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



function test.menu_hides_focusNextZScreen()
    local bindings = {['Ctrl-Tab']=":lua require('gui').focusNextZScreen()"}
    mock.patch(hotkeys, 'getHotkeys', mock.func({'Ctrl-Tab'}, bindings), function()
        local menu = hotkeys.Menu{hotspot={frame={t=0, l=0}}}
        local choices = menu.subviews.list:getChoices()
        expect.eq(1, #choices)
        expect.eq('gui/launcher', choices[1].command)
    end)
end

function test.console_errors_are_counted()
    delay() -- from here on, output goes to the DFHack console, also when the tests are started with dfhack-run
    local count = dfhack.getConsoleErrorCount()
    dfhack.run_command('no-such-command')
    expect.eq(count + 1, dfhack.getConsoleErrorCount())
    dfhack.run_command_silent('no-such-command')
    expect.eq(count + 1, dfhack.getConsoleErrorCount())
end

function test.menu_shows_new_errors_once()
    local hotspot = hotkeys.HotspotMenuWidget{frame={l=5, t=1, w=4, h=3}}
    local count = dfhack.getConsoleErrorCount() + 1
    mock.patch({
        {dfhack, 'getConsoleErrorCount', function() return count end},
        {hotkeys, 'seen_error_count', count - 1},
    }, function()
        mock.patch(require('gui'), 'blink_visible', function() return true end, function()
            expect.true_(hotspot.subviews.error_mark.visible())
            expect.true_(hotkeys.Menu{hotspot=hotspot}.subviews.errors.visible)
            expect.false_(hotspot.subviews.error_mark.visible())
            expect.false_(hotkeys.Menu{hotspot=hotspot}.subviews.errors.visible)
            count = count + 1
            expect.true_(hotspot.subviews.error_mark.visible())
        end)
    end)
    hotkeys.cleanupHotkeys() -- the menus above were never dismissed
end
