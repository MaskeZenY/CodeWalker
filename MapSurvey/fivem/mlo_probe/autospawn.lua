-- Enabled only on a dedicated test instance that sets mlo_probe_autospawn to 1.
if GetConvarInt('mlo_probe_autospawn', 0) ~= 1 then return end

CreateThread(function()
    while not NetworkIsSessionStarted() do Wait(100) end
    local step = MloProbe.steps[1]
    exports.spawnmanager:setAutoSpawn(false)
    exports.spawnmanager:spawnPlayer({
        x = step.point.x, y = step.point.y, z = step.point.z + 0.1,
        heading = step.heading, model = 'mp_m_freemode_01', skipFade = false,
    }, function()
        TriggerServerEvent('mlo_probe:ready')
    end)
end)
