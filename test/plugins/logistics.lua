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

-- calls fn with a bin that holds an amulet and a ring, on a new one-tile stockpile that accepts bins
local function with_bin_on_stockpile(fn)
    local unit = dfhack.units.getCitizens(true)[1]
    local bin, amulet, ring, sp
    dfhack.with_finalize(function()
        if sp then dfhack.buildings.deconstruct(sp) end
        if amulet then dfhack.items.remove(amulet) end
        if ring then dfhack.items.remove(ring) end
        if bin then dfhack.items.remove(bin) end
    end, function()
        local pos
        -- a citizen can stand in a building, where no stockpile can be placed, or on an item, which would be counted too
        for _,citizen in ipairs(dfhack.units.getCitizens(true)) do
            pos = xyz2pos(dfhack.units.getPosition(citizen))
            local _, occupancy = dfhack.maps.getTileFlags(pos)
            sp = not occupancy.item and
                dfhack.buildings.constructBuilding{type=df.building_type.Stockpile, pos=pos, width=1, height=1, abstract=true}
            if sp then break end
        end
        sp.settings.flags.furniture = true
        sp.settings.furniture.type:resize(df.furniture_type._last_item + 1)
        sp.settings.furniture.type[df.furniture_type.BIN] = 1
        bin = dfhack.items.createItem(unit, df.item_type.BIN, -1, 0, 0)[1]
        amulet = dfhack.items.createItem(unit, df.item_type.AMULET, -1, 0, 0)[1]
        ring = dfhack.items.createItem(unit, df.item_type.RING, -1, 0, 0)[1]
        dfhack.items.moveToGround(bin, pos)
        expect.true_(dfhack.items.moveToContainer(amulet, bin))
        expect.true_(dfhack.items.moveToContainer(ring, bin))
        fn(sp.stockpile_number)
    end)
end

function test.autotrade_skips_bin_with_banned_item()
    with_bin_on_stockpile(function(sp_number)
        expect.eq(1, get_stats_for(sp_number).trade.designatable)
        local mandates = df.global.world.mandates.all
        mandates:insert('#', {new=true, mode=df.mandate_type.Export, item_type=df.item_type.AMULET, mat_index=-1})
        local mandate = mandates[#mandates - 1]
        dfhack.with_finalize(function()
            mandates:erase(#mandates - 1)
            mandate:delete()
        end, function()
            expect.eq(0, get_stats_for(sp_number).trade.designatable)
        end)
    end)
end

function test.autotrade_skips_bin_with_item_a_noble_likes()
    local position, noble
    for _,pos in ipairs(df.historical_entity.find(df.global.plotinfo.group_id).positions.own) do
        position, noble = pos, dfhack.units.getUnitsByNobleRole(pos.code)[1]
        if noble then break end
    end
    if not noble then return end
    -- the noble can hold other positions that can issue mandates
    local noble_positions, mandate_maxes = dfhack.units.getNoblePositions(noble), {}
    for i,np in ipairs(noble_positions) do mandate_maxes[i] = np.position.mandate_max end
    local preferences = noble.status.current_soul.preferences
    with_bin_on_stockpile(function(sp_number)
        preferences:insert('#', {new=true, type=df.unitpref_type.LikeItem, item_type=df.item_type.AMULET, item_subtype=-1,
            flags={visible=true}})
        dfhack.with_finalize(function()
            for i,np in ipairs(noble_positions) do np.position.mandate_max = mandate_maxes[i] end
            local preference = preferences[#preferences - 1]
            preferences:erase(#preferences - 1)
            preference:delete()
        end, function()
            for _,np in ipairs(noble_positions) do np.position.mandate_max = 0 end
            expect.eq(1, get_stats_for(sp_number).trade.designatable, 'a noble that cannot issue mandates')
            position.mandate_max = 1
            expect.eq(0, get_stats_for(sp_number).trade.designatable, 'a noble that can issue mandates')
        end)
    end)
end
