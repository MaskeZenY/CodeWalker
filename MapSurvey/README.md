# GTA V Legacy area survey

This PowerShell 7 CLI reads a local GTA V Legacy installation with an existing CodeWalker build. It finds map placements in and around a point, resolves their archetypes and asset dependencies, and exports a reference pack for Blender and Sollumz.

## Run

Use the directory containing `CodeWalker.Core.dll`, `SharpDX.dll` and `SharpDX.Mathematics.dll`. CodeWalker dev46 is the tested build. Supply the actual paths and in-game world coordinates.

### Start from a building name

```powershell
python ./MapSurvey/Prepare-MloBuilding.py bh1_49_bld_chrch --gta 'E:/Grand Theft Auto V' --codewalker 'E:/CodeWalker30_dev46'
```

This command runs a survey and prepares a reference `.blend` through the open Blender MCP session with Sollumz enabled. It resolves the active YMAP instance by name, imports its map hierarchy, linked drawable and physical collision candidates, checks the world transform against CodeWalker, measures the visual geometry and reports unresolved texture references. It saves the editable reference and `releve-batiment.json`. Use `--uvx` if uvx is outside PATH. Installations can be provided by `MAPSURVEY_GTA` and `MAPSURVEY_CODEWALKER`. If an archetype has multiple placements, the CLI reports the candidates and accepts `--map` and `--entity-index` to select one.

The default project location is `Documents/Mapping/<archetype>/`. Source exports are kept in `source/survey/`, the Blender file in `blender/` and the reference report in `validation/`. The project reserves `exports/xml/` for intermediate mapping exports and `resource/stream/` for the final FiveM binaries. A repeat command reuses a complete, matching reference. Override the location with `--output` or change the default parent with `MAPSURVEY_PROJECTS`.

Use the prepared scene for architectural planning and editing. The measured bounds describe the outer visual asset; usable interior and openings still need to be established from the actual mesh and inspections. The building command leaves the GTA archives read-only.

### Survey only

Pass `-Archetype bh1_49_bld_chrch` without `-X` or `-Y` for the by-name survey without starting Blender. To explicitly center the survey on a given point, use coordinates:

```powershell
pwsh -NoProfile -File ./MapSurvey/Survey-GtaArea.ps1 `
  -Gta 'E:/Grand Theft Auto V' `
  -CodeWalker 'E:/CodeWalker30_dev46' `
  -X 425 -Y -979 -Radius 18 `
  -Archetype dt1_19_lspd05 `
  -Output './mission-row-survey'
```

- `-Archetype` marks the target by name or hexadecimal hash while keeping nearby placements in the inventory. Check the target matches and the coordinates before importing. If the name is unknown, start with `-InventoryOnly` and inspect the nearest results.
- `-InventoryOnly` writes only the JSON inventory and performs no asset extraction. Each command requires a new or empty output folder.
- `-Dlc` selects a CodeWalker Legacy DLC build by name. By default the script selects the latest Legacy DLC build found locally.

## Output

- `survey.json` contains world transforms, the source YMAP and entity index, target matches, sector collision and occlusion candidates, archive-to-export paths and unresolved dependencies. Rotations use CodeWalker's world orientation in XYZW quaternion order.
- `assets/` contains CodeWalker XML and the DDS textures emitted by its exporter, preserving separate archive paths. Assets include nearby YMAPs and resolved YTYP, drawable, texture dictionary and collision references.

The radius uses the XY plane at all elevations. Large assets touching the area may have pivots farther away. Exported YMAP files are complete source tiles. Use the filtered placements in `survey.json` to decide which entities to retain when importing. Sector collisions and occlusion files are candidates for visual review. The inventory reports unresolved references and archive or export errors for follow-up.

Inspect the pack in Blender with Sollumz, starting with the target placement and its source drawable. The CLI writes reference files outside the GTA installation. Keep the extracted game assets local. CodeWalker DLLs and game assets are supplied by the user and are absent from this repository's survey directory.

## Context preview and runtime verification

For a real building, import its source YMAP, YTYP, drawable and relevant collisions in Sollumz. Compare the linked Blender instance with the YMAP world transformation before planning an interior. This preserves orientation and lets you take real dimensions from the reference meshes.

`Render-MloContext.py` creates a context PNG through a running Blender MCP session with Sollumz enabled. It imports resolved high-detail YDR files, places them with the MapSurvey transforms and renders a placed collection instance from the active scene. It uses Blender's Workbench renderer. Its JSON reports omitted placements and import failures.

```powershell
python ./MapSurvey/Render-MloContext.py --survey ./mission-row-survey/survey.json --instance mz_mrpd_pavilion.001 --eye 452 -1052 51 --target 423 -1011 28 --output ./mission-row-context.png
```

Supply the name of the actual instance in the active scene. The command needs Python 3.10+ and `uvx` on PATH (or pass `--uvx`). Use a survey with assets, rather than an inventory-only report. See the [FiveM runtime probe](fivem/) for floor, wall, portal and screenshot checks against the placed map.
