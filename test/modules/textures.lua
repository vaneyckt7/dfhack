config.target = 'core'
config.mode = 'title' -- DF draws no frames, so frees nothing, until a screen is up

local raws = df.global.enabler.textures.raws

function test.deleteHandle()
    local pixels = {}
    for i = 1, 8 * 12 do
        pixels[i] = 0xff0000ff
    end

    for _ = 1, 20 do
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

        -- the textures are freed when DF next draws a frame; ask it to draw one.
        -- the limit is high because DF can run 100+ sim frames between two draws
        delay_until(function()
            dfhack.screen.invalidate()
            return not raws[texposes[10]]
        end, 1000)
        for i = 1, 10 do
            expect.false_(raws[texposes[i]], 'the texpos should be empty')
        end
    end
end
