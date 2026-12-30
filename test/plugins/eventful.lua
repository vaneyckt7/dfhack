config.target = 'eventful'

local eventful = require('plugins.eventful')
local gui = require('gui')

function test.registerSidebar_class()
    local focus = 'dwarfmode/ViewSheets/BUILDING/Workshop/Carpenters/Tasks'
    local shown, dismissed = {}, {}
    local building = {button={}}
    local Sidebar = defclass(nil, gui.Screen)
    Sidebar.ATTRS{workshop=DEFAULT_NIL}
    -- returns nothing: a class may override show() like this
    function Sidebar:show(parent)
        Sidebar.super.show(self, parent)
        table.insert(shown, self)
    end
    function Sidebar:dismiss()
        table.insert(dismissed, self)
        Sidebar.super.dismiss(self)
    end

    local shop = {}

    mock.patch({
        {eventful, '_registeredStuff', {}},
        {eventful, 'df', {global={game={main_interface={building=building}}}}},
        {eventful.onWorkshopFillSidebarMenu, '_library', nil},
        {dfhack.onStateChange, 'eventful', nil},
        {dfhack.gui, 'matchFocusString', function(str, screen)
            expect.eq(dfhack.gui.getDFViewscreen(true), screen, 'the DF screen is checked, not a DFHack window')
            return focus:startswith(str)
        end},
    }, function()
        eventful.registerSidebar('CARPENTERS', Sidebar)
        local on_fill = eventful._registeredStuff.customSidebar.CARPENTERS

        on_fill(shop)
        expect.eq(1, #shown)
        expect.eq(shop, shown[1].workshop)
        expect.eq(0, #dismissed)

        building.button = {'a task'}
        on_fill(shop)
        building.button = {}
        expect.eq(1, #shown, 'a submenu does not show a new sidebar')
        expect.eq(0, #dismissed, 'a submenu does not dismiss the sidebar')

        on_fill(shop)
        expect.eq(2, #shown)
        expect.eq(1, #dismissed)
        expect.eq(shown[1], dismissed[1], 'the open sidebar is dismissed')

        shown[2]:dismiss()
        on_fill(shop)
        expect.eq(3, #shown)
        expect.eq(2, #dismissed, 'a closed sidebar is not dismissed again')

        focus = 'dwarfmode/Default'
        on_fill(shop)
        expect.eq(3, #shown, 'nothing is shown without an open workshop sheet')
        expect.eq(3, #dismissed)
        expect.false_(shown[3]:isActive())
    end)
end
