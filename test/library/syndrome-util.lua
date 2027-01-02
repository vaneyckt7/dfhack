config.mode = 'fortress'
config.target = 'core'

local syndrome_util = require('syndrome-util')

local target_mode = df.creature_interaction_effect_target_mode

-- each target is {mode, key, tissue}
local function add_pain(syndrome, ...)
    local effect = df.creature_interaction_effect_painst:new()
    effect.prob = 100
    effect.start = 10
    effect['end'] = 60
    effect.dwf_stretch = 2
    for _, target in ipairs{...} do
        effect.target.mode:insert('#', target[1])
        for i, field in ipairs{'key', 'tissue'} do
            local str = df.new('string')
            str.value = target[i + 1]
            effect.target[field]:insert('#', str)
        end
    end
    syndrome.ce:insert('#', effect)
    return effect
end

-- calls fn(unit, syndrome, symptoms); add_effects(syndrome, unit) fills syndrome.ce
local function with_infected_citizen(add_effects, fn)
    local unit = dfhack.units.getCitizens(true)[1]
    local syndrome = df.syndrome:new()
    syndrome.id = -2
    dfhack.with_finalize(
        function()
            syndrome_util.eraseSyndromes(unit, syndrome.id)
            for _, effect in ipairs(syndrome.ce) do effect:delete() end
            syndrome:delete()
        end,
        function()
            add_effects(syndrome, unit)
            syndrome_util.infectWithSyndrome(unit, syndrome)
            fn(unit, syndrome, syndrome_util.findUnitSyndrome(unit, syndrome.id).symptoms)
        end)
end

-- lists {part, layer} in DF's order for every layer that fits
local function get_layers(unit, fits)
    local layers = {}
    local tissues = df.creature_raw.find(unit.race).tissue
    local parts = unit.body.body_plan.body_parts
    for bp = #parts - 1, 0, -1 do
        for tl = #parts[bp].layers - 1, 0, -1 do
            local layer = parts[bp].layers[tl]
            if fits(parts[bp], tissues[layer.tissue_id], layer) then table.insert(layers, {bp, tl}) end
        end
    end
    return layers
end

local function expect_targets(expected, symptom, name)
    local targets = {}
    for i, bp in ipairs(symptom.target_bp) do table.insert(targets, {bp, symptom.target_layer[i]}) end
    expect.table_eq(expected, targets, name)
end

function test.symptoms_have_full_quantity()
    with_infected_citizen(function(syndrome)
        local dizziness = df.creature_interaction_effect_dizzinessst:new()
        dizziness.prob = 100
        syndrome.ce:insert('#', dizziness)
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'})
    end, function(unit, _, symptoms)
        expect.eq(1000, symptoms[0].quantity)
        expect.eq(0, #symptoms[0].target_bp)

        local layers = get_layers(unit, function() return true end)
        expect.eq(0, symptoms[1].quantity)
        expect_targets(layers, symptoms[1])
        for field, value in pairs{target_quantity=1000, target_delay=0, target_ticks=0} do
            expect.eq(#layers, #symptoms[1][field], field)
            expect.eq(value, symptoms[1][field][0], field)
        end
    end)
end

function test.effect_with_failed_chance_is_disabled()
    with_infected_citizen(function(syndrome)
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).prob = 0
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'})
    end, function(_, _, symptoms)
        expect.true_(symptoms[0].flags.disabled)
        expect.eq(0, #symptoms[0].target_bp)
        expect.false_(symptoms[1].flags.disabled)
        -- DF sets this when the effect starts
        expect.false_(symptoms[1].flags.active)
    end)
end

-- nothing seeds math.random, so chance rolls made with it repeat after every game start
function test.chance_rolls_do_not_depend_on_math_random()
    local function roll_effects()
        math.randomseed(1)
        local rolls = ''
        with_infected_citizen(function(syndrome)
            for _ = 1, 64 do add_pain(syndrome).prob = 50 end
        end, function(_, _, symptoms)
            for _, symptom in ipairs(symptoms) do rolls = rolls .. (symptom.flags.disabled and '-' or '+') end
        end)
        return rolls
    end
    expect.ne(roll_effects(), roll_effects())
end

function test.targets_are_the_ones_df_picks()
    local token
    with_infected_citizen(function(syndrome, unit)
        token = unit.body.body_plan.body_parts[0].token
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).flags.LOCALIZED = true
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'GRASP', 'ALL'})
        add_pain(syndrome, {target_mode.BY_TOKEN, token, 'ALL'})
        add_pain(syndrome, {target_mode.BY_TYPE, 'GRASP', 'ALL'})
        add_pain(syndrome, {target_mode.BY_TYPE, 'GRASP', 'RESERVED_WHOLE_PART'})
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).flags.MUSCULAR_ONLY = true
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).flags.VASCULAR_ONLY = true
        -- the last target that hits something on a part wins
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'SKIN'}, {target_mode.BY_TYPE, 'GRASP', 'MUSCLE'})
        add_pain(syndrome, {target_mode.BY_TYPE, 'GRASP', 'RESERVED_WHOLE_PART'}, {target_mode.BY_TYPE, 'GRASP', 'SKIN'})
        add_pain(syndrome, {target_mode.BY_TYPE, 'GRASP', 'RESERVED_WHOLE_PART'})
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'})
    end, function(unit, _, symptoms)
        local function is_grasp(part) return part.flags.GRASP end
        local grasps = {}
        local parts = unit.body.body_plan.body_parts
        for bp = #parts - 1, 0, -1 do
            if is_grasp(parts[bp]) then table.insert(grasps, {bp, -1}) end
        end
        expect.gt(#grasps, 0)

        expect_targets({}, symptoms[0], 'localized')
        expect_targets({}, symptoms[1], 'a type, not a category')
        expect_targets(get_layers(unit, function(part) return part.token == token end), symptoms[2], 'token')
        expect_targets(get_layers(unit, is_grasp), symptoms[3], 'type')
        expect_targets(grasps, symptoms[4], 'whole part')
        expect_targets(get_layers(unit, function(_, tissue) return tissue.flags.MUSCULAR end), symptoms[5], 'muscular')
        expect_targets(get_layers(unit, function(_, _, layer) return layer.vascular ~= 0 end), symptoms[6], 'vascular')
        expect_targets(get_layers(unit, function(part, tissue)
            return tissue.id == (is_grasp(part) and 'MUSCLE' or 'SKIN')
        end), symptoms[7], 'two tissues')
        expect_targets(get_layers(unit, function(part, tissue)
            return is_grasp(part) and tissue.id == 'SKIN'
        end), symptoms[8], 'whole part, then tissue')
        expect_targets(grasps, symptoms[9], 'same targets as an earlier effect')
        expect_targets(get_layers(unit, function() return true end), symptoms[10], 'everything')
    end)
end

function test.reset_policies_restart_effects()
    with_infected_citizen(function(syndrome)
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'})
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).prob = 0
        add_pain(syndrome, {target_mode.BY_CATEGORY, 'ALL', 'ALL'}).start = 0
    end, function(unit, syndrome, symptoms)
        -- like DF does when an effect has ended
        symptoms[0].flags.disabled = true
        symptoms[0].flags.active = true
        symptoms[0].ticks = 20
        symptoms[0].target_ticks[0] = 30
        -- one full run is (60 - 10) * 2 ticks
        syndrome_util.infectWithSyndrome(unit, syndrome, syndrome_util.ResetPolicy.AddDuration)
        expect.eq(-80, symptoms[0].ticks)
        expect.eq(-70, symptoms[0].target_ticks[0])
        expect.false_(symptoms[0].flags.disabled)
        expect.true_(symptoms[1].flags.disabled, 'failed chance')

        symptoms[0].flags.disabled = true
        symptoms[2].flags.active = true
        syndrome_util.infectWithSyndrome(unit, syndrome, syndrome_util.ResetPolicy.ResetDuration)
        expect.eq(0, symptoms[0].ticks)
        expect.eq(0, symptoms[0].target_ticks[0])
        expect.false_(symptoms[0].flags.disabled)
        expect.false_(symptoms[0].flags.active)
        expect.true_(symptoms[2].flags.active, 'no start to wait for')
        expect.true_(symptoms[1].flags.disabled, 'failed chance')
    end)
end
