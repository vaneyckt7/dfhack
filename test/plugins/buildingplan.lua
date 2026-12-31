config.mode = 'fortress'
config.target = 'buildingplan'

local buildingplan = require('plugins.buildingplan')

-- is_ok(pos) is an optional extra check
local function find_floor_pos(is_ok)
    for _, unit in ipairs(df.global.world.units.active) do
        for dx = -4, 4 do
            for dy = -4, 4 do
                local pos = xyz2pos(unit.pos.x + dx, unit.pos.y + dy, unit.pos.z)
                local tt = dfhack.maps.getTileType(pos)
                local block = dfhack.maps.getTileBlock(pos)
                if tt and block
                        and df.tiletype.attrs[tt].shape == df.tiletype_shape.FLOOR
                        and block.occupancy[pos.x % 16][pos.y % 16].building == 0
                        and (not is_ok or is_ok(pos)) then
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

function test.ignore_burrow()
    local burrows = df.global.plotinfo.burrows
    local prev_id = buildingplan.getGlobalSettings().ignore_burrow
    local function add_burrow(name)
        burrows.list:insert('#', {new=true, id=burrows.next_id, name=name})
        burrows.next_id = burrows.next_id + 1
        return burrows.list[#burrows.list-1].id
    end
    local unnamed_id, named_id = add_burrow(''), add_burrow('DFHACK_TEST_BURROW')
    dfhack.with_finalize(
        function()
            buildingplan.setIgnoreBurrow(prev_id)
            for _ = 1, 2 do
                burrows.list[#burrows.list-1]:delete()
                burrows.list:erase(#burrows.list-1)
            end
        end,
        function()
            expect.eq(('Burrow %d'):format(unnamed_id + 1), dfhack.burrows.getName(df.burrow.find(unnamed_id)))
            buildingplan.setIgnoreBurrow(unnamed_id)
            expect.eq(unnamed_id, buildingplan.getGlobalSettings().ignore_burrow)
            buildingplan.parse_commandline('ignore', 'DFHACK_TEST_BURROW')
            expect.eq(named_id, buildingplan.getGlobalSettings().ignore_burrow)
            buildingplan.parse_commandline('ignore', ('Burrow %d'):format(unnamed_id + 1))
            expect.eq(unnamed_id, buildingplan.getGlobalSettings().ignore_burrow)
            buildingplan.parse_commandline('ignore', '')
            expect.eq(-1, buildingplan.getGlobalSettings().ignore_burrow, 'an empty name matches no burrow')
            buildingplan.parse_commandline('ignore', 'DFHACK_TEST_BURROW')
            buildingplan.parse_commandline('ignore')
            expect.eq(-1, buildingplan.getGlobalSettings().ignore_burrow)
            buildingplan.setIgnoreBurrow(burrows.next_id)
            expect.eq(-1, buildingplan.getGlobalSettings().ignore_burrow, 'a burrow that does not exist')
        end)
end

function test.total_quality_counts_decorations()
    local iron = dfhack.matinfo.find('INORGANIC:IRON')
    local bed = dfhack.items.createItem(dfhack.units.getCitizens(true)[1], df.item_type.BED, -1, iron.type, iron.index)[1]
    local type, subtype, custom, index = df.building_type.Bed, -1, -1, 0
    -- number of beds that match when only masterful ones are allowed
    local function count_masterful(total)
        buildingplan.setQualityFilter(type, subtype, custom, index, 0, total, 5, 5)
        return #buildingplan.getAvailableItems(type, subtype, custom, index)
    end
    dfhack.with_finalize(
        function()
            buildingplan.clearFilter(type, subtype, custom, index)
            dfhack.items.remove(bed)
        end,
        function()
            bed.quality = df.item_quality.Ordinary
            local core, total = count_masterful(0), count_masterful(1)
            expect.eq(1, buildingplan.getQualityFilter(type, subtype, custom, index).total)
            expect.true_(buildingplan.hasFilter(type, subtype, custom, index))
            bed.improvements:insert('#', {new=df.itemimprovement_coveredst, quality=df.item_quality.Masterful})
            expect.eq(core, count_masterful(0))
            expect.eq(total + 1, count_masterful(1))
            buildingplan.clearFilter(type, subtype, custom, index)
            expect.eq(0, buildingplan.getQualityFilter(type, subtype, custom, index).total)
        end)
end

function test.open_space_only()
    local open_pos
    local floor_pos = find_floor_pos(function(pos)
        open_pos = xyz2pos(pos.x, pos.y, pos.z + 1)
        local tt = dfhack.maps.getTileType(open_pos)
        return tt and df.tiletype.attrs[tt].shape == df.tiletype_shape.EMPTY
            and dfhack.buildings.checkFreeTiles(pos, xy2pos(1, 1))
            and dfhack.buildings.checkFreeTiles(open_pos, xy2pos(1, 1))
    end)
    expect.ne(nil, floor_pos, 'test needs a free floor tile under open space')
    local uibs, mi = df.global.buildreq, df.global.game.main_interface
    local planner = require('plugins.buildingplan.planneroverlay').PlannerOverlay{}
    local toggle = planner.subviews.open_space_only
    local old = {type=uibs.building_type, subtype=uibs.building_subtype, custom=uibs.custom_type,
        pos=copyall(uibs.pos), selection_pos=copyall(uibs.selection_pos), mode=mi.bottom_mode_selected}
    dfhack.with_finalize(
        function()
            toggle:setOption(false, true)
            uibs.building_type, uibs.building_subtype, uibs.custom_type = old.type, old.subtype, old.custom
            uibs.pos, uibs.selection_pos = old.pos, old.selection_pos
            mi.bottom_mode_selected = old.mode
            for _, pos in ipairs{floor_pos, open_pos} do
                local bld = dfhack.buildings.findAtTile(pos)
                if bld then dfhack.buildings.deconstruct(bld) end
            end
        end,
        function()
            uibs.building_type, uibs.custom_type = df.building_type.Construction, -1
            uibs.building_subtype = df.construction_type.Floor
            uibs.selection_pos, uibs.pos = floor_pos, open_pos

            local item = planner.subviews.item1
            item:get_item_line_text()
            expect.eq(2, item.quantity)

            toggle:setOption(true, true)
            item:get_item_line_text()
            expect.eq(1, item.quantity)

            -- the option is hidden for other constructions, so it must not affect them
            uibs.building_subtype = df.construction_type.Wall
            item:get_item_line_text()
            expect.eq(2, item.quantity)

            uibs.building_subtype = df.construction_type.Floor
            mi.bottom_mode_selected = df.main_bottom_mode_type.BUILDING_PLACEMENT
            planner:overlay_onupdate()
            expect.true_(toggle:getOptionValue())

            -- the item and filter screens leave placement too, but the option must stay on until they close
            mi.bottom_mode_selected = df.main_bottom_mode_type.NONE
            planner:save_placement()
            planner:overlay_onupdate()
            expect.true_(toggle:getOptionValue())
            planner:restore_placement()
            planner.filter_screen = {isActive=function() return true end}
            planner:overlay_onupdate()
            expect.true_(toggle:getOptionValue())
            planner.filter_screen = nil

            -- leaving placement turns the option off
            planner:overlay_onupdate()
            item:get_item_line_text()
            expect.eq(2, item.quantity)
            local hollow = planner.subviews.hollow
            hollow:setOption(true)
            planner:overlay_onupdate()
            expect.false_(hollow:getOptionValue())

            toggle:setOption(true, true)
            planner:place_building{x1=floor_pos.x, y1=floor_pos.y, z1=floor_pos.z,
                x2=open_pos.x, y2=open_pos.y, z2=open_pos.z, width=1, height=1}
            expect.nil_(dfhack.buildings.findAtTile(floor_pos))
            expect.ne(nil, dfhack.buildings.findAtTile(open_pos))
        end)
end
