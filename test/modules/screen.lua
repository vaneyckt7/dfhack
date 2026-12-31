config.target = 'core'

function test.zoom()
    local width = dfhack.screen.getWindowSize()

    local function zoom_and_wait(command, is_done)
        -- one step can be too small to change the size
        for _ = 1, 10 do dfhack.screen.zoom(command) end
        -- after a pause DF can run many frames at once before it handles the commands, so wait in real time
        local deadline = dfhack.getTickCount() + 5000
        repeat delay() until is_done() or dfhack.getTickCount() > deadline
        expect.true_(is_done(), 'width: ' .. dfhack.screen.getWindowSize())
    end

    zoom_and_wait(df.zoom_commands.zoom_out, function() return dfhack.screen.getWindowSize() > width end)
    zoom_and_wait(df.zoom_commands.zoom_in, function() return dfhack.screen.getWindowSize() == width end)
end

function test.zoom_invalid()
    expect.error_match('Invalid zoom command', function() dfhack.screen.zoom(-1) end)
    expect.error_match('Invalid zoom command', function() dfhack.screen.zoom(df.zoom_commands._last_item + 1) end)
end
