config.mode = 'fortress'
config.target = 'buildingplan'

local buildingplan = require('plugins.buildingplan')
local gui = require('gui')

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

local function place(pos, building_type)
    return dfhack.buildings.constructBuilding{
        pos=pos,
        type=building_type, subtype=-1, custom=-1,
        width=1, height=1,
        filters=dfhack.buildings.getFiltersByType({}, building_type, -1, -1),
    }
end

function test.set_get_do_now()
    local pos = find_floor_pos()
    expect.ne(nil, pos, 'test needs a free floor tile')
    local bld = place(pos, df.building_type.Box)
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
    local bld = place(pos, df.building_type.Box)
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

function test.filter_desc_of_planned_building()
    local pos = find_floor_pos()
    expect.ne(nil, pos, 'test needs a free floor tile')
    local slab = df.building_type.Slab
    local bld
    local function plan_slab()
        bld = place(pos, slab)
        expect.ne(nil, bld, 'failed to place test building')
        buildingplan.addPlannedBuilding(bld)
        return bld
    end
    local function clear()
        buildingplan.clearFilter(slab, -1, -1, 0)
        buildingplan.setSpecial(slab, -1, -1, 'engraved', false)
        buildingplan.setHeatSafetyFilter(slab, -1, -1, 0)
        if bld then dfhack.buildings.deconstruct(bld) end
        bld = nil
    end
    dfhack.with_finalize(clear, function()
        clear()
        expect.eq('', buildingplan.getFilterDescString(plan_slab(), 0))
        clear()

        buildingplan.setSpecial(slab, -1, -1, 'engraved', true)
        buildingplan.setHeatSafetyFilter(slab, -1, -1, 2)
        buildingplan.setQualityFilter(slab, -1, -1, 0, 1, 3, 5)
        buildingplan.setMaterialFilter(slab, -1, -1, 0, {'marble'})
        expect.eq('engraved, magma-safe, decorated, superior to masterful, marble',
            buildingplan.getFilterDescString(plan_slab(), 0))
        -- filters that are changed later don't apply to buildings that are already placed
        buildingplan.clearFilter(slab, -1, -1, 0)
        expect.str_find('marble', buildingplan.getFilterDescString(bld, 0))
        clear()

        buildingplan.setMaterialMaskFilter(slab, -1, -1, 0, {'stone', 'metal'})
        expect.eq('metal or stone', buildingplan.getFilterDescString(plan_slab(), 0))
        clear()

        buildingplan.setMaterialFilter(slab, -1, -1, 0, {'marble', 'granite', 'diorite', 'gabbro', 'slate'})
        expect.str_find(' or 2 more$', buildingplan.getFilterDescString(plan_slab(), 0))
    end)
    expect.eq('', buildingplan.getFilterDescString(nil, 0))
end

function test.long_text_keeps_inspector_position_and_scrolled_line()
    local panel = require('plugins.buildingplan.inspectoroverlay').InspectorOverlay{}
    panel.frame = {w=30, h=15, r=40, t=44}
    panel:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 150, 66)})
    local items = panel.subviews.items
    dfhack.with_temp_object(df.building_slabst:new(), function(bld)
        mock.patch(buildingplan, 'getFilterDescString', mock.func(('marble '):rep(100)), function()
            panel:refresh(bld)
            expect.eq(44, panel.frame_rect.y1)
            expect.eq(63, panel.frame_rect.y2, 'two rows must stay free')
            items:scroll(5)
            panel:refresh(bld)
            expect.eq(6, items.start_line_num)
            bld.id = bld.id + 1
            panel:refresh(bld)
            expect.eq(1, items.start_line_num)
            items:scroll('end')
            panel:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 150, 100)})
            expect.eq(1, items.start_line_num)
        end)
    end)
end
