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

local function get_enabled_counts(...)
    local cats = buildingplan.getMaterialMaskFilter(...)
    local enabled, total = {}, {}
    for _, props in pairs(buildingplan.getMaterialFilter(...)) do
        local cat = props.category
        total[cat] = (total[cat] or 0) + 1
        if props.enabled == 'true' and cats[cat] then
            enabled[cat] = (enabled[cat] or 0) + 1
        end
    end
    return enabled, total
end

function test.toggle_category_updates_listed_materials()
    local key = {df.building_type.Box, -1, -1, 0}
    local function set_mats(mats)
        buildingplan.setMaterialFilter(key[1], key[2], key[3], key[4], mats)
    end
    local function set_cats(cats)
        buildingplan.setMaterialMaskFilter(key[1], key[2], key[3], key[4], cats)
    end
    local stone, wood
    for name, props in pairs(buildingplan.getMaterialFilter(table.unpack(key))) do
        if props.category == 'stone' then stone = name end
        if props.category == 'wood' then wood = name end
    end
    dfhack.with_finalize(
        function() buildingplan.clearFilter(table.unpack(key)) end,
        function()
            set_mats{stone}
            set_cats{'stone', 'wood'}
            local enabled, total = get_enabled_counts(table.unpack(key))
            expect.table_eq({stone=1, wood=total.wood}, enabled)

            set_cats{'stone'}
            expect.table_eq({stone=1}, (get_enabled_counts(table.unpack(key))))

            -- a category is only enabled while one of its materials is
            set_mats{stone, wood}
            set_mats{stone}
            expect.false_(buildingplan.getMaterialMaskFilter(table.unpack(key)).wood)

            -- without listed materials, whole categories are enabled
            set_mats{}
            set_cats{'wood'}
            expect.table_eq({wood=total.wood}, (get_enabled_counts(table.unpack(key))))
        end)
end

-- replaces the saved filter of the key with the given one and reads it back, as loading an old save does
local function load_saved_filter(key, serialized)
    local config_key = 'buildingplan/filter'
    -- Lua only reaches the first saved filter, so delete filters until the marked one is first
    buildingplan.setSpecial(key[1], key[2], key[3], 'marked', true)
    while not dfhack.persistent.getSiteDataString(config_key):find('marked') do
        dfhack.persistent.deleteSiteData(config_key)
    end
    dfhack.persistent.saveSiteDataString(config_key, serialized)
    dfhack.run_command('reload', 'buildingplan')
    dfhack.run_command('enable', 'buildingplan') -- a reloaded plugin starts disabled
end

function test.saved_category_without_materials_is_switched_off()
    local key = {df.building_type.Box, -1, -1, 0}
    dfhack.with_finalize(
        function() buildingplan.clearFilter(table.unpack(key)) end,
        function()
            load_saved_filter(key, 'stone,wood/INORGANIC:GRANITE/0/5/0/5|')
            local cats = buildingplan.getMaterialMaskFilter(table.unpack(key))
            expect.true_(cats.stone)
            expect.false_(cats.wood)
        end)
end

function test.material_name_covers_all_its_materials()
    local key = {df.building_type.Box, -1, -1, 0}
    local mat_table = df.global.world.raws.mat_table
    local silk_by_name, name, silks = {}, nil, {}
    for i, mat_type in ipairs(mat_table.organic_types.Silk) do
        local silk = dfhack.matinfo.decode(mat_type, mat_table.organic_indexes.Silk[i])
        local other = silk_by_name[silk:toString()]
        if other and other.index ~= silk.index then
            name, silks = silk:toString(), {other, silk}
        end
        silk_by_name[silk:toString()] = silk
    end
    if not name then return end -- this world has no silks that share a name
    local unit, boxes = dfhack.units.getCitizens(true)[1], {}
    dfhack.with_finalize(
        function()
            buildingplan.clearFilter(table.unpack(key))
            for _, box in ipairs(boxes) do dfhack.items.remove(box) end
        end,
        function()
            for _, silk in ipairs(silks) do
                table.insert(boxes, dfhack.items.createItem(unit, df.item_type.BOX, -1, silk.type, silk.index)[1])
            end
            buildingplan.setMaterialFilter(key[1], key[2], key[3], key[4], {name})
            expect.eq(#silks, buildingplan.countAvailableItems(table.unpack(key)))
            expect.eq(tostring(#silks), buildingplan.getMaterialFilter(table.unpack(key))[name].count)

            -- older versions saved only one of them
            load_saved_filter(key, ('silk/%s/0/5/0/5|'):format(silks[1]:getToken()))
            expect.eq(#silks, buildingplan.countAvailableItems(table.unpack(key)))
        end)
end

function test.toggle_material_keeps_hidden_materials()
    local filterselection = require('plugins.buildingplan.filterselection')
    local set_mats = mock.func()
    local rows = {
        {name='jet', icon=true, enabled=true},
        {name='granite', icon=true, enabled=false},
    }
    local page = {
        index=1,
        enabled_mat_names={'hidden wood', 'jet'},
    }
    mock.patch(buildingplan, 'setMaterialFilter', set_mats, function()
        filterselection.QualityAndMaterialsPage.toggle_material(page, nil, rows[1])
        filterselection.QualityAndMaterialsPage.toggle_material(page, nil, rows[2])
    end)
    expect.table_eq({'hidden wood'}, set_mats.call_args[1][5])
    expect.table_eq({'hidden wood', 'jet', 'granite'}, set_mats.call_args[2][5])
end

function test.quick_clicks_build_on_each_other()
    local filterselection = require('plugins.buildingplan.filterselection')
    local key = {df.building_type.Box, -1, -1, 0}
    local uibs = df.global.buildreq
    dfhack.with_finalize(
        function() buildingplan.clearFilter(table.unpack(key)) end,
        function()
            mock.patch({
                {uibs, 'building_type', key[1]},
                {uibs, 'building_subtype', key[2]},
                {uibs, 'custom_type', key[3]},
            }, function()
                buildingplan.clearFilter(table.unpack(key))
                local page = filterselection.QualityAndMaterialsPage{index=key[4] + 1, desc=''}
                page:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 55, 48)})
                page:refresh()
                -- not drawn in between
                page:onInput{CUSTOM_SHIFT_S=true}
                page:onInput{CUSTOM_SHIFT_O=true}
                local cats = buildingplan.getMaterialMaskFilter(table.unpack(key))
                expect.false_(cats.unset)
                expect.true_(cats.stone)
                expect.true_(cats.wood)
            end)
        end)
end
