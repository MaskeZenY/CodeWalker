# FiveM runtime check for a placed MLO

`mlo_probe` is a test-only resource. Install it next to the mapping on a controlled FXServer, start the mapping first, then start `mlo_probe`. For game captures, also start [screenshot-basic](https://github.com/citizenfx/screenshot-basic). Runs without screenshot-basic still record collision and room checks.

1. Edit `mlo_probe/route.lua` to match the mapping's world coordinates and its actual walls, portals and floor heights. The included route corresponds to the ground-level Mission Row pavilion demo, anchored at `420, -1015, 28.29` with 90° yaw. Local offsets are transformed through that same anchor.
2. Connect a FiveM client to the test server and spawn on foot. Run `mlo_probe <server-player-id>` from the server console. The pass samples a floor at each checkpoint, records room IDs, shoots test rays through known walls and passages, then returns the player to their starting location.
3. Read the resulting `report-*.json` in the resource directory. Captures appear in the server's `cache/` directory when screenshot-basic is running. The probe checks the existing YMAP instance without calling `CreateObject`.
4. Walk the route normally as a separate review of transitions, camera, textures, graphics and lighting. Keep the report, screenshots and game build alongside the matching map export.

Server startup and the client's probe result are separate checks. Treat a missing report, failed capture, incomplete ray or absent interior as unresolved. Keep the probe off public or production servers.

On a dedicated test server without a gamemode, start `spawnmanager` first and set `setr mlo_probe_autospawn 1` before starting the probe to spawn at the first checkpoint. Set `set mlo_probe_autorun 1` to start the route after that spawn. Other setups leave these convars unset and use the server console command.
