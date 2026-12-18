-- tests dfhack.hookVMethod

config.target = 'core'

local utils = require('utils')

local KEY = 'test-vmethod-hooks'

local hooked = {}
local function hook(cls, name, fn, key)
    table.insert(hooked, {cls, name, key or KEY})
    dfhack.hookVMethod(cls, name, key or KEY, fn)
end

local function unhook_all()
    for _,h in ipairs(hooked) do dfhack.hookVMethod(h[1], h[2], h[3], nil) end
    hooked = {}
end

-- runs fn(ref) with a new general_ref_unit_workerst (a general_ref_unit, which
-- is a general_ref) whose id is 5, and removes every handler fn set with hook()
local function with_ref(fn)
    local ref = df.general_ref_unit_workerst:new()
    dfhack.with_finalize(function()
        unhook_all()
        ref:delete()
    end, function()
        ref:setID(5)
        fn(ref)
    end)
end

-- general_ref_unit_workerst overrides most general_ref methods, and DF has no
-- general_ref vtable on Linux, so tests of inherited methods use items:
-- getMeleeSkill is defined in item, and item_actual, item_rockst and
-- item_barst inherit it unchanged
local function with_items(fn)
    local rock, bar = df.item_rockst:new(), df.item_barst:new()
    dfhack.with_finalize(function()
        unhook_all()
        rock:delete()
        bar:delete()
    end, function()
        fn(rock, bar)
    end)
end

function test.return_value()
    with_ref(function(ref)
        hook(df.general_ref_unit_workerst, 'getID', function(next, self)
            return next() + 100
        end)
        expect.eq(105, ref:getID())
        dfhack.hookVMethod(df.general_ref_unit_workerst, 'getID', KEY, nil)
        expect.eq(5, ref:getID())
    end)
end

function test.self_and_args()
    with_ref(function(ref)
        local seen_self, seen_arg
        hook(df.general_ref_unit_workerst, 'setID', function(next, self, id)
            seen_self, seen_arg = self, id
            next(id * 2)
        end)
        ref:setID(4)
        expect.eq(utils.addressof(ref), utils.addressof(seen_self))
        expect.true_(df.general_ref_unit_workerst:is_instance(seen_self))
        expect.eq(4, seen_arg)
        expect.eq(8, ref.unit_id)
    end)
end

function test.skip_original()
    with_ref(function(ref)
        hook(df.general_ref_unit_workerst, 'setID', function() end)
        ref:setID(9)
        expect.eq(5, ref.unit_id)
    end)
end

function test.pointer_args()
    with_ref(function(ref)
        hook(df.general_ref_unit_workerst, 'getLocation', function(next, self, x, y, z)
            next(x, y, z)
            x.value, z.value = 7, 9
        end)
        local x, y, z = df.new('int32_t'), df.new('int32_t'), df.new('int32_t')
        y.value = 3
        ref:getLocation(x, y, z)
        expect.eq(7, x.value)
        expect.eq(9, z.value)
        for _,v in ipairs{x, y, z} do v:delete() end

        hook(df.general_ref_unit_workerst, 'getDescription', function(next, self, str, flags)
            next(str, flags)
            str.value = str.value .. 'hooked'
        end)
        local str = df.new('string')
        ref:getDescription(str, 0)
        expect.str_find('hooked$', str.value)
        str:delete()
    end)
end

function test.base_class()
    with_items(function(rock, bar)
        local skill = rock:getMeleeSkill()
        hook(df.item, 'getMeleeSkill', function(next) return next() + 1 end)
        expect.eq(skill + 1, rock:getMeleeSkill())
        expect.eq(skill + 1, bar:getMeleeSkill())
    end)
end

-- each order of setting the classes' handlers patches the vtables differently
local orders = {
    {df.item, df.item_actual, df.item_rockst},
    {df.item_rockst, df.item_actual, df.item},
    {df.item_actual, df.item_rockst, df.item},
}
local adds = {[df.item]=1, [df.item_actual]=2, [df.item_rockst]=4}

function test.subclass_chains_to_base()
    for _,order in ipairs(orders) do
        with_items(function(rock)
            local skill = rock:getMeleeSkill()
            local calls = {}
            for _,cls in ipairs(order) do
                hook(cls, 'getMeleeSkill', function(next)
                    table.insert(calls, cls)
                    return next() + adds[cls]
                end)
            end
            expect.eq(skill + 7, rock:getMeleeSkill())
            expect.table_eq({df.item_rockst, df.item_actual, df.item}, calls)
            dfhack.hookVMethod(df.item_actual, 'getMeleeSkill', KEY, nil)
            expect.eq(skill + 5, rock:getMeleeSkill())
            dfhack.hookVMethod(df.item_rockst, 'getMeleeSkill', KEY, nil)
            expect.eq(skill + 1, rock:getMeleeSkill())
            dfhack.hookVMethod(df.item, 'getMeleeSkill', KEY, nil)
            expect.eq(skill, rock:getMeleeSkill())
        end)
    end
end

-- a handler may remove handlers, its own included, before it calls next
function test.remove_during_call()
    -- the vtable comes back once the call returns
    local vt, size = dfhack.internal.getVTable('general_ref_unit_workerst'), 4096
    local unhooked = df.new('uint8_t', size)
    with_ref(function(ref)
        dfhack.internal.memmove(unhooked, vt, size)
        hook(df.general_ref_unit_workerst, 'getID', function(next)
            dfhack.hookVMethod(df.general_ref_unit_workerst, 'getID', KEY, nil)
            return next() + 100
        end)
        expect.ne(0, dfhack.internal.memcmp(unhooked, vt, size), 'the window holds the hooked slot')
        expect.eq(105, ref:getID())
        expect.eq(0, dfhack.internal.memcmp(unhooked, vt, size), 'the link is removed')
        df.delete(unhooked)
        expect.eq(5, ref:getID())

        hook(df.general_ref_unit_workerst, 'getID', function()
            dfhack.hookVMethod(df.general_ref_unit_workerst, 'getID', KEY, nil)
            error('after removing itself')
        end)
        expect.eq(5, ref:getID(), 'the original runs after the error')
    end)
    with_items(function(rock)
        local skill = rock:getMeleeSkill()
        hook(df.item, 'getMeleeSkill', function(next) return next() + 1 end)
        hook(df.item_rockst, 'getMeleeSkill', function(next)
            dfhack.hookVMethod(df.item, 'getMeleeSkill', KEY, nil)
            return next() + 4
        end)
        expect.eq(skill + 4, rock:getMeleeSkill(), 'the removed base handler does not run')
        expect.eq(skill + 4, rock:getMeleeSkill())
    end)
end

-- a handler may also disable a C++ interpose that its chain leads to
function test.remove_cpp_interpose_during_call()
    local tweak = require('plugins.tweak')
    local was_enabled = tweak.tweak_get_status()['fast-heat']
    with_items(function(rock)
        dfhack.with_finalize(function()
            unhook_all()
            dfhack.run_command_silent('tweak', 'fast-heat', was_enabled and 'enable' or 'disable')
        end, function()
            dfhack.run_command_silent('tweak', 'fast-heat', 'disable')
            -- the original needs a world, so the base handler does not call it
            local base_calls = 0
            hook(df.item_actual, 'adjustTemperature', function()
                base_calls = base_calls + 1
                return true
            end)
            expect.true_(rock:adjustTemperature(10000, 1))
            expect.eq(1, base_calls, 'item_rockst inherits adjustTemperature')
            -- fast-heat interposes item_actual above the base handler
            dfhack.run_command_silent('tweak', 'fast-heat')
            expect.true_(tweak.tweak_get_status()['fast-heat'])
            hook(df.item_rockst, 'adjustTemperature', function(next, self, temp, mult)
                dfhack.run_command_silent('tweak', 'fast-heat', 'disable')
                return next(temp, mult)
            end)
            expect.true_(rock:adjustTemperature(10000, 1))
            expect.false_(tweak.tweak_get_status()['fast-heat'])
            expect.eq(2, base_calls)
        end)
    end)
end

-- a handler that removes itself stays in the chain until its call returns, so
-- its next() still follows the chain when a C++ interpose below goes away
function test.remove_self_then_cpp_interpose()
    local tweak = require('plugins.tweak')
    local was_enabled = tweak.tweak_get_status()['fast-heat']
    with_items(function(rock)
        dfhack.with_finalize(function()
            unhook_all()
            dfhack.run_command_silent('tweak', 'fast-heat', was_enabled and 'enable' or 'disable')
        end, function()
            dfhack.run_command_silent('tweak', 'fast-heat', 'disable')
            local base_calls = 0
            hook(df.item_actual, 'adjustTemperature', function()
                base_calls = base_calls + 1
                return true
            end)
            local rehook_calls = 0
            local function rock_handler(rehook)
                return function(next, self, temp, mult)
                    dfhack.hookVMethod(df.item_rockst, 'adjustTemperature', KEY, nil)
                    dfhack.run_command_silent('tweak', 'fast-heat', 'disable')
                    if rehook then
                        hook(df.item_rockst, 'adjustTemperature', function(n, s, t, m)
                            rehook_calls = rehook_calls + 1
                            return n(t, m)
                        end, KEY..'2')
                    end
                    return next(temp, mult)
                end
            end
            for _,rehook in ipairs{false, true} do
                dfhack.run_command_silent('tweak', 'fast-heat')
                expect.true_(tweak.tweak_get_status()['fast-heat'])
                hook(df.item_rockst, 'adjustTemperature', rock_handler(rehook))
                base_calls, rehook_calls = 0, 0
                expect.true_(rock:adjustTemperature(10000, 1))
                expect.false_(tweak.tweak_get_status()['fast-heat'])
                expect.eq(1, base_calls, rehook and 'rehooked' or 'removed')
                expect.true_(rock:adjustTemperature(10000, 1))
                expect.eq(2, base_calls)
                expect.eq(rehook and 1 or 0, rehook_calls, 'the handler added during the call stays')
                unhook_all()
                hook(df.item_actual, 'adjustTemperature', function()
                    base_calls = base_calls + 1
                    return true
                end)
            end
        end)
    end)
end

-- DF has no item_crafted vtable on Windows, so a handler for it cannot be set
-- there, and a chain from item_gobletst passes it to reach item
function test.unhookable_class_between()
    local goblet = df.item_gobletst:new()
    dfhack.with_finalize(function()
        unhook_all()
        goblet:delete()
    end, function()
        local skill = goblet:getMeleeSkill()
        hook(df.item, 'getMeleeSkill', function(next) return next() + 1 end)
        expect.eq(skill + 1, goblet:getMeleeSkill(), 'item_gobletst inherits getMeleeSkill')
        table.insert(hooked, {df.item_crafted, 'getMeleeSkill', KEY})
        pcall(dfhack.hookVMethod, df.item_crafted, 'getMeleeSkill', KEY, function(next) return next() end)
        hook(df.item_gobletst, 'getMeleeSkill', function(next)
            dfhack.hookVMethod(df.item_gobletst, 'getMeleeSkill', KEY, nil)
            dfhack.hookVMethod(df.item, 'getMeleeSkill', KEY, nil)
            return next() + 4
        end)
        expect.eq(skill + 4, goblet:getMeleeSkill())
        expect.eq(skill, goblet:getMeleeSkill())
    end)
end

-- DF's getItemDescription calls getType on the item, so a getType handler
-- can call getItemDescription again while the first call's next() runs
function test.same_object_call_during_next()
    local cage, str = df.item_cagest:new(), df.new('string')
    dfhack.with_finalize(function()
        unhook_all()
        str:delete()
        cage:delete()
    end, function()
        -- a cage has its own getItemDescription, which calls getType. A call on
        -- the cage from another method's handler during next() is not from the
        -- chain, so it reaches the cage's handler, not item's.
        local item_calls, desc_calls, armed = 0, 0, true
        hook(df.item, 'getItemDescription', function(next, self, ...)
            item_calls = item_calls + 1
            return next(...)
        end)
        hook(df.item_cagest, 'getItemDescription', function(next, self, ...)
            desc_calls = desc_calls + 1
            return next(...)
        end)
        hook(df.item_cagest, 'getType', function(next, self)
            if armed then
                armed = false
                local inner = df.new('string')
                self:getItemDescription(inner, 0)
                inner:delete()
            end
            return next()
        end)
        cage:getItemDescription(str, 0)
        expect.false_(armed, 'getItemDescription calls getType on the cage')
        expect.eq(2, desc_calls)
        expect.eq(0, item_calls)
    end)
end

function test.handlers_of_one_class()
    with_ref(function(ref)
        hook(df.general_ref_unit_workerst, 'getID', function(next) return next() * 2 end, 'double')
        hook(df.general_ref_unit_workerst, 'getID', function(next) return next() + 1 end, 'inc')
        expect.eq(11, ref:getID(), 'the handler set last runs first')
        hook(df.general_ref_unit_workerst, 'getID', nil, 'inc')
        expect.eq(10, ref:getID())
        hook(df.general_ref_unit_workerst, 'getID', nil, 'no such key')
        expect.eq(10, ref:getID())
    end)
end

function test.handler_errors()
    with_ref(function(ref)
        hook(df.general_ref_unit_workerst, 'getID', function() error('before next') end)
        expect.eq(5, ref:getID(), 'the original runs when the handler fails before next')
        expect.eq(5, ref:getID(), 'and again, without printing the error again')

        local calls = 0
        hook(df.general_ref_unit_workerst, 'getID', function(next) calls = calls + 1 return next() end, 'count')
        hook(df.general_ref_unit_workerst, 'getID', function(next) next() error('after next') end)
        expect.eq(5, ref:getID(), 'the result of next is kept when the handler fails after it')
        expect.eq(1, calls, 'next is not called twice')

        hook(df.general_ref_unit_workerst, 'getID', function() return 'not a number' end)
        expect.eq(5, ref:getID(), 'a return value of the wrong type is an error')
    end)
end

function test.next_misuse()
    with_ref(function(ref)
        local saved_next, err
        hook(df.general_ref_unit_workerst, 'getID', function(next)
            saved_next = next
            local ok
            ok, err = pcall(next, 1)
            return next()
        end)
        expect.eq(5, ref:getID())
        expect.str_find('argument count', err)
        expect.error_match('after the handler returned', function() saved_next() end)
    end)
end

function test.rejects()
    local fn = function(next) return next() end
    expect.error_match('has no method', function()
        dfhack.hookVMethod(df.general_ref, 'noSuchMethod', KEY, fn)
    end)
    expect.error_match('class type expected', function()
        dfhack.hookVMethod(df.coord, 'isValid', KEY, fn)
    end)
    -- removing a handler that was never set is not an error
    dfhack.hookVMethod(df.general_ref, 'getID', KEY, nil)
end
