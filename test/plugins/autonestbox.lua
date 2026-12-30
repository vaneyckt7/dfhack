config.mode = 'fortress'
config.target = 'autonestbox'

local autonestbox = require('plugins.autonestbox')

local function parse(args)
    local opts = {}
    autonestbox.parse_commandline(opts, args)
    return opts
end

function test.now_flag()
    expect.true_(parse({'now'}).now)
end

function test.help_flag()
    expect.true_(parse({'help'}).help)
    expect.true_(parse({'--help'}).help)
    expect.true_(parse({'-h'}).help)
end

function test.help_does_not_set_now()
    local opts = parse({'help', 'now'})
    expect.true_(opts.help)
    expect.nil_(opts.now)
end

function test.unknown_positionals_ignored()
    local opts = parse({'bogus'})
    expect.nil_(opts.now)
    expect.nil_(opts.help)
end

function test.mixed_positionals()
    local opts = parse({'bogus', 'now', 'other'})
    expect.true_(opts.now)
end

function test.create_zones_args()
    local opts = parse({'create-zones'})
    expect.true_(opts.create_zones)
    expect.nil_(opts.cur_zlevel)
    expect.nil_(opts.now)
    for _,option in ipairs{'-z', '--cur-zlevel'} do
        opts = parse({'create-zones', option})
        expect.true_(opts.create_zones)
        expect.true_(opts.cur_zlevel)
    end
end

function test.create_zones()
    local nestbox = {x1=1, y1=2, z=10}
    local nestbox_below = {x1=3, y1=4, z=9}
    local zoned_nestbox = {x1=5, y1=6, z=10}
    local apply_blueprint = mock.func({zone_designated={value=1}})
    local function zoned_x(cur_zlevel)
        apply_blueprint.call_args = {}
        autonestbox.create_zones(cur_zlevel)
        local xs = {}
        for _,args in ipairs(apply_blueprint.call_args) do
            table.insert(xs, args[1].pos.x)
        end
        return xs
    end
    mock.patch({
        {autonestbox, 'df', {global={window_z=10, world={buildings={other={NEST_BOX={nestbox, nestbox_below, zoned_nestbox}}}}}}},
        {dfhack.buildings, 'findCivzonesAt', function(pos) return pos.x == 5 and {{}} or nil end},
        {autonestbox, 'reqscript', function() return {apply_blueprint=apply_blueprint} end},
        {autonestbox, 'print', mock.func()},
    }, function()
        expect.table_eq({1, 3}, zoned_x(false))
        expect.table_eq({1}, zoned_x(true))
        expect.table_eq({mode='zone', data='n', pos={x=1, y=2, z=10}}, apply_blueprint.call_args[1][1])
        expect.str_find('Created 1 ', autonestbox.print.call_args[2][1])
    end)
end
