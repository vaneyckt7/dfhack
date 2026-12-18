-- tests dfhack.hookVMethod

config.target = 'core'

local utils = require('utils')

local KEY = 'test-vmethod-hooks'

-- runs fn(ref) with a new general_ref_unit_workerst (a general_ref_unit, which
-- is a general_ref) whose id is 5, and removes every handler fn set with hook()
local hooked = {}
local function hook(cls, name, fn, key)
    table.insert(hooked, {cls, name, key or KEY})
    dfhack.hookVMethod(cls, name, key or KEY, fn)
end

local function with_ref(fn)
    local ref = df.general_ref_unit_workerst:new()
    dfhack.with_finalize(function()
        for _,h in ipairs(hooked) do dfhack.hookVMethod(h[1], h[2], h[3], nil) end
        hooked = {}
        ref:delete()
    end, function()
        ref:setID(5)
        fn(ref)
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
    with_ref(function(ref)
        hook(df.general_ref, 'getID', function(next) return next() + 10 end)
        expect.eq(15, ref:getID())
        local item_ref = df.general_ref_item:new()
        dfhack.with_temp_object(item_ref, function()
            item_ref.item_id = 3
            expect.eq(13, item_ref:getID())
        end)
    end)
end

-- each order of setting the classes' handlers patches the vtables differently
local orders = {
    {df.general_ref, df.general_ref_unit, df.general_ref_unit_workerst},
    {df.general_ref_unit_workerst, df.general_ref_unit, df.general_ref},
    {df.general_ref_unit, df.general_ref_unit_workerst, df.general_ref},
}
local adds = {[df.general_ref]=10, [df.general_ref_unit]=1000, [df.general_ref_unit_workerst]=100}

function test.subclass_chains_to_base()
    for _,order in ipairs(orders) do
        with_ref(function(ref)
            local calls = {}
            for _,cls in ipairs(order) do
                hook(cls, 'getID', function(next)
                    table.insert(calls, cls)
                    return next() + adds[cls]
                end)
            end
            expect.eq(1115, ref:getID())
            expect.table_eq({df.general_ref_unit_workerst, df.general_ref_unit, df.general_ref}, calls)
            dfhack.hookVMethod(df.general_ref_unit, 'getID', KEY, nil)
            expect.eq(115, ref:getID())
            dfhack.hookVMethod(df.general_ref_unit_workerst, 'getID', KEY, nil)
            expect.eq(15, ref:getID())
            dfhack.hookVMethod(df.general_ref, 'getID', KEY, nil)
            expect.eq(5, ref:getID())
        end)
    end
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

        local calls = 0
        hook(df.general_ref, 'getID', function(next) calls = calls + 1 return next() end)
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
