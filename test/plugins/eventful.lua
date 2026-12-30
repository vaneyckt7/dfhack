config.target = 'eventful'
config.mode = 'fortress'

local eventful = require('plugins.eventful')

function test.onUnitLeftActive()
    local unit = df.global.world.units.active[0]
    local was_inactive = unit.flags1.inactive
    local count = 0
    eventful.onUnitLeftActive.test_eventful = function(id)
        if id == unit.id then count = count + 1 end
    end
    dfhack.with_finalize(function()
        unit.flags1.inactive = was_inactive
        eventful.onUnitLeftActive.test_eventful = nil
    end, function()
        unit.flags1.inactive = false
        eventful.enableEvent(eventful.eventType.UNIT_LEFT_ACTIVE, 0)
        delay(2)
        count = 0

        unit.flags1.inactive = true
        delay(2)
        expect.eq(1, count, 'reported once, not on every check')

        unit.flags1.inactive = false
        delay(2)
        expect.eq(1, count, 'becoming active is not reported')

        unit.flags1.inactive = true
        delay(2)
        expect.eq(2, count, 'reported again when it leaves again')
    end)
end
