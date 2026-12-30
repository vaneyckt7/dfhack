config.mode = 'fortress'
config.target = 'autodump'

local dwarfmode = require('gui.dwarfmode')

local function find_floor_pos()
    for _, block in ipairs(df.global.world.map.map_blocks) do
        for x = 0, 15 do
            for y = 0, 15 do
                local tt = block.tiletype[x][y]
                local des = block.designation[x][y]
                local occ = block.occupancy[x][y]
                if df.tiletype.attrs[tt].shape == df.tiletype_shape.FLOOR
                        and not des.hidden and occ.building == 0 then
                    return block.map_pos.x + x, block.map_pos.y + y,
                           block.map_pos.z
                end
            end
        end
    end
end

local function set_cursor(x, y, z)
    dwarfmode.setCursorPos(xyz2pos(x, y, z))
end

local function clear_cursor()
    dwarfmode.clearCursorPos()
end

local function find_dumpable_item()
    for _, item in ipairs(df.global.world.items.other.IN_PLAY) do
        if not item.flags.dump and not item.flags.construction
                and not item.flags.in_building and not item.flags.artifact
                and not item.flags.in_job and not item.flags.forbid
                and not item.flags.owned and not item.flags.in_inventory then
            return item
        end
    end
end

local function block_has_item(block, id)
    for _, bid in ipairs(block.items) do
        if bid == id then return true end
    end
    return false
end

local function items_sorted(block)
    local prev = -1
    for _, id in ipairs(block.items) do
        if id <= prev then return false end
        prev = id
    end
    return true
end

function test.dump_moves_item_to_cursor()
    local x, y, z = find_floor_pos()
    local item = find_dumpable_item()
    expect.ne(nil, x, 'test needs a revealed floor tile')
    expect.ne(nil, item, 'test needs a dumpable item')
    local ix, iy, iz = dfhack.items.getPosition(item)
    expect.ne(nil, ix, 'test item needs a real position')
    local old_block = dfhack.maps.getTileBlock(ix, iy, iz)
    local new_block = dfhack.maps.getTileBlock(x, y, z)

    return dfhack.with_finalize(function()
        item.flags.dump = false
        item.flags.forbid = false
        dfhack.items.moveToGround(item, xyz2pos(ix, iy, iz))
        clear_cursor()
    end, function()
        set_cursor(x, y, z)
        item.flags.dump = true

        local _, status = dfhack.run_command_silent('autodump')
        expect.eq(CR_OK, status)
        -- item was teleported to the cursor and marked as dumped
        expect.eq(x, item.pos.x)
        expect.eq(y, item.pos.y)
        expect.eq(z, item.pos.z)
        expect.false_(item.flags.dump)
        expect.true_(item.flags.forbid)
        expect.true_(item.flags.on_ground)
        expect.false_(item.flags.in_inventory)
        expect.false_(item.flags.in_building)

        -- the destination tile's occupancy and the map_block item
        -- vectors must reflect the move
        local _, occ = dfhack.maps.getTileFlags(x, y, z)
        expect.true_(occ.item)
        expect.true_(block_has_item(new_block, item.id),
            'item id should be in the new map_block.items')
        if old_block ~= new_block then
            expect.false_(block_has_item(old_block, item.id),
                'item id should be removed from the old map_block.items')
        end
        expect.true_(items_sorted(new_block),
            'map_block.items should remain sorted')
    end)
end

function test.conflicting_filters_is_wrong_usage()
    local output, status = dfhack.run_command_silent('autodump', 'visible', 'hidden')
    expect.eq(CR_WRONG_USAGE, status)
    expect.str_find("both hidden and visible", output)
end

function test.forbidden_and_include_forbidden_is_wrong_usage()
    local output, status = dfhack.run_command_silent('autodump', 'forbidden', 'include-forbidden')
    expect.eq(CR_WRONG_USAGE, status)
    expect.str_find('not both', output)
end

function test.bad_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('autodump', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.destroy_and_undestroy()
    local item = find_dumpable_item()
    expect.ne(nil, item, 'test needs a dumpable item')

    local was_paused = dfhack.world.ReadPauseState()
    return dfhack.with_finalize(function()
        dfhack.world.SetPauseState(was_paused)
        dfhack.run_command_silent('autodump', 'undestroy')
        item.flags.dump = false
        item.flags.garbage_collect = false
        item.flags.forbid = false
        item.flags.hidden = false
    end, function()
        item.flags.dump = true
        -- undestroy only restores marks made in the same frame, so the
        -- game must stay paused between destroy and undestroy
        dfhack.world.SetPauseState(true)

        local _, status = dfhack.run_command_silent('autodump', 'destroy')
        expect.eq(CR_OK, status)
        expect.true_(item.flags.garbage_collect)
        expect.true_(item.flags.forbid)
        expect.true_(item.flags.hidden)

        local output, status2 = dfhack.run_command_silent('autodump', 'undestroy')
        expect.eq(CR_OK, status2)
        expect.str_find('unmarked for destruction', output)
        expect.false_(item.flags.garbage_collect)
        expect.false_(item.flags.forbid)
        expect.false_(item.flags.hidden)
        -- undestroy restores the pre-destroy flags, including the dump
        -- flag we set ourselves
        expect.true_(item.flags.dump)
    end)
end

function test.forbidden_filters()
    local forbidden_item = find_dumpable_item()
    expect.ne(nil, forbidden_item, 'test needs a dumpable item')
    forbidden_item.flags.forbid = true
    local unforbidden_item = find_dumpable_item()

    local was_paused = dfhack.world.ReadPauseState()
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('autodump', 'undestroy')
        dfhack.world.SetPauseState(was_paused)
        forbidden_item.flags.dump = false
        forbidden_item.flags.forbid = false
        if unforbidden_item then unforbidden_item.flags.dump = false end
    end, function()
        expect.ne(nil, unforbidden_item, 'test needs a second dumpable item')
        forbidden_item.flags.dump = true
        unforbidden_item.flags.dump = true
        dfhack.world.SetPauseState(true)

        local function expect_destroyed(option, forbidden, unforbidden)
            local _, status = dfhack.run_command_silent('autodump', 'destroy', option)
            expect.eq(CR_OK, status)
            expect.eq(forbidden, forbidden_item.flags.garbage_collect)
            expect.eq(unforbidden, unforbidden_item.flags.garbage_collect)
            dfhack.run_command_silent('autodump', 'undestroy')
        end
        expect_destroyed(nil, false, true)
        expect_destroyed('forbidden', true, false)
        expect_destroyed('include-forbidden', true, true)
    end)
end
