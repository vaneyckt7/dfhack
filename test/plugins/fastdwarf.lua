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
