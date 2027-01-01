config.mode = 'fortress'
config.target = 'autodump'

local dwarfmode = require('gui.dwarfmode')
local utils = require('utils')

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

function test.destroy_container_keeps_contents()
    local container = find_dumpable_item()
    expect.ne(nil, container, 'test needs a dumpable item')
    container.flags.dump = true
    local item = find_dumpable_item()
    expect.ne(nil, item, 'test needs a second dumpable item')
    local pos = xyz2pos(dfhack.items.getPosition(item))

    local was_paused = dfhack.world.ReadPauseState()
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('autodump', 'undestroy')
        container.flags.dump = false
        item.flags.dump = false
        local job_ref = dfhack.items.getSpecificRef(item, df.specific_ref_type.JOB)
        if job_ref then dfhack.job.removeJob(job_ref.data.job) end
        dfhack.items.moveToGround(item, pos)
        dfhack.items.moveToGround(container, pos)
        dfhack.world.SetPauseState(was_paused)
    end, function()
        dfhack.world.SetPauseState(true)
        expect.true_(dfhack.items.moveToContainer(item, container))
        local job = df.job:new()
        dfhack.job.linkIntoWorld(job, true)
        expect.true_(dfhack.job.attachJobItem(job, item, df.job_role_type.Reagent, -1, -1))

        -- unmarked contents are left on the ground
        dfhack.run_command_silent('autodump', 'destroy')
        expect.true_(container.flags.garbage_collect)
        expect.false_(item.flags.garbage_collect)
        expect.true_(item.flags.on_ground)
        expect.eq(nil, dfhack.items.getContainer(item))

        dfhack.run_command_silent('autodump', 'undestroy')
        expect.false_(container.flags.garbage_collect)
        expect.eq(container, dfhack.items.getContainer(item))
        -- a job that uses the contents is not canceled
        expect.ne(nil, dfhack.items.getSpecificRef(item, df.specific_ref_type.JOB))
        expect.true_(item.flags.in_job)

        -- DF does not set in_job for a job that only fills the item, but does set it while the item falls. Undo clears it again.
        job.items[0].role = df.job_role_type.TargetContainer
        item.flags.in_job = false
        local air_pos = xyz2pos(pos.x, pos.y, df.global.world.map.z_count - 2)
        -- an item only falls if the map blocks of its own tile and of the tile below it exist
        expect.ne(nil, dfhack.maps.ensureTileBlock(air_pos))
        expect.ne(nil, dfhack.maps.ensureTileBlock(pos.x, pos.y, air_pos.z - 1))
        expect.true_(dfhack.items.moveToGround(container, air_pos))
        dfhack.run_command_silent('autodump', 'destroy')
        expect.true_(item.flags.in_job)
        dfhack.run_command_silent('autodump', 'undestroy')
        expect.eq(container, dfhack.items.getContainer(item))
        expect.false_(item.flags.in_job)
        dfhack.items.moveToGround(container, pos)

        -- marked contents are destroyed, also when their container is not
        container.flags.dump = false
        item.flags.dump = true
        dfhack.run_command_silent('autodump', 'destroy')
        expect.false_(container.flags.garbage_collect)
        expect.true_(item.flags.garbage_collect)

        -- but not when a unit carries the container
        dfhack.run_command_silent('autodump', 'undestroy')
        expect.true_(dfhack.items.moveToInventory(container, dfhack.units.getCitizens()[1]))
        expect.eq(container, dfhack.items.getContainer(item))
        dfhack.run_command_silent('autodump', 'destroy')
        expect.true_(item.flags.dump)
        expect.false_(item.flags.garbage_collect)
    end)
end

function test.undestroy_restores_marked_drink()
    local drink, barrel
    for _, item in ipairs(df.global.world.items.other.DRINK) do
        barrel = dfhack.items.getContainer(item)
        if barrel and not barrel.flags.in_inventory and not barrel.flags.in_job then
            drink = item
            break
        end
    end
    expect.ne(nil, drink, 'test needs a barrel with a drink')

    local was_paused = dfhack.world.ReadPauseState()
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('autodump', 'undestroy')
        drink.flags.dump = false
        barrel.flags.dump = false
        dfhack.world.SetPauseState(was_paused)
    end, function()
        dfhack.world.SetPauseState(true)
        drink.flags.dump = true
        barrel.flags.dump = true
        dfhack.run_command_silent('autodump', 'destroy')
        expect.true_(barrel.flags.garbage_collect)

        dfhack.run_command_silent('autodump', 'undestroy')
        expect.eq(barrel, dfhack.items.getContainer(drink))
        expect.false_(drink.flags.garbage_collect)
        -- DF takes a drink out of the item lists when it is moved to the ground
        expect.true_(utils.linear_index(df.global.world.items.other.DRINK, drink))
    end)
end

function test.destroy_skips_container_with_creature()
    local container = find_dumpable_item()
    expect.ne(nil, container, 'test needs a dumpable item')

    container.general_refs:insert('#', {new=df.general_ref_contains_unitst, unit_id=-1})

    local was_paused = dfhack.world.ReadPauseState()
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('autodump', 'undestroy')
        container.general_refs[#container.general_refs-1]:delete()
        container.general_refs:erase(#container.general_refs-1)
        container.flags.dump = false
        dfhack.world.SetPauseState(was_paused)
    end, function()
        dfhack.world.SetPauseState(true)
        container.flags.dump = true
        dfhack.run_command_silent('autodump', 'destroy')
        expect.false_(container.flags.garbage_collect)
    end)
end
