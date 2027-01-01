config.mode = 'fortress'
config.target = 'work-now'

-- enabled state persists; capture it and restore afterwards
config.wrapper = function(test_fn)
    local was_enabled = not dfhack.run_command_silent('work-now'):find('not actively poking', 1, true)
    local was_paused = df.global.pause_state
    return dfhack.with_finalize(function()
        dfhack.run_command_silent(was_enabled and 'enable' or 'disable', 'work-now')
        df.global.pause_state = was_paused
    end, test_fn)
end

local function pause_with_poke_flags_cleared()
    df.global.pause_state = false
    delay(2)
    -- DF does not change these flags while it is paused
    df.global.process_jobs = false
    df.global.process_dig = false
    df.global.pause_state = true
    delay(2)
end

function test.pausing_pokes_idlers_while_enabled()
    dfhack.run_command_silent('enable', 'work-now')
    pause_with_poke_flags_cleared()
    expect.true_(df.global.process_jobs)
    expect.true_(df.global.process_dig)
end

function test.pausing_does_not_poke_idlers_while_disabled()
    dfhack.run_command_silent('disable', 'work-now')
    pause_with_poke_flags_cleared()
    expect.false_(df.global.process_jobs)
    expect.false_(df.global.process_dig)
end

function test.loading_while_enabled_listens_for_finished_jobs()
    dfhack.run_command_silent('enable', 'work-now')
    dfhack.run_command_silent('reload', 'work-now') -- loads the saved enabled state again
    dfhack.internal.resetPerfCounters(false)
    -- EventManager counts a job as finished when it disappears with its timer at 0
    local job = dfhack.job.createLinked()
    job.completion_timer = 0
    df.global.pause_state = false
    delay(2)
    dfhack.job.removeJob(job)
    delay_until(function()
        local job_counters = select(3, dfhack.internal.getPerfCounters()).JOB_COMPLETED
        return job_counters and job_counters['<null>'] -- work-now's handler has no plugin name
    end)
end
