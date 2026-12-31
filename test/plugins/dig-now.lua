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
