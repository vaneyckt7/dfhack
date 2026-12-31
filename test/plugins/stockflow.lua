config.mode = 'fortress'
config.target = 'stockflow'

local stockflow = require('plugins.stockflow')

function test.loads_orders_only_in_fort_mode()
    dfhack.run_command_silent('disable', 'stockflow')
    mock.patch({
        {df.global, 'gametype', df.game_type.ADVENTURE_MAIN},
        {df.global, 'gamemode', df.game_mode.ADVENTURE},
    }, function()
        dfhack.run_command_silent('enable', 'stockflow')
        expect.eq(0, #stockflow.reaction_list)
        dfhack.run_command_silent('disable', 'stockflow')
    end)

    dfhack.run_command_silent('enable', 'stockflow')
    expect.gt(#stockflow.reaction_list, 0)
    dfhack.run_command_silent('disable', 'stockflow')
end
