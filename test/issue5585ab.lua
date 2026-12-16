-- THROWAWAY issue 5585: run the A/B harness natively on the CI test fort (Dreamfort). Never merge.
config.mode = 'fortress'
config.target = 'core'  -- without a target ci/test.lua skips the file and still reports passed

local function world_counts()
    local n, f = 0, 0
    for _, it in ipairs(df.global.world.items.all) do
        n = n + 1
        local b = it.flags
        if b.foreign or b.trader or b.owned or b.spider_web then f = f + 1 end
    end
    local j, p, l = 0, 0, df.global.world.jobs.list.next
    while l do
        j = j + 1
        if l.item.posting_index == -1 then p = p + 1 end
        l = l.next
    end
    return ('items=%d filtered=%d kept=%d jobs=%d jobs_posting_-1=%d buildings=%d frame=%d paused=%s'):format(
        n, f, n - f, j, p, #df.global.world.buildings.all, df.global.world.frame_counter, tostring(df.global.pause_state))
end

function test.native_ab()
    local log = io.open('issue5585ab_native.txt', 'w')
    log:write('before: ', world_counts(), '\n')
    for run = 1, 2 do
        local out, res = dfhack.run_command_silent('issue5585ab', '20000', ('issue5585ab_run%d.csv'):format(run))
        log:write(('== run %d status %s\n'):format(run, tostring(res)), out, '\n')
        log:flush()
        expect.eq(0, res)
    end
    log:write('after: ', world_counts(), '\n')
    log:close()
end
