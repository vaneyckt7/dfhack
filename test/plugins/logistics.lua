config.mode = 'fortress'
config.target = 'logistics'

local logistics = require('plugins.logistics')

local saved_autoretrain = logistics.logistics_getFeature('autoretrain')
local saved_configs = {}

config.wrapper = function(test_fn)
    return dfhack.with_finalize(function()
        logistics.logistics_setFeature(saved_autoretrain, 'autoretrain')
        for sp_number, configs in pairs(saved_configs) do
            for _,c in ipairs(configs) do
                logistics.logistics_setStockpileConfig(
                    c.stockpile_number, c.melt == 1, c.trade == 1,
                    c.dump == 1, c.train == 1, c.forbid,
                    c.melt_masterworks == 1)
            end
        end
    end, test_fn)
end

local function snapshot_config(sp_number)
    if saved_configs[sp_number] then return end
    saved_configs[sp_number] =
        logistics.logistics_getStockpileConfigs(sp_number) or {}
end

local function get_first_stockpile()
    local stockpiles = df.global.world.buildings.other.STOCKPILE
    if #stockpiles == 0 then return nil end
    return stockpiles[0].stockpile_number
end

local function get_stats_for(sp_number)
    for _,sp in ipairs(logistics.getStockpileData().sp_stats) do
        if sp.sp_number == sp_number then return sp end
    end
end

function test.help()
    expect.false_(logistics.parse_commandline{'help'})
    expect.false_(logistics.parse_commandline{'-h'})
end

function test.status()
    expect.true_(logistics.parse_commandline{})
    expect.true_(logistics.parse_commandline{'status'})
end

function test.unrecognized_command()
    expect.false_(logistics.parse_commandline{'bogus'})
end

function test.autoretrain_toggle()
    expect.true_(logistics.parse_commandline{'enable', 'autoretrain'})
    expect.true_(logistics.logistics_getFeature('autoretrain'))
    expect.true_(logistics.parse_commandline{'disable', 'autoretrain'})
    expect.false_(logistics.logistics_getFeature('autoretrain'))
end

function test.unknown_feature()
    expect.error_match('unknown feature', function()
        logistics.parse_commandline{'enable', 'bogus_feature'} end)
end

function test.missing_feature()
    expect.error(function()
        logistics.parse_commandline{'enable'} end)
end

function test.getStockpileData()
    local data = logistics.getStockpileData()
    expect.eq(#df.global.world.buildings.other.STOCKPILE,
              #data.sp_stats)
    -- totals are the sum of the per-stockpile stats
    for _,desig in ipairs{'melt', 'trade', 'dump', 'train', 'forbid'} do
        local designated, designatable = 0, 0
        for _,sp in ipairs(data.sp_stats) do
            designated = designated + sp[desig].designated
            designatable = designatable + sp[desig].designatable
        end
        expect.eq(designated, data.sp_totals[desig].designated)
        expect.eq(designatable, data.sp_totals[desig].designatable)
    end
end

function test.add_and_clear_config()
    local sp_number = get_first_stockpile()
    if not sp_number then return end
    snapshot_config(sp_number)
    expect.true_(logistics.parse_commandline{
        'add', 'melt', '-s', tostring(sp_number)})
    local sp = get_stats_for(sp_number)
    expect.true_(sp.melt.enabled)
    expect.false_(sp.trade.enabled)
    expect.true_(logistics.parse_commandline{
        'add', 'trade', 'dump', '-s', tostring(sp_number)})
    sp = get_stats_for(sp_number)
    expect.true_(sp.melt.enabled)
    expect.true_(sp.trade.enabled)
    expect.true_(sp.dump.enabled)
    expect.true_(logistics.parse_commandline{
        'clear', '-s', tostring(sp_number)})
    sp = get_stats_for(sp_number)
    expect.false_(sp.melt.enabled)
    expect.false_(sp.trade.enabled)
    expect.false_(sp.dump.enabled)
end

function test.add_invalid_stockpile()
    expect.printerr_match('invalid stockpile', function()
        logistics.parse_commandline{'add', 'melt', '-s', '999999'} end)
end

function test.cycle()
    -- a cycle can designate items if any stockpile configs are enabled;
    -- only run it when the fort has none so no state is mutated
    for _,desig in ipairs{'melt', 'trade', 'dump', 'train', 'forbid', 'claim'} do
        if logistics.getStockpileData().sp_totals[desig].enabled_count > 0 then
            return
        end
    end
    expect.true_(logistics.parse_commandline{'now'})
end

-- a stockpile with both trade and forbid keeps its items forbidden until a caravan comes
function test.forbid_until_trade()
    for _,desig in ipairs{'melt', 'trade', 'dump', 'train', 'forbid', 'claim'} do
        if logistics.getStockpileData().sp_totals[desig].enabled_count > 0 then return end
    end
    local caravans = df.global.plotinfo.caravans
    if #caravans > 0 then return end

    local stockpile, pos
    for _,citizen in ipairs(dfhack.units.getCitizens(true)) do
        pos = xyz2pos(dfhack.units.getPosition(citizen))
        -- a loose item on the tile would be marked too
        local _, occupancy = dfhack.maps.getTileFlags(pos)
        stockpile = not occupancy.item and dfhack.buildings.constructBuilding{
            type=df.building_type.Stockpile, abstract=true, pos=pos, width=1, height=1}
        if stockpile then break end
    end
    if not stockpile then return end

    -- the plugin only reads these two, so they do not have to be on the map
    local caravan = df.caravan_state:new()
    local depot = df.building_tradedepotst:new()
    local depots = df.global.world.buildings.other.TRADE_DEPOT
    local items = {}
    local function create_item(item_type)
        local item = dfhack.items.createItem(dfhack.units.getCitizens(true)[1], item_type, -1, 0, 0)[1]
        table.insert(items, item)
        dfhack.items.moveToGround(item, pos)
        return item
    end
    local function remove_jobs()
        for i = #depot.jobs - 1, 0, -1 do
            local job = depot.jobs[i]
            depot.jobs:erase(i)
            dfhack.job.removeJob(job)
        end
    end

    dfhack.with_finalize(function()
        remove_jobs()
        if #depots > 0 and depots[0] == depot then depots:erase(0) end
        caravans:resize(0)
        depot:delete()
        caravan:delete()
        logistics.logistics_clearStockpileConfig(stockpile.stockpile_number)
        for i = #items, 1, -1 do dfhack.items.remove(items[i]) end
        dfhack.buildings.deconstruct(stockpile)
    end, function()
        local bin = create_item(df.item_type.BIN)
        bin.stockpile.id = stockpile.id
        local amulet = create_item(df.item_type.AMULET)
        dfhack.items.moveToContainer(amulet, bin)
        local crown = create_item(df.item_type.CROWN)
        crown.flags.owned = true -- cannot be traded
        dfhack.items.moveToContainer(crown, bin)
        local ring = create_item(df.item_type.RING)
        logistics.parse_commandline{'add', 'trade', 'forbid', 'dump', '-s', tostring(stockpile.stockpile_number)}

        logistics.logistics_cycle()
        expect.true_(ring.flags.forbid, 'no caravan: loose item')
        expect.true_(amulet.flags.forbid, 'no caravan: item in bin')
        expect.eq(2, get_stats_for(stockpile.stockpile_number).trade.designatable)

        caravan.trade_state = df.caravan_state.T_trade_state.AtDepot
        caravan.time_remaining = 1000
        caravans:insert('#', caravan)
        depot:setBuildStage(depot:getMaxBuildStage())
        depot.contained_items:insert('#', {new=true, item=bin})
        depots:insert(0, depot)
        logistics.logistics_cycle()
        expect.eq(2, #depot.jobs)
        expect.false_(ring.flags.forbid, 'caravan: loose item')
        expect.false_(amulet.flags.forbid, 'caravan: item in bin')
        expect.false_(ring.flags.dump, 'caravan: loose item is not marked for dumping')
        expect.false_(amulet.flags.dump, 'caravan: item in bin is not marked for dumping')
        expect.true_(crown.flags.forbid, 'caravan: item in bin that cannot be traded')

        remove_jobs()
        caravan.trade_state = df.caravan_state.T_trade_state.Leaving
        logistics.logistics_cycle()
        expect.eq(0, #depot.jobs)
        expect.true_(ring.flags.forbid, 'caravan gone: loose item')
        expect.true_(amulet.flags.forbid, 'caravan gone: item in bin')
    end)
end
