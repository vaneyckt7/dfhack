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

-- returns the block and the block below it where tile 8, 8 and the tiles around it are natural stone walls in both
local function find_stone_walls()
    local function has_walls(block)
        for x = 7, 9 do for y = 7, 9 do
            local attrs = df.tiletype.attrs[block.tiletype[x][y]]
            if attrs.shape ~= df.tiletype_shape.WALL or attrs.material ~= df.tiletype_material.STONE then return false end
        end end
        return true
    end
    for _, block in ipairs(df.global.world.map.map_blocks) do
        local below = dfhack.maps.getTileBlock(block.map_pos.x, block.map_pos.y, block.map_pos.z - 1)
        if below and has_walls(block) and has_walls(below) then return block, below end
    end
    qerror('test needs natural stone walls')
end

-- the expected tiles are what a miner leaves in DF v53.18
function test.channel_above_semi_molten_rock_or_magma_flow()
    local block, below = find_stone_walls()
    local tiletypes, designations = {}, {}
    for _, b in ipairs{block, below} do
        tiletypes[b] = b.tiletype[8][8]
        for x = 7, 9 do for y = 7, 9 do
            table.insert(designations, {block=b, x=x, y=y, whole=b.designation[x][y].whole})
        end end
    end
    local function restore()
        for b, tiletype in pairs(tiletypes) do b.tiletype[8][8] = tiletype end
        for _, d in ipairs(designations) do d.block.designation[d.x][d.y].whole = d.whole end
    end
    local pos = ('%d,%d,%d'):format(block.map_pos.x + 8, block.map_pos.y + 8, block.map_pos.z)
    local function channel_above(tiletype_below, option)
        restore()
        for x = 7, 9 do for y = 7, 9 do block.designation[x][y].hidden = false end end
        below.designation[8][8].hidden = true
        below.tiletype[8][8] = df.tiletype[tiletype_below]
        local d = block.designation[8][8]
        d.outside, d.light, d.subterranean = true, true, false
        d.dig = df.tile_dig_designation.Channel
        dfhack.run_command_silent('dig-now', pos, option)
        expect.eq(tiletype_below, df.tiletype[below.tiletype[8][8]], 'the tile below must stay')
        expect.eq(df.tile_dig_designation.No, d.dig)
        expect.eq(tiletype_below == 'MagmaFlow', below.designation[8][8].outside)
        expect.eq(tiletype_below ~= 'MagmaFlow', below.designation[8][8].hidden)
        return df.tiletype[block.tiletype[8][8]]
    end
    dfhack.with_finalize(restore, function()
        local next_item_id = df.global.item_next_id
        expect.eq('MagmaFlow', channel_above('SemiMoltenRock', '--everywhere'))
        expect.eq(next_item_id, df.global.item_next_id, 'must not leave a boulder')
        expect.eq('OpenSpace', channel_above('MagmaFlow', '--clean'))
    end)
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
