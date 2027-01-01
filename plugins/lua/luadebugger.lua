-- Debug Adapter Protocol (DAP) debuggee for DFHack Lua.
--
-- This module implements the "debug adapter" side of a DAP session in pure
-- Lua. It talks to the remote client through whole DAP message bodies
-- exchanged with the luadebugger plugin's mailboxes (debugger_recv /
-- debugger_send); the plugin owns the TCP listener and the transport threads.
--
-- Execution model: debug.sethook installs a line hook on the main state and
-- on every coroutine created after session start (coroutine entry points and
-- the dfhack.* entry points that core C++ resumes in fresh threads are
-- wrapped). When a breakpoint is hit the hook enters a command loop that
-- blocks the simulation thread in debugger_recv() until the client resumes
-- execution. The game therefore freezes while stopped, which is the intended
-- "paused" semantics and needs no cooperation from DF's event loop.
--
-- poll() is invoked once per frame by plugin_onupdate whenever the plugin has
-- inbound traffic or a client state change, so connection setup and commands
-- that don't require a stopped thread are serviced even when no Lua code is
-- running.

local _ENV = mkmodule('plugins.luadebugger')

local json = require('json')

local recv_raw = debugger_recv
local send_raw = debugger_send
local is_connected = debugger_connected

local DBG_SOURCE = debug.getinfo(1, 'S').source
local main_thread = coroutine.running()

-- tunables
local POLL_INTERVAL = 128     -- line-hook events between inbound mailbox drains
local MAX_STRING = 1024       -- max string length reported in variables
local MAX_CHILDREN = 1000     -- max children listed when the client sets no count

------------------------------------------------------------------------
-- session state
------------------------------------------------------------------------
local active = false            -- session active (hooks installed)
local attach_args = nil         -- arguments from the attach request
local stopped_co = nil          -- coroutine currently blocked in debug_loop
local stopped_depth = 0         -- stack depth of stopped_co measured in hook
local pause_requested = false
local pause_explained = false   -- told the user how to end a pause
local stepping = nil            -- {mode='in'|'over'|'out', co=thread, depth=int}
local seq_counter = 0

local breakpoints = {}          -- normalized client path -> {line -> true}
local chunk_to_path = {}        -- chunk source -> normalized client path|false
local seen_sources = {}         -- all chunk sources observed by the hook

local thread_ids = setmetatable({}, {__mode='k'})  -- thread -> int id
local next_thread_id = 0

local var_refs = {}             -- variablesReference -> descriptor
local next_var_ref = 1
local frame_refs = {}           -- stackFrame id -> {co, rel}
local next_frame_id = 1

local saved = {}                -- original functions, for unpatch
local check_thread = nil        -- set while a typed expression runs, see run_checked

------------------------------------------------------------------------
-- small utilities
------------------------------------------------------------------------
local function next_seq()
    seq_counter = seq_counter + 1
    return seq_counter
end

-- DAP messages are UTF-8, but the game's own text is CP437: convert each quoted
-- string that is not UTF-8.
local function send_message(message)
    send_raw((json.encode(message):gsub('[^"]+', function(s)
        if not utf8.len(s) then return dfhack.df2utf(s) end
    end)))
end

local function send_response(req, body, ok, message)
    send_message{
        seq = next_seq(),
        type = 'response',
        request_seq = req.seq,
        command = req.command,
        success = ok ~= false,
        message = message,
        body = body,
    }
end

local function send_event(event, body)
    send_message{
        seq = next_seq(),
        type = 'event',
        event = event,
        body = body,
    }
end

local function tostring_safe(v)
    local ok, s = pcall(tostring, v)
    if ok then return s end
    return '(' .. type(v) .. ': tostring failed)'
end

local function normalize_path(p)
    return tostring(p or ''):gsub('\\', '/'):lower()
end

local function thread_id(co)
    local id = thread_ids[co]
    if not id then
        next_thread_id = next_thread_id + 1
        id = next_thread_id
        thread_ids[co] = id
    end
    return id
end

local function thread_of_id(id)
    for co, tid in pairs(thread_ids) do
        if tid == id then return co end
    end
end

local function thread_name(co)
    if co == main_thread then return 'main thread' end
    local info = debug.getinfo(co, 0, 'Sl')
    if info then
        return ('coroutine %s:%d (%s)'):format(
            info.short_src, info.currentline, coroutine.status(co))
    end
    return 'coroutine (' .. coroutine.status(co) .. ')'
end

local function register_thread(co)
    thread_id(co)
end

------------------------------------------------------------------------
-- stack inspection
------------------------------------------------------------------------
-- Stack layout while the hook is executing (levels as debug.getinfo counts
-- them, from inside hook_impl):
--     0  the debug.getinfo C call itself
--     1  hook_impl                     (this file)
--     2  pcall                         (C)
--     3  hook_fn                       (this file)
--     4  the frame that fired the event
--     5+ user call frames
-- Debugger frames appear only above the firing frame, and user_base_for must
-- therefore subtract one frame per helper function on the call path: a level
-- number is only valid for the frame that computes it.

-- Returns the getinfo level of co's first non-debugger frame, adjusted so the
-- result is valid when used by this function's caller.
local function user_frame_level(co)
    local m = 2   -- 0 = the getinfo call, 1 = this frame; start at the caller
    while true do
        local info = debug.getinfo(co, m, 'S')
        if not info or
           (info.source ~= DBG_SOURCE and info.source ~= '=[C]') then
            return m - 1
        end
        m = m + 1
    end
end

local function stack_depth(co)
    local n = 0
    while debug.getinfo(co, n) do n = n + 1 end
    return n
end

-- getinfo level of a frame in the stopped thread, adjusted for this
-- function's own frame. rel=0 is the user frame that fired the hook; larger
-- rel values walk towards the stack bottom.
local function user_base_for(co)
    if co == stopped_co then
        return user_frame_level(co) - 1
    end
    return 0
end

local function frame_source(info)
    local src = {name = info.short_src}
    if info.source:sub(1, 1) == '@' then
        src.path = info.source:sub(2)
    end
    return src
end

local function frame_func_env(co, level)
    if co == stopped_co then level = level + 1 end   -- skip this function's own frame
    -- a module's top-level code has its globals in `local _ENV = mkmodule(...)`
    local env
    local i = 1
    while true do
        local name, v = debug.getlocal(co, level, i)
        if not name then break end
        if name == '_ENV' then env = v end
        i = i + 1
    end
    if env then return env end
    local info = debug.getinfo(co, level, 'f')
    if info and info.func then
        local i = 1
        while true do
            local name, v = debug.getupvalue(info.func, i)
            if not name then break end
            if name == '_ENV' then return v end
            i = i + 1
        end
    end
end

------------------------------------------------------------------------
-- breakpoint bookkeeping
------------------------------------------------------------------------
local function chunk_key(source)
    if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then
        return nil
    end
    return normalize_path(source:sub(2))
end

-- Suffix-match a chunk path against the paths clients have breakpoints on.
-- VSCode sends absolute filesystem paths; DFHack chunks may be absolute or
-- relative (e.g. @./hack/lua/foo.lua), so match on trailing path segments.
local function suffix_match(key, path)
    if #key >= #path then
        return key:sub(-#path) == path and
               (#key == #path or key:sub(-#path - 1, -#path - 1) == '/')
    else
        return path:sub(-#key) == key and
               (#path == #key or path:sub(-#key - 1, -#key - 1) == '/')
    end
end

local function match_bp_path(chunk_src)
    local cached = chunk_to_path[chunk_src]
    if cached ~= nil then return cached end
    local key = chunk_key(chunk_src)
    local found = false
    if key then
        local best = 0
        for bp_path in pairs(breakpoints) do
            if suffix_match(key, bp_path) and #bp_path > best then
                best = #bp_path
                found = bp_path
            end
        end
    end
    chunk_to_path[chunk_src] = found
    return found
end

------------------------------------------------------------------------
-- variable materialization
------------------------------------------------------------------------
local function make_var_ref(entry)
    local id = next_var_ref
    next_var_ref = id + 1
    var_refs[id] = entry
    return id
end

-- True for tables such as df.global that look empty to next(), and for pens
local function has_pairs(v)
    local mt = debug.getmetatable(v)
    return mt and rawget(mt, '__pairs') ~= nil
end

local function is_game_object(v)
    return df.isvalid(v) == 'ref'
end

local function object_id(object)
    local _, address = df.sizeof(object)
    return ('%s %s'):format(debug.getmetatable(object).__metatable, address)
end

-- What is known about each game object that was seen in this pause: object_id() -> marks.
--   is_live: reached from df.global, so the game has not deleted it. Not set inside a
--     C++ union if DFHack does not know which of its fields is in use
--   in_game: reached from df.global or from an object in the game's list for its type.
--     Only these can be edited: anything else may be deleted
--   source, key: it was read from source[key]. Without a key, a function got source and
--     returned it, and df.global means that df.new() made it. An object in the game's
--     list needs none
--   source_id: object_id(source), or nil for df.global
--   given_at: the value of deletion_count when a function returned it
--   is_listed: from is_listed()
--   is_gone: it was in the game's list, and is not any more. Another object can still
--     point to it, so finding it there does not make it safe
--   is_deleted: the expression passed it to df.delete()
--   passed_to: the last function that got it as an argument
--   renewed_at: the value of deletion_count when the marks were right
local all_marks = {}
-- Goes up each time when a function may have deleted objects.
local deletion_count = 0
local last_delete = 0       -- the value of deletion_count at the last df.delete()
local linked_objects = {}   -- object_id() of the objects in linked lists, and of the links
local last_indexes = {}     -- address of a list -> where the last object was found in it

local function forget_marks()
    all_marks, linked_objects = {}, {}
end

-- The game keeps its jobs and projectiles in linked lists.
local function list_linked_objects()
    local found = {made_at = deletion_count, is_fresh = true}
    for _, link in ipairs{df.global.world.jobs.list, df.global.world.projectiles.all} do
        while link do
            found[object_id(link)] = true
            if link.item then found[object_id(link.item)] = true end
            link = link.next
        end
    end
    return found
end

-- The game keeps lists of its units, items, jobs and so on. Returns whether v is in
-- the list for its type, or nil if there is no such list. This compares addresses only:
-- the list can have deleted objects, and reading one can crash the game.
local function is_listed(v)
    local ok, object_type = pcall(function() return v._type end)
    if not ok then return nil end
    if object_type == df.job or object_type == df.job_list_link or
       object_type == df.proj_list_link or df.projectile:is_instance(v) then
        local id = object_id(v)
        if linked_objects.made_at ~= deletion_count or
           not (linked_objects[id] or linked_objects.is_fresh) then
            linked_objects = list_linked_objects()
        end
        return linked_objects[id] or false
    end
    local has_list, list = pcall(function() return object_type.get_vector() end)
    if not has_list then return nil end
    return dfhack.with_temp_object(df.new('uintptr_t'), function(address)
        local size = df.sizeof(address)
        address.value = select(2, df.sizeof(v))
        local function find(first, count)
            if count == 0 then return nil end
            local index = dfhack.internal.memscan(list:_field(first), count, size, address, size)
            return index and first + index
        end
        -- A loop often finds the next or the previous object. So start one place before
        -- the last one, and search the places before that only if it is not there.
        local _, id = df.sizeof(list)
        local start = math.min(math.max((last_indexes[id] or 0) - 1, 0), #list)
        local index = find(start, #list - start) or find(0, start)
        last_indexes[id] = index or last_indexes[id]
        return index ~= nil
    end)
end

local get_marks

local function set_source(marks, source, key)
    marks.source, marks.key = source, key
    marks.source_id = source ~= df.global and object_id(source) or nil
end

-- True if the object can still be read from the place where it was read before.
local function is_still_there(object, marks)
    local source, key = marks.source, marks.key
    local source_marks = get_marks(source)
    if not source_marks.in_game then return false end
    if key == nil then return true end
    local function is_at(k)
        if source ~= df.global and
           debugger_read_problem(source, k, source_marks.is_live) then return false end
        return source[k] == object
    end
    if source == df.global or source._kind ~= 'container' then return is_at(key) end
    if key < #source and is_at(key) then return true end
    -- the items before it may be gone
    for i = 0, #source - 1 do
        if is_at(i) then
            marks.key = i
            return true
        end
    end
    return false
end

-- Returns the marks of the object, renewed if a function may have deleted it.
function get_marks(object)
    if object == df.global then return {is_live = true, in_game = true} end
    local id = object_id(object)
    local marks = all_marks[id]
    if not marks then
        marks = {}
        all_marks[id] = marks
    end
    if marks.renewed_at == deletion_count then return marks end
    local listed
    -- nil the first time: this type has no list, and never will
    if not marks.renewed_at or marks.is_listed ~= nil then
        listed = is_listed(object)
    end
    marks.renewed_at = deletion_count
    if marks.is_deleted then
        -- a new object can have its address, and the game puts that one in the list
        local is_new = marks.is_listed == false and listed
        marks.is_listed = listed
        if not is_new then return marks end
        marks.is_deleted = false
    end
    if listed then
        -- without a source, so the sources never go round in a circle
        marks.in_game, marks.is_gone, marks.source = true, false, nil
    elseif marks.is_listed or marks.source and not is_still_there(object, marks) then
        marks.is_live, marks.in_game, marks.source = false, false, nil
        marks.is_gone = marks.is_listed
        forget_readable_memory()
    elseif marks.in_game and not marks.source and (marks.given_at or 0) < last_delete then
        marks.is_live, marks.in_game = nil, nil     -- it may be a part of what was deleted
    end
    if listed == false then marks.in_game = marks.in_game or false end
    marks.is_listed = listed
    return marks
end

-- A list can have names for its indexes. Returns the index for a name, else the key.
local function index_of(object, key)
    local enum = type(key) == 'string' and object._kind == 'container' and object._enum
    local index = enum and enum[key]    -- can be a field of the enum itself, such as _kind
    return type(index) == 'number' and index or key
end

-- True if the source was found through the object: then it cannot show that the object
-- is still in the game.
local function is_found_through(source, object)
    local id, wanted = source ~= df.global and object_id(source), object_id(object)
    while id and id ~= wanted do
        local marks = all_marks[id]
        id = marks and marks.source and marks.source_id
    end
    return id == wanted
end

-- The object was just read from source[key].
-- is_live: the mark of the values in the source
local function mark_value(source, key, object, is_live)
    local marks = get_marks(object)
    if marks.is_deleted or marks.is_gone then return end
    marks.is_live = marks.is_live or is_live
    -- an object that a function gave is in the game, but this is its first place
    if marks.in_game and (marks.key ~= nil or marks.is_listed or
                          is_found_through(source, object)) then return end
    local is_source_in_game = get_marks(source).in_game
    if is_source_in_game then set_source(marks, source, key) end
    marks.in_game = marks.in_game or is_source_in_game
end

local function var_entry(name, v)
    local t = type(v)
    local e = {name = tostring_safe(name), type = t, variablesReference = 0}
    if t == 'string' then
        local s = v
        if #s > MAX_STRING then s = s:sub(1, MAX_STRING) .. '...' end
        e.value = '"' .. s .. '"'
    elseif t == 'table' then
        e.value = tostring_safe(v)
        if not has_pairs(v) then
            local named, indexed = 0, 0
            for k in next, v do
                if type(k) == 'number' then indexed = indexed + 1
                else named = named + 1 end
            end
            e.namedVariables = named
            e.indexedVariables = indexed
        end
        e.variablesReference = make_var_ref{kind = 'table', t = v}
    elseif t == 'function' then
        local info = debug.getinfo(v, 'nS')
        if info then
            e.value = ('function %s:%d'):format(info.short_src, info.linedefined)
        else
            e.value = tostring_safe(v)
        end
    elseif is_game_object(v) then
        local marks = get_marks(v)
        local problem = debugger_read_problem(v, nil, marks.is_live)
        if problem then
            e.value = ('<%s> (%s)'):format(debug.getmetatable(v).__metatable, problem)
            return e
        end
        e.value = tostring_safe(v)
        -- the running game may free an object before its fields are read, so
        -- only list them during a pause
        if not stopped_co then return e end
        if marks.in_game == false then
            e.value = e.value .. " (not in the game's list: deleted, or never added)"
        end
        e.variablesReference = make_var_ref{kind = 'table', t = v}
        -- VSCode reads a list in pages only if it knows the length. Flags
        -- have a length too, but names instead of numbers.
        if v._kind == 'container' and not v._enum and #v > MAX_CHILDREN then
            e.indexedVariables = #v
        end
    else
        e.value = tostring_safe(v)
        if has_pairs(v) then e.variablesReference = make_var_ref{kind = 'table', t = v} end
    end
    return e
end

-- Like pairs(), but for a game object it also returns why a value cannot be read, if
-- that is so. pairs() itself would crash the game there.
local function safe_pairs(t)
    if t == df.global then
        local next_item, state, key = pairs(t)
        return function()
            local v
            key, v = next_item(state, key)
            if is_game_object(v) then mark_value(t, key, v, true) end
            return key, v
        end
    end
    if not is_game_object(t) then return pairs(t) end
    local is_live = get_marks(t).is_live
    -- the debug console may have deleted it since it was shown
    local object_problem = debugger_read_problem(t, nil, is_live)
    if object_problem then error(object_problem, 0) end
    local is_list = t._kind == 'container'
    local names = not is_list and debugger_field_names(t)
    local enum = is_list and t._enum
    local count = is_list and #t or #names
    local i = -1
    return function()
        i = i + 1
        if i >= count then return end
        local key = is_list and i or names[i + 1]
        local shown_key = enum and enum[i] or key
        local problem, is_value_live = debugger_read_problem(t, key, is_live)
        if problem then return shown_key, nil, problem end
        local v = t[key]
        if is_game_object(v) then mark_value(t, key, v, is_value_live) end
        return shown_key, v
    end
end

-- Lists the values in a table or the fields of a game object.
local function children(t, args)
    local vars = {}
    local start = args.start or 0
    local count = args.count
    if count == 0 then count = nil end    -- 0 also means all
    local filter = args.filter
    local idx = 0
    local function add_note(text)
        vars[#vars + 1] = {name = '...', value = text,
                           type = 'string', variablesReference = 0}
    end
    local ok, err = pcall(function()
        for k, v, problem in safe_pairs(t) do
            local indexed = type(k) == 'number'
            if not filter or (filter == 'indexed') == indexed then
                idx = idx + 1
                if idx > start then
                    if #vars == (count or MAX_CHILDREN) then
                        if not count then add_note('(truncated)') end
                        break
                    end
                    local e = var_entry(k, v)
                    if problem then e.value = '(' .. problem .. ')' end
                    vars[#vars + 1] = e
                end
            end
        end
    end)
    if not ok then add_note('(error: ' .. tostring_safe(err) .. ')') end
    return vars
end

-- The client sends a key as text, so the keys 7 and '7' both arrive as '7'.
local function find_key(t, name)
    local found
    for k, _, problem in safe_pairs(t) do
        if tostring_safe(k) == name then
            if problem then error(problem, 0) end
            if found ~= nil then
                error('more than one key is shown as ' .. name, 0)
            end
            found = k
        end
    end
    if found == nil then error('nothing is named ' .. name, 0) end
    return found
end

------------------------------------------------------------------------
-- request handlers; a handler returns 'continue' to resume execution
------------------------------------------------------------------------
local request_handlers = {}

request_handlers.initialize = function(req, args)
    breakpoints = {}    -- from the last session
    chunk_to_path = {}
    send_response(req, {
        supportsConfigurationDoneRequest = true,
        supportsEvaluateForHovers = true,
        supportsSetVariable = true,
        supportsLoadedSourcesRequest = true,
    })
    send_event('initialized')
end

request_handlers.attach = function(req, args)
    attach_args = args
    send_response(req)
end

request_handlers.launch = function(req)
    send_response(req, nil, false,
                  'luadebugger only supports attach requests')
end

request_handlers.setBreakpoints = function(req, args)
    local src = args.source or {}
    local path = src.path or src.name
    local resp = {}
    if path then
        local lines = {}
        for _, bp in ipairs(args.breakpoints or {}) do
            if bp.line then lines[bp.line] = true end
            resp[#resp + 1] = {verified = true, line = bp.line}
        end
        breakpoints[normalize_path(path)] = lines
        chunk_to_path = {}    -- invalidate the chunk->client path cache
    end
    send_response(req, {breakpoints = resp})
end

request_handlers.setExceptionBreakpoints = function(req)
    send_response(req, {breakpoints = {}})
end

request_handlers.setFunctionBreakpoints = function(req)
    send_response(req, {breakpoints = {}})
end

request_handlers.configurationDone = function(req)
    send_response(req)
    if attach_args and attach_args.stopOnEntry then
        pause_requested = true
    end
end

request_handlers.pause = function(req)
    pause_requested = true
    send_response(req)
end

request_handlers.threads = function(req)
    local list, seen = {}, {}
    local function add(co)
        if co and not seen[co] and coroutine.status(co) ~= 'dead' then
            seen[co] = true
            list[#list + 1] = {id = thread_id(co), name = thread_name(co)}
        end
    end
    add(stopped_co)
    for co in pairs(thread_ids) do add(co) end
    add(main_thread)
    send_response(req, {threads = list})
end

request_handlers.stackTrace = function(req, args)
    local co = thread_of_id(args.threadId) or stopped_co
    local frames, total = {}, 0
    if co and coroutine.status(co) ~= 'dead' then
        local base = user_base_for(co)
        local startf = args.startFrame or 0
        local maxn = args.levels
        local rel = 0
        while true do
            local info = debug.getinfo(co, base + rel, 'nSl')
            if not info then break end
            total = total + 1
            if rel >= startf and (not maxn or #frames < maxn) then
                local fid = next_frame_id
                next_frame_id = fid + 1
                frame_refs[fid] = {co = co, rel = rel}
                frames[#frames + 1] = {
                    id = fid,
                    name = info.name or
                           ('%s:%d'):format(info.short_src, info.currentline),
                    source = frame_source(info),
                    line = info.currentline,
                    column = 0,
                }
            end
            rel = rel + 1
        end
    end
    send_response(req, {stackFrames = frames, totalFrames = total})
end

request_handlers.scopes = function(req, args)
    local fr = frame_refs[args.frameId]
    local scopes = {}
    if fr then
        scopes[#scopes + 1] = {name = 'Locals', expensive = false,
            variablesReference = make_var_ref{kind = 'locals',
                                              co = fr.co, rel = fr.rel}}
        scopes[#scopes + 1] = {name = 'Upvalues', expensive = false,
            variablesReference = make_var_ref{kind = 'upvalues',
                                              co = fr.co, rel = fr.rel}}
        scopes[#scopes + 1] = {name = 'Globals', expensive = true,
            variablesReference = make_var_ref{kind = 'globals',
                                              co = fr.co, rel = fr.rel}}
    end
    send_response(req, {scopes = scopes})
end

request_handlers.variables = function(req, args)
    local entry = var_refs[args.variablesReference]
    local vars = {}
    if entry then
        if entry.kind == 'table' then
            vars = children(entry.t, args)
        elseif entry.kind == 'globals' then
            local level = user_base_for(entry.co) + entry.rel
            local fenv = frame_func_env(entry.co, level) or dfhack.BASE_G
            vars = children(fenv, args)
        else
            local level = user_base_for(entry.co) + entry.rel
            if entry.kind == 'locals' then
                local shown = {}    -- name -> its last entry
                local i = 1
                while true do
                    local n, v = debug.getlocal(entry.co, level, i)
                    if not n then break end
                    -- the client edits by name, which means the inner local
                    if shown[n] then shown[n].name = n .. ' (hidden)' end
                    shown[n] = var_entry(n, v)
                    vars[#vars + 1] = shown[n]
                    i = i + 1
                end
                i = -1
                while true do
                    local n, v = debug.getlocal(entry.co, level, i)
                    if not n then break end
                    vars[#vars + 1] = var_entry(n, v)
                    i = i - 1
                end
            elseif entry.kind == 'upvalues' then
                local info = debug.getinfo(entry.co, level, 'f')
                if info and info.func then
                    local i = 1
                    while true do
                        local n, v = debug.getupvalue(info.func, i)
                        if not n then break end
                        vars[#vars + 1] = var_entry(n, v)
                        i = i + 1
                    end
                end
            end
        end
    end
    send_response(req, {variables = vars})
end

local function eval_env(co, rel)
    local env, names = {}, {}
    local fenv = dfhack.BASE_G
    if co and rel then
        local level = user_base_for(co) + rel
        local info = debug.getinfo(co, level, 'f')
        local i = 1
        while info and info.func do
            local n, v = debug.getupvalue(info.func, i)
            if not n then break end
            names[n], env[n] = true, v
            i = i + 1
        end
        -- after the upvalues, because a local hides an upvalue of the same name
        i = 1
        while true do
            local n, v = debug.getlocal(co, level, i)
            if not n then break end
            names[n], env[n] = true, v
            i = i + 1
        end
        fenv = frame_func_env(co, level) or fenv
    end
    return setmetatable(env, {__index = function(_, name)
        if not names[name] then return fenv[name] end    -- else it is nil
    end})
end

-- The functions of Lua itself. They only read a game object through its metatable.
local lua_functions = {}
for _, library in ipairs{dfhack.BASE_G, string, table, math, utf8, coroutine, debug,
                         os, io} do
    for _, f in pairs(library) do
        if type(f) == 'function' then lua_functions[f] = true end
    end
end
lua_functions[ipairs{}] = true      -- the function that gets the next item
-- these only give what a script put in the event, which can be a deleted object
local event = dfhack.event.new()
lua_functions[debug.getmetatable(event).__index] = true
lua_functions[pairs(event)] = true
-- these only look at the type and the address of an object
for _, name in ipairs{'is_instance', 'isnull', 'isvalid', 'sizeof'} do
    lua_functions[df[name]] = true
end

-- These functions of DFHack only look at the game or make an object, so they delete nothing.
local only_looks = {[df.new] = true}
for _, library in pairs(dfhack) do
    for name, f in pairs(type(library) == 'table' and library or {}) do
        if type(name) == 'string' and (name:find('^get%u') or name:find('^is%u') or
                                       name:find('^can%u') or name:find('^has%u')) then
            only_looks[f] = true
        end
    end
end
-- These catch an error, or run code that was set up earlier. The function that raised
-- the error may have deleted an object.
local may_hide_deletion = {[pcall] = true, [xpcall] = true, [dfhack.safecall] = true,
                           [load] = true, [coroutine.resume] = true,
                           [collectgarbage] = true}

-- True for an object with only numbers, text and so on, such as a position. It has no
-- pointers or lists, which a function would follow without checking them.
local function has_only_plain_values(object)
    if object._kind == 'container' then return false end
    for _, v, problem in safe_pairs(object) do
        if problem or type(v) == 'userdata' then return false end
    end
    return true
end

-- A function got the object and returned this part of it. The game can delete a
-- general_ref or a specific_ref while it keeps the object, so its marks need its place.
local function mark_reference(object, part, marks)
    for field, part_type in pairs{general_refs = df.general_ref,
                                  specific_refs = df.specific_ref} do
        local has_list, list = pcall(function() return object[field] end)
        if has_list and part_type:is_instance(part) then
            mark_value(object, field, list, true)
            local place = {source = list, key = 0}
            if is_still_there(part, place) then
                set_source(marks, place.source, place.key)
            end
        end
    end
end

-- Runs a typed expression. An editor also does this for the name under the mouse,
-- such as unit.name.nickname, without being asked.
--
-- Reading a deleted game object can crash the game. Each read is a call to a function
-- in the metatable of the object: #list calls __len. So Lua's call hook checks the
-- objects in each call before it runs, and raises an error instead of a crash.
--
-- Returns like pcall().
local function run_checked(chunk)
    local gives_objects = {}    -- function outside Lua -> its results are in the game
    local old_hooks = {}    -- coroutine -> the hook that it had
    if not stopped_co then forget_marks() end   -- the game ran since the last expression

    -- Raises an error if read_problem(...) gives a problem, else returns is_live.
    local function check_memory(read_problem, ...)
        local problem, is_live = read_problem(...)
        if problem then
            -- the expression may have made the object after the memory was listed
            forget_readable_memory()
            problem, is_live = read_problem(...)
        end
        if problem then error(problem, 0) end
        return is_live
    end

    -- Returns the marks for the values inside the object.
    local function check_read(object, key)
        local marks = get_marks(object)
        if object == df.global then return marks end
        local is_live = check_memory(debugger_read_problem, object, key, marks.is_live)
        return {is_live = is_live, in_game = marks.in_game}
    end

    local function check_in_game(marks, action)
        if marks.in_game then return end
        error(('it may be deleted, so %s can crash the game. If the game still has ' ..
               'it, open it from df.global'):format(action), 0)
    end

    -- object[key] is about to be read.
    local function check_index(object, key)
        local marks = check_read(object, key)
        local value = object[key]
        if is_game_object(value) then
            mark_value(object, key, value, marks.is_live)
        elseif type(value) == 'function' then
            check_in_game(marks, 'calling its functions')
        end
    end

    -- pairs() or ipairs() is about to read the item after this key. For an object that
    -- is not a list, they read each field with __index.
    local function check_next(object, key)
        check_read(object)
        if object._kind ~= 'container' then return end
        local index = key and key + 1 or 0
        if index < #object then check_index(object, index) end
    end

    -- A function outside Lua is about to get this object, and can read all of it.
    local function check_argument(object, f)
        local marks = get_marks(object)
        marks.passed_to = f
        check_read(object)
        -- the function may put a new object in another one, and that one can be deleted
        if marks.source == df.global and not marks.key then
            marks.source, marks.given_at = nil, deletion_count
        end
        if marks.in_game then return end
        if f == df.delete or f == df.assign or marks.in_game == false or
           not has_only_plain_values(object) then
            check_in_game(marks, 'passing it to this function')
        end
    end

    -- True if f, a function outside Lua's code, may have deleted objects.
    local function may_delete(f)
        return gives_objects[f] ~= nil and not only_looks[f] and
            (may_hide_deletion[f] or not lua_functions[f])
    end

    -- A function outside Lua returned: the game has the objects that it gives.
    local function add_results(f)
        if may_delete(f) then deletion_count = deletion_count + 1 end
        if not gives_objects[f] then return end    -- nil: it read or wrote a field
        -- the first argument, if the game has it: a result can be a part of it, such as
        -- the name that dfhack.units.getVisibleName(unit) gives
        local source
        local i = 1
        while true do
            -- the arguments and the results
            local name, v = debug.getlocal(3, i)
            if not name then break end
            if is_game_object(v) then
                local id = object_id(v)
                local marks = all_marks[id]
                -- the copy that df.new(object) makes can have the address of an older argument
                if marks and marks.passed_to == f and (f ~= df.new or i == 1) then
                    if i == 1 and get_marks(v).in_game then source = v end  -- may be deleted now
                else
                    marks = marks and get_marks(v)
                    -- A new object can have the address of a deleted one, and so its marks.
                    if not marks or f == df.new or
                       not (marks.in_game or marks.is_gone or
                            marks.is_deleted and marks.is_listed) then
                        marks = {is_live = true, in_game = true, given_at = deletion_count}
                        if f == df.new then
                            -- it is no part of another object, and in no list yet
                            source, marks.is_listed, marks.renewed_at = df.global, false, deletion_count
                        end
                        if source then set_source(marks, source) end
                        all_marks[id] = marks
                        get_marks(v)
                        if source then mark_reference(source, v, marks) end
                    end
                end
            end
            i = i + 1
        end
    end

    -- object[key] = value or list:insert(key, value) has just run. The value can be
    -- deleted together with the object that keeps it now.
    local function mark_stored_value(object, key, value)
        if key == '#' then key = #object - 1 end    -- insert() at the end
        local marks = get_marks(value)
        if not marks.is_listed and not is_found_through(object, value) then
            set_source(marks, object, key)
        end
    end

    -- A function outside Lua is about to get this value.
    local function check_value(v, f)
        if is_game_object(v) then
            check_argument(v, f)
        elseif type(v) == 'table' and not debug.getmetatable(v) then
            for _, item in next, v do
                if is_game_object(item) then check_argument(item, f) end
            end
        end
    end

    local store     -- the last write of a game object: {f, object, key, value}
    local filled    -- the write of a table that just started: {owner, key, is_live, is_new}

    local function check_call(event)
        linked_objects.is_fresh = false     -- the expression ran, so it may have added one
        if event == 'count' then
            -- "luadebugger stop" also ends an expression that never finishes
            if not is_connected() then error('the debug session ended', 0) end
            return
        end
        -- a write that failed has no event, so `filled` only counts for the next one
        local was_filled = filled
        filled = nil
        local info = debug.getinfo(2, 'fS')
        local f = info.func
        if event == 'return' then
            add_results(f)
            if store and store[1] == f then
                mark_stored_value(table.unpack(store, 2))
            end
            return
        end
        local _, object = debug.getlocal(2, 1)
        -- owner[key] = {...} and owner:insert(key, {...}) call this next, for the object there
        if f == df.assign and was_filled and is_game_object(object) then
            local owner, key, is_live, is_new = table.unpack(was_filled)
            -- a new object can have the address of a deleted one, and so its marks
            if is_new then all_marks[object_id(object)] = nil end
            mark_value(owner, key, object, is_live)
        end
        if is_game_object(object) or object == df.global then
            local _, key = debug.getlocal(2, 2)
            local _, value = debug.getlocal(2, 3)
            key = index_of(object, key)
            local mt = debug.getmetatable(object)
            if f == mt.__index then return check_index(object, key) end
            store = nil     -- that write is done, or failed
            local is_write = f == mt.__newindex
            local marks = is_write and check_read(object, key)
            if is_write then check_in_game(marks, 'writing to it') end
            if (is_game_object(value) or type(value) == 'table') and (is_write or
                object._kind == 'container' and f == object.insert) then
                if type(value) == 'table' then
                    -- insert() fills the object before it puts it in the list
                    filled = is_write and {object, key, marks.is_live,
                                           object[key] == nil} or {df.global, nil, true, true}
                else
                    check_in_game(get_marks(value), 'storing it')
                    store = {f, object, key, value}
                end
            end
            if is_write then
                return check_value(value, f)
            elseif object ~= df.global then
                if f == mt.__len or f == mt.__tostring then
                    check_read(object)
                    return
                elseif f == mt.__pairs or f == mt.__ipairs or f == mt.__eq then
                    return    -- these do not read the object
                end
                -- the first upvalue of __pairs is the function that gets the next item
                for _, start in pairs{mt.__pairs, mt.__ipairs} do
                    local _, next_item = debug.getupvalue(start, 1)
                    if f == next_item then return check_next(object, key) end
                end
            end
        end
        if info.what ~= 'C' then
            -- a function outside Lua may call this one after it deleted an object
            local caller = debug.getinfo(3, 'f')
            if not caller or may_delete(caller.func) then
                deletion_count = deletion_count + 1
            end
            return
        end

        if f == df.reinterpret_cast and type(object) == 'table' then
            local _, address = debug.getlocal(2, 2)
            if is_game_object(address) then _, address = df.sizeof(address) end
            check_memory(debugger_cast_problem, object._identity, address)
        end
        -- The last two return an object at any address that the user types.
        gives_objects[f] = not lua_functions[f] and
            f ~= df.reinterpret_cast and f ~= df._displace
        -- coroutine.wrap() and dfhack.curry() keep what they call in an upvalue
        for _, get_value in ipairs{debug.getupvalue, debug.getlocal} do
            local i = 1
            while true do
                local name, v = get_value(get_value == debug.getlocal and 2 or f, i)
                if not name then break end
                -- a function that calls Lua can return any object
                if type(v) == 'thread' or type(v) == 'function' then
                    gives_objects[f] = false
                end
                if type(v) == 'thread' then
                    check_thread(v)     -- a coroutine has its own hook
                elseif not lua_functions[f] then
                    check_value(v, f)
                end
                i = i + 1
            end
        end
        -- on a list of pointers these only drop the pointer: the object itself stays
        if is_game_object(object) and object._kind == 'container' and
           (f == object.erase or f == object.resize) and #object > 0 then
            local item = object:_field(0)   -- nil for a BitArray
            only_looks[f] = item and item._kind == 'primitive'
        end
        if f == df.delete and is_game_object(object) then
            local marks = get_marks(object)
            deletion_count = deletion_count + 1
            last_delete = deletion_count
            marks.in_game, marks.is_live, marks.is_deleted = false, false, true
            forget_readable_memory()
        end
    end

    function check_thread(co)
        if debug.gethook(co) == check_call then return end
        old_hooks[co] = table.pack(debug.gethook(co))
        debug.sethook(co, check_call, 'cr', 100000)
    end

    -- hooks are off in this coroutine while the script is paused in one
    local co = (saved.create or coroutine.create)(function()
        local ok, res = pcall(function()
            check_thread(coroutine.running())
            return chunk()
        end)
        -- The error can be a game object, and its text is checked too. The function that
        -- raised it may have deleted objects: the pcall() in tostring_safe() counts that.
        if not ok then res = tostring_safe(res) end
        return ok, res
    end)
    local resumed, ok, res = coroutine.resume(co)
    check_thread = nil
    for thread, hook in pairs(old_hooks) do
        -- DFHack's own hook is not a Lua function, so Lua cannot put it back
        if type(hook[1]) ~= 'function' then hook = {} end
        debug.sethook(thread, table.unpack(hook, 1, 3))
    end
    forget_readable_memory()    -- the expression may have made or deleted objects
    if not resumed then return false, ok end
    if coroutine.status(co) ~= 'dead' then return false, 'cannot yield here' end
    return ok, res
end

request_handlers.evaluate = function(req, args)
    local fr = args.frameId and frame_refs[args.frameId]
    local env = fr and eval_env(fr.co, fr.rel) or eval_env()
    local chunk = load('return ' .. args.expression, '=(debug eval)', 't', env)
    if not chunk then
        chunk = load(args.expression, '=(debug eval)', 't', env)
    end
    if not chunk then
        send_response(req, nil, false,
                      'cannot parse expression: ' .. args.expression)
        return
    end
    local ok, res = run_checked(chunk)
    if not ok then
        send_response(req, nil, false, res)
        return
    end
    local e = var_entry('result', res)
    send_response(req, {
        result = e.value, type = e.type,
        variablesReference = e.variablesReference,
        namedVariables = e.namedVariables,
        indexedVariables = e.indexedVariables,
    })
end

request_handlers.setVariable = function(req, args)
    local entry = var_refs[args.variablesReference]
    if not entry then
        send_response(req, nil, false, 'unknown variable')
        return
    end
    local chunk = load('return ' .. args.value, '=(debug setvar)', 't', {})
    local ok, parsed
    if chunk then ok, parsed = pcall(chunk) end
    if not ok then
        send_response(req, nil, false, 'cannot parse value: ' .. args.value)
        return
    end
    if entry.kind == 'table' or entry.kind == 'globals' then
        local t = entry.t
        if entry.kind == 'globals' then
            local level = user_base_for(entry.co) + entry.rel
            t = frame_func_env(entry.co, level) or dfhack.BASE_G
        end
        local key = find_key(t, args.name)
        if type(t) == 'userdata' and type(parsed) == 'string' then
            parsed = dfhack.utf2df(parsed)
        end
        ok, parsed = run_checked(function()
            t[key] = parsed
            return t[key]    -- a small field of a game object stores 4464 for 70000
        end)
        if not ok then
            send_response(req, nil, false, parsed)
            return
        end
    else
        local level = user_base_for(entry.co) + entry.rel
        local func = debug.getinfo(entry.co, level, 'f').func
        local found
        local i = 1
        while true do
            local n
            if entry.kind == 'locals' then
                n = debug.getlocal(entry.co, level, i)
            else
                n = debug.getupvalue(func, i)
            end
            if not n then break end
            -- keep the last one: an inner local hides an outer one
            if n == args.name then found = i end
            i = i + 1
        end
        if not found then error('cannot edit ' .. args.name, 0) end
        if entry.kind == 'locals' then
            debug.setlocal(entry.co, level, found, parsed)
        else
            debug.setupvalue(func, found, parsed)
        end
    end
    local e = var_entry(args.name, parsed)
    send_response(req, {value = e.value, type = e.type,
                        variablesReference = e.variablesReference})
end

request_handlers['continue'] = function(req)
    send_response(req, {allThreadsContinued = true})
    send_event('continued', {
        threadId = stopped_co and thread_id(stopped_co) or 1,
        allThreadsContinued = true})
    return 'continue'
end

local function step(mode)
    return function(req)
        stepping = {mode = mode, co = stopped_co, depth = stopped_depth}
        send_response(req)
        return 'continue'
    end
end
request_handlers.next = step('over')
request_handlers.stepIn = step('in')
request_handlers.stepOut = step('out')

request_handlers.disconnect = function(req)
    send_response(req)
    send_event('terminated')
    deactivate()
    return 'continue'
end
request_handlers.terminate = request_handlers.disconnect

request_handlers.loadedSources = function(req)
    local srcs = {}
    for s in pairs(seen_sources) do
        local e = {name = s}
        if s:sub(1, 1) == '@' then
            e.name = s:sub(2):match('[^/\\]+$') or s:sub(2)
            e.path = s:sub(2)
        end
        srcs[#srcs + 1] = e
    end
    send_response(req, {sources = srcs})
end

------------------------------------------------------------------------
-- message dispatch
------------------------------------------------------------------------
local function handle_message(data)
    local ok, req = pcall(json.decode, data)
    if not ok or type(req) ~= 'table' or req.type ~= 'request' then
        return
    end
    local handler = request_handlers[req.command]
    if not handler then
        send_response(req, nil, false,
                      'unsupported request: ' .. tostring(req.command))
        return
    end
    local ok2, resume = pcall(handler, req, req.arguments or {})
    -- `evaluate` may have run `luadebugger stop`, and then poll() is not called
    -- again
    if not is_connected() then deactivate() end
    if not ok2 then
        send_response(req, nil, false,
                      'handler error: ' .. tostring_safe(resume))
        return
    end
    return resume
end

local function drain_messages()
    for _ = 1, 32 do
        local data = recv_raw(0)
        if data == '' then break end
        if not active then activate() end
        handle_message(data)
    end
end

------------------------------------------------------------------------
-- the debug loop: entered from the hook while stopped
------------------------------------------------------------------------
local function debug_loop(reason, co)
    stopped_co = co
    forget_marks()
    var_refs = {}
    next_var_ref = 1
    frame_refs = {}
    next_frame_id = 1

    if not pause_explained then
        pause_explained = true
        -- the console and dfhack-run each run one command at a time, so the one
        -- that started this script is busy until the script ends
        saved.print('luadebugger: a script is paused. Continue it in your debugger, ' ..
                    'or run "luadebugger stop": with dfhack-run, or in the DFHack console ' ..
                    'if dfhack-run started the script.')
    end
    send_event('stopped', {
        reason = reason,
        threadId = thread_id(co),
        allThreadsStopped = true,
    })

    while active and is_connected() do
        local data = recv_raw(-1)
        if data == '' then break end   -- disconnect or plugin shutdown
        if handle_message(data) then break end
    end

    stopped_co = nil
    -- the game may free these objects once it runs again
    var_refs = {}
    forget_marks()
end

------------------------------------------------------------------------
-- the hook
------------------------------------------------------------------------
local in_hook = false
local poll_counter = 0

local function hook_impl(event, line, info)
    local co = coroutine.running()
    -- info describes the frame that fired this event; if it is debugger code
    -- (e.g. the coroutine.create wrapper or captured_print running under a
    -- user call), skip the event entirely.
    if not info or info.source == DBG_SOURCE then return end
    seen_sources[info.source] = true

    poll_counter = poll_counter + 1
    if poll_counter >= POLL_INTERVAL then
        poll_counter = 0
        drain_messages()
        if not active then return end
    end

    if pause_requested then
        pause_requested = false
        stopped_depth = stack_depth(co)
        debug_loop('pause', co)
        return
    end

    if stepping and stepping.co == co then
        -- depths compared here are measured with hook_impl on the stack, so
        -- stopped_depth is recorded at this same call site for consistency
        local d = stack_depth(co)
        local hit = (stepping.mode == 'in') or
                    (stepping.mode == 'over' and d <= stepping.depth) or
                    (stepping.mode == 'out' and d < stepping.depth)
        if hit then
            stepping = nil
            stopped_depth = d
            debug_loop('step', co)
            return
        end
    end

    if event == 'line' and next(breakpoints) ~= nil then
        local bp_path = match_bp_path(info.source)
        if bp_path and breakpoints[bp_path][line] then
            stopped_depth = stack_depth(co)
            debug_loop('breakpoint', co)
        end
    end
end

local function hook_fn(event, line)
    if not active then
        debug.sethook()     -- left over from an ended session: remove itself
        return
    end
    if in_hook then return end
    in_hook = true
    -- the frame that triggered this event sits directly below this hook
    -- function (level 0 is the getinfo call itself, level 1 is hook_fn)
    local info = debug.getinfo(2, 'nSl')
    local ok, err = pcall(hook_impl, event, line, info)
    in_hook = false
    if not ok then
        pcall(send_event, 'output', {
            category = 'stderr',
            output = 'luadebugger: internal error: ' ..
                     tostring_safe(err) .. '\n',
        })
        deactivate()
    end
end

------------------------------------------------------------------------
-- session lifecycle
------------------------------------------------------------------------
local function install_thread_hook(co)
    co = co or main_thread
    debug.sethook(co, hook_fn, 'l')
    register_thread(co)
    if check_thread then check_thread(co) end    -- a typed expression started it
end

local function wrap_body(fn)
    return function(...)
        if active then
            install_thread_hook(coroutine.running())
        end
        return fn(...)
    end
end

-- The wrappers hold the original functions themselves: scripts may keep a
-- wrapper and call it after the session, when `saved` is empty.
local function patch_entry_points()
    local create, wrap = coroutine.create, coroutine.wrap
    local print, dfhack_print = dfhack.BASE_G.print, dfhack.print
    saved.create = create
    coroutine.create = function(f, ...)
        local co = create(function(...)
            install_thread_hook(coroutine.running())
            return f(...)
        end)
        register_thread(co)
        return co
    end
    saved.wrap = wrap
    coroutine.wrap = function(f, ...)
        -- wrap() does not expose the thread, so it must self-register inside
        return wrap(function(...)
            local me = coroutine.running()
            install_thread_hook(me)
            register_thread(me)
            return f(...)
        end)
    end
    -- These dfhack functions are the bodies of coroutines created by core C++
    -- (Lua::NewCoroutine via RunCoreQueryLoop); wrapping them hooks those
    -- threads at startup.
    for _, field in ipairs{'run_script', 'enable_script', 'interpreter'} do
        local fn = dfhack[field]
        if type(fn) == 'function' then
            saved['dfhack.' .. field] = fn
            dfhack[field] = wrap_body(fn)
        end
    end
    -- Redirect print output to the debug console while a session is active.
    saved.print = print
    saved.dfhack_print = dfhack_print
    local function captured_print(...)
        local parts = {}
        for i = 1, select('#', ...) do
            parts[#parts + 1] = tostring_safe(select(i, ...))
        end
        -- fails if the plugin was unloaded during a session
        pcall(send_event, 'output', {
            category = 'stdout',
            output = table.concat(parts, '\t') .. '\n',
        })
        print(...)
    end
    dfhack.BASE_G.print = captured_print
    dfhack.print = captured_print
end

local function unpatch_entry_points()
    if saved.create then coroutine.create = saved.create end
    if saved.wrap then coroutine.wrap = saved.wrap end
    for _, field in ipairs{'run_script', 'enable_script', 'interpreter'} do
        local k = 'dfhack.' .. field
        if saved[k] then dfhack[field] = saved[k] end
    end
    if saved.print then dfhack.BASE_G.print = saved.print end
    if saved.dfhack_print then dfhack.print = saved.dfhack_print end
    saved = {}
end

function activate()
    if active then return end
    active = true
    pause_explained = false
    patch_entry_points()
    install_thread_hook(main_thread)
    send_event('output', {
        category = 'console',
        output = 'luadebugger: debug session started\n',
    })
end

function deactivate()
    if not active then return end
    active = false
    debug.sethook()                       -- clear hook on current (main) thread
    for co in pairs(thread_ids) do
        pcall(debug.sethook, co)          -- clear hooks on coroutines
    end
    unpatch_entry_points()
    pause_requested = false
    stepping = nil
    stopped_co = nil
    -- thread/frame/variable ids are session-scoped
    thread_ids = setmetatable({}, {__mode='k'})
    next_thread_id = 0
end

-- Called once per frame from the plugin's onupdate whenever the transport has
-- inbound traffic or a client state change. in_hook suppresses the line hook
-- for the duration: functions the debuggee itself calls (json decode/encode,
-- client callbacks) are ordinary Lua code and would otherwise trigger hook
-- events that recursively drain the mailbox and reorder message handling.
function poll()
    if in_hook then return end
    in_hook = true
    local ok, err = pcall(function()
        if not is_connected() then
            deactivate()
            return
        end
        for _ = 1, 64 do
            local data = recv_raw(0)
            if data == '' then break end
            if not active then activate() end
            handle_message(data)
        end
    end)
    in_hook = false
    if not ok then
        pcall(send_event, 'output', {
            category = 'stderr',
            output = 'luadebugger: poll error: ' ..
                     tostring_safe(err) .. '\n',
        })
        deactivate()
    end
end

return _ENV
