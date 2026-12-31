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
