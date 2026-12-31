config.target = 'core'

local function get_lua_timers()
    return (select(6, dfhack.internal.getPerfCounters()))
end

local function run_timer(name)
    local ran = false
    local function callback()
        local start_ms = dfhack.getTickCount()
        while dfhack.getTickCount() - start_ms < 20 do end
        ran = true
    end
    local id = dfhack.timeout(1, 'frames', callback, name)
    expect.eq(callback, dfhack.timeout_active(id))
    delay_until(function() return ran end)
end

function test.timeout_name()
    dfhack.with_finalize(
        dfhack.internal.resetPerfCounters,
        function()
            dfhack.internal.resetPerfCounters(true)
            run_timer()
            expect.nil_(get_lua_timers()[''])
            run_timer('test timer')
            expect.ge(get_lua_timers()['test timer'], 20)
            run_timer('test timer')
            expect.ge(get_lua_timers()['test timer'], 40)
        end)
end

function test.timeout_name_not_a_string()
    expect.error_match('string expected', function()
        dfhack.timeout(1, 'frames', function() end, {})
    end)
end
