local ADDON_NAME, ns = ...

local ADDON_TITLE = "What! Where? When?!"
local MAX_SAVED_KILLS = 500
local RETENTION_SECONDS = 30 * 24 * 60 * 60
local ROW_HEIGHT = 70

local UI_COLORS = {
	accent = { 0.96, 0.73, 0.30 },
	level = { 0.92, 0.73, 0.43 },
	muted = { 0.78, 0.69, 0.56 },
	rowOdd = { 0.14, 0.075, 0.032, 0.88 },
	rowEven = { 0.20, 0.115, 0.052, 0.94 },
	highlight = { 0.62, 0.16, 0.035, 0.24 },
	divider = { 0.56, 0.36, 0.12, 0.55 },
	panel = { 0.045, 0.025, 0.012, 0.96 },
	panelBorder = { 0.50, 0.31, 0.10, 0.82 },
}

local db
local mainFrame
local settingsFrame
local filterFrame
local scrollChild
local rows = {}
local selectedKill
local portraitModel
local portraitRequestSerial = 0
local portraitDisplayByNPC = {}
local namesByGUID = {}
local xpPatterns = {}
local minimapButton
local retentionTicker
local pendingPartyKills = {}
local recentXpMessages = {}
local ToggleSettings
local ToggleFilters
local IsElite
local IsRare

local function IsSecret(value)
	if type(issecretvalue) ~= "function" then
		return false
	end
	local ok, result = pcall(issecretvalue, value)
	return ok and result == true
end

local function CreateJournalPanel(parent)
	local panel = CreateFrame("Frame", nil, parent)
	local background = panel:CreateTexture(nil, "BACKGROUND")
	background:SetAllPoints()
	background:SetColorTexture(UI_COLORS.panel[1], UI_COLORS.panel[2], UI_COLORS.panel[3], UI_COLORS.panel[4])

	local top = panel:CreateTexture(nil, "BORDER")
	top:SetPoint("TOPLEFT")
	top:SetPoint("TOPRIGHT")
	top:SetHeight(1)
	top:SetColorTexture(UI_COLORS.panelBorder[1], UI_COLORS.panelBorder[2], UI_COLORS.panelBorder[3], UI_COLORS.panelBorder[4])
	local bottom = panel:CreateTexture(nil, "BORDER")
	bottom:SetPoint("BOTTOMLEFT")
	bottom:SetPoint("BOTTOMRIGHT")
	bottom:SetHeight(1)
	bottom:SetColorTexture(UI_COLORS.panelBorder[1], UI_COLORS.panelBorder[2], UI_COLORS.panelBorder[3], UI_COLORS.panelBorder[4])
	local left = panel:CreateTexture(nil, "BORDER")
	left:SetPoint("TOPLEFT")
	left:SetPoint("BOTTOMLEFT")
	left:SetWidth(1)
	left:SetColorTexture(UI_COLORS.panelBorder[1], UI_COLORS.panelBorder[2], UI_COLORS.panelBorder[3], UI_COLORS.panelBorder[4])
	local right = panel:CreateTexture(nil, "BORDER")
	right:SetPoint("TOPRIGHT")
	right:SetPoint("BOTTOMRIGHT")
	right:SetWidth(1)
	right:SetColorTexture(UI_COLORS.panelBorder[1], UI_COLORS.panelBorder[2], UI_COLORS.panelBorder[3], UI_COLORS.panelBorder[4])
	return panel
end

local function SafeCall(fn, ...)
	if type(fn) ~= "function" then
		return nil
	end
	local ok, a, b, c = pcall(fn, ...)
	if ok then
		return a, b, c
	end
	return nil
end

local function EscapePatternCharacter(character)
	if character == "^" or character == "$" or character == "(" or character == ")"
		or character == "." or character == "[" or character == "]" or character == "*"
		or character == "+" or character == "-" or character == "?" then
		return "%" .. character
	end
	return character
end

local function CompileMessageTemplate(template)
	-- Remove positional markers (for example, %1$s) before handling placeholders.
	template = template:gsub("%%(%d+)%$", "")

	local pattern = { "^" }
	local captures = {}
	local index = 1

	while index <= #template do
		local character = template:sub(index, index)
		if character == "%" and index < #template then
			local placeholder = template:sub(index + 1, index + 1)
			if placeholder == "s" then
				pattern[#pattern + 1] = "(.+)"
				captures[#captures + 1] = "string"
				index = index + 2
			elseif placeholder == "d" then
				pattern[#pattern + 1] = "([%d%., ]+)"
				captures[#captures + 1] = "number"
				index = index + 2
			elseif placeholder == "%" then
				pattern[#pattern + 1] = "%%"
				index = index + 2
			else
				pattern[#pattern + 1] = "%%"
				index = index + 1
			end
		else
			pattern[#pattern + 1] = EscapePatternCharacter(character)
			index = index + 1
		end
	end

	pattern[#pattern + 1] = "$"
	return table.concat(pattern), captures
end

local function BuildXPMessages()
	local keys = {}
	for key, value in pairs(_G) do
		if type(key) == "string" and key:match("^COMBATLOG_XPGAIN")
			and type(value) == "string" and value:find("%%s") then
			table.insert(keys, key)
		end
	end
	table.sort(keys)

	for _, key in ipairs(keys) do
		local pattern, captures = CompileMessageTemplate(_G[key])
		for _, kind in ipairs(captures) do
			if kind == "string" then
				table.insert(xpPatterns, { key = key, pattern = pattern, captures = captures })
				break
			end
		end
	end
end

local function ParseNPCName(message)
	if type(message) ~= "string" or IsSecret(message) then
		return nil
	end

	for _, item in ipairs(xpPatterns) do
		local values = { message:match(item.pattern) }
		if #values > 0 then
			for index, kind in ipairs(item.captures) do
				if kind == "string" and type(values[index]) == "string" then
					local name = values[index]:gsub("^%s+", ""):gsub("%s+$", "")
					if name ~= "" then
						return name
					end
				end
			end
		end
	end

	return nil
end

local function GetServerOffsetMinutes(timestamp)
	local hour, minute = SafeCall(GetGameTime)
	if type(hour) ~= "number" or type(minute) ~= "number" then
		return 0
	end

	local utc = date("!*t", timestamp)
	local realmMinutes = hour * 60 + minute
	local utcMinutes = utc.hour * 60 + utc.min
	return ((realmMinutes - utcMinutes + 720) % 1440) - 720
end

local function GetPositionSnapshot()
	local zone = SafeCall(GetRealZoneText) or SafeCall(GetZoneText) or "Unknown zone"
	if IsSecret(zone) or type(zone) ~= "string" or zone == "" then
		zone = "Unknown zone"
	end

	local mapID = C_Map and SafeCall(C_Map.GetBestMapForUnit, "player")
	if type(mapID) ~= "number" or IsSecret(mapID) then
		return { zone = zone }
	end

	local position = SafeCall(C_Map.GetPlayerMapPosition, mapID, "player")
	if not position or IsSecret(position) then
		return { zone = zone, mapID = mapID }
	end

	local ok, x, y = pcall(function()
		return position:GetXY()
	end)
	if not ok or type(x) ~= "number" or type(y) ~= "number" or IsSecret(x) or IsSecret(y) then
		return { zone = zone, mapID = mapID }
	end

	return {
		zone = zone,
		mapID = mapID,
		x = math.floor(x * 10000 + 0.5) / 100,
		y = math.floor(y * 10000 + 0.5) / 100,
	}
end

local function CaptureEntry(name, npcID, source, metadata)
	local timestamp = SafeCall(GetServerTime) or time()
	local entry = GetPositionSnapshot()
	local playerLevel = SafeCall(UnitLevel, "player")
	if type(playerLevel) == "number" and not IsSecret(playerLevel) and playerLevel >= 1 then
		entry.playerLevel = playerLevel
	end
	entry.name = name
	entry.npcID = npcID
	entry.source = source
	entry.timestamp = math.floor(timestamp)
	entry.serverOffsetMinutes = GetServerOffsetMinutes(entry.timestamp)
	local _, instanceType = SafeCall(IsInInstance)
	entry.instanceType = not IsSecret(instanceType) and type(instanceType) == "string" and instanceType or "unknown"
	if type(metadata) == "table" then
		if type(entry.npcID) ~= "number" and type(metadata.npcID) == "number" then
			entry.npcID = metadata.npcID
		end
		entry.level = metadata.level
		entry.classification = metadata.classification
		entry.isTrivial = metadata.isTrivial
	end
	if entry.npcID then
		entry.displayID = portraitDisplayByNPC[entry.npcID]
	end
	return entry
end

local function IsFallbackName(name)
	return type(name) == "string" and name:match("^NPC #") ~= nil
end

local function SameKill(left, right)
	local delta = math.abs((left.timestamp or 0) - (right.timestamp or 0))
	if delta > 2 or left.source == right.source then
		return false
	end

	if left.npcID and right.npcID and left.npcID == right.npcID then
		return true
	end
	if left.npcID and right.npcID and left.npcID ~= right.npcID then
		return false
	end
	if left.name == right.name then
		return true
	end
	return (IsFallbackName(left.name) or IsFallbackName(right.name)) and (not left.npcID or not right.npcID)
end

local function FormatServerTime(entry)
	local timestamp = entry.timestamp or 0
	local offset = entry.serverOffsetMinutes or 0
	return date("!%Y-%m-%d %H:%M:%S", timestamp + offset * 60)
end

local function FormatListTime(entry)
	local timestamp = entry.timestamp or 0
	local offset = entry.serverOffsetMinutes or 0
	return date("!%m-%d %H:%M", timestamp + offset * 60)
end

local function FormatLevels(entry)
	local npcLevel = type(entry.level) == "number" and tostring(entry.level) or "?"
	local playerLevel = type(entry.playerLevel) == "number" and tostring(entry.playerLevel) or "?"
	return string.format("NPC Lv. %s  •  You Lv. %s", npcLevel, playerLevel)
end

local function FormatCoordinates(entry)
	if type(entry.x) ~= "number" or type(entry.y) ~= "number" then
		return "Unavailable"
	end
	return string.format("%.2f, %.2f", entry.x, entry.y)
end

local function SetDetailPortrait(displayID)
	local icon = mainFrame and mainFrame.detailIcon
	if not icon then return false end
	if type(displayID) == "number" and displayID > 0
		and type(SetPortraitTextureFromCreatureDisplayID) == "function" then
		local ok = pcall(SetPortraitTextureFromCreatureDisplayID, icon, displayID)
		if ok then return true end
	end
	icon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
	return false
end

local function ShowKillPortrait(entry)
	portraitRequestSerial = portraitRequestSerial + 1
	local serial = portraitRequestSerial
	local icon = mainFrame and mainFrame.detailIcon
	if not icon then return end
	SetDetailPortrait(nil)

	local npcID = entry and tonumber(entry.npcID)
	if not npcID or npcID <= 0 then return end
	local displayID = tonumber(entry.displayID) or portraitDisplayByNPC[npcID]
	if displayID and SetDetailPortrait(displayID) then return end
	if type(CreateFrame) ~= "function" or type(SetPortraitTextureFromCreatureDisplayID) ~= "function" then return end

	if not portraitModel then
		local ok, model = pcall(CreateFrame, "PlayerModel", nil, UIParent)
		if not ok or not model then return end
		portraitModel = model
		model:SetSize(1, 1)
		model:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
		model:SetAlpha(0)
	end

	local model = portraitModel
	model:SetScript("OnUpdate", nil)
	model:SetScript("OnModelLoaded", nil)
	local previousDisplayID = SafeCall(model.GetDisplayInfo, model)
	if model.ClearModel then pcall(model.ClearModel, model) end
	local loaded = false
	local elapsed = 0
	model:SetScript("OnModelLoaded", function()
		if serial == portraitRequestSerial then loaded = true end
	end)
	model:Show()
	local started = pcall(model.SetCreature, model, npcID)
	if not started then
		model:SetScript("OnUpdate", nil)
		model:SetScript("OnModelLoaded", nil)
		model:Hide()
		return
	end
	model:SetScript("OnUpdate", function(self, delta)
		if serial ~= portraitRequestSerial or not mainFrame or not mainFrame:IsShown()
			or mainFrame.detailEntry ~= entry then
			self:SetScript("OnUpdate", nil)
			self:SetScript("OnModelLoaded", nil)
			self:Hide()
			return
		end

		elapsed = elapsed + delta
		local resolvedDisplayID = SafeCall(self.GetDisplayInfo, self)
		if type(resolvedDisplayID) == "number" and resolvedDisplayID > 0
			and (loaded or resolvedDisplayID ~= previousDisplayID) then
			self:SetScript("OnUpdate", nil)
			self:SetScript("OnModelLoaded", nil)
			self:Hide()
			portraitDisplayByNPC[npcID] = resolvedDisplayID
			entry.displayID = resolvedDisplayID
			if mainFrame.detailEntry == entry then
				SetDetailPortrait(resolvedDisplayID)
			end
		elseif elapsed >= 3 then
			self:SetScript("OnUpdate", nil)
			self:SetScript("OnModelLoaded", nil)
			self:Hide()
		end
	end)
end

local function UpdateKillDetails(entry)
	local fields = mainFrame and mainFrame.detailFields
	if not fields then return end
	mainFrame.detailEntry = entry
	ShowKillPortrait(entry)

	if not entry then
		fields.title:SetText("No kills match these filters")
		fields.levels:SetText("Use Filter to broaden the history.")
		fields.time:SetText("")
		fields.zone:SetText("")
		fields.coordinates:SetText("")
		fields.type:SetText("")
		fields.extras:SetText("")
		return
	end

	fields.title:SetText(entry.name or "Unknown NPC")
	fields.levels:SetText(FormatLevels(entry))
	fields.time:SetText(FormatServerTime(entry))
	fields.zone:SetText(entry.zone or "Unknown zone")
	fields.coordinates:SetText(FormatCoordinates(entry))

	local classificationNames = {
		rareelite = "Rare elite",
		worldboss = "World boss",
	}
	local classification = entry.classification or "normal"
	local mobType = classificationNames[classification] or (classification:gsub("^%l", string.upper))
	local locationNames = {
		none = "Open world",
		party = "Dungeon",
		raid = "Raid",
		pvp = "PvP",
		arena = "Arena",
		battleground = "Battleground",
		scenario = "Scenario",
	}
	local areaType = locationNames[entry.instanceType] or "Unknown instance"
	fields.type:SetText(mobType .. "  •  " .. areaType)
	local xp = entry.gaveXP == true and "Yes" or entry.gaveXP == false and "No" or "Unknown"
	local color = entry.isTrivial == true and "Gray" or entry.isTrivial == false and "Non-gray" or "Unknown"
	fields.extras:SetText(xp .. "  •  " .. color)
end

local function IsWithinLevelRange(value, minimum, maximum)
	if minimum == nil and maximum == nil then
		return true
	end
	if type(value) ~= "number" then
		return false
	end
	if minimum and value < minimum then
		return false
	end
	if maximum and value > maximum then
		return false
	end
	return true
end

local function MatchesLogFilters(entry)
	local filters = db and db.logFilters or {}
	local search = type(filters.search) == "string" and filters.search:lower() or ""
	if search ~= "" then
		local name = type(entry.name) == "string" and entry.name:lower() or ""
		local zone = type(entry.zone) == "string" and entry.zone:lower() or ""
		local npcID = entry.npcID and tostring(entry.npcID) or ""
		local haystack = name .. " " .. zone .. " " .. npcID
		if not haystack:find(search, 1, true) then
			return false
		end
	end

	local location = filters.location or "all"
	local instanceType = entry.instanceType or "unknown"
	if location == "openWorld" and instanceType ~= "none" then
		return false
	elseif location == "dungeons" and instanceType ~= "party" then
		return false
	elseif location == "raids" and instanceType ~= "raid" then
		return false
	elseif location == "pvp" and instanceType ~= "pvp" and instanceType ~= "arena" and instanceType ~= "battleground" then
		return false
	elseif location == "other" then
		local knownInstance = instanceType == "none" or instanceType == "party" or instanceType == "raid"
			or instanceType == "pvp" or instanceType == "arena" or instanceType == "battleground"
		if knownInstance then
			return false
		end
	end

	if not IsWithinLevelRange(entry.level, filters.npcMin, filters.npcMax)
		or not IsWithinLevelRange(entry.playerLevel, filters.playerMin, filters.playerMax) then
		return false
	end
	if filters.onlyXP and entry.gaveXP ~= true then
		return false
	end
	if filters.onlyElites and not IsElite(entry.classification) then
		return false
	end
	if filters.onlyRares and not IsRare(entry.classification) then
		return false
	end
	if filters.skipGray and entry.isTrivial ~= false then
		return false
	end
	return true
end

local function RefreshWindow()
	if not mainFrame or not mainFrame:IsShown() then
		return
	end

	local kills = db and db.kills or {}
	local visibleCount = 0
	local firstVisible
	local selectedVisible = false
	if mainFrame.iconCheckbox then
		mainFrame.iconCheckbox:SetChecked(db.showMinimapIcon ~= false)
	end
	for _, entry in ipairs(kills) do
		if MatchesLogFilters(entry) then
			visibleCount = visibleCount + 1
			local index = visibleCount
			if not firstVisible then firstVisible = entry end
			if entry == selectedKill then selectedVisible = true end
			local row = rows[index]
			if not row then
				row = CreateFrame("Button", nil, scrollChild)
				row:SetPoint("TOPLEFT", 0, -((index - 1) * ROW_HEIGHT))
				row:SetSize(280, ROW_HEIGHT)
				row:EnableMouse(true)

				row.background = row:CreateTexture(nil, "BACKGROUND")
				row.background:SetAllPoints()

				row.selected = row:CreateTexture(nil, "BACKGROUND")
				row.selected:SetAllPoints()
				row.selected:SetColorTexture(UI_COLORS.highlight[1], UI_COLORS.highlight[2], UI_COLORS.highlight[3], 0.38)
				row.selected:Hide()

				row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
				row.highlight:SetAllPoints()
				row.highlight:SetColorTexture(UI_COLORS.highlight[1], UI_COLORS.highlight[2], UI_COLORS.highlight[3], UI_COLORS.highlight[4])

				row.accent = row:CreateTexture(nil, "BORDER")
				row.accent:SetPoint("TOPLEFT")
				row.accent:SetPoint("BOTTOMLEFT")
				row.accent:SetWidth(3)
				row.accent:SetColorTexture(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3], 0.82)

				row.divider = row:CreateTexture(nil, "BORDER")
				row.divider:SetPoint("BOTTOMLEFT", 0, 0)
				row.divider:SetPoint("BOTTOMRIGHT", 0, 0)
				row.divider:SetHeight(1)
				row.divider:SetColorTexture(UI_COLORS.divider[1], UI_COLORS.divider[2], UI_COLORS.divider[3], UI_COLORS.divider[4])

				row.what = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
				row.what:SetPoint("TOPLEFT", 12, -9)
				row.what:SetWidth(170)
				row.what:SetJustifyH("LEFT")
				row.what:SetWordWrap(false)

				row.levels = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
				row.levels:SetPoint("BOTTOMLEFT", 12, 7)
				row.levels:SetWidth(255)
				row.levels:SetJustifyH("LEFT")
				row.levels:SetWordWrap(false)
				row.levels:SetTextColor(UI_COLORS.level[1], UI_COLORS.level[2], UI_COLORS.level[3])

				row.when = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
				row.when:SetPoint("TOPRIGHT", -10, -11)
				row.when:SetWidth(96)
				row.when:SetJustifyH("RIGHT")
				row.when:SetWordWrap(false)
				row:SetHeight(ROW_HEIGHT)
				row:SetScript("OnClick", function(self)
					selectedKill = self.entry
					RefreshWindow()
				end)
				rows[index] = row
			end

			local rowColor = index % 2 == 0 and UI_COLORS.rowEven or UI_COLORS.rowOdd
			row.background:SetColorTexture(rowColor[1], rowColor[2], rowColor[3], rowColor[4])
			row.entry = entry
			row.what:SetText(entry.name or "Unknown NPC")
			row.levels:SetText(FormatLevels(entry))
			row.when:SetText(FormatListTime(entry))
			row:Show()
		end
	end

	for index = visibleCount + 1, #rows do
		rows[index]:Hide()
	end
	if not selectedVisible then
		selectedKill = firstVisible
	end
	for _, row in ipairs(rows) do
		if row:IsShown() then
			if row.entry == selectedKill then row.selected:Show() else row.selected:Hide() end
		end
	end

	scrollChild:SetHeight(math.max(1, visibleCount * ROW_HEIGHT))
	if mainFrame.countLabel then
		mainFrame.countLabel:SetText(string.format("Showing %d of %d", visibleCount, #kills))
	end
	UpdateKillDetails(selectedKill)
end

local function CreateWindow()
	if mainFrame then
		return
	end

	mainFrame = CreateFrame("Frame", "WhatWhereWhenFrame", UIParent, "BasicFrameTemplateWithInset")
	mainFrame:SetSize(920, 590)
	mainFrame:SetPoint("CENTER")
	mainFrame:SetFrameStrata("DIALOG")
	mainFrame:SetClampedToScreen(true)
	mainFrame:SetToplevel(true)
	mainFrame:SetMovable(true)
	mainFrame:EnableMouse(true)
	mainFrame:RegisterForDrag("LeftButton")
	mainFrame:SetScript("OnDragStart", mainFrame.StartMoving)
	mainFrame:SetScript("OnDragStop", mainFrame.StopMovingOrSizing)
	mainFrame:SetScript("OnHide", function()
		if settingsFrame and settingsFrame:IsShown() then settingsFrame:Hide() end
		if filterFrame and filterFrame:IsShown() then filterFrame:Hide() end
	end)
	mainFrame:SetScript("OnShow", RefreshWindow)

	local title = mainFrame.TitleText or (mainFrame.TitleContainer and mainFrame.TitleContainer.TitleText)
	if title then
		title:SetText(ADDON_TITLE)
		title:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	end
	if UISpecialFrames then
		table.insert(UISpecialFrames, "WhatWhereWhenFrame")
	end

	local content = mainFrame.Inset or mainFrame
	local subtitle = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	subtitle:SetPoint("TOPLEFT", 12, -30)
	subtitle:SetText("Newest first  •  Records expire after 30 days")
	subtitle:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])

	local listPanel = CreateJournalPanel(content)
	listPanel:SetPoint("TOPLEFT", content, "TOPLEFT", 12, -58)
	listPanel:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 12, 46)
	listPanel:SetWidth(320)
	local detailPanel = CreateJournalPanel(content)
	detailPanel:SetPoint("TOPLEFT", listPanel, "TOPRIGHT", 10, 0)
	detailPanel:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -12, 46)
	mainFrame.detailPanel = detailPanel

	local function AddPanelHeading(panel, text)
		local heading = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		heading:SetPoint("TOPLEFT", 14, -10)
		heading:SetText(text)
		heading:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
		local divider = panel:CreateTexture(nil, "ARTWORK")
		divider:SetPoint("TOPLEFT", 10, -31)
		divider:SetPoint("TOPRIGHT", -10, -31)
		divider:SetHeight(1)
		divider:SetColorTexture(UI_COLORS.divider[1], UI_COLORS.divider[2], UI_COLORS.divider[3], UI_COLORS.divider[4])
	end
	AddPanelHeading(listPanel, "Recent Kills")
	AddPanelHeading(detailPanel, "Kill Details")

	local detailTitle = detailPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	detailTitle:SetPoint("TOPLEFT", 18, -44)
	detailTitle:SetWidth(430)
	detailTitle:SetJustifyH("LEFT")
	detailTitle:SetWordWrap(false)
	detailTitle:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])

	local detailIcon = detailPanel:CreateTexture(nil, "ARTWORK")
	detailIcon:SetSize(42, 42)
	detailIcon:SetPoint("TOPRIGHT", -18, -40)
	detailIcon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
	mainFrame.detailIcon = detailIcon

	local detailFields = { title = detailTitle }
	local function AddDetailCard(key, label, y)
		local card = CreateFrame("Frame", nil, detailPanel)
		card:SetPoint("TOPLEFT", 12, y)
		card:SetPoint("TOPRIGHT", -12, y)
		card:SetHeight(44)
		local background = card:CreateTexture(nil, "BACKGROUND")
		background:SetAllPoints()
		background:SetColorTexture(UI_COLORS.rowOdd[1], UI_COLORS.rowOdd[2], UI_COLORS.rowOdd[3], 0.92)
		local accent = card:CreateTexture(nil, "BORDER")
		accent:SetPoint("TOPLEFT")
		accent:SetPoint("BOTTOMLEFT")
		accent:SetWidth(2)
		accent:SetColorTexture(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3], 0.76)
		local divider = card:CreateTexture(nil, "BORDER")
		divider:SetPoint("BOTTOMLEFT")
		divider:SetPoint("BOTTOMRIGHT")
		divider:SetHeight(1)
		divider:SetColorTexture(UI_COLORS.divider[1], UI_COLORS.divider[2], UI_COLORS.divider[3], UI_COLORS.divider[4])
		local labelText = card:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		labelText:SetPoint("LEFT", 12, 0)
		labelText:SetWidth(128)
		labelText:SetJustifyH("LEFT")
		labelText:SetText(label)
		labelText:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
		local valueText = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		valueText:SetPoint("LEFT", labelText, "RIGHT", 8, 0)
		valueText:SetPoint("RIGHT", -10, 0)
		valueText:SetJustifyH("LEFT")
		valueText:SetWordWrap(false)
		detailFields[key] = valueText
	end
	AddDetailCard("levels", "LEVELS", -94)
	AddDetailCard("time", "SERVER TIME", -154)
	AddDetailCard("zone", "ZONE", -214)
	AddDetailCard("coordinates", "MAP COORDINATES", -274)
	AddDetailCard("type", "NPC TYPE / AREA", -334)
	AddDetailCard("extras", "XP / MOB COLOR", -394)
	mainFrame.detailFields = detailFields

	local iconCheckbox = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
	iconCheckbox:SetSize(24, 24)
	iconCheckbox:SetPoint("BOTTOMLEFT", 8, 5)
	iconCheckbox:SetChecked(db.showMinimapIcon ~= false)
	mainFrame.iconCheckbox = iconCheckbox
	iconCheckbox:SetScript("OnClick", function(self)
		db.showMinimapIcon = self:GetChecked() and true or false
		if minimapButton then
			if db.showMinimapIcon then
				minimapButton:Show()
			else
				minimapButton:Hide()
			end
		end
	end)
	local iconLabel = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	iconLabel:SetPoint("LEFT", iconCheckbox, "RIGHT", 0, 0)
	iconLabel:SetText("Show minimap icon")
	iconLabel:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])

	local countLabel = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	countLabel:SetPoint("BOTTOMLEFT", 165, 12)
	countLabel:SetWidth(170)
	countLabel:SetJustifyH("CENTER")
	countLabel:SetText("")
	countLabel:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
	mainFrame.countLabel = countLabel

	local clearButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	clearButton:SetSize(112, 24)
	clearButton:SetPoint("BOTTOMRIGHT", -10, 8)
	clearButton:SetText("Clear all data")
	clearButton:SetScript("OnClick", function()
		wipe(db.kills)
		pendingPartyKills = {}
		recentXpMessages = {}
		RefreshWindow()
	end)
	local settingsButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	settingsButton:SetSize(92, 24)
	settingsButton:SetPoint("RIGHT", clearButton, "LEFT", -8, 0)
	settingsButton:SetText("Settings")
	settingsButton:SetScript("OnClick", function()
		if ToggleSettings then ToggleSettings() end
	end)
	local filterButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	filterButton:SetSize(112, 24)
	filterButton:SetPoint("RIGHT", settingsButton, "LEFT", -8, 0)
	filterButton:SetText("Filter")
	filterButton:SetScript("OnClick", function()
		if ToggleFilters then ToggleFilters() end
	end)

	local scroll = CreateFrame("ScrollFrame", nil, listPanel, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 8, -38)
	scroll:SetPoint("BOTTOMRIGHT", -26, 8)
	scrollChild = CreateFrame("Frame", nil, scroll)
	scrollChild:SetSize(278, 1)
	scroll:SetScrollChild(scrollChild)

	mainFrame:Hide()
end

local function ToggleWindow()
	if not mainFrame then
		return
	end
	if mainFrame:IsShown() then
		mainFrame:Hide()
	else
		mainFrame:Show()
	end
end

local function CreateSettingsWindow()
	if settingsFrame then return end

	settingsFrame = CreateFrame("Frame", "WhatWhereWhenSettingsFrame", UIParent, "BasicFrameTemplateWithInset")
	settingsFrame:SetSize(460, 470)
	settingsFrame:SetPoint("CENTER", UIParent, "CENTER")
	settingsFrame:SetFrameStrata("FULLSCREEN_DIALOG")
	settingsFrame:SetFrameLevel(mainFrame:GetFrameLevel() + 100)
	settingsFrame:SetToplevel(true)
	settingsFrame:SetClampedToScreen(true)
	settingsFrame:SetMovable(true)
	settingsFrame:EnableMouse(true)
	settingsFrame:RegisterForDrag("LeftButton")
	settingsFrame:SetScript("OnDragStart", settingsFrame.StartMoving)
	settingsFrame:SetScript("OnDragStop", settingsFrame.StopMovingOrSizing)
	if UISpecialFrames then
		table.insert(UISpecialFrames, "WhatWhereWhenSettingsFrame")
	end

	local title = settingsFrame.TitleText or (settingsFrame.TitleContainer and settingsFrame.TitleContainer.TitleText)
	if title then
		title:SetText("Kill tracking settings")
		title:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	end
	local content = settingsFrame.Inset or settingsFrame
	local intro = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	intro:SetPoint("TOPLEFT", 14, -30)
	intro:SetWidth(420)
	intro:SetWordWrap(true)
	intro:SetText("Filters combine. They affect new kills; existing records stay in your log.")
	intro:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])

	local function AddCheckbox(key, label, help, y)
		local check = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
		check:SetSize(24, 24)
		check:SetPoint("TOPLEFT", 12, y)
		check:SetChecked(db.settings[key] == true)
		local text = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		text:SetPoint("LEFT", check, "RIGHT", 4, 1)
		text:SetText(label)
		text:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
		local detail = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		detail:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -3)
		detail:SetText(help)
		detail:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
		check:SetScript("OnClick", function(self)
			db.settings[key] = self:GetChecked() and true or false
			pendingPartyKills = {}
			recentXpMessages = {}
		end)
		return detail
	end

	AddCheckbox("onlyXP", "Only track mobs that award XP", "Requires an NPC XP message for the kill.", -62)
	local levelHelp = AddCheckbox("nearLevel", "Only track mobs near my level", "Level range: within two levels of your character.", -116)
	local levelRangeButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	levelRangeButton:SetSize(86, 22)
	levelRangeButton:SetPoint("TOPRIGHT", -16, -118)
	local function UpdateLevelRangeButton()
		local range = tonumber(db.settings.levelRange) or 2
		levelRangeButton:SetText("±" .. range .. " levels")
		levelHelp:SetText(string.format("Level range: within %d level%s of your character.", range, range == 1 and "" or "s"))
	end
	levelRangeButton:SetScript("OnClick", function()
		db.settings.levelRange = (tonumber(db.settings.levelRange) or 2) % 10 + 1
		pendingPartyKills = {}
		recentXpMessages = {}
		UpdateLevelRangeButton()
	end)
	UpdateLevelRangeButton()
	AddCheckbox("skipGray", "Skip gray (trivial) mobs", "Requires the game to identify the mob as non-trivial.", -170)
	AddCheckbox("onlyElites", "Only track elites and bosses", "Includes rare elites and world bosses.", -224)
	AddCheckbox("onlyRares", "Only track rare mobs", "Includes rare elites. If both type filters are on, only rare elites match.", -278)

	local scopeLabel = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	scopeLabel:SetPoint("TOPLEFT", 18, -346)
	scopeLabel:SetText("Tracking area")
	scopeLabel:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	local scopeButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	scopeButton:SetSize(190, 24)
	scopeButton:SetPoint("TOPLEFT", 18, -370)
	local scopeHelp = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	scopeHelp:SetPoint("TOPLEFT", 20, -402)
	scopeHelp:SetWidth(410)
	scopeHelp:SetWordWrap(true)
	scopeHelp:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
	local scopes = { "all", "openWorld", "dungeons" }
	local scopeNames = {
		all = "Anywhere",
		openWorld = "Open world only",
		dungeons = "Dungeons only",
	}
	local scopeDescriptions = {
		all = "Track in the open world and instances.",
		openWorld = "Do not track inside instances or battlegrounds.",
		dungeons = "Track in 5-player dungeons; exclude raids and PvP instances.",
	}
	local function UpdateScopeButton()
		local scope = db.settings.locationScope or "all"
		scopeButton:SetText(scopeNames[scope] or scopeNames.all)
		scopeHelp:SetText(scopeDescriptions[scope] or scopeDescriptions.all)
	end
	scopeButton:SetScript("OnClick", function()
		local current = db.settings.locationScope or "all"
		local nextIndex = 1
		for index, scope in ipairs(scopes) do
			if scope == current then nextIndex = index % #scopes + 1 break end
		end
		db.settings.locationScope = scopes[nextIndex]
		pendingPartyKills = {}
		recentXpMessages = {}
		UpdateScopeButton()
	end)
	UpdateScopeButton()

	local note = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	note:SetPoint("BOTTOMLEFT", 16, 8)
	note:SetText("Missing level, type, or trivial-mob data cannot pass its active filter.")
	note:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
	settingsFrame:Hide()
end

ToggleSettings = function()
	if not settingsFrame then CreateSettingsWindow() end
	if settingsFrame:IsShown() then
		settingsFrame:Hide()
	else
		settingsFrame:Show()
		settingsFrame:SetFrameLevel(mainFrame:GetFrameLevel() + 100)
		settingsFrame:Raise()
		if filterFrame and filterFrame:IsShown() then filterFrame:Hide() end
	end
end

local function CreateFilterWindow()
	if filterFrame then return end

	filterFrame = CreateFrame("Frame", "WhatWhereWhenFiltersFrame", UIParent, "BasicFrameTemplateWithInset")
	filterFrame:SetSize(500, 520)
	filterFrame:SetPoint("CENTER", UIParent, "CENTER")
	filterFrame:SetFrameStrata("FULLSCREEN_DIALOG")
	filterFrame:SetFrameLevel(mainFrame:GetFrameLevel() + 100)
	filterFrame:SetToplevel(true)
	filterFrame:SetClampedToScreen(true)
	filterFrame:SetMovable(true)
	filterFrame:EnableMouse(true)
	filterFrame:RegisterForDrag("LeftButton")
	filterFrame:SetScript("OnDragStart", filterFrame.StartMoving)
	filterFrame:SetScript("OnDragStop", filterFrame.StopMovingOrSizing)
	if UISpecialFrames then
		table.insert(UISpecialFrames, "WhatWhereWhenFiltersFrame")
	end

	local title = filterFrame.TitleText or (filterFrame.TitleContainer and filterFrame.TitleContainer.TitleText)
	if title then
		title:SetText("Filter kill history")
		title:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	end

	local content = filterFrame.Inset or filterFrame
	local intro = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	intro:SetPoint("TOPLEFT", 14, -30)
	intro:SetWidth(440)
	intro:SetWordWrap(true)
	intro:SetText("These filters only change which saved kills are visible.")
	intro:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])

	local searchLabel = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	searchLabel:SetPoint("TOPLEFT", 16, -58)
	searchLabel:SetText("Search NPC name, zone, or NPC ID")
	searchLabel:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	local searchBox = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
	searchBox:SetSize(438, 24)
	searchBox:SetPoint("TOPLEFT", 14, -79)
	searchBox:SetAutoFocus(false)
	searchBox:SetMaxLetters(64)
	searchBox:SetTextInsets(8, 8, 0, 0)
	searchBox:SetText(db.logFilters.search or "")
	searchBox:SetScript("OnTextChanged", function(self)
		db.logFilters.search = self:GetText() or ""
		RefreshWindow()
	end)
	searchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	filterFrame.searchBox = searchBox

	local locationLabel = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	locationLabel:SetPoint("TOPLEFT", 16, -116)
	locationLabel:SetText("Location")
	locationLabel:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
	local locationButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	locationButton:SetSize(210, 24)
	locationButton:SetPoint("TOPLEFT", 14, -138)
	local locationChoices = { "all", "openWorld", "dungeons", "raids", "pvp", "other" }
	local locationNames = {
		all = "Anywhere",
		openWorld = "Open world",
		dungeons = "Dungeons",
		raids = "Raids",
		pvp = "PvP",
		other = "Other instances",
	}
	local function UpdateLocationButton()
		locationButton:SetText("Location: " .. (locationNames[db.logFilters.location] or locationNames.all))
	end
	locationButton:SetScript("OnClick", function()
		local nextIndex = 1
		for index, location in ipairs(locationChoices) do
			if location == db.logFilters.location then
				nextIndex = index % #locationChoices + 1
				break
			end
		end
		db.logFilters.location = locationChoices[nextIndex]
		UpdateLocationButton()
		RefreshWindow()
	end)
	UpdateLocationButton()

	local rangeBoxes = {}
	local function CreateRangeControls(label, minimumKey, maximumKey, y)
		local groupLabel = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		groupLabel:SetPoint("TOPLEFT", 16, y)
		groupLabel:SetText(label)
		groupLabel:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])

		local minimumLabel = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		minimumLabel:SetPoint("TOPLEFT", 155, y + 1)
		minimumLabel:SetText("Min")
		minimumLabel:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
		local minimumBox = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
		minimumBox:SetSize(72, 24)
		minimumBox:SetPoint("TOPLEFT", 182, y - 12)
		minimumBox:SetAutoFocus(false)
		minimumBox:SetNumeric(true)
		minimumBox:SetMaxLetters(3)
		minimumBox:SetTextInsets(5, 5, 0, 0)
		if db.logFilters[minimumKey] then minimumBox:SetText(tostring(db.logFilters[minimumKey])) end
		minimumBox:SetScript("OnTextChanged", function(self)
			local value = tonumber(self:GetText())
			db.logFilters[minimumKey] = value
			RefreshWindow()
		end)
		minimumBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

		local maximumLabel = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		maximumLabel:SetPoint("TOPLEFT", 275, y + 1)
		maximumLabel:SetText("Max")
		maximumLabel:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
		local maximumBox = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
		maximumBox:SetSize(72, 24)
		maximumBox:SetPoint("TOPLEFT", 305, y - 12)
		maximumBox:SetAutoFocus(false)
		maximumBox:SetNumeric(true)
		maximumBox:SetMaxLetters(3)
		maximumBox:SetTextInsets(5, 5, 0, 0)
		if db.logFilters[maximumKey] then maximumBox:SetText(tostring(db.logFilters[maximumKey])) end
		maximumBox:SetScript("OnTextChanged", function(self)
			local value = tonumber(self:GetText())
			db.logFilters[maximumKey] = value
			RefreshWindow()
		end)
		maximumBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
		rangeBoxes[minimumKey] = minimumBox
		rangeBoxes[maximumKey] = maximumBox
	end
	CreateRangeControls("NPC level", "npcMin", "npcMax", -178)
	CreateRangeControls("Your level", "playerMin", "playerMax", -232)

	local checks = {}
	local function AddLogCheckbox(key, label, y)
		local check = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
		check:SetSize(24, 24)
		check:SetPoint("TOPLEFT", 12, y)
		check:SetChecked(db.logFilters[key] == true)
		local text = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		text:SetPoint("LEFT", check, "RIGHT", 4, 1)
		text:SetText(label)
		text:SetTextColor(UI_COLORS.accent[1], UI_COLORS.accent[2], UI_COLORS.accent[3])
		check:SetScript("OnClick", function(self)
			db.logFilters[key] = self:GetChecked() and true or false
			RefreshWindow()
		end)
		checks[key] = check
	end
	AddLogCheckbox("onlyXP", "Only show mobs that awarded XP", -282)
	AddLogCheckbox("onlyElites", "Only show elites and bosses", -319)
	AddLogCheckbox("onlyRares", "Only show rare mobs", -356)
	AddLogCheckbox("skipGray", "Hide gray (trivial) mobs", -393)

	local note = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	note:SetPoint("BOTTOMLEFT", 16, 12)
	note:SetText("Blank level limits include every level.")
	note:SetTextColor(UI_COLORS.muted[1], UI_COLORS.muted[2], UI_COLORS.muted[3])
	local resetButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
	resetButton:SetSize(112, 24)
	resetButton:SetPoint("BOTTOMRIGHT", -12, 8)
	resetButton:SetText("Clear filters")
	resetButton:SetScript("OnClick", function()
		db.logFilters.search = ""
		db.logFilters.location = "all"
		db.logFilters.npcMin = nil
		db.logFilters.npcMax = nil
		db.logFilters.playerMin = nil
		db.logFilters.playerMax = nil
		db.logFilters.onlyXP = false
		db.logFilters.onlyElites = false
		db.logFilters.onlyRares = false
		db.logFilters.skipGray = false
		searchBox:SetText("")
		for key, box in pairs(rangeBoxes) do
			box:SetText("")
		end
		for key, check in pairs(checks) do
			check:SetChecked(false)
		end
		UpdateLocationButton()
		RefreshWindow()
	end)
	filterFrame:Hide()
end

ToggleFilters = function()
	if not filterFrame then CreateFilterWindow() end
	if filterFrame:IsShown() then
		filterFrame:Hide()
	else
		if settingsFrame and settingsFrame:IsShown() then settingsFrame:Hide() end
		filterFrame:Show()
		filterFrame:SetFrameLevel(mainFrame:GetFrameLevel() + 100)
		filterFrame:Raise()
		RefreshWindow()
	end
end

local function PositionMinimapButton()
	if not minimapButton or not Minimap then
		return
	end
	local angle = math.rad(tonumber(db.minimapAngle) or 225)
	local radius = (Minimap:GetWidth() / 2) + 6
	minimapButton:ClearAllPoints()
	minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function UpdateMinimapButtonPosition(self)
	local centerX, centerY = Minimap:GetCenter()
	local cursorX, cursorY = GetCursorPosition()
	local scale = UIParent:GetEffectiveScale()
	cursorX, cursorY = cursorX / scale, cursorY / scale
	db.minimapAngle = math.deg(math.atan2(cursorY - centerY, cursorX - centerX)) % 360
	PositionMinimapButton()
end

local function CreateMinimapButton()
	if minimapButton or not Minimap then
		return
	end

	minimapButton = CreateFrame("Button", "WhatWhereWhenMinimapButton", Minimap)
	minimapButton:SetSize(31, 31)
	minimapButton:SetFrameStrata("MEDIUM")
	minimapButton:SetFrameLevel(Minimap:GetFrameLevel() + 5)
	minimapButton:RegisterForClicks("LeftButtonUp")
	minimapButton:RegisterForDrag("LeftButton")
	minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

	local background = minimapButton:CreateTexture(nil, "BACKGROUND")
	background:SetSize(24, 24)
	background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	background:SetPoint("CENTER", 0, 1)

	local icon = minimapButton:CreateTexture(nil, "ARTWORK")
	icon:SetSize(18, 18)
	icon:SetTexture("Interface\\AddOns\\whatwherewhen\\whatwherewhen-icon.png")
	icon:SetPoint("CENTER", 0, 1)
	minimapButton.icon = icon

	local border = minimapButton:CreateTexture(nil, "OVERLAY")
	border:SetSize(50, 50)
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	border:SetPoint("TOPLEFT", 0, 0)

	minimapButton:SetScript("OnClick", ToggleWindow)
	minimapButton:SetScript("OnDragStart", function(self)
		self:SetScript("OnUpdate", UpdateMinimapButtonPosition)
	end)
	minimapButton:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
	end)
	minimapButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetText(ADDON_TITLE, 1, 0.82, 0)
		GameTooltip:AddLine("Click to open your kill history", 1, 1, 1)
		GameTooltip:AddLine("Drag to move this icon", 0.75, 0.75, 0.75)
		GameTooltip:Show()
	end)
	minimapButton:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)

	PositionMinimapButton()
	if db.showMinimapIcon == false then
		minimapButton:Hide()
	end
end

local function PruneExpiredKills()
	if not db or type(db.kills) ~= "table" then
		return
	end

	local now = SafeCall(GetServerTime) or time()
	local oldestAllowed = now - RETENTION_SECONDS
	local removed = 0
	for index = #db.kills, 1, -1 do
		local entry = db.kills[index]
		local timestamp = type(entry) == "table" and tonumber(entry.timestamp)
		if not timestamp or timestamp < oldestAllowed then
			table.remove(db.kills, index)
			removed = removed + 1
		end
	end

	while #db.kills > MAX_SAVED_KILLS do
		table.remove(db.kills)
	end
	if removed > 0 then
		RefreshWindow()
	end
end

local function RememberUnit(unit)
	if type(unit) ~= "string" then
		return
	end

	local guid = SafeCall(UnitGUID, unit)
	local name = SafeCall(UnitName, unit)
	if not guid or not name or IsSecret(guid) or IsSecret(name) or type(name) ~= "string" or name == "" then
		return
	end

	local level = SafeCall(UnitLevel, unit)
	if type(level) ~= "number" or IsSecret(level) or level < 1 then
		level = nil
	end
	local classification = SafeCall(UnitClassification, unit)
	if type(classification) ~= "string" or IsSecret(classification) then
		classification = nil
	end
	local isTrivial = SafeCall(UnitIsTrivial, unit)
	if type(isTrivial) ~= "boolean" or IsSecret(isTrivial) then
		isTrivial = nil
	end
	local npcID = C_CreatureInfo and SafeCall(C_CreatureInfo.GetCreatureID, guid)
	if type(npcID) ~= "number" or IsSecret(npcID) then
		npcID = nil
	end

	local now = SafeCall(GetTime) or 0
	namesByGUID[guid] = {
		name = name,
		npcID = npcID,
		seen = now,
		level = level,
		classification = classification,
		isTrivial = isTrivial,
	}
end

local function GetMetadataForGUID(guid)
	if not guid or IsSecret(guid) then
		return nil
	end

	local cached = namesByGUID[guid]
	if cached then
		local now = SafeCall(GetTime) or cached.seen
		if now - cached.seen <= 600 then
			return cached
		end
		namesByGUID[guid] = nil
	end

	local targetGUID = SafeCall(UnitGUID, "target")
	if targetGUID and not IsSecret(targetGUID) and targetGUID == guid then
		RememberUnit("target")
		return namesByGUID[guid]
	end

	return nil
end

local function GetMetadataForName(name)
	local best
	local now = SafeCall(GetTime) or 0
	for _, metadata in pairs(namesByGUID) do
		if metadata.name == name and now - metadata.seen <= 10 and (not best or metadata.seen > best.seen) then
			best = metadata
		end
	end
	return best
end

IsElite = function(classification)
	return classification == "elite" or classification == "rareelite" or classification == "worldboss"
end

IsRare = function(classification)
	return classification == "rare" or classification == "rareelite"
end

local function ShouldTrack(entry)
	local settings = db and db.settings or {}
	if settings.onlyXP and entry.gaveXP ~= true then
		return false
	end

	if settings.locationScope == "openWorld" and entry.instanceType ~= "none" then
		return false
	elseif settings.locationScope == "dungeons" and entry.instanceType ~= "party" then
		return false
	end

	if settings.nearLevel then
		local playerLevel = SafeCall(UnitLevel, "player")
		local levelRange = tonumber(settings.levelRange) or 2
		if type(playerLevel) ~= "number" or IsSecret(playerLevel) or type(entry.level) ~= "number"
			or IsSecret(entry.level) or math.abs(entry.level - playerLevel) > levelRange then
			return false
		end
	end

	if settings.onlyElites and not IsElite(entry.classification) then
		return false
	end
	if settings.onlyRares and not IsRare(entry.classification) then
		return false
	end
	if settings.skipGray and entry.isTrivial ~= false then
		return false
	end
	return true
end

local function MergeEntryDetails(target, source)
	if IsFallbackName(target.name) and source.name and not IsFallbackName(source.name) then
		target.name = source.name
	end
	target.npcID = target.npcID or source.npcID
	target.displayID = target.displayID or source.displayID
	target.level = target.level or source.level
	target.playerLevel = target.playerLevel or source.playerLevel
	target.classification = target.classification or source.classification
	if target.isTrivial == nil then target.isTrivial = source.isTrivial end
	if target.instanceType == "unknown" then target.instanceType = source.instanceType end
	if (not target.x or not target.y) and source.x and source.y then
		target.x, target.y, target.mapID = source.x, source.y, source.mapID
		target.zone = source.zone
	end
	target.gaveXP = target.gaveXP or source.gaveXP
	if target.source ~= source.source then target.source = "both" end
end

local function MatchesCandidate(left, right)
	local delta = math.abs((left.timestamp or 0) - (right.timestamp or 0))
	if delta > 4 then return false end
	if left.npcID and right.npcID and left.npcID ~= right.npcID then return false end
	if left.name == right.name then return true end
	return IsFallbackName(left.name) or IsFallbackName(right.name)
end

local function PruneKillSignals()
	local now = SafeCall(GetTime) or 0
	for _, list in ipairs({ pendingPartyKills, recentXpMessages }) do
		for index = #list, 1, -1 do
			if now - list[index].seenAt > 5 then
				table.remove(list, index)
			end
		end
		while #list > 20 do table.remove(list, 1) end
	end
end

local function TakeMatchingSignal(list, entry)
	for index = #list, 1, -1 do
		if MatchesCandidate(list[index].entry, entry) then
			return table.remove(list, index).entry
		end
	end
	return nil
end

local function EnrichRecentSavedKill(entry)
	for index = 1, math.min(#db.kills, 10) do
		local previous = db.kills[index]
		if MatchesCandidate(previous, entry) then
			MergeEntryDetails(previous, entry)
			RefreshWindow()
			return true
		end
	end
	return false
end

local function AddKill(entry)
	for index = 1, math.min(#db.kills, 10) do
		local previous = db.kills[index]
		if SameKill(previous, entry) then
			MergeEntryDetails(previous, entry)
			RefreshWindow()
			return false
		end
	end
	if not ShouldTrack(entry) then
		return false
	end

	table.insert(db.kills, 1, entry)
	selectedKill = entry
	while #db.kills > MAX_SAVED_KILLS do
		table.remove(db.kills)
	end
	RefreshWindow()
	return true
end

local function HandlePartyKill(attackerGUID, targetGUID)
	if not attackerGUID or not targetGUID or IsSecret(attackerGUID) or IsSecret(targetGUID) then
		return
	end

	local playerGUID = SafeCall(UnitGUID, "player")
	if not playerGUID or IsSecret(playerGUID) then
		return
	end
	if attackerGUID ~= playerGUID then
		local petGUID = SafeCall(UnitGUID, "pet")
		if not petGUID or IsSecret(petGUID) or attackerGUID ~= petGUID then
			return
		end
	end

	local creatureID = C_CreatureInfo and SafeCall(C_CreatureInfo.GetCreatureID, targetGUID)
	if type(creatureID) ~= "number" or IsSecret(creatureID) then
		return
	end

	local metadata = GetMetadataForGUID(targetGUID)
	local name = metadata and metadata.name
	if not name then
		name = "NPC #" .. tostring(creatureID)
	end
	local entry = CaptureEntry(name, creatureID, "party", metadata)
	PruneKillSignals()

	local xpEntry = TakeMatchingSignal(recentXpMessages, entry)
	if xpEntry then
		MergeEntryDetails(entry, xpEntry)
		entry.gaveXP = true
	end
	if db.settings.onlyXP and not entry.gaveXP then
		table.insert(pendingPartyKills, { entry = entry, seenAt = SafeCall(GetTime) or 0 })
		return
	end

	AddKill(entry)
end

local function HandleXPKill(message)
	local name = ParseNPCName(message)
	if not name then
		return
	end

	local metadata = GetMetadataForName(name)
	local entry = CaptureEntry(name, nil, "xp", metadata)
	entry.gaveXP = true
	PruneKillSignals()

	-- In a group, pair XP messages only with kills credited to this player or pet.
	local inGroup = SafeCall(IsInGroup)
	if inGroup then
		local pending = TakeMatchingSignal(pendingPartyKills, entry)
		if pending then
			MergeEntryDetails(pending, entry)
			pending.gaveXP = true
			pending.source = "both"
			AddKill(pending)
			return
		end

		table.insert(recentXpMessages, { entry = entry, seenAt = SafeCall(GetTime) or 0 })
		if not db.settings.onlyXP then EnrichRecentSavedKill(entry) end
		return
	end

	local pending = TakeMatchingSignal(pendingPartyKills, entry)
	if pending then
		MergeEntryDetails(pending, entry)
		pending.gaveXP = true
		pending.source = "both"
		entry = pending
	end
	AddKill(entry)
end

local eventFrame = CreateFrame("Frame")
local events = {
	"ADDON_LOADED",
	"CHAT_MSG_COMBAT_XP_GAIN",
	"PARTY_KILL",
	"PLAYER_TARGET_CHANGED",
	"NAME_PLATE_UNIT_ADDED",
	"UNIT_NAME_UPDATE",
}
for _, event in ipairs(events) do
	pcall(eventFrame.RegisterEvent, eventFrame, event)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
	if event == "ADDON_LOADED" then
		local loadedAddon = ...
		if loadedAddon ~= ADDON_NAME then
			return
		end

		if type(WhatWhereWhenDB) ~= "table" then
			WhatWhereWhenDB = {}
		end
		if type(WhatWhereWhenDB.kills) ~= "table" then
			WhatWhereWhenDB.kills = {}
		end
		if type(WhatWhereWhenDB.settings) ~= "table" then
			WhatWhereWhenDB.settings = {}
		end
		if type(WhatWhereWhenDB.logFilters) ~= "table" then
			WhatWhereWhenDB.logFilters = {}
		end
		db = WhatWhereWhenDB
		local logFilters = db.logFilters
		logFilters.search = type(logFilters.search) == "string" and logFilters.search or ""
		if logFilters.location ~= "openWorld" and logFilters.location ~= "dungeons"
			and logFilters.location ~= "raids" and logFilters.location ~= "pvp" and logFilters.location ~= "other" then
			logFilters.location = "all"
		end
		logFilters.npcMin = tonumber(logFilters.npcMin)
		logFilters.npcMax = tonumber(logFilters.npcMax)
		logFilters.playerMin = tonumber(logFilters.playerMin)
		logFilters.playerMax = tonumber(logFilters.playerMax)
		logFilters.onlyXP = logFilters.onlyXP == true
		logFilters.onlyElites = logFilters.onlyElites == true
		logFilters.onlyRares = logFilters.onlyRares == true
		logFilters.skipGray = logFilters.skipGray == true
		db.settings.onlyXP = db.settings.onlyXP == true
		db.settings.nearLevel = db.settings.nearLevel == true
		db.settings.skipGray = db.settings.skipGray == true
		db.settings.onlyElites = db.settings.onlyElites == true
		db.settings.onlyRares = db.settings.onlyRares == true
		db.settings.levelRange = math.max(1, math.min(10, tonumber(db.settings.levelRange) or 2))
		if db.settings.locationScope ~= "openWorld" and db.settings.locationScope ~= "dungeons" then
			db.settings.locationScope = "all"
		end
		db.showMinimapIcon = db.showMinimapIcon ~= false
		if type(db.minimapAngle) ~= "number" then
			db.minimapAngle = 225
		end
		PruneExpiredKills()
		BuildXPMessages()
		CreateWindow()
		CreateMinimapButton()
		if C_Timer and type(C_Timer.NewTicker) == "function" then
			retentionTicker = C_Timer.NewTicker(60, PruneExpiredKills)
		end
		return
	end

	if event == "CHAT_MSG_COMBAT_XP_GAIN" then
		HandleXPKill(...)
	elseif event == "PARTY_KILL" then
		HandlePartyKill(...)
	elseif event == "PLAYER_TARGET_CHANGED" then
		RememberUnit("target")
	elseif event == "NAME_PLATE_UNIT_ADDED" or event == "UNIT_NAME_UPDATE" then
		RememberUnit((...))
	end
end)

SLASH_WHATWHEREWHEN1 = "/wi"
SLASH_WHATWHEREWHEN2 = "/whatwherewhen"
SlashCmdList.WHATWHEREWHEN = function(message)
	message = (message or ""):lower():match("^%s*(.-)%s*$")
	if message == "clear" then
		if db then
			wipe(db.kills)
			pendingPartyKills = {}
			recentXpMessages = {}
			RefreshWindow()
		end
		return
	end

	if message == "icon" then
		if db then
			db.showMinimapIcon = db.showMinimapIcon == false
			if minimapButton then
				if db.showMinimapIcon then minimapButton:Show() else minimapButton:Hide() end
			end
			if mainFrame and mainFrame.iconCheckbox then
				mainFrame.iconCheckbox:SetChecked(db.showMinimapIcon)
			end
		end
		return
	end

	if message == "settings" then
		if mainFrame and ToggleSettings then
			ToggleSettings()
		end
		return
	end

	if message == "filter" or message == "filters" then
		if mainFrame and ToggleFilters then
			ToggleFilters()
		end
		return
	end

	if not mainFrame then
		return
	end
	if mainFrame:IsShown() then
		mainFrame:Hide()
	else
		mainFrame:Show()
	end
end
