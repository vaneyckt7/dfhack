config.target = 'core'
config.mode = 'title' -- the cleanup deletes every waiting popup

local status = df.global.world.status

function test.portrait_follows_first_popup()
    dfhack.with_finalize(
        function()
            for i = #status.popups-1, 0, -1 do
                status.popups[i]:delete()
                status.popups:erase(i)
            end
            status.mega_portrait_hfid = -1
        end,
        function()
            dfhack.gui.showPopupAnnouncement('portrait', COLOR_WHITE, true, 7)
            expect.eq(7, status.popups[0].portrait_hfid)
            expect.eq(7, status.mega_portrait_hfid)

            dfhack.gui.showPopupAnnouncement('no portrait')
            expect.eq(-1, status.popups[1].portrait_hfid)
            expect.eq(7, status.mega_portrait_hfid, 'the first popup is still the one on screen')

            dfhack.gui.showPopupAnnouncement('nil portrait', COLOR_WHITE, true, nil)
            expect.eq(-1, status.popups[2].portrait_hfid)
        end)
end
