config.mode = 'fortress'
config.target = 'dig'

local gui = require('gui')
local overlay = require('plugins.overlay')

local TestScreen = defclass(TestScreen, gui.ZScreen)
TestScreen.ATTRS{focus_path='quickfort'}

function test.ascii_designations_visible_in_quickfort()
    require('plugins.dig')
    overlay.rescan()
    local widget = overlay.get_state().db['dig.asciidesignated'].widget
    expect.eq('dwarfmode/dfhack/lua/quickfort',
              widget.viewscreens[#widget.viewscreens])

    local render = mock.func()
    local screen = TestScreen{}
    screen:show()
    dfhack.with_finalize(
        function() screen:dismiss() end,
        function()
            mock.patch(widget, 'render', render, function()
                overlay.render_viewscreen_widgets(
                    'viewscreen_dwarfmodest',
                    dfhack.gui.getViewscreenByType(df.viewscreen_dwarfmodest, 0))
            end)
        end)
    expect.eq(1, render.call_count)
end

-- the middle of a map block that has no block events (veins, grass, priorities), and none in the blocks above and below it either
local function find_tile_without_block_events()
    for _, block in ipairs(df.global.world.map.map_blocks) do
        local pos = block.map_pos
        local above = dfhack.maps.getTileBlock(pos.x, pos.y, pos.z+1)
        local below = dfhack.maps.getTileBlock(pos.x, pos.y, pos.z-1)
        if above and below and #block.block_events + #above.block_events + #below.block_events == 0 then
            return xyz2pos(pos.x+8, pos.y+8, pos.z)
        end
    end
end

function test.nosmooth_skips_smooth_tiles_and_fortifications()
    local center = find_tile_without_block_events()
    expect.true_(center, 'the test fort has no place without block events')
    if not center then return end

    local dig, tiletype = df.tile_dig_designation, df.tiletype
    local center_designation = dfhack.maps.getTileFlags(center)
    local saved = {}
    local function set_tile(dx, dy, dz, tt)
        local block = dfhack.maps.getTileBlock(center.x, center.y, center.z+dz)
        local x, y = 8+dx, 8+dy
        local designation = block.designation[x][y]
        table.insert(saved, {block=block, x=x, y=y, tiletype=block.tiletype[x][y], designation=designation.whole})
        block.tiletype[x][y] = tt
        designation.dig = dig.No
        -- the same layer stone everywhere
        designation.biome = center_designation.biome
        designation.geolayer_index = center_designation.geolayer_index
    end
    local function expect_center_dig(expected, command, ...)
        local _, status = dfhack.run_command_silent(command, ...)
        expect.eq(CR_OK, status)
        for i, tile in ipairs(saved) do
            expect.eq(i == 1 and expected or dig.No, tile.block.designation[tile.x][tile.y].dig, command .. ' tile ' .. i)
        end
    end

    local cursor = copyall(df.global.cursor)
    dfhack.with_finalize(
        function()
            for _, tile in ipairs(saved) do
                -- the test's vein, and the priorities that the dig commands add
                for i = #tile.block.block_events-1, 0, -1 do
                    tile.block.block_events[i]:delete()
                    tile.block.block_events:erase(i)
                end
                tile.block.tiletype[tile.x][tile.y] = tile.tiletype
                tile.block.designation[tile.x][tile.y].whole = tile.designation
            end
            df.global.cursor:assign(cursor)
        end,
        function()
            set_tile(0, 0, 0, tiletype.StoneWall)
            for dx = -1, 1 do
                for dy = -1, 1 do
                    if dx ~= 0 or dy ~= 0 then
                        set_tile(dx, dy, 0, dx == dy and tiletype.StoneFortification or tiletype.StoneWallSmoothLRUD)
                    end
                end
            end
            set_tile(0, 0, -1, tiletype.StoneWallSmoothLRUD)
            set_tile(0, 0, 1, tiletype.StoneFloorSmooth)
            df.global.cursor:assign(center)

            expect_center_dig(dig.Default, 'diglx', 'nosmooth')
            expect_center_dig(dig.No, 'diglx', 'nosmooth', 'undo')

            for dz = -1, 1 do
                local block = dfhack.maps.getTileBlock(center.x, center.y, center.z+dz)
                block.block_events:insert(0, {new=df.block_square_event_mineralst, inorganic_mat=0})
                for i in ipairs(block.block_events[0].tile_bitmask.bits) do
                    block.block_events[0].tile_bitmask.bits[i] = 0xffff
                end
            end
            expect_center_dig(dig.Default, 'digvx', 'nosmooth')
        end)
end
