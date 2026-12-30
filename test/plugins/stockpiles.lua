config.mode = 'fortress'
config.target = 'stockpiles'

local stockpiles = require('plugins.stockpiles')
local utils = require('utils')

-- a hauling stop has the same settings as a stockpile, but needs no space on the map
local function with_hauling_stop(fn)
    local hauling = df.global.plotinfo.hauling
    local route = df.hauling_route:new()
    route.id = hauling.next_id
    route.stops:insert('#', {new=true, id=1})
    hauling.routes:insert('#', route)
    dfhack.with_finalize(function()
        utils.erase_sorted_key(hauling.routes, route.id, 'id')
        route.stops[0]:delete()
        route:delete()
    end, function() fn(route.stops[0].settings, {route_id=route.id, stop_id=1}) end)
end

local function is_corpse_enabled(settings, creature_id)
    local idx = utils.linear_index(df.global.world.raws.creatures.all, creature_id, 'creature_id')
    return settings.corpses.corpses[idx] ~= 0
end

function test.butcherable()
    with_hauling_stop(function(settings, opts)
        opts.filters = {'butcherable'}
        stockpiles.import_settings('library/cat_corpses', opts)
        expect.true_(is_corpse_enabled(settings, 'DOG'))
        expect.true_(is_corpse_enabled(settings, 'ELEPHANT'))
        expect.false_(is_corpse_enabled(settings, 'GOBLIN')) -- can learn
        expect.false_(is_corpse_enabled(settings, 'TROLL')) -- can learn but not speak
        expect.false_(is_corpse_enabled(settings, 'RAT')) -- vermin
    end)
end
