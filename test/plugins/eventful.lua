config.target = 'eventful'
config.mode = 'fortress'

local eventful = require('plugins.eventful')

function test.onReport_repeated_announcements()
    local first, second = 'eventful test: first', 'eventful test: second'
    local times = {[first]=0, [second]=0}
    eventful.enableEvent(eventful.eventType.REPORT, 0)
    eventful.onReport.test_eventful = function(id)
        local report = df.report.find(id)
        if report and times[report.text] then
            times[report.text] = times[report.text] + 1
        end
    end
    dfhack.with_finalize(function() eventful.onReport.test_eventful = nil end, function()
        dfhack.gui.showAnnouncement(first)
        dfhack.gui.showAnnouncement(first)
        dfhack.gui.showAnnouncement(second)
        delay(2)
        expect.table_eq({[first]=2, [second]=1}, times)

        -- repeats a report that is not the newest one
        dfhack.gui.showAnnouncement(first)
        delay(2)
        expect.table_eq({[first]=3, [second]=1}, times)

        delay(2)
        expect.table_eq({[first]=3, [second]=1}, times, 'nothing happened, so no more events')
    end)
end

function test.onReport_handler_repeats_its_own_announcement()
    local calls, answer_calls = 0, 0
    eventful.enableEvent(eventful.eventType.REPORT, 0)
    eventful.onReport.test_eventful = function(id)
        local report = df.report.find(id)
        if report and report.text:startswith('eventful test:') then
            calls = calls + 1
            if report.text == 'eventful test: answer' then
                answer_calls = answer_calls + 1
            end
            dfhack.gui.showAnnouncement('eventful test: answer')
        end
    end
    dfhack.with_finalize(function() eventful.onReport.test_eventful = nil end, function()
        dfhack.gui.showAnnouncement('eventful test: question 1')
        dfhack.gui.showAnnouncement('eventful test: question 2')
        delay(5)
        expect.lt(0, calls)
        expect.le(answer_calls, 1, 'the second answer is a repeat that the handler made')
        local calls_before = calls
        delay(5)
        expect.eq(calls_before, calls, 'the handler must not trigger itself forever')
    end)
end
