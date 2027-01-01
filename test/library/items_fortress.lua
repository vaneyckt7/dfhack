config.mode = 'fortress'
config.target = 'core'

local utils = require('utils')

-- NOTE: fixtures are discovered at runtime rather than pinned to specific
-- item ids, since item ids vary across generated saves (including the CI
-- dreamfort).

local _container, _children
local function find_item_with_children(min_children)
    if _container and #_children >= min_children then
        return _container, _children
    end
    local items = df.global.world.items.all
    for i = 0, #items - 1 do
        local it = items[i]
        local children = dfhack.items.getContainedItems(it)
        if #children >= min_children then
            _container, _children = it, children
            return it, children
        end
    end
end

local function find_non_container_item()
    local items = df.global.world.items.all
    for i = 0, #items - 1 do
        local it = items[i]
        if #dfhack.items.getContainedItems(it) == 0 then
            return it
        end
    end
end

local function find_largest_container()
    local best, best_children
    local items = df.global.world.items.all
    for i = 0, #items - 1 do
        local it = items[i]
        local children = dfhack.items.getContainedItems(it)
        if not best_children or #children > #best_children then
            best, best_children = it, children
        end
    end
    return best, best_children
end

function test.getContainedItems_empty()
    local item = find_non_container_item()
    expect.ne(item, nil, 'no non-container item found')
    if not item then return end
    expect.table_eq(dfhack.items.getContainedItems(item), {})
end

function test.getContainedItems_baseline()
    local container, children = find_item_with_children(2)
    expect.ne(container, nil, 'no container with >=2 children found')
    if not container then return end
    -- result is stable across calls
    expect.eq(#dfhack.items.getContainedItems(container), #children)
    for i, child in ipairs(children) do
        expect.eq(type(child), 'userdata', ('child %d'):format(i))
        -- every child resolves to a concrete item subclass
        expect.ne(child._type, df.item, ('child %d'):format(i))
        expect.eq(type(child.id), 'number', ('child %d'):format(i))
    end
end

function test.getContainedItems_large()
    local container, children = find_largest_container()
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    expect.gt(#children, 0)
    expect.eq(#dfhack.items.getContainedItems(container), #children)
end

-- Returned element refs are canonical: identical across calls and equal to
-- df.item.find() lookups.
function test.getContainedItems_ref_identity()
    local container, a = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    local b = dfhack.items.getContainedItems(container)
    expect.eq(#a, #b)
    for i = 1, #a do
        expect.true_(rawequal(a[i], b[i]), ('child %d'):format(i))
        expect.true_(rawequal(a[i], df.item.find(a[i].id)), ('child %d'):format(i))
    end
end

function test.getOuterContainerRef()
    local container, children = find_item_with_children(1)
    expect.ne(container, nil, 'no container found')
    if not container then return end
    -- the container may itself be held by a unit or another item
    local outer = dfhack.items.getOuterContainerRef(container)
    local ref = dfhack.items.getOuterContainerRef(children[1])
    expect.eq('number', type(ref.type))
    expect.eq(outer.type, ref.type)
    expect.eq(outer.object, ref.object)
    -- an item that nothing holds is its own outer container
    local items = df.global.world.items.all
    for i = 0, #items - 1 do
        if not items[i].flags.in_inventory and not items[i].flags.removed then
            expect.eq(df.specific_ref_type.ITEM_GENERAL, dfhack.items.getOuterContainerRef(items[i]).type)
            return
        end
    end
    expect.fail('no loose item found')
end

-- getGeneralRef returns the child-side contained_in_item ref pointing back
-- at the container.
function test.getGeneralRef()
    local container, children = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    local r = dfhack.items.getGeneralRef(children[1],
                                         df.general_ref_type.CONTAINED_IN_ITEM)
    expect.eq(r._type, df.general_ref_contained_in_itemst)
    expect.eq(r.item_id, container.id)
end

function test.getGeneralRef_identity()
    local container, children = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    local a = dfhack.items.getGeneralRef(children[1],
                                         df.general_ref_type.CONTAINED_IN_ITEM)
    local b = dfhack.items.getGeneralRef(children[1],
                                         df.general_ref_type.CONTAINED_IN_ITEM)
    expect.true_(rawequal(a, b))
end

-- The container's own general_refs carry the contains_item direction, one
-- per contained child.
function test.general_refs_baseline()
    local container, children = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    local contains = {}
    for i = 0, #container.general_refs - 1 do
        local r = container.general_refs[i]
        if r._type == df.general_ref_contains_itemst then
            contains[r.item_id] = true
        end
    end
    for _, child in ipairs(children) do
        expect.true_(contains[child.id],
                     ('missing contains_item ref for child %d'):format(child.id))
    end
end

function test.general_refs_identity()
    local container = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    expect.true_(rawequal(container.general_refs[0], container.general_refs[0]))
end

-- The child-side ref and the container-side ref are different objects and
-- must NOT collapse into one canonical ref.
function test.different_refs_not_identical()
    local container, children = find_item_with_children(1)
    expect.ne(container, nil, 'no containers found')
    if not container then return end
    local child_ref = dfhack.items.getGeneralRef(
        children[1], df.general_ref_type.CONTAINED_IN_ITEM)
    local container_ref = container.general_refs[0]
    expect.false_(rawequal(child_ref, container_ref))
end

function test.item_find_bogus()
    expect.nil_(df.item.find(-1))
    expect.nil_(df.item.find(99999999))
end

local function find_worn_owned_pants(skip_unit)
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        for _, inv in ipairs(unit.inventory) do
            local item = inv.item
            if unit ~= skip_unit and item:getType() == df.item_type.PANTS and item:isClothing() and
                dfhack.items.getOwner(item) == unit
            then
                return unit, item, inv.body_part_id
            end
        end
    end
end

-- a unit that loses clothing it wears must check its clothing again at once, but only if there is a replacement to claim
function test.setOwner_ends_clothing_cooldown()
    local unit, item, body_part = find_worn_owned_pants()
    local other_unit, other_item, other_body_part = find_worn_owned_pants(unit)
    expect.ne(other_item, nil, 'no two units with worn, owned pants found')
    if not other_item then return end
    local units = {unit, other_unit}

    -- the game removes the trait when it runs out, so add one of our own in front
    local cooldowns = {}
    for i, u in ipairs(units) do
        u.status.misc_traits:insert(0, {new=true, id=df.misc_trait_type.ClaimClothingCooldown, value=5000})
        cooldowns[i] = u.status.misc_traits[0]
    end
    -- other free pants would also be replacements
    local forbidden = {}
    for _, pants in ipairs(df.global.world.items.other.PANTS) do
        if not pants.flags.forbid then
            pants.flags.forbid = true
            table.insert(forbidden, pants)
        end
    end
    local wear, other_profession = item:getWear(), other_unit.profession
    local other_squad_id, other_squad_position = other_unit.military.squad_id, other_unit.military.squad_position
    local squad, position = df.squad:new(), df.squad_position:new()
    squad.id = 2^31 - 1 -- the list is sorted by id
    squad.positions:insert('#', position)
    df.global.world.squads.all:insert('#', squad)
    local new_items = {}
    dfhack.with_finalize(function()
        item:setWear(wear)
        dfhack.items.setOwner(item, unit)
        dfhack.items.moveToInventory(other_item, other_unit, df.inv_item_role_type.Worn, other_body_part)
        dfhack.items.setOwner(other_item, other_unit)
        other_unit.profession = other_profession
        other_unit.military.squad_id, other_unit.military.squad_position = other_squad_id, other_squad_position
        df.global.world.squads.all:erase(#df.global.world.squads.all - 1)
        position:delete()
        squad:delete()
        for _, new_item in ipairs(new_items) do
            dfhack.items.remove(new_item)
        end
        for _, pants in ipairs(forbidden) do
            pants.flags.forbid = false
        end
        for i, u in ipairs(units) do
            cooldowns[i]:delete()
            u.status.misc_traits:erase(0)
        end
    end, function()
        for i = 1, 2 do
            new_items[i] = dfhack.items.createItem(unit, item:getType(), item:getSubtype(), item:getMaterial(), item:getMaterialIndex())[1]
        end
        local free_item, spare = table.unpack(new_items)
        free_item.flags.forbid = false
        local goblin = utils.linear_index(df.global.world.raws.creatures.all, 'GOBLIN', 'creature_id')
        free_item:setMakerRace(goblin) -- goblins are the same size as dwarves

        item:setWear(0)
        expect.true_(dfhack.items.setOwner(item, unit))
        expect.eq(5000, cooldowns[1].value, 'the owner did not change')
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.nil_(dfhack.items.getOwner(item))
        expect.eq(5000, cooldowns[1].value, 'a unit does not swap an intact garment')
        dfhack.items.setOwner(item, unit)

        spare:setWear(2)
        expect.true_(dfhack.items.moveToInventory(spare, unit, df.inv_item_role_type.Hauled))
        dfhack.items.setOwner(spare, unit)
        expect.true_(dfhack.items.setOwner(spare, nil))
        expect.eq(5000, cooldowns[1].value, 'a unit does not replace a garment that it only carries')

        item:setWear(2)
        expect.true_(dfhack.items.moveToInventory(spare, unit, df.inv_item_role_type.Worn, body_part))
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(5000, cooldowns[1].value, 'the unit wears a second garment of this kind that it put on later')
        dfhack.items.setOwner(item, unit)

        local pos = xyz2pos(dfhack.units.getPosition(unit))
        expect.true_(dfhack.items.moveToGround(spare, pos))
        dfhack.items.setOwner(other_item, nil)
        expect.true_(dfhack.items.moveToGround(other_item, pos))
        cooldowns[2].value = 0
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(5000, cooldowns[1].value, 'the other unit has no pants left and is about to claim the only free ones')

        dfhack.items.setOwner(item, unit)
        dfhack.items.setOwner(free_item, unit)
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(0, cooldowns[1].value, 'the unit changes into its own spare')
        dfhack.items.setOwner(free_item, nil)

        cooldowns[1].value = 5000
        cooldowns[2].value = 5000
        dfhack.items.setOwner(item, unit)
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(0, cooldowns[1].value)

        cooldowns[1].value = 5000
        cooldowns[2].value = 0
        other_unit.profession = df.profession.BABY
        dfhack.items.setOwner(item, unit)
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(0, cooldowns[1].value, 'babies do not claim clothing')

        cooldowns[1].value = 5000
        other_unit.profession = other_profession
        other_unit.military.squad_id, other_unit.military.squad_position = squad.id, 0
        position.equipment.assigned_items:insert('#', spare.id)
        expect.true_(dfhack.items.moveToInventory(spare, other_unit, df.inv_item_role_type.Worn, other_body_part))
        dfhack.items.setOwner(item, unit)
        expect.true_(dfhack.items.setOwner(item, nil))
        expect.eq(0, cooldowns[1].value, 'a soldier in uniform pants does not claim other ones')
    end)
end
