#!/usr/bin/env python3
"""Render a placed Blender MLO with a local MapSurvey reference pack, using Blender MCP."""
import argparse
import json
import os
from pathlib import Path
import subprocess
from textwrap import dedent


def prepare_scene(survey_path, limit, instance, eye, target, lens, ortho, output):
    survey = json.loads(survey_path.read_text(encoding="utf-8-sig"))
    if survey["inventoryOnly"]:
        raise ValueError("This survey has no assets. Run the full MapSurvey export first.")
    models = {}
    textures = {}
    base = survey_path.parent.resolve()
    for asset in survey["assets"]:
        if not asset["xml"]:
            continue
        path = (base / asset["xml"]).resolve()
        if not path.is_relative_to(base):
            raise ValueError(f"Survey path escapes the pack: {path.name}")
        if path.name.lower().endswith(".ydr.xml") and path.is_file():
            models.setdefault(path.name[:-8].lower(), []).append(path)
    for texture in (base / "assets").rglob("*"):
        if texture.suffix.lower() == ".dds" and texture.is_file():
            textures.setdefault(texture.stem.lower(), []).append(texture)

    def priority(item):
        name = item["name"].lower()
        large = name.startswith(("dt1_", "hei_dt1_", "sc1_", "bh1_", "hw1_", "id1_", "id2_"))
        return (not item["target"], not large, item["distanceXY"])

    placements = []
    seen = set()
    skipped = {"lod": 0, "missing_or_ambiguous_drawable": 0, "model_limit": 0}
    for entry in sorted(survey["placements"], key=priority):
        if not entry["lod"].endswith("_HD") and not entry["lod"].endswith("_ORPHANHD"):
            skipped["lod"] += 1
            continue
        name = entry["name"].lower()
        matches = models.get(name, [])
        if len(matches) != 1:
            skipped["missing_or_ambiguous_drawable"] += 1
            continue
        if name not in seen and len(seen) >= limit:
            skipped["model_limit"] += 1
            continue
        seen.add(name)
        placements.append({
            "model": matches[0].as_posix(), "position": entry["position"],
            "quaternion": entry["rotationQuaternionXYZW"], "scale": entry["scale"],
        })
    if not placements:
        raise ValueError("No matching high-detail YDR files were found in this survey.")

    texture_names = set()
    from xml.etree import ElementTree
    for model in {entry["model"] for entry in placements}:
        xml = ElementTree.parse(model).getroot()
        texture_names.update(
            name.text.lower() for item in xml.findall(".//Parameters/Item")
            if item.get("type") == "Texture"
            and (name := item.find("Name")) is not None and name.text
        )
    return {
        "placements": placements,
        "textures": {
            key: items[0].as_posix() for key, items in textures.items()
            if len(items) == 1 and key in texture_names
        },
        "instance": instance, "eye": eye, "target": target, "lens": lens, "ortho": ortho,
        "output": output.as_posix(), "skipped": skipped,
    }


SCENE_SCRIPT = dedent('''
    import bpy
    import json
    from mathutils import Quaternion, Vector

    source_scene = bpy.context.scene
    wanted = spec["instance"]
    matches = [
        obj for obj in source_scene.objects
        if obj.instance_type == "COLLECTION" and obj.instance_collection
        and (obj.name == wanted or obj.instance_collection.name == wanted + ".for_instancing")
    ]
    if len(matches) != 1:
        raise RuntimeError("Expected one placed collection instance in the active Blender scene: " + wanted)
    placed = matches[0]
    parent = bpy.data.scenes.new("MapSurvey | world preview")
    bpy.context.window.scene = parent
    parent.collection.objects.link(placed)
    shared = {}
    imported = 0
    missing = []

    def style_material(material):
        if not material or not material.node_tree:
            return
        sampler = material.node_tree.nodes.get("DiffuseSampler")
        if sampler is None:
            return
        image = sampler.image
        key = image.name.split(".")[0].lower() if image else ""
        if image and not image.has_data and key in spec["textures"]:
            sampler.image = bpy.data.images.load(spec["textures"][key], check_existing=True)
            image = sampler.image
        light_linear = (0.32, 0.34, 0.36)
        if image and image.has_data and min(image.size) > 0:
            width, height = image.size
            pixels = image.pixels
            totals = [0.0, 0.0, 0.0]
            collected = 0
            for row in (1, 3, 5, 7):
                for column in (1, 3, 5, 7):
                    i = ((height * row // 8) * width + (width * column // 8)) * 4
                    if pixels[i + 3] < 0.45:
                        continue
                    for channel in range(3):
                        totals[channel] += pixels[i + channel]
                    collected += 1
            if collected:
                light_linear = tuple(max(0.055, min(0.84, total / collected)) for total in totals)
        material.diffuse_color = (*light_linear, 1)

    for placement in spec["placements"]:
        path = placement["model"]
        if path not in shared:
            previous = set(parent.objects[:])
            directory, filename = path.rsplit("/", 1)
            result = bpy.ops.sollumz.import_assets(directory=directory + "/", files=[{"name": filename}])
            objects = [obj for obj in parent.objects if obj not in previous]
            if "FINISHED" not in result or not objects:
                shared[path] = None
                missing.append(filename)
                continue
            group = bpy.data.collections.new("Vanilla | " + filename[:-8])
            styled = set()
            for obj in objects:
                group.objects.link(obj)
                if obj.type == "MESH":
                    for material in obj.data.materials:
                        if material and material not in styled:
                            style_material(material)
                            styled.add(material)
                for linked in list(obj.users_collection):
                    if linked != group:
                        linked.objects.unlink(obj)
            shared[path] = group
            imported += 1
        group = shared[path]
        if group is None:
            continue
        proxy = bpy.data.objects.new(group.name, None)
        proxy.instance_type = "COLLECTION"
        proxy.instance_collection = group
        proxy.location = placement["position"]
        x, y, z, w = placement["quaternion"]
        proxy.rotation_mode = "QUATERNION"
        proxy.rotation_quaternion = Quaternion((w,x,y,z))
        proxy.scale = placement["scale"]
        parent.collection.objects.link(proxy)

    camera_data = bpy.data.cameras.new("MapSurvey camera")
    camera = bpy.data.objects.new("MapSurvey camera", camera_data)
    parent.collection.objects.link(camera)
    parent.camera = camera
    camera.location = spec["eye"]
    camera.rotation_euler = (Vector(spec["target"]) - camera.location).to_track_quat("-Z", "Y").to_euler()
    camera_data.lens = spec["lens"]
    if spec["ortho"]:
        camera_data.type = "ORTHO"
        camera_data.ortho_scale = spec["ortho"]
    camera_data.clip_end = 2000
    parent.render.engine = "BLENDER_WORKBENCH"
    parent.render.resolution_x = 1600
    parent.render.resolution_y = 1000
    parent.render.resolution_percentage = 100
    parent.render.image_settings.file_format = "PNG"
    parent.render.filepath = spec["output"]
    parent.world = bpy.data.worlds.new("MapSurvey background")
    parent.world.color = (0.13, 0.16, 0.19)
    shading = parent.display.shading
    shading.light = "STUDIO"
    shading.color_type = "MATERIAL"
    shading.background_type = "WORLD"
    shading.show_cavity = True
    shading.cavity_type = "BOTH"
    shading.show_shadows = True
    try:
        result = bpy.ops.render.render(write_still=True)
        if "FINISHED" not in result:
            raise RuntimeError("Blender did not complete the render")
        print("MAPSURVEY_RESULT " + json.dumps({
            "importedDrawables": imported,
            "instances": sum(obj.instance_type == "COLLECTION" for obj in parent.objects) - 1,
            "importFailures": missing, "skipped": spec["skipped"],
        }))
    finally:
        bpy.context.window.scene = source_scene
''')


def render(code, uvx, work):
    env = dict(os.environ, BLENDER_MCP_SAFE_MODE="1")
    if work:
        env.update(UV_CACHE_DIR=str(work / "cache"), UV_PYTHON_INSTALL_DIR=str(work / "python"))
    arguments = [uvx, "--python", "3.11", "mcp-for-blender@2.5.2", "--host", "127.0.0.1"]
    with subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          encoding="utf-8", env=env) as process:
        def request(method, params=None, request_id=None):
            message = {"jsonrpc": "2.0", "method": method}
            if params is not None:
                message["params"] = params
            if request_id is not None:
                message["id"] = request_id
            process.stdin.write(json.dumps(message) + "\n")
            process.stdin.flush()
            if request_id is not None:
                for line in process.stdout:
                    reply = json.loads(line)
                    if reply.get("id") == request_id:
                        if "error" in reply:
                            raise RuntimeError(reply["error"])
                        return reply["result"]
                raise RuntimeError(f"MCP closed before replying to {method}")

        try:
            request("initialize", {
                "protocolVersion": "2025-03-26", "capabilities": {},
                "clientInfo": {"name": "mapsurvey-context", "version": "1.0"},
            }, 1)
            request("notifications/initialized")
            response = request("tools/call", {
                "name": "execute_blender_code", "arguments": {"code": code},
            }, 2)
            result = response.get("structuredContent", {}).get("result", "")
            for line in result.splitlines():
                if line.startswith("MAPSURVEY_RESULT "):
                    return json.loads(line.removeprefix("MAPSURVEY_RESULT "))
            raise RuntimeError(result or str(response.get("content", [])))
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--survey", type=Path, required=True)
    parser.add_argument("--instance", required=True, help="Name of the placed MLO collection instance")
    parser.add_argument("--eye", type=float, nargs=3, required=True, metavar=("X", "Y", "Z"))
    parser.add_argument("--target", type=float, nargs=3, required=True, metavar=("X", "Y", "Z"))
    parser.add_argument("--lens", type=float, default=46)
    parser.add_argument("--ortho", type=float, help="Orthographic framing width in metres")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--max-models", type=int, default=64)
    parser.add_argument("--uvx", default="uvx")
    parser.add_argument("--uv-work", type=Path)
    options = parser.parse_args()
    output = options.output.resolve()
    if output.suffix.lower() != ".png" or not 1 <= options.max_models <= 300 or not 15 <= options.lens <= 120:
        parser.error("Use a .png output, 1 to 300 models, and a 15 to 120 mm lens")
    if output.exists():
        parser.error("Choose a new output file")
    spec = prepare_scene(options.survey, options.max_models, options.instance, options.eye,
                         options.target, options.lens, options.ortho, output)
    output.parent.mkdir(parents=True, exist_ok=True)
    code = "spec = " + repr(spec) + "\n" + SCENE_SCRIPT
    report = render(code, options.uvx, options.uv_work.resolve() if options.uv_work else None)
    if not output.is_file() or output.stat().st_size == 0:
        raise RuntimeError("Blender reported success but the PNG is missing")
    output.with_suffix(".json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(output)


if __name__ == "__main__":
    main()
