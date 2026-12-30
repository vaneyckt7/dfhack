config.mode = 'fortress'
config.target = 'buildingplan'

local buildingplan = require('plugins.buildingplan')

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

local function get_materials(subtype, index)
    local mats = {}
    for mat, props in pairs(buildingplan.getMaterialFilter(df.building_type.Construction, subtype, -1, index)) do
        if props.enabled == 'true' then table.insert(mats, mat) end
    end
    table.sort(mats)
    return mats
end

function test.construction_materials()
    local Construction = df.building_type.Construction
    local ctype = df.construction_type
    for subtype = ctype.Fortification, ctype._last_item do
        if buildingplan.hasFilter(Construction, subtype, -1, 0) then
            qerror('test needs a fort without construction filters')
        end
    end
    dfhack.with_finalize(
        function()
            for subtype = ctype.Fortification, ctype._last_item do
                buildingplan.clearFilter(Construction, subtype, -1, 0)
            end
        end,
        function()
            local num_bar_mats = #get_materials(ctype.ReinforcedWall, 1)
            buildingplan.setMaterialMaskFilter(Construction, ctype.Wall, -1, 0, {'wood'})
            dfhack.run_command_silent('buildingplan', 'construction-materials', 'DIORITE', 'rock salt')
            for subtype = ctype.Fortification, ctype._last_item do
                expect.table_eq({'diorite', 'rock salt'}, get_materials(subtype, 0), ctype[subtype])
            end
            expect.false_(buildingplan.getMaterialMaskFilter(Construction, ctype.Wall, -1, 0).wood)
            expect.eq(num_bar_mats, #get_materials(ctype.ReinforcedWall, 1))

            local output, status = dfhack.run_command_silent('buildingplan', 'construction-materials', 'jet', 'xyzzy')
            expect.eq(CR_FAILURE, status)
            expect.str_find('xyzzy', output)
            expect.table_eq({'diorite', 'rock salt'}, get_materials(ctype.Wall, 0), 'unchanged after an unknown name')

            dfhack.run_command_silent('buildingplan', 'construction-materials')
            expect.false_(buildingplan.hasFilter(Construction, ctype.Wall, -1, 0))
        end)
end

-- plans a building of the other type first, which must not change the count
local function check_pending_count(btype, subtype, index, other_btype)
    local function count_after_planning(planned_btype, planned_subtype)
        local bld = dfhack.buildings.constructBuilding{
            pos=find_floor_pos(), type=planned_btype, subtype=planned_subtype}
        expect.ne(nil, bld, 'failed to place test building')
        return dfhack.with_finalize(
            function() dfhack.buildings.deconstruct(bld) end,
            function()
                buildingplan.addPlannedBuilding(bld)
                return buildingplan.countAvailableItems(btype, subtype, -1, index)
            end)
    end

    -- pending items are only counted when none are in stock, so ask for a material that these items are never made of
    buildingplan.setMaterialMaskFilter(btype, subtype, -1, index, {'yarn'})
    dfhack.with_finalize(
        function() buildingplan.clearFilter(btype, subtype, -1, index) end,
        function()
            local before = buildingplan.countAvailableItems(btype, subtype, -1, index)
            expect.eq(before, count_after_planning(other_btype, -1))
            expect.eq(before - 1, count_after_planning(btype, subtype))
        end)
end

function test.pending_tools_are_counted_by_tool_use()
    check_pending_count(df.building_type.Hive, -1, 0, df.building_type.NestBox)
end

function test.pending_weapons_do_not_include_building_materials()
    check_pending_count(df.building_type.Trap, df.trap_type.WeaponTrap, 1, df.building_type.Support)
end
