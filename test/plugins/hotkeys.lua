config.target = 'hotkeys'

local hotkeys = require('plugins.hotkeys')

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
