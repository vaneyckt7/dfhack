config.mode = 'fortress'
config.target = 'fastdwarf'

local function get_state()
    local output = dfhack.run_command_silent('fastdwarf')
    return output:match('fast = (%d), teleport = (%d)')
end

local function test_wrapper(test_fn)
    local fast, tele = get_state()
    return dfhack.with_finalize(
        function() dfhack.run_command_silent('fastdwarf', fast, tele) end,
        test_fn)
end
config.wrapper = test_wrapper

local function expect_state(expected_fast, expected_tele)
    local fast, tele = get_state()
    expect.eq(expected_fast, fast)
    expect.eq(expected_tele, tele)
    -- the plugin only runs each frame while it is enabled
    local enabled = dfhack.run_command_silent('plug', 'fastdwarf'):find('enabled') ~= nil
    expect.eq(expected_fast ~= '0' or expected_tele ~= '0', enabled)
end

function test.teledwarf_keeps_fast_mode()
    for _, fast in ipairs{'0', '1', '2'} do
        dfhack.run_command_silent('fastdwarf', fast)
        dfhack.run_command_silent('teledwarf', '1')
        expect_state(fast, '1')
        dfhack.run_command_silent('teledwarf', '0')
        expect_state(fast, '0')
    end
end

function test.teledwarf_status()
    dfhack.run_command_silent('fastdwarf', '1', '1')
    local expected = dfhack.run_command_silent('fastdwarf')
    expect.eq(expected, (dfhack.run_command_silent('teledwarf')))
    expect.eq(expected, (dfhack.run_command_silent('teledwarf', 'status')))
    expect_state('1', '1')
end

function test.teledwarf_rejects_bad_values()
    dfhack.run_command_silent('fastdwarf', '1', '1')
    for _, args in ipairs{{'2'}, {'on'}, {'0', '0'}} do
        local _, status = dfhack.run_command_silent('teledwarf', table.unpack(args))
        expect.eq(CR_WRONG_USAGE, status)
        expect_state('1', '1')
    end
end
