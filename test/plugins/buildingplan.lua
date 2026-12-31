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
