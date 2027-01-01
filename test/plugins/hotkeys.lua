config.target = 'hotkeys'

local gui = require('gui')
local hotkeys = require('plugins.hotkeys')

local function check_slide_in(hotspot_frame, get_hidden_rows)
    local now_ms = 1000
    mock.patch(dfhack, 'getTickCount', function() return now_ms end, function()
        local menu = hotkeys.MenuScreen{hotspot={frame=hotspot_frame}}.subviews[1]
        hotkeys.cleanupHotkeys()
        local list_panel, help_panel = menu.subviews.list_panel, menu.subviews.help_panel
        local drawn_y
        help_panel.on_render = function(dc) drawn_y = dc.y1 end

        local function get_drawn_offset(elapsed_ms)
            now_ms = 1000 + elapsed_ms
            menu:render(gui.Painter.new())
            -- the mouse uses the layout, which must always be the final one
            expect.eq(menu.frame_body.y1 + list_panel.frame_rect.y1 + 1, list_panel.frame_body.y1)
            return drawn_y - help_panel.frame_body.y1
        end

        local start = get_drawn_offset(0)
        expect.eq(get_hidden_rows(menu, help_panel.frame_rect), start, 'starts just off the screen')
        local halfway = get_drawn_offset(50)
        expect.lt(0, math.abs(halfway))
        expect.lt(math.abs(halfway), math.abs(start) / 2, 'slows down as it arrives')
        expect.eq(0, get_drawn_offset(100))
        expect.eq(0, get_drawn_offset(5000))
        expect.eq(0, get_drawn_offset(-5000), 'stays visible when the system clock is set back')

        expect.ne(0, get_drawn_offset(50))
        mock.patch(dfhack.screen, 'getMousePos', mock.func(help_panel.frame_body.x1, help_panel.frame_body.y1), function()
            menu:onInput{_MOUSE_L=true}
            expect.eq(0, get_drawn_offset(50), 'a click ends the slide')
        end)
    end)
end

function test.menu_slides_in_from_top()
    check_slide_in({l=4, t=0, w=4, h=3}, function(_, help_rect) return -(help_rect.y2 + 1) end)
end

function test.menu_slides_in_from_bottom()
    check_slide_in({l=4, b=12, w=4, h=3}, function(menu, help_rect) return menu.frame_body.height - help_rect.y1 end)
end


