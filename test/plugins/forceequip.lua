config.mode = 'fortress'
config.target = 'forceequip'

local dwarfmode = require('gui.dwarfmode')

local view_sheets = df.global.game.main_interface.view_sheets

-- calls fn with a citizen that has a new iron cap at its feet, while the cursor is on a tile without units
local function with_cap(fn)
    local unit = dfhack.units.getCitizens(true)[1]
    local iron = dfhack.matinfo.find('INORGANIC:IRON')
    local cap = dfhack.items.createItem(unit, df.item_type.HELM, 0, iron.type, iron.index)[1]
    return dfhack.with_finalize(function()
        view_sheets.open = false
        dwarfmode.clearCursorPos()
        dfhack.items.remove(cap)
    end, function()
        expect.true_(dfhack.items.moveToGround(cap, xyz2pos(dfhack.units.getPosition(unit))))
        dwarfmode.setCursorPos(xyz2pos(0, 0, 0))
        fn(unit, cap)
    end)
end

local function select_sheet(sheet_type, id)
    view_sheets.open = true
    view_sheets.active_sheet = df.view_sheet_type[sheet_type]
    view_sheets.active_id = id
end

-- runs forceequip while the unit is in a cage, played by the cap
local function run_with_caged_unit(unit, cap, ...)
    unit.general_refs:insert('#', {new=df.general_ref_contained_in_itemst, item_id=cap.id})
    unit.flags1.caged = true
    local output = dfhack.run_command_silent('forceequip', ...)
    -- uncage before anything else looks up a position, which would never end if the unit wears its own cage
    unit.flags1.caged = false
    unit.general_refs[#unit.general_refs-1]:delete()
    unit.general_refs:erase(#unit.general_refs-1)
    return output
end

function test.equips_selected_unit_with_cursor_elsewhere()
    with_cap(function(unit, cap)
        select_sheet('UNIT', unit.id)
        local output, status = dfhack.run_command_silent('forceequip', 'multi')
        expect.eq(CR_OK, status)
        expect.str_find('items equipped', output)
        expect.eq(unit, dfhack.items.getHolderUnit(cap))
    end)
end

function test.equips_selected_item_with_cursor_elsewhere()
    with_cap(function(_, cap)
        select_sheet('ITEM', cap.id)
        local output, status = dfhack.run_command_silent('forceequip', 'selected', 'multi')
        expect.eq(CR_OK, status)
        expect.str_find('items equipped', output)
        expect.true_(cap.flags.in_inventory)
    end)
end

function test.equips_unit_at_cursor()
    with_cap(function(unit, cap)
        view_sheets.open = false
        dwarfmode.setCursorPos(xyz2pos(dfhack.units.getPosition(unit)))
        local output, status = dfhack.run_command_silent('forceequip', 'multi')
        expect.eq(CR_OK, status)
        expect.str_find('items equipped', output)
        expect.true_(cap.flags.in_inventory)
    end)
end

function test.skips_forbidden_item()
    with_cap(function(unit, cap)
        cap.flags.forbid = true
        dwarfmode.setCursorPos(xyz2pos(dfhack.units.getPosition(unit)))
        select_sheet('UNIT', unit.id)
        dfhack.run_command_silent('forceequip', 'multi')
        expect.false_(cap.flags.in_inventory)
        select_sheet('ITEM', cap.id)
        dfhack.run_command_silent('forceequip', 'selected', 'multi')
        expect.false_(cap.flags.in_inventory)
    end)
end

function test.does_not_equip_cage_onto_its_prisoner()
    with_cap(function(unit, cap)
        -- the cap plays the cage, away from the last position of the unit
        local pos = xyz2pos(1, 1, 1)
        expect.true_(dfhack.items.moveToGround(cap, pos))
        dwarfmode.setCursorPos(pos)
        local output = run_with_caged_unit(unit, cap, 'multi')
        expect.str_find('No usable items found', output)
        expect.false_(cap.flags.in_inventory)
    end)
end

function test.equips_standing_unit_before_caged_unit()
    with_cap(function(unit, cap)
        -- comes after the caged unit in the unit list
        local standing = dfhack.units.getCitizens(true)[2]
        expect.true_(dfhack.items.moveToGround(cap, xyz2pos(dfhack.units.getPosition(standing))))
        select_sheet('ITEM', cap.id)
        local output = run_with_caged_unit(unit, cap, 'selected', 'multi')
        expect.str_find('items equipped', output)
        expect.true_(cap.flags.in_inventory)
    end)
end

function test.prints_that_selected_item_is_not_on_map()
    with_cap(function(_, cap)
        select_sheet('ITEM', cap.id)
        cap.flags.removed = true
        local output, status = dfhack.run_command_silent('forceequip', 'selected')
        cap.flags.removed = false
        expect.eq(CR_FAILURE, status)
        expect.str_find('selected item is not on the map', output)
    end)
end

function test.prints_that_selected_unit_is_not_on_map()
    with_cap(function(unit, cap)
        select_sheet('UNIT', unit.id)
        unit.flags1.inactive = true
        local output, status = dfhack.run_command_silent('forceequip', 'multi')
        unit.flags1.inactive = false
        expect.eq(CR_FAILURE, status)
        expect.str_find('selected unit is not on the map', output)
        expect.false_(cap.flags.in_inventory)
    end)
end

function test.prints_that_no_unit_is_selected()
    view_sheets.open = false
    dwarfmode.clearCursorPos()
    local output, status = dfhack.run_command_silent('forceequip')
    expect.eq(CR_FAILURE, status)
    expect.str_find('No unit selected', output)
end
