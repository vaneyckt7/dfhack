config.mode = 'fortress'
config.target = 'prospector'

local prospector = require('plugins.prospector')
local tile_material = require('tile-material')

local function parse(args)
    local opts = {}
    prospector.parse_commandline(opts, args)
    return opts
end

function test.help_flag()
    expect.true_(parse({'--help'}).help)
    expect.true_(parse({'-h'}).help)
end

function test.all_and_hell_set_hidden()
    expect.true_(parse({'all'}).hidden)
    expect.nil_(parse({'all'}).tube)
    local opts = parse({'hell'})
    expect.true_(opts.hidden)
    expect.true_(opts.tube)
end

function test.unknown_keyword_errors()
    expect.error_match('unknown keyword',
        function() prospector.parse_commandline({}, {'bogus'}) end)
end

function test.show_sections_set_flags()
    local opts = parse({'-s', 'gems,ores'})
    expect.true_(opts.gems)
    expect.true_(opts.ores)
    -- selecting any section disables the rest
    expect.false_(opts.summary)
    expect.false_(opts.layers)
end

function test.show_all_sections()
    local opts = parse({'-s', 'summary,liquids,layers,features,ores,gems,veins,shrubs,trees'})
    for _,s in ipairs{'summary', 'liquids', 'layers', 'features', 'ores',
            'gems', 'veins', 'shrubs', 'trees'} do
        expect.true_(opts[s], 'expected section flag set: '..s)
    end
end

function test.unknown_show_section_errors()
    expect.error_match('unknown report section',
        function() prospector.parse_commandline({}, {'-s', 'bogus'}) end)
end

function test.values_flag()
    expect.true_(parse({'-v'}).value)
    expect.true_(parse({'--values'}).value)
end

local function tree_total(sections)
    local output = dfhack.run_command_silent('prospect', 'all', '-s', sections)
    return tonumber(output:match('Wood in trees:.->>> TOTAL = (%d+)'))
end

function test.trees_are_counted_without_shrubs()
    local total = tree_total('shrubs,trees')
    expect.lt(0, total) -- the test fort has trees, and this fails if the output stops parsing
    expect.eq(total, tree_total('trees'))
end

local function find_layer_stone_wall()
    for _,block in ipairs(df.global.world.map.map_blocks) do
        for x,column in ipairs(block.tiletype) do
            for y,tiletype in ipairs(column) do
                if tiletype == df.tiletype.StoneWall and not tile_material.GetVeinMat(xyz2pos(
                        block.map_pos.x + x, block.map_pos.y + y, block.map_pos.z)) then
                    return column, y
                end
            end
        end
    end
end

function test.mineral_wall_without_vein_is_layer_stone()
    local column, y = find_layer_stone_wall()
    local before = dfhack.run_command_silent('prospect', 'all', '-s', 'layers,veins')
    local after = dfhack.with_finalize(
        function() column[y] = df.tiletype.StoneWall end,
        function()
            column[y] = df.tiletype.MineralWall
            return dfhack.run_command_silent('prospect', 'all', '-s', 'layers,veins')
        end)
    expect.str_find('Layer materials:.->>> TOTAL = [1-9]', before)
    expect.eq(before, after)
end
