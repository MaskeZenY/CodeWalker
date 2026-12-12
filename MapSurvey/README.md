# GTA V Legacy area survey

This PowerShell 7 CLI reads a local GTA V Legacy installation with an existing CodeWalker build. It finds map placements in and around a point, resolves their archetypes and asset dependencies, and exports a reference pack for Blender and Sollumz.

## Run

Use the directory containing `CodeWalker.Core.dll`, `SharpDX.dll` and `SharpDX.Mathematics.dll`. CodeWalker dev46 is the tested build. Supply the actual paths and in-game world coordinates.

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
