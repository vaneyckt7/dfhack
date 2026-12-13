config.target = 'core'
config.mode = 'title' -- DF draws no frames, so frees nothing, until a screen is up

local raws = df.global.enabler.textures.raws

function test.deleteHandle()
    local pixels = {}
    for i = 1, 8 * 12 do
        pixels[i] = 0xff0000ff
    end

    local enabler = df.global.enabler
    for round = 1, 20 do
        local handles, texposes = {}, {}
        for i = 1, 10 do
            handles[i] = dfhack.textures.createTile(pixels, 8, 12)
            texposes[i] = dfhack.textures.getTexposByHandle(handles[i])
            expect.lt(0, texposes[i])
            expect.true_(raws[texposes[i]], 'the texture should be in the raws')
        end

        dfhack.textures.deleteHandle(handles)
        for i = 1, 10 do
            expect.nil_(dfhack.textures.getTexposByHandle(handles[i]),
                'a deleted handle should be invalid at once')
        end
        dfhack.textures.deleteHandle(handles) -- a second delete does nothing

        -- the textures are freed when DF next draws a frame; ask it to draw one
        -- DIAGNOSTIC (temporary): log how the wait went
        local frames, ms0, ticks0, last0 = 0, dfhack.getTickCount(), enabler.gputicks, enabler.gframe_last
        repeat
            dfhack.screen.invalidate()
            delay()
            frames = frames + 1
        until not raws[texposes[10]] or frames >= 300
        print(('textures diag: round %d freed=%s frames=%d ms=%d draw_requests=%d drew=%s focus=%s flag=%d calc_gfps=%d calc_fps=%d'):format(
            round, not raws[texposes[10]], frames, dfhack.getTickCount() - ms0,
            enabler.gputicks - ticks0, enabler.gframe_last ~= last0,
            dfhack.gui.getCurFocus(true)[1], enabler.flag.whole,
            enabler.calculated_gfps, enabler.calculated_fps))
        for i = 1, 10 do
            expect.false_(raws[texposes[i]], 'the texpos should be empty')
        end
    end
end
