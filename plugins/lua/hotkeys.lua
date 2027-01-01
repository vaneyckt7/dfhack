local _ENV = mkmodule('plugins.hotkeys')

local gui = require('gui')
local helpdb = require('helpdb')
local overlay = require('plugins.overlay')
local widgets = require('gui.widgets')

local logo_textures = dfhack.textures.loadTileset(dfhack.getHackPath()..'/data/art/logo.png', 8, 12, true)

local function get_command(cmdline)
    local first_word = cmdline:trim():split(' +')[1]
    if first_word:startswith(':') then first_word = first_word:sub(2) end
    return first_word
end

function should_hide_armok(cmdline)
    local command = get_command(cmdline)
    return dfhack.getMortalMode() and helpdb.has_tag(command, 'armok')
end

seen_error_count = seen_error_count or 0

local function has_unseen_errors()
    return dfhack.getConsoleErrorCount() ~= seen_error_count
end

-- ----------------- --
-- HotspotMenuWidget --
-- ----------------- --

HotspotMenuWidget = defclass(HotspotMenuWidget, overlay.OverlayWidget)
HotspotMenuWidget.ATTRS{
    default_enabled=true,
    frame={w=4, h=3}
}

local VERT_BAR = 179

function HotspotMenuWidget:init()
    self:addviews{
        widgets.Label{
            text=widgets.makeButtonLabelText{
                chars={
                    {VERT_BAR, 'D', 'F', VERT_BAR},
                    {VERT_BAR, 'H', 'a', VERT_BAR},
                    {VERT_BAR, 'c', 'k', VERT_BAR},
                },
                tileset=logo_textures,
                tileset_offset=1,
                tileset_stride=8,
                tileset_hover=logo_textures,
                tileset_hover_offset=5,
                tileset_hover_stride=8,
            },
            on_click=function() dfhack.run_command{'hotkeys', 'menu', self.name} end,
        },
        widgets.Label{
            view_id='error_mark',
            frame={t=0, r=0, w=1, h=1},
            text={{text='!', pen=COLOR_LIGHTRED}},
            visible=function() return has_unseen_errors() and gui.blink_visible(500) end,
        },
    }
end

function HotspotMenuWidget:overlay_trigger()
    return MenuScreen{hotspot=self}:show()
end

----------------------
-- specializations
--

DwarfHotspotMenuWidget = defclass(DwarfHotspotMenuWidget, HotspotMenuWidget)
DwarfHotspotMenuWidget.ATTRS{
    desc='Shows the DFHack logo context menu button on most screens.',
    default_pos={x=5, y=1},
    version=2,
    viewscreens={
        'adopt_region',
        'choose_game_type',
        'dwarfmode',
        'export_region',
        'game_cleaner',
        'initial_prep',
        'loadgame',
        'savegame',
        'setupdwarfgame',
        'title/Default',
        'update_region',
        'world'
    },
}

EmbarkHotspotMenuWidget = defclass(EmbarkHotspotMenuWidget, HotspotMenuWidget)
EmbarkHotspotMenuWidget.ATTRS{
    desc='Shows the DFHack logo context menu button on the embark and new game screens.',
    default_pos={x=2, y=-2},
    viewscreens={
        'choose_start_site',
        'new_arena',
        'new_region',
    },
}

LegendsHotspotMenuWidget = defclass(LegendsHotspotMenuWidget, HotspotMenuWidget)
LegendsHotspotMenuWidget.ATTRS{
    desc='Shows the DFHack logo context menu button on the legends screen.',
    default_pos={x=19, y=1},
    viewscreens={
        'legends',
    },
}

DungeonHotspotMenuWidget = defclass(DungeonHotspotMenuWidget, HotspotMenuWidget)
DungeonHotspotMenuWidget.ATTRS{
    desc='Shows the DFHack logo context menu button on adventure mode screens.',
    default_pos={x=5, y=-13},
    viewscreens={
        -- 'adventure_log', -- need to verify compatibility
        -- 'barter', -- need to verify compatibility
        -- 'dungeon_monsterstatus', -- need to verify compatibility
        'dungeonmode',
        -- 'layer_unit_action', -- need to verify compatibility
        -- 'layer_unit_health', -- need to verify compatibility
    },
}

NewAdventureHotspotMenuWidget = defclass(NewAdventureHotspotMenuWidget, HotspotMenuWidget)
NewAdventureHotspotMenuWidget.ATTRS{
    desc='Shows the DFHack logo context menu button on the new adventure screen.',
    default_pos={x=-2, y=10},
    viewscreens={
        'setupadventure',
    },
}

-- register the menu hotspot with the overlay
OVERLAY_WIDGETS = {
    menu=DwarfHotspotMenuWidget,
    embarkmenu=EmbarkHotspotMenuWidget,
    legendsmenu=LegendsHotspotMenuWidget,
    adventuremenu=DungeonHotspotMenuWidget,
    newadventuremenu=NewAdventureHotspotMenuWidget,
}

-- ---- --
-- Menu --
-- ---- --

local ARROW = string.char(26)
local MAX_LIST_WIDTH = 45
local MAX_LIST_HEIGHT = 15
local SLIDE_IN_MS = 100

Menu = defclass(Menu, widgets.Panel)
Menu.ATTRS{
    hotspot=DEFAULT_NIL,
}

-- get a map from the binding string to a list of hotkey strings that all
-- point to that binding
local function get_bindings_to_hotkeys(hotkeys, bindings)
    local bindings_to_hotkeys = {}
    for _,hotkey in ipairs(hotkeys) do
        local binding = bindings[hotkey]
        table.insert(ensure_key(bindings_to_hotkeys, binding), hotkey)
    end
    return bindings_to_hotkeys
end

-- number of non-text tiles: icon, space between cmd and hk, scrollbar+margin
local LIST_BUFFER = 2 + 1 + 3

local function get_choices(hotkeys, bindings, is_inverted)
    local choices, max_width, seen = {}, 0, {}
    local bindings_to_hotkeys = get_bindings_to_hotkeys(hotkeys, bindings)

    -- build list choices
    for _,hotkey in ipairs(hotkeys) do
        local command = bindings[hotkey]
        if seen[command] then goto continue end
        seen[command] = true
        local hk_width, tokens = 0, {}
        for _,hk in ipairs(bindings_to_hotkeys[command]) do
            if hk_width ~= 0 then
                table.insert(tokens, ', ')
                hk_width = hk_width + 2
            end
            table.insert(tokens, {text=hk, pen=COLOR_LIGHTGREEN})
            hk_width = hk_width + #hk
        end
        local command_str = command
        if hk_width + #command + LIST_BUFFER > MAX_LIST_WIDTH then
            local max_command_len = MAX_LIST_WIDTH - hk_width - LIST_BUFFER
            command_str = command:sub(1, max_command_len - 3) .. '...'
        end
        table.insert(tokens, 1, {text=command_str})
        local choice = {icon=ARROW, command=command, text=tokens,
                        hk_width=hk_width}
        max_width = math.max(max_width, hk_width + #command_str + LIST_BUFFER)
        table.insert(choices, is_inverted and 1 or #choices + 1, choice)
        ::continue::
    end

    -- adjust width of command fields so the hotkey tokens are right justified
    for _,choice in ipairs(choices) do
        local command_token = choice.text[1]
        command_token.width = max_width - choice.hk_width - (LIST_BUFFER - 1)
    end

    return choices, max_width
end

function Menu:init()
    local hotkeys, bindings = getHotkeys()
    -- not listed: Ctrl-Tab sorts first, and Enter in a freshly opened menu has to start gui/launcher
    for i = #hotkeys, 1, -1 do
        if bindings[hotkeys[i]]:find('focusNextZScreen', 1, true) then table.remove(hotkeys, i) end
    end
    if #hotkeys == 0 then
        hotkeys = {''}
        bindings = {['']='gui/launcher'}
    end

    local is_inverted = not not self.hotspot.frame.b
    local choices,list_width = get_choices(hotkeys, bindings, is_inverted)

    list_width = math.max(35, list_width)

    local error_count = dfhack.getConsoleErrorCount()
    local show_errors = error_count ~= seen_error_count
    seen_error_count = error_count

    local list_frame = copyall(self.hotspot.frame)
    local list_widget_frame = {h=math.min(#choices, MAX_LIST_HEIGHT)}
    local errors_frame = {}
    local quickstart_frame = {}
    list_frame.w = list_width + 2
    list_frame.h = list_widget_frame.h + (show_errors and 5 or 4)
    if list_frame.t then
        list_frame.t = math.max(0, list_frame.t - 1)
        list_widget_frame.t = 0
        errors_frame.b = 1
        quickstart_frame.b = 0
    else
        list_frame.b = math.max(0, list_frame.b - 1)
        list_widget_frame.b = 0
        errors_frame.t = 1
        quickstart_frame.t = 0
    end
    if list_frame.l then
        list_frame.l = math.max(0, list_frame.l + 5)
    else
        list_frame.r = math.max(0, list_frame.r + 5)
    end

    local help_frame = {w=list_frame.w, l=list_frame.l, r=list_frame.r}
    if list_frame.t then
        help_frame.t = list_frame.t + list_frame.h
    else
        help_frame.b = list_frame.b + list_frame.h
    end

    self:addviews{
        widgets.Panel{
            view_id='list_panel',
            frame=list_frame,
            frame_style=gui.PANEL_FRAME,
            frame_background=gui.CLEAR_PEN,
            subviews={
                widgets.List{
                    view_id='list',
                    frame=list_widget_frame,
                    choices=choices,
                    icon_width=2,
                    on_select=self:callback('onSelect'),
                    on_submit=self:callback('onSubmit'),
                    on_submit2=self:callback('onSubmit2'),
                },
                widgets.Panel{frame={h=1}},
                widgets.Label{
                    view_id='errors',
                    frame=errors_frame,
                    text={{text='Errors: see console or stderr.log', pen=COLOR_LIGHTRED}},
                    visible=show_errors,
                },
                widgets.HotkeyLabel{
                    frame=quickstart_frame,
                    label='Quickstart guide',
                    key='STRING_A063',
                    on_activate=function()
                        self:onSubmit(nil, {command='quickstart-guide'})
                    end,
                },
            },
        },
        widgets.ResizingPanel{
            view_id='help_panel',
            autoarrange_subviews=true,
            frame=help_frame,
            frame_style=gui.PANEL_FRAME,
            frame_background=gui.CLEAR_PEN,
            subviews={
                widgets.WrappedLabel{
                    view_id='help',
                    text_to_wrap='',
                    scroll_keys={},
                },
            },
        },
    }

    self.initialize = function()
        self.subviews.list:setSelected(is_inverted and #choices or 1)
    end

    self.slide_start_ms = dfhack.getTickCount()
end

function Menu:onSelect(_, choice)
    if not choice or #self.subviews == 0 then return end
    local command = get_command(choice.command)
    self.subviews.help.text_to_wrap = helpdb.is_entry(command) and
            helpdb.get_entry_short_help(command) or 'Command not found'
    self.subviews.help_panel:updateLayout()
end

function Menu:onSubmit(_, choice)
    if not choice then return end
    dfhack.screen.hideGuard(self.parent_view, dfhack.run_command, choice.command)
    self.parent_view:dismiss()
end

function Menu:onSubmit2(_, choice)
    if not choice then return end
    self.parent_view:dismiss()
    dfhack.run_script('gui/launcher', choice.command)
end

function Menu:onInput(keys)
    if keys.LEAVESCREEN or keys._MOUSE_R then
        return false
    elseif keys.KEYBOARD_CURSOR_RIGHT then
        self:onSubmit2(self.subviews.list:getSelected())
        return true
    elseif keys._MOUSE_L then
        -- end the slide, or dragging the scrollbar would use the positions that the panels are moved to
        self.slide_start_ms = 0
        local list = self.subviews.list
        local x = list:getMousePos()
        if x == 0 then -- clicked on icon
            self:onSubmit2(list:getSelected())
            return true
        end
        if not self:getMouseFramePos() then
            self.parent_view:dismiss()
            return true
        end
    end
    self:inputToSubviews(keys)
    return true -- we're modal
end

function Menu:onRenderFrame(dc, rect)
    if self.initialize then
        self.initialize()
        self.initialize = nil
    end
    Menu.super.onRenderFrame(self, dc, rect)
end

function Menu:getMouseFramePos()
    return self.subviews.list_panel:getMouseFramePos() or
            self.subviews.help_panel:getMouseFramePos()
end

function Menu:onRenderBody(dc)
    Menu.super.onRenderBody(self, dc)
    local list = self.subviews.list
    local idx = list:getIdxUnderMouse()
    if idx and idx ~= self.last_mouse_idx then
        -- focus follows mouse, but if cursor keys were used to change the
        -- selection, don't override the selection until the mouse moves to
        -- another item
        list:setSelected(idx)
        self.last_mouse_idx = idx
    end
end

-- slide the panels in from the screen edge that the menu is anchored to. they are only moved while they are drawn, so
-- clicks and the selection that follows the mouse always use their final positions
function Menu:renderSubviews(dc)
    local remaining = 1 - (dfhack.getTickCount() - self.slide_start_ms) / SLIDE_IN_MS
    -- more than 1 means that the system clock was set back
    if remaining <= 0 or remaining > 1 then
        Menu.super.renderSubviews(self, dc)
        return
    end

    -- the help panel is the one farthest from the edge
    local help_rect = self.subviews.help_panel.frame_rect
    local from_top = self.subviews.list_panel.frame.t
    local distance = from_top and help_rect.y2 + 1 or dc.height - help_rect.y1
    -- quadratic ease-out: starts fast, slows down as it arrives
    local offset = math.floor(distance * remaining^2)
    local moved_dc = dc:viewport(0, from_top and -offset or offset, dc.width, dc.height)
    self:updateSubviewLayout(moved_dc)
    Menu.super.renderSubviews(self, moved_dc)
    self:updateSubviewLayout(self.frame_body)
end

-- ---------- --
-- MenuScreen --
-- ---------- --

MenuScreen = defclass(MenuScreen, gui.ZScreen)
MenuScreen.ATTRS {
    focus_path='hotkeys/menu',
    initial_pause=false,
    hotspot=DEFAULT_NIL,
}

function MenuScreen:init()
    self:addviews{
        Menu{
            frame=gui.get_interface_frame(),
            hotspot=self.hotspot,
        },
    }
end

function MenuScreen:onDismiss()
    cleanupHotkeys()
end

return _ENV
