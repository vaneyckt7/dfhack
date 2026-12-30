config.mode = 'fortress'
config.target = '3dveins'

function test.rewrites_veins()
    -- the fort may have an aquifer that already leaks, and 3dveins keeps those leaks
    dfhack.run_command_silent('aquifer', 'drain', '--all')
    dfhack.run_command_silent('aquifer', 'add', 'light', '--all')
    local output, status = dfhack.run_command_silent('3dveins')
    expect.eq(CR_OK, status)
    expect.str_find('Writing tiles', output)
    expect.str_find('light aquifer', (dfhack.run_command_silent('aquifer', 'list')))
    expect.str_find('No leaking aquifer', (dfhack.run_command_silent('aquifer', 'list', '--leaky')))
    dfhack.run_command_silent('aquifer', 'drain', '--all')
end

function test.verbose_option()
    local _, status = dfhack.run_command_silent('3dveins', 'verbose')
    expect.eq(CR_OK, status)
end

function test.bad_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('3dveins', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end
