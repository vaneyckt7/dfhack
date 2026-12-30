config.target = 'core'

function test.zoom()
    local width = dfhack.screen.getWindowSize()
    local steps = 0
    -- one step can be too small to change the size
    delay_until(function()
        if dfhack.screen.getWindowSize() > width then return true end
        dfhack.screen.zoom(df.zoom_commands.zoom_out)
        steps = steps + 1
    end)
    for _ = 1, steps do
        dfhack.screen.zoom(df.zoom_commands.zoom_in)
    end
    delay_until(function() return dfhack.screen.getWindowSize() == width end)
end

function test.zoom_invalid()
    expect.error_match('Invalid zoom command', function() dfhack.screen.zoom(-1) end)
    expect.error_match('Invalid zoom command', function() dfhack.screen.zoom(df.zoom_commands._last_item + 1) end)
end
