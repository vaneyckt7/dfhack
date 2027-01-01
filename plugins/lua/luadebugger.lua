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
-- inbound traffic or a client state change, or `kill-lua force` replaced the
-- main thread's hook, so connection setup and commands
-- that don't require a stopped thread are serviced even when no Lua code is
-- running.

local _ENV = mkmodule('plugins.luadebugger')

local json = require('json')
local utils = require('utils')

local recv_raw = debugger_recv
local send_raw = debugger_send
local is_connected = debugger_connected
local restore_kill_hook = debugger_restore_hook

local DBG_SOURCE = debug.getinfo(1, 'S').source
local main_thread = debug.getregistry()[1]   -- a coroutine can load this file

-- pcall() for a function that must not be skipped: `kill-lua force` can stop the first try
local function keep_trying(f, ...)
    for _ = 1, 3 do
        local ok, result = pcall(f, ...)
        if ok then return true, result end
    end
end

local function restore_hook(co)
    -- fails if the plugin was unloaded during a session
    if not keep_trying(restore_kill_hook, co) then debug.sethook(co) end
end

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
local hook_fn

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

-- True for game objects such as a unit, and for tables such as df.global that
-- look empty to next()
local function has_pairs(v)
    local mt = debug.getmetatable(v)
    return mt and rawget(mt, '__pairs') ~= nil
end

-- The game keeps lists of its units, items, jobs and so on. Returns whether v is in
-- the list for its type, or nil if there is no such list. Only compares addresses.
local function is_listed(v)
    local ok, object_type = pcall(function() return v._type end)
    if not ok then return nil end
    if df.job and object_type == df.job then
        for _, job in utils.listpairs(df.global.world.jobs.list) do
            if job == v then return true end
        end
        return false
    end
    local has_list, list = pcall(function() return object_type.get_vector() end)
    if not has_list then return nil end
    if #list == 0 then return false end
    return dfhack.with_temp_object(df.new('uintptr_t'), function(address)
        local size = df.sizeof(address)
        address.value = select(2, df.sizeof(v))
        return dfhack.internal.memscan(
            list:_field(0), #list, size, address, size) ~= nil
    end)
end

-- source: the var_refs entry of the object or table that v was read from.
-- Entries of game objects have two marks, which the values inside them inherit:
--   is_live: reached from df.global, so the game has not deleted it. Not set inside a
--     C++ union if DFHack does not know which of its fields is in use
--   in_game: reached from df.global or from an object in the game's list for its type.
--     Only these can be edited: anything else may be deleted
local function var_entry(name, v, source)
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
        e.variablesReference = make_var_ref{
            kind = 'table', t = v, is_live = v == df.global, in_game = v == df.global}
    elseif t == 'function' then
        local info = debug.getinfo(v, 'nS')
        if info then
            e.value = ('function %s:%d'):format(info.short_src, info.linedefined)
        else
            e.value = tostring_safe(v)
        end
    elseif t == 'userdata' and has_pairs(v) then
        local problem, is_live = debugger_read_problem(v, nil, source and source.is_live)
        if problem then
            e.value = ('<%s> (%s)'):format(debug.getmetatable(v).__metatable, problem)
            return e
        end
        e.value = tostring_safe(v)
        -- the running game may free an object before its fields are read, so
        -- only list them during a pause
        if not stopped_co then return e end
        local in_game = source and source.in_game
        if not in_game then
            in_game = is_listed(v)
            if in_game == false then
                e.value = e.value .. " (not in the game's list: deleted, or never added)"
            end
        end
        e.variablesReference = make_var_ref{
            kind = 'table', t = v, is_live = is_live, in_game = in_game}
        -- VSCode reads a list in pages only if it knows the length. Flags
        -- have a length too, but names instead of numbers.
        if v._kind == 'container' and not v._enum and #v > MAX_CHILDREN then
            e.indexedVariables = #v
        end
    else
        e.value = tostring_safe(v)
    end
    return e
end

-- Like pairs(), but for a game object it also returns why a value cannot be read, if
-- that is so. pairs() itself would crash the game there.
local function safe_pairs(entry)
    local t = entry.t
    if type(t) ~= 'userdata' then return pairs(t) end
    -- the debug console may have deleted it since it was shown
    local object_problem = debugger_read_problem(t, nil, entry.is_live)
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
        local problem = debugger_read_problem(t, key, entry.is_live)
        if problem then return shown_key, nil, problem end
        return shown_key, t[key]
    end
end

-- Lists the values in a table or the fields of a game object.
local function children(entry, args)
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
        for k, v, problem in safe_pairs(entry) do
            local indexed = type(k) == 'number'
            if not filter or (filter == 'indexed') == indexed then
                idx = idx + 1
                if idx > start then
                    if #vars == (count or MAX_CHILDREN) then
                        if not count then add_note('(truncated)') end
                        break
                    end
                    local e = var_entry(k, v, entry)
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
local function find_key(entry, name)
    local found
    for k, _, problem in safe_pairs(entry) do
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
            vars = children(entry, args)
        elseif entry.kind == 'globals' then
            local level = user_base_for(entry.co) + entry.rel
            local fenv = frame_func_env(entry.co, level) or dfhack.BASE_G
            vars = children({t = fenv}, args)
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
-- these only look at the type and the address of an object
for _, name in ipairs{'is_instance', 'isnull', 'isvalid', 'sizeof'} do
    lua_functions[df[name]] = true
end

local function is_game_object(v)
    return type(v) == 'userdata' and has_pairs(v)
end

-- True for an object with only numbers, text and so on, such as a position. It has no
-- pointers or lists, which a function would follow without checking them.
local function has_only_plain_values(object)
    if object._kind == 'container' then return false end
    for _, v, problem in safe_pairs{t = object} do
        if problem or type(v) == 'userdata' then return false end
    end
    return true
end

-- Runs a typed expression. An editor also does this for the name under the mouse,
-- such as unit.name.nickname, without being asked.
--
-- Reading a deleted game object can crash the game. Each read is a call to a function
-- in the metatable of the object: #list calls __len. So Lua's call hook checks the
-- objects in each call before it runs, and raises an error instead of a crash.
--
-- Returns like pcall(), followed by the marks of the result, see var_entry.
local function run_checked(chunk)
    local all_marks = {}    -- type and address of an object -> its marks
    local gives_objects = {}    -- function outside Lua -> its results are in the game
    local old_hooks = {}    -- coroutine -> the hook that it had

    local function object_id(object)
        local _, address = df.sizeof(object)
        return ('%s %s'):format(debug.getmetatable(object).__metatable, address)
    end

    local function get_marks(object)
        if object == df.global then return {is_live = true, in_game = true} end
        local id = object_id(object)
        local marks = all_marks[id] or {}
        all_marks[id] = marks
        if not marks.in_game and not marks.is_looked_up then
            marks.is_looked_up = true
            local listed = is_listed(object)
            if listed ~= nil then marks.in_game = listed end
        end
        return marks
    end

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
        -- a list can have names for its indexes
        local enum = object ~= df.global and type(key) == 'string' and
            object._kind == 'container' and object._enum
        local marks = check_read(object, enum and enum[key] or key)
        local value = object[key]
        if is_game_object(value) then
            local id = object_id(value)
            local known = all_marks[id] or {}
            all_marks[id] = {is_live = known.is_live or marks.is_live,
                             in_game = known.in_game or marks.in_game}
        elseif type(value) == 'function' then
            check_in_game(marks, 'calling its functions')
        end
    end

    -- pairs() or ipairs() is about to read the item after this key. For an object that
    -- is not a list, they read each field with __index.
    local function check_next(object, key)
        check_read(object)
        if object._kind ~= 'container' then return end
        if type(key) == 'string' then key = object._enum[key] end
        local index = key and key + 1 or 0
        if index < #object then check_index(object, index) end
    end

    -- A function outside Lua is about to get this object, and can read all of it.
    local function check_argument(object, f)
        local marks = get_marks(object)
        check_read(object)
        if marks.in_game then return end
        if f == df.delete or f == df.assign or marks.in_game == false or
           not has_only_plain_values(object) then
            check_in_game(marks, 'passing it to this function')
        end
    end

    -- A function outside Lua returned: the game has the objects that it gives.
    local function add_results(f)
        if not gives_objects[f] then return end
        local i = 1
        while true do
            -- the arguments and the results
            local name, v = debug.getlocal(3, i)
            if not name then break end
            -- An argument already has marks, and may be deleted now. A new object can
            -- have the address of a deleted one, and so its marks.
            if is_game_object(v) and (f == df.new and i > 1 or
                                      not all_marks[object_id(v)]) then
                all_marks[object_id(v)] = {is_live = true, in_game = true}
            end
            i = i + 1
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

    local function check_call(event)
        -- `kill-lua force` stopped run_checked() before it gave this thread its own hook back
        if not check_thread then return debug.sethook(coroutine.running(), hook_fn, 'l') end
        if event == 'count' then
            -- "luadebugger stop" also ends an expression that never finishes
            if not is_connected() then error('the debug session ended', 0) end
            return
        end
        local info = debug.getinfo(2, 'fS')
        local f = info.func
        if event == 'return' then
            add_results(f)
            return
        end
        local _, object = debug.getlocal(2, 1)
        if is_game_object(object) or object == df.global then
            local _, key = debug.getlocal(2, 2)
            local mt = debug.getmetatable(object)
            if f == mt.__index then
                return check_index(object, key)
            elseif f == mt.__newindex then
                check_in_game(check_read(object, key), 'writing to it')
                local _, value = debug.getlocal(2, 3)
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
        if info.what ~= 'C' then return end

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
        if f == df.delete and is_game_object(object) then
            all_marks = {[object_id(object)] = {in_game = false, is_looked_up = true}}
            forget_readable_memory()
        end
    end

    function check_thread(co)
        -- commands that the expression runs on the main thread are not checked
        if co == main_thread or debug.gethook(co) == check_call then return end
        old_hooks[co] = table.pack(debug.gethook(co))
        debug.sethook(co, check_call, 'cr', 100000)
    end

    -- hooks are off in this coroutine while the script is paused in one
    local co = (saved.create or coroutine.create)(function()
        local ok, res = pcall(chunk)
        -- the error can be a game object, and its text is checked too
        if not ok then res = tostring_safe(res) end
        return ok, res
    end)
    check_thread(co)
    local finished, resumed, ok, res = pcall(coroutine.resume, co)
    check_thread = nil
    for thread, hook in pairs(old_hooks) do
        if type(hook[1]) == 'function' then
            debug.sethook(thread, table.unpack(hook, 1, 3))
        else
            restore_hook(thread)
        end
    end
    forget_readable_memory()    -- the expression may have made or deleted objects
    if not finished then return false, resumed end    -- `kill-lua force`
    if not resumed then return false, ok end
    if coroutine.status(co) ~= 'dead' then return false, 'cannot yield here' end
    return ok, res, is_game_object(res) and all_marks[object_id(res)] or nil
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
    local ok, res, marks = run_checked(chunk)
    if not ok then
        send_response(req, nil, false, res)
        return
    end
    local e = var_entry('result', res, marks)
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
        if type(t) == 'userdata' and not entry.in_game then
            error('it may be deleted, so writing to it can damage the game. ' ..
                  'If the game still has it, open it from df.global', 0)
        end
        local key = find_key({t = t, is_live = entry.is_live}, args.name)
        if type(t) == 'userdata' and type(parsed) == 'string' then
            parsed = dfhack.utf2df(parsed)
        end
        t[key] = parsed
        parsed = t[key]    -- a small field of a game object stores 4464 for 70000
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
    local e = var_entry(args.name, parsed,
                        type(entry.t) == 'userdata' and entry or nil)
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
    local ok, req = keep_trying(json.decode, data)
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
    check_thread = nil    -- `kill-lua force` may have stopped a typed expression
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

-- `kill-lua force` puts DFHack's hook on the main thread only, with a count of 1. Until
-- the main thread runs again, give that hook to the running scripts too, so that it can
-- stop them. Returns true while it does.
local function pass_kill_on()
    -- Lua shows a hook written in C++ as a string
    local hook, _, count = debug.gethook(main_thread)
    if type(hook) == 'function' or count ~= 1 then return false end
    for co in pairs(thread_ids) do
        -- a thread that has the hook keeps it: setting it again restarts its count
        if coroutine.status(co) ~= 'suspended' and type(debug.gethook(co)) ~= 'string' then
            restore_hook(co)
        end
    end
    if coroutine.running() == main_thread then restore_hook(main_thread) end
    return true
end

local function install_thread_hook(co)
    register_thread(co)
    if check_thread and co == main_thread then return end
    -- a kill waits until a typed expression ends, as the expression needs its own hook
    if check_thread or not pass_kill_on() then debug.sethook(co, hook_fn, 'l') end
    if check_thread then check_thread(co) end
end

local function drain_messages()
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
    -- a function is our hook or that of e.g. the profiler; anything else comes from kill-lua
    if active and type(debug.gethook(main_thread)) ~= 'function' and not pass_kill_on()
            and coroutine.running() == main_thread then
        for co in pairs(thread_ids) do    -- also a console that caught the error and runs on
            if type(debug.gethook(co)) ~= 'function' then install_thread_hook(co) end
        end
    end
end

------------------------------------------------------------------------
-- the debug loop: entered from the hook while stopped
------------------------------------------------------------------------
local function debug_loop(reason, co)
    stopped_co = co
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
    var_refs = {}    -- the game may free these objects once it runs again
end

------------------------------------------------------------------------
-- the hook
------------------------------------------------------------------------
local in_hook = false
local poll_counter = 0

local function hook_impl(event, line, info)
    in_hook = true    -- set in here, so that it is never left set if the stack is full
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

function hook_fn(event, line)
    if not active then
        restore_hook((coroutine.running()))     -- left over from an ended session
        return
    end
    if in_hook then return end
    -- the frame that triggered this event sits directly below this hook
    -- function (level 0 is the getinfo call itself, level 1 is hook_fn)
    local info = debug.getinfo(2, 'nSl')
    local ok, err = pcall(hook_impl, event, line, info)
    in_hook = false
    stopped_co = nil    -- a pause that ran out of stack did not clear it
    -- a script with endless recursion: its own next call fails with the same error
    if type(err) == 'string' and err:find('stack overflow') then return end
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
            install_thread_hook(coroutine.running())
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
    for co in pairs(thread_ids) do restore_hook(co) end
    unpatch_entry_points()
    pause_requested = false
    stepping = nil
    stopped_co = nil
    -- thread/frame/variable ids are session-scoped
    thread_ids = setmetatable({}, {__mode='k'})
    next_thread_id = 0
    active = false    -- last, so that a session whose end was stopped by kill-lua ends later
end

-- Called by the plugin's onupdate, see the top of this file. in_hook suppresses the line hook
-- for the duration: functions the debuggee itself calls (json decode/encode,
-- client callbacks) are ordinary Lua code and would otherwise trigger hook
-- events that recursively drain the mailbox and reorder message handling.
-- is_retry: kill-lua stopped the last call, so in_hook may be left over from it
function poll(is_retry)
    if in_hook and not is_retry then return end
    local ok, err = pcall(function()
        in_hook = true    -- set in here, so that kill-lua never leaves it set
        drain_messages()
        in_hook = false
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
