config.mode = 'fortress'
config.target = 'buildingplan'

local gui = require('gui')
local buildingplan = require('plugins.buildingplan')
local filterselection = require('plugins.buildingplan.filterselection')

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

local function get_allowed_materials()
    local allowed = {}
    for name, props in pairs(buildingplan.getMaterialFilter(df.building_type.Box, -1, -1, 0)) do
        if props.enabled == 'true' then table.insert(allowed, name) end
    end
    table.sort(allowed)
    return allowed
end

function test.allow_materials_shown_by_color()
    local uibs = df.global.buildreq
    local prev = {uibs.building_type, uibs.building_subtype, uibs.custom_type}
    uibs.building_type, uibs.building_subtype, uibs.custom_type = df.building_type.Box, -1, -1
    buildingplan.clearFilter(df.building_type.Box, -1, -1, 0)
    dfhack.with_finalize(
        function()
            buildingplan.setHeatSafetyFilter(df.building_type.Box, -1, -1, 0)
            buildingplan.clearFilter(df.building_type.Box, -1, -1, 0)
            uibs.building_type, uibs.building_subtype, uibs.custom_type = table.unpack(prev)
        end,
        function()
            local page = filterselection.QualityAndMaterialsPage{index=1, desc='box'}
            page:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 73, 53)})
            page.subviews.hide_zero:setOption(false)
            -- no refresh between the keys, like when several arrive before the next draw
            local function allow_shown(search)
                page.subviews.materials_mats:setFilter(search)
                page:allow_shown_materials()
            end
            expect.true_(page.subviews.search.on_char('('))
            expect.true_(page.subviews.search.on_char(')'))
            allow_shown('(blue-gray)')
            expect.table_eq({'steel'}, get_allowed_materials())
            allow_shown('no such color')
            expect.table_eq({'steel'}, get_allowed_materials())
            allow_shown('(russet)')
            expect.table_eq({'slate', 'steel'}, get_allowed_materials())

            -- a chosen type stays allowed
            buildingplan.clearFilter(df.building_type.Box, -1, -1, 0)
            buildingplan.setMaterialMaskFilter(df.building_type.Box, -1, -1, 0, {'stone'})
            page:refresh()
            local stone_and_steel = copyall(page.enabled_mat_names)
            table.insert(stone_and_steel, 'steel')
            table.sort(stone_and_steel)
            allow_shown('(blue-gray)')
            expect.table_eq(stone_and_steel, get_allowed_materials())

            -- no cloth is magma safe, so there is nothing to allow; the chosen type must stay
            buildingplan.clearFilter(df.building_type.Box, -1, -1, 0)
            buildingplan.setMaterialMaskFilter(df.building_type.Box, -1, -1, 0, {'cloth'})
            buildingplan.setHeatSafetyFilter(df.building_type.Box, -1, -1, 2)
            allow_shown('no such color')
            expect.false_(buildingplan.getMaterialMaskFilter(df.building_type.Box, -1, -1, 0).unset)
        end)
end
