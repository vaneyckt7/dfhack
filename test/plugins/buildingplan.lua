config.mode = 'fortress'
config.target = 'buildingplan'

local buildingplan = require('plugins.buildingplan')
local json = require('json')
local planneroverlay = require('plugins.buildingplan.planneroverlay')

local function find_floor_pos()
    for _, unit in ipairs(df.global.world.units.active) do
        for dx = -4, 4 do
            for dy = -4, 4 do
                local pos = xyz2pos(unit.pos.x + dx, unit.pos.y + dy, unit.pos.z)
                local tt = dfhack.maps.getTileType(pos)
                local block = dfhack.maps.getTileBlock(pos)
                if tt and block
                        and df.tiletype.attrs[tt].shape == df.tiletype_shape.FLOOR
                        and block.occupancy[pos.x % 16][pos.y % 16].building == 0 then
                    return pos
                end
            end
        end
    end
end

local function place_box(pos)
    return dfhack.buildings.constructBuilding{
        pos=pos,
        type=df.building_type.Box, subtype=-1, custom=-1,
        width=1, height=1,
        filters=dfhack.buildings.getFiltersByType({}, df.building_type.Box, -1, -1),
    }
end

function test.set_get_do_now()
    local pos = find_floor_pos()
    expect.ne(nil, pos, 'test needs a free floor tile')
    local bld = place_box(pos)
    expect.ne(nil, bld, 'failed to place test building')
    dfhack.with_finalize(
        function() dfhack.buildings.deconstruct(bld) end,
        function()
            expect.false_(buildingplan.getDoNow(bld))
            expect.true_(buildingplan.setDoNow(bld, true))
            expect.true_(buildingplan.getDoNow(bld))
            expect.true_(bld.jobs[0].flags.do_now)
            expect.true_(buildingplan.setDoNow(bld, false))
            expect.false_(buildingplan.getDoNow(bld))
        end)
end

function test.do_now_invalid_input()
    expect.false_(buildingplan.setDoNow(nil, true))
    expect.false_(buildingplan.getDoNow(nil))
end

function test.do_now_flag_survives_registration()
    local pos = find_floor_pos()
    expect.ne(nil, pos, 'test needs a free floor tile')
    local bld = place_box(pos)
    expect.ne(nil, bld, 'failed to place test building')
    dfhack.with_finalize(
        function() dfhack.buildings.deconstruct(bld) end,
        function()
            buildingplan.addPlannedBuilding(bld)
            expect.true_(buildingplan.isPlannedBuilding(bld))
            expect.true_(buildingplan.setDoNow(bld, true))
            -- the flag is set on the job directly, so buildingplan's own
            -- suspend/cycle handling must not clear it
            buildingplan.doCycle()
            expect.true_(buildingplan.getDoNow(bld))
        end)
end

function test.queue_order_material()
    local uibs, bed = df.global.buildreq, df.building_type.Bed
    local old_type, old_subtype, old_custom = uibs.building_type, uibs.building_subtype, uibs.custom_type
    local overlay = {subviews={item1={available=0, quantity=2}}}
    local run_command, announce = mock.func(), mock.func()
    local function get_order()
        planneroverlay.PlannerOverlay.queue_order(overlay, 1)
        local args = run_command.call_args[#run_command.call_args]
        expect.eq('workorder', args[1])
        return json.decode(args[2])
    end
    dfhack.with_finalize(
        function()
            buildingplan.clearFilter(bed, -1, -1, 0)
            uibs.building_type, uibs.building_subtype, uibs.custom_type = old_type, old_subtype, old_custom
        end,
        function()
            uibs.building_type, uibs.building_subtype, uibs.custom_type = bed, -1, -1
            buildingplan.clearFilter(bed, -1, -1, 0)
            mock.patch({
                {dfhack, 'run_command_silent', run_command},
                {dfhack.gui, 'showAnnouncement', announce},
            }, function()
                local wood_order = {job='ConstructBed', amount_total=2, material_category={'wood'}}
                expect.table_eq(wood_order, get_order(), 'no filter')
                buildingplan.setQualityFilter(bed, -1, -1, 0, 0, df.item_quality.FinelyCrafted, df.item_quality.Masterful)
                expect.true_(buildingplan.hasFilter(bed, -1, -1, 0))
                expect.table_eq(wood_order, get_order(), 'quality filter only')
                buildingplan.setMaterialMaskFilter(bed, -1, -1, 0, {'silk'})
                expect.table_eq({'silk'}, get_order().material_category, 'material filter')
                buildingplan.setMaterialMaskFilter(bed, -1, -1, 0, {'wood', 'metal'})
                expect.table_eq(wood_order, get_order(), 'prefer the default material')
                buildingplan.setMaterialMaskFilter(bed, -1, -1, 0, {'silk', 'metal'})
                expect.table_eq({job='ConstructBed', amount_total=2, material='IRON'}, get_order(), 'one kind of material')
                buildingplan.setMaterialMaskFilter(bed, -1, -1, 0, {'silk', 'yarn'})
                expect.table_eq({'silk'}, get_order().material_category, 'one material category')
                buildingplan.setMaterialMaskFilter(bed, -1, -1, 0, {'gem'})
                local num_orders = run_command.call_count
                planneroverlay.PlannerOverlay.queue_order(overlay, 1)
                expect.eq(num_orders, run_command.call_count, 'no order without a material')
            end)
        end)
end

-- expected: the name of the order for each item of the building, or false if it cannot be ordered
local function check_item_orders(building_type, subtype, expected, mat_cats, heat_safety)
    local uibs = df.global.buildreq
    local old_type, old_subtype, old_custom = uibs.building_type, uibs.building_subtype, uibs.custom_type
    dfhack.with_finalize(
        function()
            uibs.building_type, uibs.building_subtype, uibs.custom_type = old_type, old_subtype, old_custom
            buildingplan.setHeatSafetyFilter(building_type, subtype, -1, 0)
        end,
        function()
            uibs.building_type, uibs.building_subtype, uibs.custom_type = building_type, subtype, -1
            buildingplan.setHeatSafetyFilter(building_type, subtype, -1, heat_safety or 0)
            for idx, want in ipairs(expected) do
                local name = ('%s %d item %d'):format(df.building_type[building_type], subtype, idx)
                buildingplan.clearFilter(building_type, subtype, -1, idx-1)
                buildingplan.setMaterialMaskFilter(building_type, subtype, -1, idx-1, mat_cats or {})
                local overlay = {subviews={['item'..idx]={available=0, quantity=1, desc='thing'}}}
                local orders = df.global.world.manager_orders.all
                local num_orders = #orders
                local announce = mock.func()
                mock.patch(dfhack.gui, 'showAnnouncement', announce, function()
                    planneroverlay.PlannerOverlay.queue_order(overlay, idx)
                end)
                buildingplan.clearFilter(building_type, subtype, -1, idx-1)
                expect.eq(1, announce.call_count, name)
                local order = #orders > num_orders and orders[num_orders]
                expect.eq(want, order and dfhack.job.getManagerOrderName(order), name)
                if order then
                    orders:erase(num_orders)
                    order:delete()
                end
            end
        end)
end

function test.queue_order_items()
    local bt, siege = df.building_type, df.siegeengine_type
    check_item_orders(bt.Trap, df.trap_type.WeaponTrap, {'Make rock mechanisms', 'Make menacing wooden spike'})
    check_item_orders(bt.Weapon, -1, {'Make menacing wooden spike'})
    check_item_orders(bt.Floodgate, -1, {'Make rock floodgate'})
    check_item_orders(bt.ScrewPump, -1, {'Make rock blocks', 'Make enormous wooden corkscrew', 'Make wooden pipe section'})
    check_item_orders(bt.SiegeEngine, siege.Catapult, {'Make catapult parts'})
    check_item_orders(bt.SiegeEngine, siege.Ballista, {'Make ballista parts'})
    check_item_orders(bt.SiegeEngine, siege.BoltThrower,
        {'Make bolt thrower parts', 'Make wooden bin', 'Make rock mechanisms', 'Forge iron chain'})
    check_item_orders(bt.WindowGem, -1, {'Cut green glass'})
    check_item_orders(bt.WindowGem, -1, {'Cut green glass'}, {'stone', 'glass'})
    check_item_orders(bt.WindowGem, -1, {false}, {'stone'})
    check_item_orders(bt.NestBox, -1, {'Make rock nest box'})
    check_item_orders(bt.Hive, -1, {'Make rock hive'})
    check_item_orders(bt.Bookcase, -1, {'Make rock bookcase'})
    check_item_orders(bt.DisplayFurniture, -1, {'Make rock pedestal'})
    check_item_orders(bt.OfferingPlace, -1, {'Make rock altar'})
    check_item_orders(bt.Support, -1, {'Make rock blocks'})
    -- logs, metal bars and instruments have no single job to order
    check_item_orders(bt.AxleVertical, -1, {false})
    check_item_orders(bt.BarsFloor, -1, {false})
    check_item_orders(bt.Instrument, -1, {false})
    -- with a heat safety filter (1 is fire, 2 is magma)
    local iron_pump = {'Make iron blocks', 'Forge enormous iron corkscrew', 'Forge iron pipe section'}
    check_item_orders(bt.ScrewPump, -1, iron_pump, nil, 1)
    check_item_orders(bt.ScrewPump, -1, iron_pump, nil, 2)
    check_item_orders(bt.Floodgate, -1, {'Make green glass floodgate'}, {'stone', 'wood', 'glass'}, 2)
    check_item_orders(bt.Floodgate, -1, {false}, {'wood'}, 2)
    check_item_orders(bt.WindowGlass, -1, {'Make iron window'}, {'stone', 'metal'}, 2)
    check_item_orders(bt.WindowGem, -1, {'Cut green glass'}, nil, 2)
    check_item_orders(bt.Furnace, df.furnace_type.MagmaSmelter, {'Make iron blocks'})
    check_item_orders(bt.Furnace, df.furnace_type.Smelter, {'Make rock blocks'})
    check_item_orders(bt.Furnace, df.furnace_type.Smelter, {'Make iron blocks'}, {'wood', 'metal'})
end
