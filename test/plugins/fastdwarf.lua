config.mode = 'fortress'
config.target = 'fastdwarf'

local function run(...)
    return dfhack.run_command_silent('fastdwarf', ...)
end

config.wrapper = function(test_fn)
    dfhack.with_finalize(function() run('0') end, test_fn)
end

function test.speed_is_shown_until_reset()
    local _, status = run('1', '0', '4')
    expect.eq(CR_OK, status)
    local output = run('status')
    expect.str_find('fast = 1, teleport = 0', output)
    expect.str_find('reduced by an extra 4 per tick', output)

    run('1')
    output = run('status')
    expect.str_find('fast = 1, teleport = 0', output)
    expect.nil_(output:find('per tick'))
end

function test.reload_keeps_all_units_fast()
    run('2')
    expect.true_(df.global.debug_turbospeed)
    expect.eq(CR_OK, select(2, dfhack.run_command_silent('reload', 'fastdwarf')))
    expect.str_find('fast = 2, teleport = 0', (run('status')))
    expect.true_(df.global.debug_turbospeed)
end

function test.can_be_turned_off_outside_a_site()
    local plotinfo = df.global.plotinfo
    local site_id, fortress_site = plotinfo.site_id, plotinfo.main.fortress_site
    for _, turn_off in ipairs{{'fastdwarf', '0'}, {'disable', 'fastdwarf'}} do
        run('2')
        dfhack.with_finalize(function()
            plotinfo.site_id = site_id
            plotinfo.main.fortress_site = fortress_site
        end, function()
            plotinfo.site_id = -1
            plotinfo.main.fortress_site = nil
            expect.false_(dfhack.isSiteLoaded())
            expect.eq(CR_OK, select(2, dfhack.run_command_silent(turn_off)), turn_off[1])
            expect.false_(df.global.debug_turbospeed, turn_off[1])
            expect.eq(CR_FAILURE, select(2, run('2')), 'already off')
        end)
    end
end

function test.invalid_speed_is_wrong_usage()
    for _, args in ipairs{{'1', '0', '-1'}, {'1', '0', '0'}, {'1', '0', '0.5'}, {'1', '0', 'abc'},
        {'0', '0', '4'}, {'2', '0', '4'}, {'1', '0', '4', '4'}} do
        local _, status = run(table.unpack(args))
        expect.eq(CR_WRONG_USAGE, status, table.concat(args, ' '))
    end
    expect.str_find('fast = 0, teleport = 0', (run('status')))
end

function test.speed_reduces_timers_only_on_a_new_tick()
    df.global.pause_state = true
    local unit = dfhack.units.getCitizens(true)[1]
    local action = df.unit_action:new()
    action.type = df.unit_action_type.Move
    action.id = -1
    unit.actions:insert('#', action)
    dfhack.with_finalize(function()
        unit.actions:erase(#unit.actions - 1)
        action:delete()
    end, function()
        run('1', '0', '4')
        delay(5) -- the first update after enabling counts as a new tick
        action.data.move.timer = 100
        delay(10)
        expect.eq(100, action.data.move.timer, 'paused')

        df.global.world.frame_counter = df.global.world.frame_counter + 1
        delay(10)
        expect.eq(96, action.data.move.timer, 'one new tick')
    end)
end
