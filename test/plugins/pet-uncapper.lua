config.mode = 'fortress'
config.target = 'pet-uncapper'

local RACE = 'DOG'

local function run(...)
    return dfhack.run_command_silent('pet-uncapper', ...)
end

local function get_caps()
    local status = run('status')
    return tonumber(status:match('cap per species: (%d+)')), tonumber(status:match('\n  ' .. RACE .. ': (%d+)'))
end

config.wrapper = function(test_fn)
    local saved_cap, saved_race_cap = get_caps()
    return dfhack.with_finalize(function()
        run('cap', tostring(saved_cap))
        run('cap', tostring(saved_race_cap or 'default'), RACE)
    end, test_fn)
end

function test.race_cap()
    run('cap', '30')
    run('cap', '20', RACE)
    expect.table_eq({30, 20}, {get_caps()})
    run('cap', '0', RACE)
    expect.table_eq({30, 0}, {get_caps()})
    run('cap', 'default', RACE)
    expect.table_eq({30}, {get_caps()})
end

function test.bad_input_changes_nothing()
    run('cap', '30')
    run('cap', '20', RACE)
    local status = run('status')
    for _, args in ipairs{
        {'cap', RACE}, {'cap', RACE, '10'}, {'cap', 'default'}, {'cap', '10', RACE, 'NOT_A_RACE'},
        {'cap', 'x', RACE}, {'cap', '1,000', RACE}, {'cap', '1,000'}, {'every', '500', RACE}, {'now', RACE},
    } do
        local _, result = run(table.unpack(args))
        expect.ne(CR_OK, result, table.concat(args, ' '))
        expect.eq(status, run('status'))
    end
end
