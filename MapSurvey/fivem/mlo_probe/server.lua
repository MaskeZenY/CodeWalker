local runs = {}
local runNumber = 0

local function startProbe(player)
    if not player or not GetPlayerName(player) then
        print('[mlo_probe] usage: mlo_probe <connected server player ID>')
        return
    end
    if runs[player] then
        print('[mlo_probe] this player already has a test running')
        return
    end
    runNumber = runNumber + 1
    local run = { id = ('%d-%d-%d'):format(os.time(), player, runNumber), screenshots = {} }
    runs[player] = run
    TriggerClientEvent('mlo_probe:run', player, run.id)
    SetTimeout(150000, function()
        if runs[player] == run then
            runs[player] = nil
            print(('[mlo_probe] %s timed out without a report'):format(run.id))
        end
    end)
end

RegisterCommand('mlo_probe', function(source, args)
    if source == 0 then startProbe(tonumber(args[1])) end
end, true)

RegisterNetEvent('mlo_probe:ready', function()
    if GetConvarInt('mlo_probe_autorun', 0) == 1 then
        startProbe(source)
    end
end)

RegisterNetEvent('mlo_probe:capture', function(runId, index)
    local player = source
    local run = runs[player]
    if not run or run.id ~= runId or not MloProbe.steps[index] or run.screenshots[index] then return end
    run.screenshots[index] = true
    if GetResourceState('screenshot-basic') ~= 'started' then
        TriggerClientEvent('mlo_probe:screenshotReply', player, runId, index, 'screenshot-basic absent')
        return
    end
    local filename = ('cache/mlo-%s-%02d.jpg'):format(runId, index)
    exports['screenshot-basic']:requestClientScreenshot(player, { fileName = filename }, function(err, _)
        TriggerClientEvent('mlo_probe:screenshotReply', player, runId, index, err and tostring(err) or filename)
    end)
end)

RegisterNetEvent('mlo_probe:report', function(runId, data)
    local player = source
    local run = runs[player]
    if not run or run.id ~= runId or type(data) ~= 'string' or #data > 32000 then return end
    runs[player] = nil
    local filename = ('report-%s.json'):format(run.id)
    if SaveResourceFile(GetCurrentResourceName(), filename, data, #data) then
        print(('[mlo_probe] report saved: %s'):format(filename))
    else
        print(('[mlo_probe] could not save %s'):format(filename))
    end
end)

AddEventHandler('playerDropped', function()
    runs[source] = nil
end)
