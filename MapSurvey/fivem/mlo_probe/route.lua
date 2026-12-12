-- Match the YMAP exported by Sollumz. The local offsets stay fixed when the whole map moves.
local origin = vector3(420, -1015, 28.29)
local yaw = 90
local angle = math.rad(yaw)
local function world(x, y, z)
    return origin + vector3(x * math.cos(angle) - y * math.sin(angle),
        x * math.sin(angle) + y * math.cos(angle), z)
end

MloProbe = {
    archetype = 'mz_mrpd_pavilion',
    steps = {
        { name = 'exterieur', point = world(0, -5.4, 0), heading = yaw, interior = false },
        { name = 'entree', point = world(0, -2.2, 0), heading = yaw, interior = true },
        { name = 'service', point = world(0, 1.3, 0), heading = (yaw + 180) % 360, interior = true },
    },
    walls = {
        { name = 'mur-est', from = world(2.7, -1.8, 1.45), to = world(4.2, -1.8, 1.45), hit = true },
        { name = 'passage-service', from = world(0, -.7, 1.45), to = world(0, .7, 1.45), hit = false },
        { name = 'sortie', from = world(0, -3.2, 1.45), to = world(0, -5, 1.45), hit = false },
    },
}
