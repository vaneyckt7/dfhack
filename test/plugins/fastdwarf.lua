config.mode = 'fortress'
config.target = 'fastdwarf'

local function run(...)
    return dfhack.run_command_silent('fastdwarf', ...)
end

config.wrapper = function(test_fn)
    dfhack.with_finalize(function() run('0') end, test_fn)
end

function test.invalid_modes_are_wrong_usage()
    for _, args in ipairs{{'4'}, {'-1'}, {'3', '3'}, {'3', '-1'}} do
        local _, status = run(table.unpack(args))
        expect.eq(CR_WRONG_USAGE, status, table.concat(args, ' '))
    end
    expect.str_find('fast = 0, teleport = 0', (run('status')))
end

function test.tele_mode_2_is_accepted()
    run('3', '2')
    expect.str_find('fast = 3, teleport = 2', (run('status')))
end

function test.fast_modes_affect_the_right_units()
    df.global.pause_state = true
    local unit = dfhack.units.getCitizens(true)[1]
    local action = df.unit_action:new()
    action.type = df.unit_action_type.Move
    unit.actions:insert('#', action)
    local flags1, flags2, mood = unit.flags1.whole, unit.flags2.whole, unit.mood
    local hist_figure_id, civ_id = unit.hist_figure_id, unit.civ_id

    local function expect_timer(timer, mode, comment)
        run(mode)
        action.data.move.timer = 100
        delay(10)
        expect.eq(timer, action.data.move.timer, ('mode %s, %s'):format(mode, comment))
    end

    dfhack.with_finalize(function()
        unit.flags1.whole, unit.flags2.whole, unit.mood = flags1, flags2, mood
        unit.hist_figure_id, unit.civ_id = hist_figure_id, civ_id
        unit.actions:erase(#unit.actions - 1)
        action:delete()
    end, function()
        expect_timer(100, '0', 'citizen')
        expect_timer(1, '1', 'citizen')
        expect_timer(1, '3', 'citizen')

        unit.flags1.merchant = true
        expect_timer(100, '1', 'merchant')
        expect_timer(1, '3', 'merchant')
        unit.mood = df.mood_type.Berserk
        expect_timer(100, '3', 'berserk merchant')

        unit.mood = df.mood_type.None
        unit.flags1.merchant = false
        unit.flags1.forest = true
        expect_timer(1, '3', 'caravan guard')

        unit.flags1.forest = false
        unit.flags1.inactive = true
        expect_timer(100, '3', 'off the map')

        unit.flags1.inactive = false
        unit.hist_figure_id = -1
        unit.flags2.resident = true
        expect_timer(1, '3', 'long-term resident')

        unit.flags2.resident = false
        unit.civ_id = -1
        expect_timer(100, '3', 'wild')
        unit.flags2.visitor_uninvited = true
        expect_timer(100, '3', 'uninvited visitor')

        unit.flags2.visitor_uninvited = false
        unit.flags1.tame = true
        expect_timer(1, '3', 'tame')
    end)
end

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
