#!/usr/bin/env python3
"""Resolve a GTA V building by archetype and open an accurately placed Sollumz study."""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
import os
from pathlib import Path, PureWindowsPath
import re
import subprocess
from textwrap import dedent
from xml.etree import ElementTree

from blender_mcp import execute


IMPORT = dedent('''
    import bpy
    import json
    from mathutils import Quaternion, Vector

    original = bpy.context.scene
    scene = bpy.data.scenes.new(spec["target"]["archetype"] + " | relevé")
    bpy.context.window.scene = scene

    def import_files(directory, names):
        result = bpy.ops.sollumz.import_assets(
            directory=directory + "/", files=[{"name": name} for name in names],
            use_custom_settings=True, ymap_instance_entities=True,
        )
        if "FINISHED" not in result:
            raise RuntimeError("Import failed: " + str(names))

    try:
        import_files(spec["drawable"][0], [spec["drawable"][1]])
        import_files(spec["ytyp"][0], [spec["ytyp"][1]])
        for directory, names in spec["ymaps"]:
            import_files(directory, names)
        candidates = [
            item for group in scene.sz_maps_container.sz_maps.groups for item in group.entities
            if item.archetype_name.lower() == spec["target"]["archetype"].lower()
            and (item.position - Vector(spec["target"]["position"])).length < 0.03
        ]
        if len(candidates) != 1 or candidates[0].linked_object is None:
            raise RuntimeError("Sollumz did not link exactly one matching building instance from the source YMAP.")
        entry = candidates[0]
        building = entry.linked_object
        bpy.context.view_layer.update()
        matrix = building.matrix_world.copy()
        translation, rotation, scale = matrix.decompose()
        x, y, z, w = spec["target"]["rotationQuaternionXYZW"]
        surveyed_rotation = Quaternion((w, x, y, z))
        if ((translation - Vector(spec["target"]["position"])).length > 0.03
                or abs(rotation.dot(surveyed_rotation)) < .9999
                or (scale - Vector(spec["target"]["scale"])).length > .01):
            raise RuntimeError("The linked building transform differs from the surveyed YMAP.")

        materials = set()
        corners = []
        if building.instance_collection:
            reference_meshes = [
                (obj, matrix @ obj.matrix_world)
                for obj in building.instance_collection.all_objects if obj.type == "MESH"
            ]
        else:
            reference_meshes = [
                (obj, obj.matrix_world)
                for obj in (building, *building.children_recursive) if obj.type == "MESH"
            ]
        for obj, transform in reference_meshes:
            corners.extend(transform @ Vector(corner) for corner in obj.bound_box)
            materials.update(mat for mat in obj.data.materials if mat)
        if not corners:
            raise RuntimeError("The building instance contains no measurable mesh geometry.")
        world_min = [min(corner[axis] for corner in corners) for axis in range(3)]
        world_max = [max(corner[axis] for corner in corners) for axis in range(3)]

        unresolved = set()
        resolved = 0
        for material in materials:
            if not material.node_tree:
                continue
            for node in material.node_tree.nodes:
                if node.type != "TEX_IMAGE" or not node.image:
                    continue
                if not node.image.has_data:
                    key = node.image.name.lower().removesuffix(".dds")
                    if key not in spec["images"]:
                        unresolved.add(key)
                        continue
                    node.image = bpy.data.images.load(spec["images"][key], check_existing=True)
                    resolved += 1
                if node.image.has_data and not node.image.packed_file:
                    node.image.pack()

        collision_collection = bpy.data.collections.new("Références | collisions vanilla")
        scene.collection.children.link(collision_collection)
        incoming = []
        for directory, name in spec["collisions"]:
            before = set(scene.objects[:])
            import_files(directory, [name])
            imported = [obj for obj in scene.objects if obj not in before]
            if not imported:
                raise RuntimeError("No collision objects imported from " + name)
            for obj in imported:
                collision_collection.objects.link(obj)
                for coll in list(obj.users_collection):
                    if coll != collision_collection:
                        coll.objects.unlink(obj)
            incoming.append(name)
        collision_collection.hide_render = True
        collision_collection.hide_viewport = True
        work_collection = bpy.data.collections.new("Mapping | plan et construction")
        scene.collection.children.link(work_collection)
        cursor = scene.cursor
        cursor.location = translation
        marker = bpy.data.objects.new("Origine locale du bâtiment (YMAP)", None)
        marker.empty_display_type = "ARROWS"
        marker.matrix_world = matrix
        work_collection.objects.link(marker)
        for area in bpy.context.screen.areas:
            if area.type == "VIEW_3D":
                region = area.spaces.active.region_3d
                region.view_location = (Vector(world_min) + Vector(world_max)) / 2
                region.view_distance = max(world_max[i] - world_min[i] for i in range(3)) * 1.65
                region.view_rotation = Quaternion((0.82, 0.42, 0.17, 0.34)).normalized()
                region.view_perspective = "PERSP"
        report = {
            "scene": scene.name, "linkedObject": building.name, "mapCoordinatesVerified": True,
            "geometryBounds": {"min": world_min, "max": world_max},
            "geometryDimensionsXYZ": [round(world_max[i] - world_min[i], 4) for i in range(3)],
            "collisionFilesImported": incoming, "samplersLinked": resolved,
            "unresolvedTextures": sorted(unresolved),
        }
        result = bpy.ops.wm.save_as_mainfile(filepath=spec["blend"], copy=True)
        if "FINISHED" not in result:
            raise RuntimeError("Saving the reference .blend failed")
        print("MAPSURVEY_RESULT " + json.dumps(report))
    except Exception:
        bpy.context.window.scene = original
        raise
''')


def build_spec(survey_path, blend):
    report = json.loads(survey_path.read_text(encoding="utf-8-sig"))
    target = report.get("target")
    if report["inventoryOnly"] or not target or report["targetMatches"] != 1:
        raise ValueError("A full by-name survey with a unique matched placement is required.")
    base = survey_path.parent.resolve()
    files = {}
    for asset in report["assets"]:
        if not asset["xml"]:
            continue
        extracted = (base / asset["xml"]).resolve()
        if extracted.is_relative_to(base) and extracted.is_file():
            files[asset["source"]] = extracted

    def split(path):
        return [path.parent.as_posix(), path.name]

    def required(source):
        if source not in files:
            raise ValueError(f"A required export is missing: {source}")
        return files[source]

    drawable = required(target["ydr"])
    ytyp = required(target["ytyp"])
    maps = defaultdict(list)
    for source in target["ymapChain"]:
        folder, name = split(required(source))
        maps[folder].append(name)

    candidates = report["targetCollisionCandidates"]
    building_archive = PureWindowsPath(target["ydr"]).parent
    physical = [
        path for path in candidates if path in files and not PureWindowsPath(path).name.startswith("ma@")
    ]
    physical.sort(key=lambda path: (PureWindowsPath(path).parent != building_archive, path))
    if not physical:
        raise ValueError("No matching physical collision exported. Inspect the survey before building.")

    texture_names = set()
    xml = ElementTree.parse(drawable)
    for parameter in xml.findall(".//Parameters/Item"):
        name = parameter.findtext("Name")
        if parameter.get("type") == "Texture" and name:
            texture_names.add(name.lower())
    dds = defaultdict(list)
    for path in (base / "assets").rglob("*"):
        if path.suffix.lower() == ".dds" and path.stem.lower() in texture_names:
            dds[path.stem.lower()].append(path)
    archetypes = ElementTree.parse(ytyp).findall("./archetypes/Item")
    texture_dictionary = next((
        (item.findtext("textureDictionary") or "").lower() for item in archetypes
        if (item.findtext("name") or "").lower() == target["archetype"].lower()
    ), "")

    def identical(items):
        return items[0] if items and (
            len(items) == 1 or len({sha256(path.read_bytes()).digest() for path in items}) == 1
        ) else None

    # Prefer the declared dictionary. Shared textures with identical DDS payloads are interchangeable.
    images = {}
    for name, options in dds.items():
        options.sort()
        tiers = [
            [p for p in options if p.parent.name.lower() == dictionary]
            for dictionary in (texture_dictionary + "+hi", texture_dictionary) if texture_dictionary
        ] + [
            [p for p in options if p.is_relative_to(drawable.parent)],
            [p for p in options if p.parent.name.lower().endswith("+hi")],
            options,
        ]
        for tier in tiers:
            candidate = identical(tier)
            if candidate:
                images[name] = candidate.as_posix()
                break
    return {
        "target": target, "drawable": split(drawable), "ytyp": split(ytyp),
        "ymaps": list(maps.items()), "collisions": [split(files[path]) for path in physical],
        "images": images, "blend": blend.as_posix(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archetype", help="GTA archetype, e.g. bh1_49_bld_chrch")
    parser.add_argument("--gta", default=os.environ.get("MAPSURVEY_GTA"))
    parser.add_argument("--codewalker", default=os.environ.get("MAPSURVEY_CODEWALKER"))
    parser.add_argument("--output", type=Path, help="Override the project folder under Documents/Mapping")
    parser.add_argument("--survey", type=Path, help="Reuse an existing full by-name survey")
    parser.add_argument("--map", help="Pick a YMAP when the archetype occurs at multiple locations")
    parser.add_argument("--entity-index", type=int)
    parser.add_argument("--uvx", default="uvx")
    parser.add_argument("--uv-work", type=Path)
    options = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9_@+.-]+", options.archetype) or options.archetype in (".", ".."):
        parser.error("Pass a GTA archetype name or hexadecimal hash")
    projects = Path(os.environ.get("MAPSURVEY_PROJECTS", str(Path.home() / "Documents" / "Mapping")))
    output = (options.output or projects / options.archetype).resolve()
    survey_path = options.survey or output / "source" / "survey" / "survey.json"
    blend = output / "blender" / (options.archetype + "-reference.blend")
    summary = output / "validation" / "releve-batiment.json"
    if blend.is_file() and summary.is_file():
        report = json.loads(summary.read_text(encoding="utf-8"))
        match = report["target"]
        if (options.archetype.lower() not in (match["archetype"].lower(), match["hash"].lower()) or
                (options.map and PureWindowsPath(match["ymap"]).stem.lower() != Path(options.map.lower()).stem) or
                (options.entity_index is not None and options.entity_index != match["entityIndex"])):
            parser.error("This project refers to a different placement. Choose a separate --output.")
        if options.survey and Path(report["survey"]).resolve() != options.survey.resolve():
            parser.error("This project has a different survey. Choose a separate --output.")
        print(blend)
        return
    if blend.exists():
        parser.error("An existing .blend has no matching report. Use a separate --output to preserve it.")
    if not options.survey and not survey_path.is_file():
        if not options.gta or not options.codewalker:
            parser.error("Supply --gta and --codewalker, or set MAPSURVEY_GTA and MAPSURVEY_CODEWALKER")
        cmd = ["pwsh", "-NoProfile", "-File", str(Path(__file__).with_name("Survey-GtaArea.ps1")),
               "-Gta", options.gta, "-CodeWalker", options.codewalker, "-Archetype", options.archetype,
               "-Output", str(survey_path.parent)]
        if options.map:
            cmd.extend(["-MapName", options.map])
        if options.entity_index is not None:
            cmd.extend(["-EntityIndex", str(options.entity_index)])
        subprocess.run(cmd, check=True)
    spec = build_spec(survey_path, blend)
    if options.archetype.lower() not in (spec["target"]["archetype"].lower(), spec["target"]["hash"].lower()):
        raise ValueError("The supplied survey belongs to another archetype.")
    if (options.map and PureWindowsPath(spec["target"]["ymap"]).stem.lower() != Path(options.map.lower()).stem or
            options.entity_index is not None and options.entity_index != spec["target"]["entityIndex"]):
        raise ValueError("The supplied survey belongs to another placement.")
    for folder in ("blender", "exports/xml", "resource/stream", "validation"):
        (output / folder).mkdir(parents=True, exist_ok=True)
    result = execute("spec = " + repr(spec) + "\n" + IMPORT, options.uvx, options.uv_work)
    if not blend.is_file() or blend.stat().st_size == 0:
        raise RuntimeError("Blender reported success but the reference file is missing.")
    result.update(target=spec["target"], referenceBlend=str(blend), survey=str(survey_path.resolve()))
    summary.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    readme = output / "README.md"
    if not readme.exists():
        readme.write_text(dedent(f"""\
            # {spec["target"]["archetype"]}

            Référence du bâtiment importée et placée à partir du YMAP d’origine.

            - `source/survey/` contient le relevé GTA et les XML et DDS extraits si le relevé a été généré ici.
            - `blender/` contient le .blend de référence, puis le projet de mapping.
            - `exports/xml/` contient les exports intermédiaires du mapping.
            - `resource/` reçoit le `fxmanifest.lua` et les binaires jouables dans `stream/`.
            - `validation/` contient le relevé de géométrie, puis les rapports et captures de contrôle.

            Le fichier `validation/releve-batiment.json` indique le YMAP, le repère monde, les collisions importées, les cotes extérieures et le chemin du relevé.
            """), encoding="utf-8")
    print(blend)


if __name__ == "__main__":
    main()
