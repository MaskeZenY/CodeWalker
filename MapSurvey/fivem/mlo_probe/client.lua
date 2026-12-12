local running = false
local camera
local restore
local screenshotReply

local function waitUntil(check, milliseconds)
    local expires = GetGameTimer() + milliseconds
    repeat
        if check() then return true end
        Wait(0)
    until GetGameTimer() >= expires
    return false
end

local function reset()
    if camera then
        RenderScriptCams(false, false, 0, true, true)
        DestroyCam(camera, false)
        camera = nil
    end
    ClearFocus()
    if restore and DoesEntityExist(restore.ped) then
        local position = restore.position
        RequestCollisionAtCoord(position.x, position.y, position.z)
        SetEntityCoordsNoOffset(restore.ped, position.x, position.y, position.z, false, false, false)
        SetEntityHeading(restore.ped, restore.heading)
        FreezeEntityPosition(restore.ped, false)
    end
    restore = nil
end

local function ray(from, to, ignore)
    local handle = StartShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z, 1, ignore, 7)
    local completed
    local result
    waitUntil(function()
        local state, hit, point, normal, material = GetShapeTestResultIncludingMaterial(handle)
        if state == 1 then return false end
        completed = state == 2
        if completed then
            result = { hit = hit == true or hit == 1, point = { point.x, point.y, point.z }, material = material }
        end
        return true
    end, 2000)
    return result, completed == true
end

RegisterNetEvent('mlo_probe:screenshotReply', function(runId, step, outcome)
    if source ~= 65535 then return end
    screenshotReply = { runId = runId, step = step, outcome = outcome }
end)

RegisterNetEvent('mlo_probe:run', function(runId)
    if source ~= 65535 or running then return end
    running = true
    local ped = PlayerPedId()
    local report = { archetype = MloProbe.archetype, gameBuild = GetGameBuildNumber(), steps = {}, rays = {} }
    local ok, err = xpcall(function()
        assert(DoesEntityExist(ped) and not IsEntityDead(ped) and not IsPedInAnyVehicle(ped, false),
            'A living player on foot is required')
        restore = { ped = ped, position = GetEntityCoords(ped), heading = GetEntityHeading(ped) }
        FreezeEntityPosition(ped, true)
        camera = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)
        RenderScriptCams(true, false, 0, true, true)
        for index, step in ipairs(MloProbe.steps) do
            local p = step.point
            SetFocusPosAndVel(p.x, p.y, p.z, 0, 0, 0)
            SetEntityCoordsNoOffset(ped, p.x, p.y, p.z + 0.06, false, false, false)
            SetEntityHeading(ped, step.heading)
            local streamed = waitUntil(function()
                RequestCollisionAtCoord(p.x, p.y, p.z)
                return HasCollisionLoadedAroundEntity(ped)
            end, 8000)
            SetCamCoord(camera, p.x, p.y, p.z + 1.65)
            SetCamRot(camera, -4.0, 0.0, step.heading, 2)
            Wait(350)
            local interior = GetInteriorFromEntity(ped)
            local floor, complete = ray(p + vector3(0, 0, 1.1), p - vector3(0, 0, 0.6), ped)
            local goodFloor = complete and floor.hit and math.abs(floor.point[3] - p.z) < 0.14
            screenshotReply = nil
            TriggerServerEvent('mlo_probe:capture', runId, index)
            local replied = waitUntil(function()
                return screenshotReply and screenshotReply.runId == runId and screenshotReply.step == index
            end, 12000)
            report.steps[index] = {
                name = step.name, loaded = streamed, expectedInterior = step.interior, interior = interior,
                roomKey = GetRoomKeyFromEntity(ped), floor = floor, floorPass = goodFloor == true,
                screenshot = replied and screenshotReply.outcome or 'timeout',
                pass = streamed and goodFloor == true and ((interior ~= 0) == step.interior),
            }
        end
        for _, wall in ipairs(MloProbe.walls) do
            local observed, complete = ray(wall.from, wall.to, ped)
            report.rays[#report.rays + 1] = {
                name = wall.name, expectedHit = wall.hit, result = observed,
                pass = complete and observed.hit == wall.hit or false,
            }
        end
        local entry, service = report.steps[2], report.steps[3]
        report.roomTransition = entry.interior ~= 0 and entry.interior == service.interior
            and entry.roomKey ~= 0 and service.roomKey ~= 0 and entry.roomKey ~= service.roomKey
    end, debug.traceback)
    reset()
    report.completed = ok
    if not ok then report.error = err end
    running = false
    TriggerServerEvent('mlo_probe:report', runId, json.encode(report))
end)

AddEventHandler('onResourceStop', function(name)
    if name == GetCurrentResourceName() and running then reset() end
end)
