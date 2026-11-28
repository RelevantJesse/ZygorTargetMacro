local ADDON_NAME = ...

local MACRO_NAME = "ZGVTargeting"
local MACRO_ICON = "Ability_eyeoftheowl"
local MAX_MACRO_CHARS = 255

local _, _, _, INTERFACE_VERSION = GetBuildInfo()
local IS_FOREVER = (WOW_PROJECT_ID and WOW_PROJECT_CAMELOT and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT)
	or (INTERFACE_VERSION and INTERFACE_VERSION >= 16000 and INTERFACE_VERSION < 20000)
local IS_MIDNIGHT_PLUS = (INTERFACE_VERSION and INTERFACE_VERSION >= 120000)
local USE_BANG_TM = IS_FOREVER or IS_MIDNIGHT_PLUS

-- Spam-safe non-toggling raid marker helper for Classic flavors where SetRaidTarget is unprotected
function _G.ZTM_M(marker)
	if not marker or not UnitExists("target") then return end
	if GetRaidTargetIndex("target") ~= marker then
		SetRaidTarget("target", marker)
	end
end

-- Raid target icon indices (Skull = 8 is intentionally never used)
local MARKER_STAR     = 1
local MARKER_CIRCLE   = 2
local MARKER_TRIANGLE = 4
local MARKER_MOON     = 5
local MARKER_SQUARE   = 6
local MARKER_CROSS    = 7

local ENEMY_PRIMARY  = { MARKER_CROSS, MARKER_SQUARE, MARKER_MOON }
local NPC_PRIMARY    = { MARKER_CIRCLE, MARKER_STAR }
local ESCORT_POOL    = { MARKER_TRIANGLE, MARKER_CIRCLE, MARKER_STAR }
local MARKER_BACKUP  = MARKER_TRIANGLE

local MARKER_NAMES = {
	[1] = "Star",
	[2] = "Circle",
	[3] = "Diamond",
	[4] = "Triangle",
	[5] = "Moon",
	[6] = "Square",
	[7] = "Cross",
	[8] = "Skull",
}

local NPC_ACTIONS = {
	talk = true,
	talknpcs = true,
	clicknpc = true,
	vendor = true,
	trainer = true,
	stablemaster = true,
}

local ENEMY_ACTIONS = {
	kill = true,
	killboss = true,
}

local HEADER_BOUNDARY_ACTIONS = {
	talk = true,
	talknpcs = true,
	clicknpc = true,
	vendor = true,
	trainer = true,
	stablemaster = true,
	kill = true,
	killboss = true,
}

local pendingUpdate = false
local updateScheduled = false
local hookedZGV = false
local lastMacroBody = nil
local lastTargetSignature = nil
local lastTargets = {}
local rangeChecker = nil
local nameplateTicker = nil

local function PublicValue(v)
	if issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

local function GetRangeChecker()
	if rangeChecker == false then return nil end
	if rangeChecker then return rangeChecker end
	if LibStub then
		local lrc = LibStub("LibRangeCheck-3.0", true)
		if lrc and (lrc.GetRange or lrc.getRange) then
			rangeChecker = lrc
			return rangeChecker
		end
	end
	rangeChecker = false
	return nil
end

local function EstimateUnitDistance(unit)
	local lrc = GetRangeChecker()
	if lrc then
		local fn = lrc.GetRange or lrc.getRange
		local ok, minR, maxR = pcall(fn, lrc, unit)
		if ok then
			minR = PublicValue(minR)
			maxR = PublicValue(maxR)
			if type(maxR) == "number" then
				return maxR
			elseif type(minR) == "number" then
				return minR + 5
			end
		end
	end

	-- Secret-safe fallback using built-in interact distance checks
	if CheckInteractDistance then
		if PublicValue(CheckInteractDistance(unit, 3)) then return 8 end   -- Duel (~8y)
		if PublicValue(CheckInteractDistance(unit, 2)) then return 11 end  -- Trade (~11y)
		if PublicValue(CheckInteractDistance(unit, 4)) then return 28 end  -- Follow (~28y)
	end
	return 40
end

local function Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage("|cfff4bf2a[ZygorTargetMacro]|r " .. tostring(msg))
end

local function StripFormatting(text)
	if type(text) ~= "string" then return nil end
	-- Strip WoW color codes and Zygor inline color tags like {o}...{}
	text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	text = text:gsub("{[a-zA-Z]*}", "")
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return nil end
	return text
end

local function ResolveNPCName(id, fallback)
	local ZGV = _G.ZGV
	local numId = tonumber(id)
	local resolved = fallback
	if numId and ZGV and ZGV.Localizers and ZGV.Localizers.GetTranslatedNPC then
		local ok, name = pcall(ZGV.Localizers.GetTranslatedNPC, ZGV.Localizers, numId, fallback)
		if ok and type(name) == "string" and name ~= "" then
			resolved = name
		end
	end
	resolved = StripFormatting(resolved)
	if not resolved then return nil end
	-- Ignore Zygor's unresolved placeholder like "(npc 1234)"
	if resolved:match("^%(npc %d+%)$") then
		return StripFormatting(fallback)
	end
	return resolved
end

local function TextMentionsEscort(text)
	if type(text) ~= "string" then return false end
	local lower = text:lower()
	return lower:find("escort", 1, true) ~= nil
		or lower:find("follow and protect", 1, true) ~= nil
		or lower:find("safely to", 1, true) ~= nil
end

local function StepMentionsEscort(step)
	if not step or not step.goals then return false end
	for _, goal in ipairs(step.goals) do
		if TextMentionsEscort(goal.tooltip)
			or TextMentionsEscort(goal.text)
			or TextMentionsEscort(goal.info)
			or TextMentionsEscort(goal.infoL)
		then
			return true
		end
	end
	return false
end

local function GetStepQuestIDs(step)
	local qids = {}
	if not step or not step.goals then return qids end
	for _, goal in ipairs(step.goals) do
		if goal.questid then
			qids[goal.questid] = true
		end
	end
	return qids
end

local function ExtractTalkNPCsFromStep(step)
	local npcs = {}
	if not step or not step.goals then return npcs end
	for _, goal in ipairs(step.goals) do
		if goal.action == "talk" or goal.action == "clicknpc" then
			if goal.targets then
				for _, t in ipairs(goal.targets) do
					local name = ResolveNPCName(t[2], t[1])
					if name then
						table.insert(npcs, name)
					end
				end
			else
				local name = ResolveNPCName(goal.useid or goal.npcid, goal.usename or goal.npc)
				if name then
					table.insert(npcs, name)
				end
			end
		end
	end
	return npcs
end

-- If the active step is the escort-in-progress step (which often only has a quest
-- objective line like "Escort Prospector Remtravel |q 731/1" without a talk goal),
-- look back 1-2 steps for the escort NPC tied to the same quest or mentioned in text.
local function FindLookbackEscortNPCs(ZGV, currentStep)
	local found = {}
	if not ZGV or not ZGV.CurrentGuide or not ZGV.CurrentGuide.steps then return found end
	if not currentStep or not currentStep.num then return found end
	if not StepMentionsEscort(currentStep) then return found end

	local curQuests = GetStepQuestIDs(currentStep)
	local stepTextBlob = ""
	for _, goal in ipairs(currentStep.goals or {}) do
		if goal.tooltip then stepTextBlob = stepTextBlob .. " " .. goal.tooltip end
		if goal.text then stepTextBlob = stepTextBlob .. " " .. goal.text end
		if goal.info then stepTextBlob = stepTextBlob .. " " .. goal.info end
	end
	stepTextBlob = (StripFormatting(stepTextBlob) or ""):lower()

	for offset = 1, 2 do
		local prevStep = ZGV.CurrentGuide.steps[currentStep.num - offset]
		if prevStep then
			local prevQuests = GetStepQuestIDs(prevStep)
			local sharedQuest = false
			for qid in pairs(curQuests) do
				if prevQuests[qid] then
					sharedQuest = true
					break
				end
			end
			local prevHasEscort = StepMentionsEscort(prevStep)
			if sharedQuest or prevHasEscort then
				local prevNPCs = ExtractTalkNPCsFromStep(prevStep)
				for _, npcName in ipairs(prevNPCs) do
					if sharedQuest or stepTextBlob:find(npcName:lower(), 1, true) then
						table.insert(found, npcName)
					end
				end
				if #found > 0 then
					return found
				end
			end
		end
	end
	return found
end

-- For uncompletable helper lines (like `kill Mob A` right above `collect 8 Item |q X/1`,
-- or `talk NPC A` right above `turnin Quest A`), check whether all completable goals
-- grouped beneath that header on the same step are already complete.
local function IsHelperHeaderFinished(goals, startIndex)
	local header = goals[startIndex]
	if not header then return false end
	if header.IsCompleteable and header:IsCompleteable() then
		return false
	end

	local foundCompletable = false
	for i = startIndex + 1, #goals do
		local g = goals[i]
		local visible = (not g.IsVisible) or g:IsVisible()
		if visible then
			if HEADER_BOUNDARY_ACTIONS[g.action] then
				break
			end
			if g.IsCompleteable and g:IsCompleteable() then
				foundCompletable = true
				local done = g.IsComplete and g:IsComplete()
				if not done then
					return false
				end
			end
		end
	end

	return foundCompletable
end

local function CollectTargetsFromStep(step, isSticky, addTarget)
	if not step or not step.goals then return end

	local stepIsEscort = StepMentionsEscort(step)

	for idx, goal in ipairs(step.goals) do
		local visible = (not goal.IsVisible) or goal:IsVisible()
		local complete = goal.IsComplete and goal:IsComplete()
		if visible and not complete then
			local action = goal.action
			local goalIsEscort = stepIsEscort or TextMentionsEscort(goal.tooltip) or TextMentionsEscort(goal.text)

			if ENEMY_ACTIONS[action] then
				if not IsHelperHeaderFinished(step.goals, idx) then
					if goal.targets then
						for _, t in ipairs(goal.targets) do
							local name = ResolveNPCName(t[2], t[1])
							if name then
								addTarget(name, "enemy", isSticky)
							end
						end
					else
						local name = ResolveNPCName(goal.useid or goal.targetid, goal.usename or goal.target)
						if name then
							addTarget(name, "enemy", isSticky)
						end
					end
				end
			elseif NPC_ACTIONS[action] then
				if not IsHelperHeaderFinished(step.goals, idx) then
					local kind = goalIsEscort and "escort" or "npc"
					if goal.targets then
						for _, t in ipairs(goal.targets) do
							local name = ResolveNPCName(t[2], t[1])
							if name then
								addTarget(name, kind, isSticky)
							end
						end
					else
						local name = ResolveNPCName(goal.useid or goal.npcid, goal.usename or goal.npc)
						if name then
							addTarget(name, kind, isSticky)
						end
					end
				end
			end

			-- Also capture mobs from `from` goals (e.g. collect item |from MobA, MobB),
			-- skipping `avoid` goals where you do not want to target the mob.
			if goal.mobs and action ~= "avoid" then
				for _, mob in ipairs(goal.mobs) do
					local name = ResolveNPCName(mob.id, mob.name)
					if name then
						addTarget(name, "enemy", isSticky)
					end
				end
			end
		end
	end
end

local KIND_RANK = {
	escort = 3,
	enemy = 2,
	npc = 1,
}

local function CollectStepTargets()
	local ZGV = _G.ZGV
	if not ZGV or not ZGV.CurrentStep then
		return {}
	end

	local ordered = {}
	local byKey = {}

	local function addTarget(name, kind, isSticky)
		if not name or name == "" then return end
		local key = name:lower()
		local existing = byKey[key]
		if existing then
			-- Upgrade kind if needed (e.g. escort > enemy > npc) and clear sticky if on main step
			if KIND_RANK[kind] > KIND_RANK[existing.kind] then
				existing.kind = kind
			end
			if not isSticky then
				existing.sticky = false
			end
			return
		end
		local entry = {
			name = name,
			kind = kind,
			sticky = isSticky and true or false,
			order = #ordered + 1,
		}
		byKey[key] = entry
		table.insert(ordered, entry)
	end

	-- 1. Current step
	CollectTargetsFromStep(ZGV.CurrentStep, false, addTarget)

	-- 2. Lookback escort NPC if current step is an active escort step without a talk goal
	local hasEscortAlready = false
	for _, t in ipairs(ordered) do
		if t.kind == "escort" then
			hasEscortAlready = true
			break
		end
	end
	if not hasEscortAlready then
		local lookbackNPCs = FindLookbackEscortNPCs(ZGV, ZGV.CurrentStep)
		for _, npcName in ipairs(lookbackNPCs) do
			addTarget(npcName, "escort", false)
		end
	end

	-- 3. Incomplete sticky steps attached to the current step
	if ZGV.GetStickiesAt and ZGV.CurrentStep.num then
		local stickies = ZGV:GetStickiesAt(ZGV.CurrentStep.num)
		if stickies then
			for _, stickyStep in ipairs(stickies) do
				if not (stickyStep.IsComplete and stickyStep:IsComplete()) then
					CollectTargetsFromStep(stickyStep, true, addTarget)
				end
			end
		end
	end

	-- Priority sort:
	-- 1. Escort NPCs first (so Triangle is reserved and escort is top target priority)
	-- 2. Main-step targets before sticky-step targets
	-- 3. Original guide order within each tier
	table.sort(ordered, function(a, b)
		local aEscort = (a.kind == "escort")
		local bEscort = (b.kind == "escort")
		if aEscort ~= bEscort then
			return aEscort
		end
		if a.sticky ~= b.sticky then
			return not a.sticky
		end
		return a.order < b.order
	end)

	return ordered
end

-- Assign raid markers with Skull (8) completely skipped:
--   Escort NPCs : Triangle (4) -> Circle (2) -> Star (1)
--   Enemies     : Cross (7) -> Square (6) -> Moon (5) -> backup Triangle (4) -> cycle
--   Friendly NPC: Circle (2) -> Star (1) -> backup Triangle (4) -> cycle
local function AssignMarkers(targets)
	local used = {}
	local escortUsedTriangle = false
	local enemyPrimaryIdx = 0
	local npcPrimaryIdx = 0
	local escortIdx = 0

	-- Pass 1: Escorts first (claims Triangle priority), then primary pools for enemies/NPCs
	for _, t in ipairs(targets) do
		if t.kind == "escort" then
			local assigned
			for _, m in ipairs(ESCORT_POOL) do
				if not used[m] then
					assigned = m
					break
				end
			end
			if not assigned then
				escortIdx = escortIdx + 1
				assigned = ESCORT_POOL[((escortIdx - 1) % #ESCORT_POOL) + 1]
			end
			t.marker = assigned
			used[assigned] = true
			if assigned == MARKER_TRIANGLE then
				escortUsedTriangle = true
			end
		end
	end

	for _, t in ipairs(targets) do
		if not t.marker then
			if t.kind == "enemy" then
				enemyPrimaryIdx = enemyPrimaryIdx + 1
				if enemyPrimaryIdx <= #ENEMY_PRIMARY then
					local m = ENEMY_PRIMARY[enemyPrimaryIdx]
					t.marker = m
					used[m] = true
				end
			else
				npcPrimaryIdx = npcPrimaryIdx + 1
				if npcPrimaryIdx <= #NPC_PRIMARY then
					local m = NPC_PRIMARY[npcPrimaryIdx]
					t.marker = m
					used[m] = true
				end
			end
		end
	end

	-- Pass 2: Overflow targets claim Triangle (4) if unused, otherwise cycle cleanly (never Skull)
	local enemyOverflowIdx = 0
	local npcOverflowIdx = 0
	for _, t in ipairs(targets) do
		if not t.marker then
			if not used[MARKER_BACKUP] then
				t.marker = MARKER_BACKUP
				used[MARKER_BACKUP] = true
			elseif t.kind == "enemy" then
				enemyOverflowIdx = enemyOverflowIdx + 1
				local pool = escortUsedTriangle
					and ENEMY_PRIMARY
					or { MARKER_CROSS, MARKER_SQUARE, MARKER_MOON, MARKER_BACKUP }
				t.marker = pool[((enemyOverflowIdx - 1) % #pool) + 1]
			else
				npcOverflowIdx = npcOverflowIdx + 1
				local pool = escortUsedTriangle
					and NPC_PRIMARY
					or { MARKER_CIRCLE, MARKER_STAR, MARKER_BACKUP }
				t.marker = pool[((npcOverflowIdx - 1) % #pool) + 1]
			end
		end
	end

	return targets
end

-- Scan visible nameplates (out of combat) to find the closest alive, untagged
-- unit for each step target. Markers stay stable; macro ordering puts the best
-- nearby candidate last so it becomes your active target on press.
local function AnnotateAndPrioritizeByNameplates(targets)
	if #targets == 0 then return targets end
	if not (ZygorTargetMacroDB and ZygorTargetMacroDB.smartNameplates ~= false) then
		return targets
	end
	if not (C_NamePlate and C_NamePlate.GetNamePlates) then
		return targets
	end

	local byKey = {}
	for i, t in ipairs(targets) do
		t.baseOrder = i
		t.bestUnit = nil
		t.bestDist = nil
		t.onlyTapDenied = false
		byKey[t.name:lower()] = t
	end

	local seenAliveAny = {}
	local nameplates = C_NamePlate.GetNamePlates()
	if nameplates then
		for _, plate in ipairs(nameplates) do
			local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
			if unit and PublicValue(UnitExists(unit)) then
				local uname = PublicValue(UnitName(unit))
				local entry = uname and byKey[uname:lower()]
				if entry then
					local isDead = PublicValue(UnitIsDeadOrGhost(unit)) or PublicValue(UnitIsDead(unit))
					if not isDead then
						local isTapDenied = false
						if entry.kind == "enemy" and UnitIsTapDenied then
							isTapDenied = PublicValue(UnitIsTapDenied(unit)) and true or false
						end
						seenAliveAny[entry] = true
						if not isTapDenied then
							local dist = EstimateUnitDistance(unit)
							if not entry.bestDist or dist < entry.bestDist then
								entry.bestUnit = unit
								entry.bestDist = dist
							end
						end
					end
				end
			end
		end
	end

	for _, t in ipairs(targets) do
		if seenAliveAny[t] and not t.bestUnit then
			-- Every visible alive nameplate of this mob is tagged by someone else
			t.onlyTapDenied = true
		end
	end

	-- Reorder for macro targeting priority (markers already assigned so icons stay stable):
	--   0: Escort NPCs (always top priority)
	--   1: Visible alive + untagged targets, closest first
	--   2: Targets not currently on nameplates (out of range / behind camera)
	--   3: Targets whose visible alive nameplates are all tagged by other players
	table.sort(targets, function(a, b)
		local function tier(x)
			if x.kind == "escort" then return 0 end
			if x.bestUnit then return 1 end
			if x.onlyTapDenied then return 3 end
			return 2
		end
		local ta, tb = tier(a), tier(b)
		if ta ~= tb then
			return ta < tb
		end
		if ta == 1 and a.bestDist ~= b.bestDist then
			return a.bestDist < b.bestDist
		end
		return a.baseOrder < b.baseOrder
	end)

	return targets
end

local function FormatBlocks(selectedTargets, includeDeadClear, nameplateMode)
	-- Emit in reverse priority order so all in-range targets get marked with their
	-- distinct markers while the highest-priority (closest, alive, untagged) target
	-- ends up selected.
	-- nameplateMode: "all" | "top" | "none"
	local parts = {}
	for i = #selectedTargets, 1, -1 do
		local t = selectedTargets[i]
		local usePlate = t.bestUnit
			and (nameplateMode == "all" or (nameplateMode == "top" and i == 1))
		table.insert(parts, "/cleartarget")
		if usePlate then
			-- Out of combat, directly target the verified closest alive untagged nameplate.
			-- In combat (when EditMacro is locked), nocombat safely falls back to /targetexact.
			table.insert(parts, ("/target [@%s,nodead,nocombat]"):format(t.bestUnit))
			table.insert(parts, "/targetexact [noexists] " .. t.name)
		else
			table.insert(parts, "/targetexact " .. t.name)
		end
		if includeDeadClear and t.kind == "enemy" then
			table.insert(parts, "/cleartarget [dead]")
		end
		if USE_BANG_TM then
			table.insert(parts, "/tm !" .. t.marker)
		else
			table.insert(parts, "/run ZTM_M(" .. t.marker .. ")")
		end
	end
	table.insert(parts, "/targetlasttarget [noexists]")
	return table.concat(parts, "\n")
end

local function AppendFinalDeadClearIfFits(body)
	if (#body + 20) <= MAX_MACRO_CHARS then
		return body .. "\n/cleartarget [dead]"
	end
	return body
end

local function BuildMacroBody(targets)
	if #targets == 0 then
		return "// ZygorTargetMacro - no targets on current step", {}
	end

	local hasAnyPlate = false
	for _, t in ipairs(targets) do
		if t.bestUnit then
			hasAnyPlate = true
			break
		end
	end

	-- Try fitting ALL targets first, preferring nameplate precision + per-enemy dead clear
	local attempts = hasAnyPlate and {
		{ dead = true,  plate = "all"  },
		{ dead = true,  plate = "top"  },
		{ dead = false, plate = "all"  },
		{ dead = false, plate = "top"  },
		{ dead = true,  plate = "none" },
		{ dead = false, plate = "none" },
	} or {
		{ dead = true,  plate = "none" },
		{ dead = false, plate = "none" },
	}

	for _, cfg in ipairs(attempts) do
		local body = FormatBlocks(targets, cfg.dead, cfg.plate)
		if #body <= MAX_MACRO_CHARS then
			return AppendFinalDeadClearIfFits(body), targets
		end
	end

	-- Overflow: trim lowest-priority targets until strictly <= 255 chars
	local kept = {}
	local bestBody = nil
	local bestKept = {}

	local trimModes = hasAnyPlate and {
		{ dead = true,  plate = "top"  },
		{ dead = true,  plate = "none" },
		{ dead = false, plate = "top"  },
		{ dead = false, plate = "none" },
	} or {
		{ dead = true,  plate = "none" },
		{ dead = false, plate = "none" },
	}

	for _, cfg in ipairs(trimModes) do
		wipe(kept)
		for i = 1, #targets do
			table.insert(kept, targets[i])
			local candidate = FormatBlocks(kept, cfg.dead, cfg.plate)
			if #candidate <= MAX_MACRO_CHARS then
				if #kept > #bestKept or (not bestBody) then
					bestBody = candidate
					bestKept = {}
					for j = 1, #kept do bestKept[j] = kept[j] end
				end
			else
				table.remove(kept)
				break
			end
		end
	end

	if bestBody then
		return AppendFinalDeadClearIfFits(bestBody), bestKept
	end

	-- Extreme fallback (single ultra-long NPC name)
	local t = targets[1]
	local markLine = USE_BANG_TM and ("/tm !%d"):format(t.marker) or ("/run ZTM_M(%d)"):format(t.marker)
	local minimal = ("/targetexact %s\n%s"):format(t.name, markLine)
	return minimal:sub(1, MAX_MACRO_CHARS), { t }
end

local function EnsureMacroExists()
	if GetMacroIndexByName(MACRO_NAME) > 0 then
		return true, false
	end

	local maxGlobal = _G.MAX_ACCOUNT_MACROS or 120
	local maxChar = _G.MAX_CHARACTER_MACROS or 18
	local numGlobal, numChar = GetNumMacros()

	local perCharacter
	if numGlobal < maxGlobal then
		perCharacter = false
	elseif numChar < maxChar then
		perCharacter = true
	else
		Print("Cannot create macro '" .. MACRO_NAME .. "' - both General and Character macro slots are full. Free one slot and run /ztm refresh.")
		return false, false
	end

	CreateMacro(MACRO_NAME, MACRO_ICON, "// ZygorTargetMacro", perCharacter)
	return true, true
end

local function MarkerIcon(marker)
	return ("|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_%d:0|t"):format(marker)
end

local function FormatTargetSummary(targets)
	if #targets == 0 then
		return "none"
	end
	local items = {}
	for _, t in ipairs(targets) do
		local tag = (t.kind == "escort" and " [Escort]") or (t.kind == "npc" and " [NPC]") or ""
		table.insert(items, ("%s %s%s"):format(MarkerIcon(t.marker), t.name, tag))
	end
	return table.concat(items, ", ")
end

local function BuildTargetSignature(targets)
	local parts = {}
	for _, t in ipairs(targets) do
		table.insert(parts, t.name .. ":" .. tostring(t.marker))
	end
	table.sort(parts)
	return table.concat(parts, "|")
end

local function UpdateMacro(force)
	updateScheduled = false

	if not _G.ZGV then
		return
	end
	if InCombatLockdown() then
		pendingUpdate = true
		return
	end
	-- Avoid resetting the user's cursor while the Blizzard Macro Editor UI is open
	if not force and MacroFrame and MacroFrame:IsShown() then
		return
	end
	pendingUpdate = false

	local ok, created = EnsureMacroExists()
	if not ok then return end

	local targets = AssignMarkers(CollectStepTargets())
	local sig = BuildTargetSignature(targets)
	targets = AnnotateAndPrioritizeByNameplates(targets)

	local body, included = BuildMacroBody(targets)
	lastTargets = included

	if force or body ~= lastMacroBody then
		EditMacro(MACRO_NAME, MACRO_NAME, nil, body)
		lastMacroBody = body

		if sig ~= lastTargetSignature then
			lastTargetSignature = sig
			if ZygorTargetMacroDB and ZygorTargetMacroDB.notify and #included > 0 then
				Print("Updated: " .. FormatTargetSummary(included))
			end
		end
	end

	if created or (ZygorTargetMacroDB and not ZygorTargetMacroDB.announced) then
		if ZygorTargetMacroDB then
			ZygorTargetMacroDB.announced = true
		end
		Print("Macro |cffffffff" .. MACRO_NAME .. "|r is ready! Drag it from /macro to your action bar (or type |cffffffff/ztm pickup|r).")
	end
end

local function ScheduleUpdate(force, delay)
	if force then
		UpdateMacro(true)
		return
	end
	if updateScheduled then return end
	updateScheduled = true
	C_Timer.After(delay or 0.05, function()
		UpdateMacro(false)
	end)
end

local function HookZygor()
	if hookedZGV then return end
	local ZGV = _G.ZGV
	if not ZGV then return end

	hookedZGV = true

	local function OnZGVMessage(_, event)
		if event ~= "ZGV_STOPPED_SKIPPING" and ZGV.skipping then
			-- Fallback in case Zygor finishes skipping via guide switch without ZGV_STOPPED_SKIPPING
			ScheduleUpdate(false, 0.35)
			return
		end
		ScheduleUpdate(false, 0.05)
	end

	if ZGV.AddMessageHandler then
		ZGV:AddMessageHandler("ZGV_STEP_CHANGED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_STEP_FINALISED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_GOAL_COMPLETED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_GOAL_UNCOMPLETED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_GOAL_VISIBILITY_CHANGED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_STOPPED_SKIPPING", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_NPC_TRANSLATED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_GUIDE_LOADED", OnZGVMessage)
		ZGV:AddMessageHandler("ZGV_INITIAL_GUIDE_LOADED", OnZGVMessage)
	end

	if ZGV.FocusStep then
		hooksecurefunc(ZGV, "FocusStep", function()
			ScheduleUpdate(false, ZGV.skipping and 0.35 or 0.05)
		end)
	end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("QUEST_LOG_UPDATE")
frame:RegisterEvent("UNIT_QUEST_LOG_CHANGED")
frame:RegisterEvent("BAG_UPDATE_DELAYED")
frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
frame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")

local function StartNameplateTicker()
	if nameplateTicker then return end
	nameplateTicker = C_Timer.NewTicker(0.5, function()
		if InCombatLockdown() then return end
		if MacroFrame and MacroFrame:IsShown() then return end
		if not (ZygorTargetMacroDB and ZygorTargetMacroDB.smartNameplates ~= false) then return end
		if #lastTargets == 0 then return end
		UpdateMacro(false)
	end)
end

frame:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
		ZygorTargetMacroDB = ZygorTargetMacroDB or {}
		if ZygorTargetMacroDB.notify == nil then
			ZygorTargetMacroDB.notify = false
		end
		if ZygorTargetMacroDB.smartNameplates == nil then
			ZygorTargetMacroDB.smartNameplates = true
		end
		HookZygor()
	elseif event == "PLAYER_LOGIN" then
		HookZygor()
		StartNameplateTicker()
		-- Give Zygor a moment to finish loading the initial step
		C_Timer.After(1.0, function()
			ScheduleUpdate(true)
		end)
	elseif event == "PLAYER_ENTERING_WORLD" then
		HookZygor()
		StartNameplateTicker()
		C_Timer.After(0.5, function()
			ScheduleUpdate(false)
		end)
	elseif event == "PLAYER_REGEN_ENABLED" then
		if pendingUpdate or #lastTargets > 0 then
			ScheduleUpdate(false)
		end
	elseif event == "QUEST_LOG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
		-- Catch partial objective completions on both main steps and sticky steps
		ScheduleUpdate(false, 0.15)
	elseif event == "UNIT_QUEST_LOG_CHANGED" and arg1 == "player" then
		ScheduleUpdate(false, 0.15)
	elseif event == "NAME_PLATE_UNIT_ADDED" or event == "NAME_PLATE_UNIT_REMOVED" then
		if not InCombatLockdown() and #lastTargets > 0 and ZygorTargetMacroDB and ZygorTargetMacroDB.smartNameplates ~= false then
			ScheduleUpdate(false, 0.15)
		end
	end
end)

SLASH_ZYGORTARGETMACRO1 = "/ztm"
SLASH_ZYGORTARGETMACRO2 = "/zgvtarget"
SlashCmdList["ZYGORTARGETMACRO"] = function(msg)
	local cmd = (msg or ""):lower():match("^%s*(%S*)")
	if cmd == "refresh" or cmd == "update" then
		if InCombatLockdown() then
			pendingUpdate = true
			Print("In combat - macro will refresh as soon as combat ends.")
		else
			UpdateMacro(true)
			Print("Macro refreshed: " .. FormatTargetSummary(lastTargets))
		end
	elseif cmd == "pickup" or cmd == "grab" then
		if InCombatLockdown() then
			Print("Cannot pick up macro while in combat.")
			return
		end
		local ok = EnsureMacroExists()
		if ok then
			PickupMacro(MACRO_NAME)
			Print("Picked up |cffffffff" .. MACRO_NAME .. "|r - click an action bar slot to place it.")
		end
	elseif cmd == "debug" then
		local idx = GetMacroIndexByName(MACRO_NAME)
		if idx == 0 then
			Print("Macro '" .. MACRO_NAME .. "' does not exist yet. Run /ztm refresh.")
			return
		end
		local _, _, body = GetMacroInfo(idx)
		body = body or ""
		Print(("Macro '%s' (%d/%d chars):"):format(MACRO_NAME, #body, MAX_MACRO_CHARS))
		for line in body:gmatch("[^\n]+") do
			DEFAULT_CHAT_FRAME:AddMessage("  |cffcccccc" .. line .. "|r")
		end
	elseif cmd == "notify" then
		ZygorTargetMacroDB = ZygorTargetMacroDB or {}
		ZygorTargetMacroDB.notify = not ZygorTargetMacroDB.notify
		Print("Chat update notifications: " .. (ZygorTargetMacroDB.notify and "|cff00ff00ON|r" or "|cffff5555OFF|r"))
	elseif cmd == "smart" then
		ZygorTargetMacroDB = ZygorTargetMacroDB or {}
		ZygorTargetMacroDB.smartNameplates = not (ZygorTargetMacroDB.smartNameplates ~= false)
		Print("Smart nameplate priority (alive/closest/untagged): " .. (ZygorTargetMacroDB.smartNameplates and "|cff00ff00ON|r" or "|cffff5555OFF|r"))
		if not InCombatLockdown() then
			UpdateMacro(true)
		end
	elseif cmd == "help" then
		Print("Commands:")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm|r - Show current targets & markers")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm pickup|r - Grab ZGVTargeting macro onto your cursor")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm refresh|r - Force macro rebuild")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm debug|r - Show raw macro body & character count")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm notify|r - Toggle chat alerts when targets change")
		DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff/ztm smart|r - Toggle smart nameplate priority (alive/closest/untagged)")
	else
		if not _G.ZGV then
			Print("Zygor Guides Viewer was not detected. Make sure Zygor is installed and enabled.")
			return
		end
		Print("Active targets: " .. FormatTargetSummary(lastTargets))
		if #lastTargets > 0 then
			for _, t in ipairs(lastTargets) do
				local mName = MARKER_NAMES[t.marker] or tostring(t.marker)
				local plateInfo = ""
				if t.bestUnit then
					plateInfo = (", %s ~%dy"):format(t.bestUnit, t.bestDist or 40)
				elseif t.onlyTapDenied then
					plateInfo = ", tagged"
				end
				DEFAULT_CHAT_FRAME:AddMessage(("  %s %s (%s, %s%s%s)"):format(
					MarkerIcon(t.marker),
					t.name,
					mName,
					t.kind,
					t.sticky and ", sticky" or "",
					plateInfo
				))
			end
		end
	end
end
