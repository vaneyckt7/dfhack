config.mode = 'fortress'
config.target = 'autoslab'

local ONLOAD_INIT = 'dfhack-config/init/onLoad.dfhackzzz_test.init'

-- ci/run-tests.py writes this file with "disable autoslab" before DF starts; the saved setting (on) must not undo it
function test.disabled_by_onload_init()
    if not dfhack.filesystem.exists(ONLOAD_INIT) then return end
    expect.str_find('autoslab:%s+off', dfhack.run_command_silent('enable'))
end
