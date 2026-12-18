config.mode = 'fortress'
config.target = 'kittens'

-- kittens is a developer plugin and is not built unless BUILD_DEV_PLUGINS is
-- on, so these tests are skipped on builds where throwtest is unavailable
local function has_throwtest()
    for _, plugin in ipairs(dfhack.internal.listPlugins()) do
        if plugin == 'kittens' then
            for _, command in ipairs(dfhack.internal.listCommands(plugin)) do
                if command == 'throwtest' then
                    return true
                end
            end
        end
    end
    return false
end

function test.exception_returns_failure()
    if not has_throwtest() then return end
    local output, status = dfhack.run_command_silent('throwtest')
    expect.eq(CR_FAILURE, status)
    expect.str_find('test exception', output)
end

function test.nonstd_exception_returns_failure()
    if not has_throwtest() then return end
    local output, status = dfhack.run_command_silent('throwtest nonstd')
    expect.eq(CR_FAILURE, status)
    expect.str_find("Exception in kittens command", output)
end

local function hook_status()
    local output = dfhack.run_command_silent('throwtest status')
    local throws, enabled = output:match('throws (%d+) enabled (%a+)')
    return tonumber(throws), enabled == 'true'
end

-- arms the kittens hook to throw, runs fn, then disarms and re-pauses
local function with_armed_hook(hook, fn)
    local was_paused = df.global.pause_state
    dfhack.run_command_silent('throwtest ' .. hook)
    dfhack.with_finalize(function()
        dfhack.run_command_silent('throwtest reset')
        df.global.pause_state = was_paused
    end, fn)
end

function test.onupdate_exception_disables_plugin()
    if not has_throwtest() then return end
    with_armed_hook('onupdate', function()
        delay(5)
        local throws, enabled = hook_status()
        expect.eq(1, throws, 'plugin_onupdate should not be called again')
        expect.false_(enabled)
    end)
end

function test.statechange_exception_disables_plugin()
    if not has_throwtest() then return end
    with_armed_hook('statechange', function()
        -- every pause or unpause is a state change event
        for _ = 1, 4 do
            df.global.pause_state = not df.global.pause_state
            delay(2)
        end
        local throws, enabled = hook_status()
        expect.eq(1, throws)
        expect.false_(enabled)
    end)
end

function test.event_handler_exception_disables_plugin()
    if not has_throwtest() then return end
    with_armed_hook('event', function()
        -- tick events need the game to run
        df.global.pause_state = false
        delay_until(function() return hook_status() > 0 end)
        delay(5)
        local throws, enabled = hook_status()
        expect.eq(1, throws, 'the throwing handler should be unregistered')
        expect.false_(enabled)
    end)
end

function test.enable_exception_fails()
    if not has_throwtest() then return end
    with_armed_hook('enable', function()
        local output, status = dfhack.run_command_silent('enable kittens')
        expect.ne(CR_OK, status)
        expect.str_find('Exception in kittens plugin_enable', output)
        local throws, enabled = hook_status()
        expect.eq(1, throws)
        expect.false_(enabled)
    end)
end
