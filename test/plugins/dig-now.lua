config.mode = 'fortress'
config.target = 'dig-now'

local dignow = require('plugins.dig-now')

local function make_opts()
    return {
        boulder_percents={},
        dump_pos={},
        start={},
        ['end']={},
    }
end

function test.clean_sets_zero_percentages()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--clean')
    expect.eq(0, opts.boulder_percents.layer)
    expect.eq(0, opts.boulder_percents.vein)
    expect.eq(0, opts.boulder_percents.small_cluster)
    expect.eq(0, opts.boulder_percents.deep)
end

function test.everywhere_sets_full_percentages()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--everywhere')
    expect.eq(100, opts.boulder_percents.layer)
    expect.eq(100, opts.boulder_percents.deep)
end

function test.percentages_custom_values()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--percentages', '0,33,100,100')
    expect.eq(0, opts.boulder_percents.layer)
    expect.eq(33, opts.boulder_percents.vein)
    expect.eq(100, opts.boulder_percents.small_cluster)
    expect.eq(100, opts.boulder_percents.deep)
end

function test.percentages_rejects_bad_values()
    local opts = make_opts()
    expect.error_match('invalid percentages',
        function() dignow.parse_commandline(opts, '-p', '0,33,101,100') end)
    expect.error_match('invalid percentages',
        function() dignow.parse_commandline(opts, '-p', '0,33,-5,100') end)
    expect.error(function()
        dignow.parse_commandline(opts, '-p', '0,33,100') end)
end

function test.coords_normalize_start_end()
    local opts = make_opts()
    dignow.parse_commandline(opts, '9,8,95', '3,4,94')
    expect.eq(3, opts.start.x)
    expect.eq(9, opts['end'].x)
    expect.eq(4, opts.start.y)
    expect.eq(8, opts['end'].y)
    expect.eq(94, opts.start.z)
    expect.eq(95, opts['end'].z)
end

function test.single_coord_sets_same_end()
    local opts = make_opts()
    dignow.parse_commandline(opts, '5,6,94')
    expect.eq(5, opts.start.x)
    expect.eq(5, opts['end'].x)
    expect.eq(6, opts['end'].y)
    expect.eq(94, opts['end'].z)
end

function test.cur_zlevel_covers_whole_map()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--cur-zlevel')
    local map = df.global.world.map
    expect.eq(0, opts.start.x)
    expect.eq(map.x_count - 1, opts['end'].x)
    expect.eq(map.y_count - 1, opts['end'].y)
    expect.eq(df.global.window_z, opts.start.z)
    expect.eq(df.global.window_z, opts['end'].z)
end

function test.help_flag_leaves_opts_untouched()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--help')
    expect.true_(opts.help)
    expect.nil_(opts.start.x)
    dignow.parse_commandline(opts, 'help')
    expect.true_(opts.help)
end

function test.dump_pos_parses_coords()
    local opts = make_opts()
    dignow.parse_commandline(opts, '--dump', '1,2,90')
    expect.eq(1, opts.dump_pos.x)
    expect.eq(2, opts.dump_pos.y)
    expect.eq(90, opts.dump_pos.z)
end

-- finds the center of a 3x3 area of natural walls, four levels deep, that lies within one block
local function find_natural_walls()
    local function is_natural_wall(x, y, z)
        local tt = dfhack.maps.getTileType(x, y, z)
        local attrs = tt and df.tiletype.attrs[tt]
        return attrs and attrs.shape == df.tiletype_shape.WALL and
            (attrs.material == df.tiletype_material.STONE or attrs.material == df.tiletype_material.SOIL)
    end
    for _, block in ipairs(df.global.world.map.map_blocks) do
        for x = block.map_pos.x + 1, block.map_pos.x + 14 do
            for y = block.map_pos.y + 1, block.map_pos.y + 14 do
                local z, all_walls = block.map_pos.z, true
                for dx = -1, 1 do for dy = -1, 1 do for dz = -3, 0 do
                    all_walls = all_walls and is_natural_wall(x + dx, y + dy, z + dz)
                end end end
                if all_walls then return xyz2pos(x, y, z) end
            end
        end
    end
end

-- channels a natural wall that is open to the sky above the given tiletype and a constructed wall, and returns the
-- resulting tiletype and whether that is the top of a constructed wall
local function channel_above(tiletype_below)
    local pos = find_natural_walls()
    expect.ne(nil, pos, 'test needs natural walls')
    local below, below_2 = xyz2pos(pos.x, pos.y, pos.z - 1), xyz2pos(pos.x, pos.y, pos.z - 2)
    local bx, by = pos.x % 16, pos.y % 16
    local block, block_below = dfhack.maps.getTileBlock(pos), dfhack.maps.getTileBlock(below)
    local block_2_below = dfhack.maps.getTileBlock(below_2)
    local block_3_below = dfhack.maps.getTileBlock(pos.x, pos.y, pos.z - 3)
    local tt, tt_below, tt_2_below = block.tiletype[bx][by], block_below.tiletype[bx][by], block_2_below.tiletype[bx][by]
    local designations = {}
    for _, b in ipairs{block, block_below, block_2_below, block_3_below} do
        for x = bx - 1, bx + 1 do for y = by - 1, by + 1 do
            table.insert(designations, {block=b, x=x, y=y, whole=b.designation[x][y].whole})
        end end
    end
    local constructions = df.global.world.event.constructions
    return dfhack.with_finalize(function()
        for i = #constructions - 1, 0, -1 do
            local c = constructions[i]
            if same_xyz(c.pos, pos) or same_xyz(c.pos, below) or same_xyz(c.pos, below_2) then
                constructions:erase(i)
                c:delete()
            end
        end
        block.tiletype[bx][by], block_below.tiletype[bx][by], block_2_below.tiletype[bx][by] = tt, tt_below, tt_2_below
        for _, d in ipairs(designations) do d.block.designation[d.x][d.y].whole = d.whole end
    end, function()
        local function add_construction(construction_pos, original_tile)
            dfhack.constructions.insert{new=true, pos=construction_pos, item_type=df.item_type.BLOCKS, item_subtype=-1,
                mat_type=0, mat_index=0, original_tile=original_tile, sec_i_sc1=-1, sec_i_sc2=-1}
        end
        -- only the ramps are not built in open space
        local is_ramp = df.tiletype.attrs[tiletype_below].shape == df.tiletype_shape.RAMP
        if df.tiletype.attrs[tiletype_below].material == df.tiletype_material.CONSTRUCTION then
            add_construction(below, is_ramp and tt_below or df.tiletype.OpenSpace)
        end
        add_construction(below_2, df.tiletype.OpenSpace)
        block_2_below.tiletype[bx][by] = df.tiletype.ConstructedPillar
        block_below.tiletype[bx][by] = tiletype_below
        local d, d_below = block.designation[bx][by], block_below.designation[bx][by]
        d.outside, d.light, d.subterranean = true, true, false
        d.dig = df.tile_dig_designation.Channel
        dfhack.run_command_silent('dig-now', ('%d,%d,%d'):format(pos.x, pos.y, pos.z), '--clean')
        expect.eq(tiletype_below, block_below.tiletype[bx][by], 'the tile below must stay')
        expect.eq(df.tile_dig_designation.No, d.dig)
        expect.true_(d_below.light)
        expect.false_(d_below.subterranean)
        expect.eq(tiletype_below ~= df.tiletype.ConstructedPillar, d_below.outside)
        local d_2_below = block_2_below.designation[bx][by]
        expect.eq(not is_ramp, d_2_below.light, 'light only passes through constructions that were built in open space')
        expect.eq(is_ramp, d_2_below.subterranean)
        expect.false_(d_2_below.outside)
        expect.false_(block_3_below.designation[bx][by].light, 'light does not reach natural walls')
        local construction = dfhack.constructions.findAtTile(pos)
        return block.tiletype[bx][by], construction and construction.flags.top_of_wall
    end)
end

-- the expected tiles are what a miner leaves in DF v53.18
function test.channel_above_construction_or_ramp()
    for below, above in pairs{ConstructedPillar='ConstructedFloor', ConstructedFloor='OpenSpace', ConstructedRamp='RampTop',
        StoneRamp='RampTop'}
    do
        local tt, top_of_wall = channel_above(df.tiletype[below])
        expect.eq(above, df.tiletype[tt], 'above ' .. below)
        expect.eq(above == 'ConstructedFloor' or nil, top_of_wall)
    end
end

-- unloading a plugin from the game thread while one of its commands is running is refused: waiting for that command
-- to return would wait for this same thread forever
function test.unload_refused_while_command_runs()
    local status
    mock.patch(dignow, 'parse_commandline', function()
        status = select(2, dfhack.run_command_silent('unload', 'dig-now'))
        qerror('stop dig-now here')
    end, function()
        dfhack.run_command_silent('dig-now')
    end)
    expect.eq(CR_FAILURE, status)
    expect.table_eq({'dig-now'}, dfhack.internal.listCommands('dig-now'))
end

local TT, SHAPE = df.tiletype, df.tiletype_shape

-- whether tile 8, 8 and all tiles up to 2 away are outside and not open space, walls, ramps, or buildings
local function has_open_center(block)
    for x = 6, 10 do for y = 6, 10 do
        local shape = TT.attrs[block.tiletype[x][y]].shape
        if not block.designation[x][y].outside or shape == SHAPE.WALL or shape == SHAPE.RAMP or
            shape == SHAPE.EMPTY or block.occupancy[x][y].building ~= df.tile_building_occ.None
        then
            return false
        end
    end end
    return true
end

local function find_open_block()
    for _, block in ipairs(df.global.world.map.map_blocks) do
        if has_open_center(block) then return block end
    end
    qerror('test needs open ground outside')
end

-- puts the tile type at 8, 8, digs it, and returns the name of the new tile type
local function dig_center(block, tiletype, dig)
    block.tiletype[8][8] = tiletype
    block.designation[8][8].dig = dig
    expect.true_(dignow.dig_now_tile(block.map_pos.x + 8, block.map_pos.y + 8, block.map_pos.z))
    block.designation[8][8].dig = df.tile_dig_designation.No
    return TT[block.tiletype[8][8]]
end

-- DF leaves bare soil or stone when a miner digs stairs in any of these
function test.stairs_dug_in_surface_tiles_are_soil_or_stone()
    local block = find_open_block()
    local old_type = block.tiletype[8][8]
    dfhack.with_finalize(function() block.tiletype[8][8] = old_type end, function()
        for _, name in ipairs{'GrassLightFloor1', 'GrassDarkFloor1', 'GrassDryFloor1', 'GrassDeadFloor1', 'MurkyPool',
            'Driftwood', 'Ashes1', 'RiverN', 'Shrub'}
        do
            local dug = dig_center(block, TT[name], df.tile_dig_designation.DownStair)
            expect.true_(dug == 'SoilStairD' or dug == 'StoneStairD' or dug == 'LavaStairD', name .. ' became ' .. dug)
        end
    end)
end

-- miners only dig the ramps of mushroom caps, but that brings down the whole mushroom, so dig-now skips the ramps too
function test.mushroom_caps_and_fires_stay()
    local block = find_open_block()
    local above = dfhack.maps.ensureTileBlock(block.map_pos.x, block.map_pos.y, block.map_pos.z + 1)
    local old_type, old_above = block.tiletype[8][8], above.tiletype[8][8]
    dfhack.with_finalize(function()
        block.tiletype[8][8], above.tiletype[8][8] = old_type, old_above
    end, function()
        local dig = df.tile_dig_designation
        for _, name in ipairs{'TreeCapPillar', 'TreeCapRamp'} do
            expect.eq(name, dig_center(block, TT[name], dig.Default))
        end
        for _, name in ipairs{'TreeCapFloor1', 'TreeCapRamp', 'Fire', 'Campfire'} do
            expect.eq(name, dig_center(block, TT[name], dig.DownStair))
        end
        above.tiletype[8][8] = TT.Fire
        dig_center(block, TT.SoilWall, dig.Ramp)
        expect.eq('Fire', TT[above.tiletype[8][8]])
    end)
end

-- same as when a miner digs the last wall next to these ramps
function test.ramps_that_lose_their_last_wall()
    local block = find_open_block()
    local above = dfhack.maps.ensureTileBlock(block.map_pos.x, block.map_pos.y, block.map_pos.z + 1)
    local ramps = {
        {x=7, y=7, name='TreeTrunkSloping', stays=true},
        {x=9, y=7, name='ConstructedRamp', stays=true},
        {x=7, y=9, name='GrassLightRamp'},
        {x=9, y=9, name='StoneRampTrackN'},
    }
    local old_center = block.tiletype[8][8]
    for _, ramp in ipairs(ramps) do
        ramp.old, ramp.old_above = block.tiletype[ramp.x][ramp.y], above.tiletype[ramp.x][ramp.y]
    end
    dfhack.with_finalize(function()
        block.tiletype[8][8] = old_center
        for _, ramp in ipairs(ramps) do
            block.tiletype[ramp.x][ramp.y], above.tiletype[ramp.x][ramp.y] = ramp.old, ramp.old_above
        end
    end, function()
        for _, ramp in ipairs(ramps) do
            block.tiletype[ramp.x][ramp.y], above.tiletype[ramp.x][ramp.y] = TT[ramp.name], TT.RampTop
        end
        dig_center(block, TT.SoilWall, df.tile_dig_designation.Default)
        for _, ramp in ipairs(ramps) do
            local now = TT[block.tiletype[ramp.x][ramp.y]]
            local is_floor = now:find('^SoilFloor%d$') or now:find('^StoneFloor%d$') or now:find('^LavaFloor%d$')
            expect.true_(ramp.stays and now == ramp.name or not ramp.stays and is_floor, ramp.name .. ' became ' .. now)
            expect.eq(ramp.stays and 'RampTop' or 'OpenSpace', TT[above.tiletype[ramp.x][ramp.y]], ramp.name)
        end
    end)
end
