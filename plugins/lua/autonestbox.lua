local _ENV = mkmodule('plugins.autonestbox')

local argparse = require('argparse')

local function process_args(opts, args)
    if args[1] == 'help' then
        opts.help = true
        return
    end

    return argparse.processArgsGetopt(args, {
            {'h', 'help', handler=function() opts.help = true end},
            {'z', 'cur-zlevel', handler=function() opts.cur_zlevel = true end},
        })
end

function parse_commandline(opts, args)
    local positionals = process_args(opts, args)

    if opts.help then return end

    for _,arg in ipairs(positionals) do
        if arg == 'now' then
            opts.now = true
        elseif arg == 'create-zones' then
            opts.create_zones = true
        end
    end
end

function create_zones(cur_zlevel)
    local quickfort = reqscript('quickfort')
    local count = 0
    for _,nestbox in ipairs(df.global.world.buildings.other.NEST_BOX) do
        local pos = xyz2pos(nestbox.x1, nestbox.y1, nestbox.z)
        -- nestbox.relations can't be used here: it only lists zones for buildings that can make a room
        if (not cur_zlevel or pos.z == df.global.window_z) and not dfhack.buildings.findCivzonesAt(pos) then
            local stats = quickfort.apply_blueprint{mode='zone', pos=pos, data='n'}
            count = count + stats.zone_designated.value
        end
    end
    print(('Created %d nestbox zone(s).'):format(count))
end

return _ENV
