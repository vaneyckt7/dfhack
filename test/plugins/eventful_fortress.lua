config.target = 'eventful'
config.mode = 'fortress'

local eventful = require('plugins.eventful')

function test.onItemCreated_all_items()
    local created, times = {}, {}
    eventful.enableEvent(eventful.eventType.ITEM_CREATED, 0)
    eventful.onItemCreated.test_eventful = function(id) times[id] = (times[id] or 0) + 1 end
    dfhack.with_finalize(function()
        eventful.onItemCreated.test_eventful = nil
        for _,item in pairs(created) do dfhack.items.remove(item) end
    end, function()
        local unit = dfhack.units.getCitizens(true)[1]
        local mat = dfhack.matinfo.find('INORGANIC:IRON')
        -- the flags of new items that belong to invaders, traders and migrants, and of spider webs
        for _,flag in ipairs{'none', 'foreign', 'trader', 'owned', 'spider_web'} do
            local item = dfhack.items.createItem(unit, df.item_type.BAR, -1, mat.type, mat.index)[1]
            if flag ~= 'none' then item.flags[flag] = true end
            created[flag] = item
        end
        delay(2)
        for flag,item in pairs(created) do
            expect.eq(1, times[item.id], flag)
        end
    end)
end
