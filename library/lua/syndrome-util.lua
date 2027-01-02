--lua/syndrome-util.lua
--author expwnent
--some utilities for adding syndromes to units

local _ENV = mkmodule("syndrome-util")
local utils = require("utils")
--math.random gives the same numbers after every game start
local rng = dfhack.random.new()

function findUnitSyndrome(unit,syn_id)
 for index,syndrome in ipairs(unit.syndromes.active) do
  if syndrome['type'] == syn_id then
   return syndrome
  end
 end
 return nil
end

--usage: syndromeUtil.ResetPolicy.DoNothing, syndromeUtil.ResetPolicy.ResetDuration, etc
ResetPolicy = ResetPolicy or utils.invert({
 "DoNothing",
 "ResetDuration",
 "AddDuration",
 "NewInstance"
})

function eraseSyndromeData(unit,syndromeId,oldestFirst)
 for i = (oldestFirst and 0) or #unit.body.wounds-1,(oldestFirst and #unit.body.wounds-1) or 0,(oldestFirst and 1) or -1 do
  if unit.body.wounds[i].syndrome_id == syndromeId then
   unit.body.wounds:erase(i)
   break
  end
 end
end

function eraseSyndrome(unit,syndromeId,oldestFirst)
 local i1
 local iN
 local d
 if oldestFirst then
  i1 = 0
  iN = #unit.syndromes.active-1
  d = 1
 else
  i1 = #unit.syndromes.active-1
  iN = 0
  d = -1
 end
 local syndromes = unit.syndromes.active
 for i=i1,iN,d do
  if syndromes[i]['type'] == syndromeId then
   eraseSyndromeData(unit,syndromeId,oldestFirst)
   syndromes:erase(i)
   return true
  end
 end
 return false
end

local function eraseSyndromeClassHelper(unit,synclass)
 for i,unitSyndrome in ipairs(unit.syndromes.active) do
  local syndrome = df.syndrome.find(unitSyndrome.type)
  for _,class in ipairs(syndrome.syn_class) do
   if class.value == synclass then
    eraseSyndromeData(unit,syndrome.id)
    unit.syndromes.active:erase(i)
    return true
   end
  end
 end
 return false
end

function eraseSyndromeClass(unit,synclass)
 local count=0
 while eraseSyndromeClassHelper(unit,synclass) do
  count = count+1
 end
 return count
end

function eraseSyndromes(unit,syndromeId)
 local count=0
 while eraseSyndrome(unit,syndromeId,true) do
  count = count+1
 end
 return count
end

--the quantity DF gives a symptom for a full dose of venom; most interactions in the vanilla raws ask for the same
local FULL_QUANTITY = 1000

local target_mode = df.creature_interaction_effect_target_mode

local function partMatches(part,mode,key)
 if mode == target_mode.BY_TYPE then
  return df.body_part_raw_flags[key] and part.flags[key]
 elseif mode == target_mode.BY_TOKEN then
  return part.token == key
 end
 return key == "ALL" or part.category == key
end

--fills the same lists in the same order as DF; symptomByTargets holds the symptoms that this infection already filled
local function addTargets(unit,effect,symptom,symptomByTargets)
 --a localized effect only hits the parts that touched the contagion, and there are none here
 if effect.flags.LOCALIZED then return end
 local target_bp,target_layer,target_quantity = symptom.target_bp,symptom.target_layer,symptom.target_quantity
 --looking up insert is slow, and some syndromes have thousands of targets
 local insertBp,insertLayer,insertQuantity = target_bp.insert,target_layer.insert,target_quantity.insert
 local function add(bp,tl)
  insertBp(target_bp,"#",bp)
  insertLayer(target_layer,"#",tl)
  insertQuantity(target_quantity,"#",FULL_QUANTITY)
 end
 local raceTissues = df.creature_raw.find(unit.race).tissue
 local vascularOnly,muscularOnly = effect.flags.VASCULAR_ONLY,effect.flags.MUSCULAR_ONLY
 --returns whether the part has a layer that the effect can hit
 local function addLayers(bp,part,wanted)
  local added = false
  local layers = part.layers
  for tl = #layers-1,0,-1 do
   if (wanted == "ALL" or wanted == raceTissues[layers[tl].tissue_id].id) and
     (not vascularOnly or layers[tl].vascular ~= 0) and
     (not muscularOnly or raceTissues[layers[tl].tissue_id].flags.MUSCULAR)
   then
    add(bp,tl)
    added = true
   end
  end
  return added
 end
 local modes,keys,tissues = effect:getTargetModes(),effect:getTargetKeys(),effect:getTargetTissues()
 --read the targets from the game once, last one first
 local targets = {}
 local targetsKey = ("%s:%s"):format(vascularOnly,muscularOnly)
 for i = #modes-1,0,-1 do
  table.insert(targets,{mode=modes[i],key=keys[i].value,tissue=tissues[i].value})
  targetsKey = ("%s:%d:%s:%s"):format(targetsKey,modes[i],keys[i].value,tissues[i].value)
 end
 --healing syndromes often have many effects with the same targets
 local filled = symptomByTargets[targetsKey]
 if filled then
  for _,list in ipairs{"target_bp","target_layer","target_quantity","target_delay","target_ticks"} do
   df.assign(symptom[list],filled[list])
  end
  return
 end
 symptomByTargets[targetsKey] = symptom
 local parts = unit.body.body_plan.body_parts
 for bp = #parts-1,0,-1 do
  local part = parts[bp]
  --only the last target that hits something on this part counts
  for _,target in ipairs(targets) do
   if partMatches(part,target.mode,target.key) then
    if target.tissue == "RESERVED_WHOLE_PART" then
     add(bp,-1)
     break
    elseif addLayers(bp,part,target.tissue) then
     break
    end
   end
  end
 end
 --resize fills these with 0
 symptom.target_delay:resize(#target_bp)
 symptom.target_ticks:resize(#target_bp)
end

--DF disables a symptom when it ends, but also when its chance roll failed: that one has no quantity and no targets
local function enableEndedSymptom(symptom)
 if symptom.quantity > 0 or #symptom.target_bp > 0 then symptom.flags.disabled = false end
end

--target is a df.unit, syndrome is a df.syndrome, resetPolicy is one of syndromeUtil.ResetPolicy
--if the target has an instance of the syndrome already, the reset policy takes effect
--returns true if the unit did not have the syndrome before calling and false otherwise
function infectWithSyndrome(target,syndrome,resetPolicy)
 local oldSyndrome = findUnitSyndrome(target,syndrome.id)
 if oldSyndrome == nil or resetPolicy == nil or resetPolicy == ResetPolicy.NewInstance then
  local unitSyndrome = df.unit_syndrome:new()
  unitSyndrome.type = syndrome.id
  unitSyndrome.year = df.global.cur_year
  unitSyndrome.year_time = df.global.cur_year_tick
  unitSyndrome.ticks = 0
  unitSyndrome.wound_id = -1
  local symptomByTargets = {}
  for k,v in ipairs(syndrome.ce) do
   local symptom = df.active_creature_interaction_effectst:new()
   if rng:random(100) >= v.prob then
    symptom.flags.disabled = true
   elseif v:isUntargeted() then
    symptom.quantity = FULL_QUANTITY
   else
    addTargets(target,v,symptom,symptomByTargets)
   end
   symptom.delay = 0
   symptom.ticks = 0
   unitSyndrome.symptoms:insert("#",symptom)
  end
  target.syndromes.active:insert("#",unitSyndrome)
 elseif resetPolicy == ResetPolicy.DoNothing then
 elseif resetPolicy == ResetPolicy.ResetDuration then
  for k,symptom in ipairs(oldSyndrome.symptoms) do
   enableEndedSymptom(symptom)
   --an effect with a START waits again; DF sets this when it starts
   if syndrome.ce[k].start > 0 then symptom.flags.active = false end
   symptom.ticks = 0
   for i in ipairs(symptom.target_ticks) do symptom.target_ticks[i] = 0 end
  end
  oldSyndrome.ticks = 0
 elseif resetPolicy == ResetPolicy.AddDuration then
  for k,symptom in ipairs(oldSyndrome.symptoms) do
   local effect = syndrome.ce[k]
   --really it's effect.end, but lua doesn't like that because keywords
   if effect["end"] ~= -1 then
    enableEndedSymptom(symptom)
    --DF only stretches effects in fortress mode
    local stretch = df.global.gamemode == df.game_mode.DWARF and effect.dwf_stretch or 1
    local duration = (effect["end"] - effect.start) * stretch
    symptom.ticks = symptom.ticks - duration
    for i,ticks in ipairs(symptom.target_ticks) do symptom.target_ticks[i] = ticks - duration end
   end
  end
 else qerror("Bad reset policy: " .. resetPolicy)
 end
 return (oldSyndrome == nil)
end

function isValidTarget(unit,syndrome)
 --mostly copied from itemsyndrome, which is based on autoSyndrome
 if
      #syndrome.syn_affected_class==0
  and #syndrome.syn_affected_creature==0
  and #syndrome.syn_affected_caste==0
  and #syndrome.syn_immune_class==0
  and #syndrome.syn_immune_creature==0
  and #syndrome.syn_immune_caste==0
 then
  return true
 end
 local affected = false
 local unitRaws = df.creature_raw.find(unit.race)
 local casteRaws = unitRaws.caste[unit.caste]
 local unitRaceName = unitRaws.creature_id
 local unitCasteName = casteRaws.caste_id
 local unitClasses = casteRaws.creature_class
 for _,unitClass in ipairs(unitClasses) do
  for _,syndromeClass in ipairs(syndrome.syn_affected_class) do
   if unitClass.value==syndromeClass.value then
    affected = true
   end
  end
 end
 for caste,creature in ipairs(syndrome.syn_affected_creature) do
  local affectedCreature = creature.value
  local affectedCaste = syndrome.syn_affected_caste[caste].value
  if affectedCreature == unitRaceName and (affectedCaste == unitCasteName or affectedCaste == "ALL") then
   affected = true
  end
 end
 for _,unitClass in ipairs(unitClasses) do
  for _,syndromeClass in ipairs(syndrome.syn_immune_class) do
   if unitClass.value == syndromeClass.value then
    affected = false
   end
  end
 end
 for caste,creature in ipairs(syndrome.syn_immune_creature) do
  local immuneCreature = creature.value
  local immuneCaste = syndrome.syn_immune_caste[caste].value
  if immuneCreature == unitRaceName and (immuneCaste == unitCasteName or immuneCaste == "ALL") then
   affected = false
  end
 end
 return affected
end

function infectWithSyndromeIfValidTarget(target,syndrome,resetPolicy)
 if isValidTarget(target,syndrome) then
  infectWithSyndrome(target,syndrome,resetPolicy)
  return true
 else
  return false
 end
end

return _ENV
