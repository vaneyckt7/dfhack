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

function test.walls_are_kept_away_from_surface_map_edge()
    local planneroverlay = require('plugins.buildingplan.planneroverlay')
    local uibs = df.global.buildreq
    local ct = df.construction_type
    local map = df.global.world.map
    -- map blocks always exist on the bottom level
    local mid_x, mid_y, z = map.x_count // 2, map.y_count // 2, 0

    local function check(expected, subtype, x, y, subterranean)
        local pos = xyz2pos(x, y, z)
        local block = dfhack.maps.getTileBlock(pos)
        local tiletypes, flags = block.tiletype[x % 16], block.designation[x % 16][y % 16]
        local saved_subtype, saved_tiletype, saved_flags = uibs.building_subtype, tiletypes[y % 16], flags.whole
        dfhack.with_finalize(
            function()
                uibs.building_subtype, tiletypes[y % 16], flags.whole = saved_subtype, saved_tiletype, saved_flags
            end,
            function()
                uibs.building_subtype, tiletypes[y % 16], flags.whole = subtype, df.tiletype.StoneFloor1, 0
                flags.subterranean = subterranean
                expect.eq(expected, planneroverlay.can_place_construction(true, pos),
                    ('%s at %d, %d'):format(ct[subtype], x, y))
            end)
    end

    for _, subtype in ipairs{ct.Wall, ct.ReinforcedWall, ct.Fortification} do
        check(false, subtype, 4, mid_y, false)
        check(true, subtype, 5, mid_y, false)
        check(false, subtype, map.x_count - 5, mid_y, false)
        check(true, subtype, map.x_count - 6, mid_y, false)
        check(false, subtype, mid_x, 4, false)
        check(true, subtype, mid_x, 5, false)
        check(false, subtype, mid_x, map.y_count - 5, false)
        check(true, subtype, mid_x, map.y_count - 6, false)
        check(true, subtype, 0, mid_y, true)
    end
    check(true, ct.Floor, 0, mid_y, false)
end
