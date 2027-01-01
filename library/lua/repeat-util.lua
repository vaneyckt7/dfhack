-- tools for registering callbacks periodically

local _ENV = mkmodule("repeat-util")

repeating = repeating or {}

dfhack.onStateChange.repeatUtilStateChange = function(code)
    if code == SC_WORLD_UNLOADED then
        for name in pairs(repeating) do
            cancel(name)
        end
    end
end

function isScheduled(name)
    return repeating[name] ~= nil
end

function listScheduled()
    local result = {}
    for name, _ in pairs(repeating) do
        table.insert(result, name)
    end
    return result
end

function cancel(name)
    if not repeating[name] then
        return false
    end
    dfhack.timeout_active(repeating[name], nil)
    repeating[name] = nil
    return true
end

function scheduleEvery(name, time, timeUnits, func)
    -- refuse a bad name (the last check is for NaN) before a timer exists: a timer without a listed name can't be canceled
    if type(name) ~= 'string' and type(name) ~= 'number' or name ~= name then
        error('invalid name: ' .. tostring(name), 2)
    end
    cancel(name)
    local timer
    local function stop()
        if repeating[name] == timer then cancel(name) end
    end
    local function helper()
        -- set the next timer first, so func can cancel or replace it; -1: no world is loaded, so func runs just once
        timer = dfhack.timeout(time, timeUnits, helper) or -1
        repeating[name] = timer

        local now_ms = dfhack.getTickCount()
        dfhack.with_onerror(stop, func)
        dfhack.internal.recordRepeatRuntime(name, now_ms)
        if timer == -1 then stop() end
    end
    helper()
end

function scheduleUnlessAlreadyScheduled(name, time, timeUnits, func)
    if repeating[name] then
        return
    end
    scheduleEvery(name, time, timeUnits, func)
end

return _ENV
