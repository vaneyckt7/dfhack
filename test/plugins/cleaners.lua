config.mode = 'fortress'
config.target = 'cleaners'

-- the plugin's command is `clean` (the plugin binary is named cleaners).
-- each subcommand prints a summary only when it actually removed something,
-- so on a clean map the output is empty but the status is still CR_OK.

local function expect_clean_ok(output, status, pattern)
    expect.eq(CR_OK, status)
    if #output > 0 then
        expect.str_find(pattern, output)
    end
end

function test.clean_map()
    local output, status = dfhack.run_command_silent('clean', 'map')
    expect_clean_ok(output, status, 'Cleaned %d+ of %d+ map blocks%.')
end

function test.clean_units()
    local output, status = dfhack.run_command_silent('clean', 'units')
    expect_clean_ok(output, status, 'Removed %d+ contaminants from %d+ creatures%.')
end

function test.clean_items()
    local output, status = dfhack.run_command_silent('clean', 'items')
    expect_clean_ok(output, status, 'Removed %d+ contaminants from %d+ items%.')
end

function test.clean_plants()
    local output, status = dfhack.run_command_silent('clean', 'plants')
    expect_clean_ok(output, status, 'Removed %d+ contaminants from %d+ plants%.')
end

function test.clean_all()
    local _, status = dfhack.run_command_silent('clean', 'all')
    expect.eq(CR_OK, status)
end

function test.no_args_is_wrong_usage()
    local _, status = dfhack.run_command_silent('clean')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.unknown_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('clean', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.only_needs_map_and_a_kind_of_spatter()
    for _, args in ipairs{{'map', 'only'}, {'all', 'only', 'blood'}, {'map', 'items', 'only', 'blood'}, {'map', 'blood'}} do
        local _, status = dfhack.run_command_silent('clean', table.unpack(args))
        expect.eq(CR_WRONG_USAGE, status, table.concat(args, ' '))
    end
end

-- puts several kinds of spatter on one map block, cleans, and returns the names of the kinds that are left
local function get_kinds_left(...)
    local block = df.global.world.map.map_blocks[0]
    dfhack.run_command_silent('clean', 'map', 'snow', 'mud', 'item')

    for _, name in ipairs{'BLOOD', 'TEARS'} do
        local mat = dfhack.matinfo.find('CREATURE:DWARF:' .. name)
        dfhack.maps.addMaterialSpatter(block.map_pos, mat.type, mat.index, df.matter_state.Liquid, 100)
    end
    dfhack.maps.addMaterialSpatter(block.map_pos, df.builtin_mats.WATER, -1, df.matter_state.Powder, 100)
    dfhack.maps.addMaterialSpatter(block.map_pos, df.builtin_mats.MUD, -1, df.matter_state.Solid, 100)
    for idx, growth in ipairs(dfhack.matinfo.find('PLANT:APPLE:LEAF').plant.growths) do
        dfhack.maps.addItemSpatter(block.map_pos, growth.item_type, idx, growth.mat_type, growth.mat_index, 0, 100)
    end

    local output, status = dfhack.run_command_silent('clean', ...)
    expect.eq(CR_OK, status)
    expect.str_find('Cleaned 1 of %d+ map blocks%.', output)

    local kinds = {}
    for _, event in ipairs(block.block_events) do
        if df.block_square_event_material_spatterst:is_instance(event) then
            -- cleaned mud stays on the block with an amount of 0
            if event.amount[0][0] > 0 then
                table.insert(kinds, dfhack.matinfo.decode(event).material.id)
            end
        elseif df.block_square_event_item_spatterst:is_instance(event) then
            table.insert(kinds, dfhack.matinfo.decode(event.mattype, event.matindex).material.id)
        end
    end
    dfhack.run_command_silent('clean', 'map', 'snow', 'mud', 'item')
    table.sort(kinds)
    return table.concat(kinds, ' ')
end

function test.clean_map_named_spatter()
    expect.eq('FLOWER FRUIT LEAF MUD WATER', get_kinds_left('map'))
    expect.eq('FLOWER FRUIT MUD WATER', get_kinds_left('map', 'leaves'))
    expect.eq('BLOOD FLOWER FRUIT MUD TEARS WATER', get_kinds_left('map', 'only', 'leaves'))
    expect.eq('FLOWER FRUIT LEAF MUD TEARS WATER', get_kinds_left('map', 'only', 'blood'))
    expect.eq('BLOOD MUD TEARS WATER', get_kinds_left('map', 'only', 'item'))
    expect.eq('BLOOD FLOWER FRUIT LEAF MUD TEARS', get_kinds_left('map', 'only', 'snow'))
    expect.eq('BLOOD FLOWER FRUIT LEAF TEARS WATER', get_kinds_left('map', 'only', 'mud'))
end
