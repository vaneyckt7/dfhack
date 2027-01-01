config.mode = 'fortress'
config.target = 'reveal'

local mock = require('test_util.mock')

-- reveal/unreveal mutate every map block's hidden flag, and the plugin
-- force-pauses the game while the map is revealed. Every test that reveals
-- must unreveal in a finalize so a failed check can't leave the game
-- revealed (and stuck paused) for the rest of the suite.
local function ensure_unrevealed()
    dfhack.run_command_silent('unreveal')
end

local function count_hidden()
    local count = 0
    for _, block in ipairs(df.global.world.map.map_blocks) do
        for x = 0, 15 do
            for y = 0, 15 do
                if block.designation[x][y].hidden then
                    count = count + 1
                end
            end
        end
    end
    return count
end

function test.reveal_and_unreveal()
    local before = count_hidden()
    expect.true_(before > 0, 'test needs at least one hidden tile on the map')

    return dfhack.with_finalize(ensure_unrevealed, function()
        local output, status = dfhack.run_command_silent('reveal')
        expect.eq(CR_OK, status)
        expect.str_find('Map revealed%.', output)
        -- blocks containing trigger events (encased horrors, treasure veins)
        -- stay hidden by design, so compare counts rather than spot tiles
        expect.lt(count_hidden(), before)

        output, status = dfhack.run_command_silent('unreveal')
        expect.eq(CR_OK, status)
        expect.eq(before, count_hidden())
    end)
end

function test.reveal_twice_fails()
    return dfhack.with_finalize(ensure_unrevealed, function()
        dfhack.run_command_silent('reveal')
        local output, status = dfhack.run_command_silent('reveal')
        expect.eq(CR_FAILURE, status)
        expect.str_find('already revealed', output)
    end)
end

function test.unreveal_nothing_fails()
    local output, status = dfhack.run_command_silent('unreveal')
    expect.eq(CR_FAILURE, status)
    expect.str_find('nothing to revert', output)
end

function test.demon_is_disabled()
    local output, status = dfhack.run_command_silent('reveal', 'demon')
    expect.eq(CR_FAILURE, status)
    expect.str_find('currently disabled', output)
end

function test.revtoggle_toggles()
    local before = count_hidden()
    expect.true_(before > 0, 'test needs at least one hidden tile on the map')

    return dfhack.with_finalize(ensure_unrevealed, function()
        local _, status = dfhack.run_command_silent('revtoggle')
        expect.eq(CR_OK, status)
        expect.lt(count_hidden(), before)

        _, status = dfhack.run_command_silent('revtoggle')
        expect.eq(CR_OK, status)
        expect.eq(before, count_hidden())
    end)
end

local function get_known_tiles(block)
    local tiles = {}
    for x = 0, 15 do
        for y = 0, 15 do
            local tile = block.designation[x][y]
            table.insert(tiles, {tile.hidden, tile.pile, block.fog_of_war[x][y]})
        end
    end
    return tiles
end

function test.adventure_unreveal_restores_known_tiles()
    -- not just any entry of map_blocks: the liquids tests leave extra blocks there that share a position
    local block = dfhack.maps.getTileBlock(dfhack.units.getPosition(dfhack.units.getCitizens(true)[1]))
    local tile, glyphs = block.designation[0][0], block.fog_of_war[0]

    -- one hidden tile, one shown tile, and one tile that the adventurer remembers
    mock.patch({
        {tile, 'hidden', true},
        {block.designation[0][1], 'hidden', false},
        {glyphs, 2, 7},
        {df.global, 'gametype', df.game_type.ADVENTURE_MAIN},
    }, function()
        dfhack.with_finalize(ensure_unrevealed, function()
            local before = get_known_tiles(block)

            local _, status = dfhack.run_command_silent('reveal')
            expect.eq(CR_OK, status)
            expect.false_(tile.hidden)
            glyphs[3] = 9 -- DF fills this while the map is revealed

            _, status = dfhack.run_command_silent('unreveal')
            expect.eq(CR_OK, status)
            expect.table_eq(before, get_known_tiles(block))
        end)
    end)
end
