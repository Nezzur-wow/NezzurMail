-- Nezzur's Mail: alt list beside the Send Mail tab, automatic subjects,
-- and a mailbox / auction house summary in chat.
-- Nezzur's Mail (c) 2026 Nezzur. MIT license (see LICENSE).
-- Taint-safe by design:
-- no changes to Blizzard frames, our panel is positioned by screen
-- coordinates, own menu (no Blizzard dropdowns), no GameTooltip writes.

local ADDON = ...
local DB
local myName, myRealm, myKey, myFaction
local floor, max, min = math.floor, math.max, math.min
local PREFIX = "|cff3fc7ebNezzur's Mail|r"

local function Print(msg) print(PREFIX .. ": " .. msg) end
local Report -- defined with the tracking code; declared here so the UI code can use it
local OpenOptions, OptionsRefresh -- the options window, defined near the end
local UpdateAttach -- the attach buttons above the panel, defined after the bag helpers

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
-- Gold as text ("12g 50s") or, for chat, with the gold, silver and copper coin icons.
local COIN_ICON = {
  g = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t",
  s = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t",
  c = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t",
}
local function Coins(c, chat)
  c = floor(c or 0)
  local g, s, cp = floor(c / 10000), floor(c / 100) % 100, c % 100
  local t = {}
  local function Add(n, k) t[#t + 1] = n .. (chat and COIN_ICON[k] or k) end
  if g > 0 then Add(g, "g") end
  if s > 0 then Add(s, "s") end
  if cp > 0 or #t == 0 then Add(cp, "c") end
  return table.concat(t, " ")
end

local function Realm()
  local r = GetNormalizedRealmName and GetNormalizedRealmName()
  if not r or r == "" then r = (GetRealmName() or ""):gsub("[%s%-]", "") end
  return r
end

-- WoW: Forever names are "First Surname", unique across the region; the game's unit
-- functions return the surname where the realm normally goes (as Olympus documents).
-- Mail goes to the plain full name; other realms (normal WoW) get Name-Realm.
-- Favorites (players who aren't your alts) are stored as DB.others["o:first surname"]
-- (the saved-data key kept its original name, so existing entries carry over).
local function Trim(s) return (s or ""):gsub("^%s+", ""):gsub("%s+$", "") end
local function OtherKey(name) return "o:" .. Trim(name):lower() end
local function IsOther(k) return type(k) == "string" and k:sub(1, 2) == "o:" end

local function ToName(k)
  if IsOther(k) then
    local o = DB.others[k]
    return o and o.full or k:sub(3)
  end
  local c = DB.chars[k]
  if not c then return k end
  local full = c.full or c.name
  if c.surname or not c.realm or c.realm == "" or c.realm == myRealm then return full end
  return full .. "-" .. c.realm
end

-- Player names compared loosely: "First Surname", "First-Surname" and
-- "First Surname-Realm" all become "first surname".
local function Norm(name)
  if type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return "" end
  local n = Trim(name)
  if n:find(" ") then
    n = n:gsub("%-[^%-%s]+$", "")
  else
    n = n:gsub("%-", " ")
  end
  return n:lower()
end

-- Class (and properly written name) for a player: alts, then Favorites, then players we've seen.
local function ClassOf(name)
  local n = Norm(name)
  if n == "" then return end
  for k, c in pairs(DB.chars) do
    if Norm(c.full or c.name) == n or Norm(k) == n then return c.class, c.full or c.name end
  end
  local o = DB.others["o:" .. n] or DB.others[OtherKey(name)]
  if o and o.class then return o.class, o.full end
  local seenP = DB.seen and DB.seen[n]
  if seenP then return seenP.class, seenP.name end
  if o then return nil, o.full end
end

local UNKNOWN_HEX = "ff9d9d9d"
local function ColorName(name)
  local class, proper = ClassOf(name)
  local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
  local hex = UNKNOWN_HEX
  if c then
    hex = c.colorStr or ("ff%02x%02x%02x"):format(floor(c.r * 255 + 0.5), floor(c.g * 255 + 0.5), floor(c.b * 255 + 0.5))
  end
  return "|c" .. hex .. (proper or name) .. "|r"
end

-- Color the player name inside a summary label ("From X", "To X (COD 5g)", "COD paid to X").
local LABEL_PATTERNS = {
  "^(From )(.+)()$",
  "^(COD paid to )(.+)()$",
  "^(To )(.-)( %(COD .-%))$",
  "^(To )(.+)()$",
}
local function ColorLabel(label)
  for _, p in ipairs(LABEL_PATTERNS) do
    local a, name, rest = label:match(p)
    if a then
      if type(rest) ~= "string" then rest = "" end
      return a .. ColorName(name) .. rest
    end
  end
  return label
end

local function IndexOf(t, v)
  for i, x in ipairs(t) do if x == v then return i end end
end

local function SendCopper()
  if SendMailMoney and MoneyInputFrame_GetCopper then
    return MoneyInputFrame_GetCopper(SendMailMoney) or 0
  end
  return 0
end

local function IsCOD()
  return SendMailCODButton and SendMailCODButton:GetChecked() and true or false
end

local MAXSEND = ATTACHMENTS_MAX_SEND or 12
local MAXRECV = ATTACHMENTS_MAX_RECEIVE or 16

---------------------------------------------------------------------------
-- Character registry
---------------------------------------------------------------------------
local function MoveKey(old, new)
  if old == new or not DB.chars[old] then return end
  local p = IndexOf(DB.pins, old)
  if p then
    if IndexOf(DB.pins, new) then table.remove(DB.pins, p) else DB.pins[p] = new end
  end
  if DB.bank[old] then DB.bank[new] = true end
  if DB.hidden[old] then DB.hidden[new] = true end
  if DB.default == old then DB.default = new end
  DB.chars[old], DB.bank[old], DB.hidden[old] = nil, nil, nil
end

local function RegisterMe()
  local first, second
  if UnitFullName then first, second = UnitFullName("player") end
  if not first or first == "" then first = UnitName("player") end
  myRealm = Realm()
  local surname
  -- Forever: the second value is a surname, not a realm.
  if type(second) == "string" and second ~= "" and second ~= myRealm then surname = second end
  myName = surname and (first .. " " .. surname) or first
  myKey = (myRealm ~= "") and (myName .. "-" .. myRealm) or myName
  myFaction = UnitFactionGroup("player")
  -- 0.1/0.2 saved this character as "First-Realm" (surname missing): carry its settings over.
  MoveKey(first .. "-" .. myRealm, myKey)
  local className, class = UnitClass("player")
  local c = DB.chars[myKey] or {}
  c.name, c.surname, c.full, c.realm = first, surname, myName, myRealm
  c.faction, c.class, c.className, c.level = myFaction, class, className, UnitLevel("player")
  DB.chars[myKey] = c
  -- This character may have been saved to Favorites (e.g. from another alt before it was
  -- ever logged in). It's an alt now: drop the Favorite, so the To field never fills in
  -- your own name, and carry the default recipient over to the alt.
  local me = Norm(myName)
  for k, o in pairs(DB.others) do
    if Norm(type(o) == "table" and o.full or k:sub(3)) == me then
      DB.others[k] = nil
      local wasDefault = DB.default == k
      if wasDefault then
        DB.default = myKey
        DB.bank[myKey] = true -- the default recipient is always a banking alt
      end
      Print(("%s is one of your alts, so it moved from Favorites to Alts%s.")
        :format(myName, wasDefault and " (still your default recipient)" or ""))
    end
  end
end

local function Eligible(k)
  if IsOther(k) then return DB.others[k] ~= nil end
  local c = DB.chars[k]
  return c and k ~= myKey and c.faction == myFaction and not DB.hidden[k]
end

---------------------------------------------------------------------------
-- To / Subject fields
---------------------------------------------------------------------------
local function SetTo(k)
  local box = SendMailNameEditBox
  if not box then return end
  box:SetText(ToName(k))
  box:ClearFocus()
end

-- The game puts the cursor in the To field when the Send Mail tab opens (and may clear the
-- field just after), so the default is filled whenever the field is empty during a short window
-- after the tab opens or a letter is sent, even while the field has focus.
local fillUntil = 0

local function FillDefault()
  local box = SendMailNameEditBox
  if not box or (box:GetText() or "") ~= "" then return end
  local k = DB.default
  if k and Eligible(k) then
    box:SetText(ToName(k))
    box:SetCursorPosition(#ToName(k))
  end
end

local function StartDefaultFill(seconds)
  fillUntil = GetTime() + (seconds or 1.5)
end

local lastAuto

local function AttachedNames()
  local first, names = nil, {}
  for i = 1, MAXSEND do
    local name, _, _, count = GetSendMailItem(i)
    if name then
      local withCount = (type(count) == "number" and count > 1) and (name .. " (" .. count .. ")") or name
      names[name] = true
      names[withCount] = true -- the game's own automatic subject for this item
      if not first then first = withCount end
    end
  end
  return first, names
end

local function UpdateSubject()
  local box = SendMailSubjectEditBox
  if not box or box:HasFocus() then return end
  local firstItem, names = AttachedNames()
  local money = SendCopper()
  local want
  if money > 0 then
    if IsCOD() then
      want = firstItem and (firstItem .. ", COD " .. Coins(money)) or ("COD " .. Coins(money))
    else
      want = Coins(money)
    end
  else
    want = firstItem or ""
  end
  local cur = box:GetText() or ""
  -- Only replace our own text, an empty box, or the game's automatic item subject.
  if cur == want then lastAuto = want; return end
  if cur == "" or cur == lastAuto or names[cur] then
    box:SetText(want)
    lastAuto = want
  end
end

---------------------------------------------------------------------------
-- Alt panel
---------------------------------------------------------------------------
local TILEH, ROWH, NROWS, W = 30, 32, 11, 240
local CLASS_TEX = "Interface\\Glues\\CharacterCreate\\UI-CharacterCreate-Classes"
local BACKDROP = {
  bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
  tile = true, tileSize = 16, edgeSize = 16,
  insets = { left = 4, right = 4, top = 4, bottom = 4 },
}
local TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil

local panel = CreateFrame("Frame", "NezzurMailPanel", UIParent, TEMPLATE)
panel:SetSize(W, 32 + NROWS * ROWH + 44) -- 44: room for the three-line hint
panel:SetFrameStrata("DIALOG")
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:EnableMouseWheel(true)
if panel.SetBackdrop then
  panel:SetBackdrop(BACKDROP)
  panel:SetBackdropColor(0, 0, 0, 0.9)
end
panel:Hide()

local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -10)

local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
hint:SetPoint("BOTTOMLEFT", 10, 8)
hint:SetPoint("BOTTOMRIGHT", -10, 8)
hint:SetJustifyH("LEFT")
hint:SetText("Log in once on each alt to list it here.\nClick: put in To field\nRight-click: options. Drag pinned.")

local empty = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
empty:SetPoint("TOPLEFT", 10, -66)
empty:SetPoint("RIGHT", -10, 0)
empty:SetJustifyH("LEFT")
empty:SetText("No other characters yet.\nLog in once on each alt with Nezzur's Mail enabled to add it.\n\nTo add someone else, type their name in the To field and click the star beside it.")

local rows, list, nPinned, offset = {}, {}, 0, 0
local pinStart = 2 -- list index of the first pinned alt (1 = "Alts" header)
local nAlts, nOthers = 0, 0
local HEADER = "#"
local menu, OpenMenu

local function ByName(a, b) return ToName(a):lower() < ToName(b):lower() end

local function BuildList()
  wipe(list)
  list[1] = HEADER .. "Alts"
  local inPins = {}
  for _, k in ipairs(DB.pins) do
    inPins[k] = true
    if Eligible(k) then list[#list + 1] = k end
  end
  nPinned = #list - 1
  local rest = {}
  for k in pairs(DB.chars) do
    if not inPins[k] and Eligible(k) then rest[#rest + 1] = k end
  end
  table.sort(rest, ByName)
  for _, k in ipairs(rest) do list[#list + 1] = k end
  nAlts = #list - 1
  local others = {}
  for k in pairs(DB.others) do others[#others + 1] = k end
  table.sort(others, ByName)
  nOthers = #others
  if nOthers > 0 then
    list[#list + 1] = HEADER .. "Favorites"
    for _, k in ipairs(others) do list[#list + 1] = k end
  end
end

local function IsHeader(k) return k:sub(1, 1) == HEADER end

local function ShowHeader(r, k)
  r.key = nil
  r:EnableMouse(false)
  r.fill:Hide(); r.edge:Hide(); r.icon:Hide(); r.sub:Hide()
  r.pin:Hide(); r.bank:Hide(); r.def:Hide()
  local label = k:sub(2)
  r.text:ClearAllPoints()
  r.text:SetPoint("BOTTOMLEFT", 2, 3)
  r.text:SetText(("%s (%d)"):format(label, label == "Alts" and nAlts or nOthers))
  r.text:SetTextColor(1, 0.82, 0)
  r:Show()
end

local function Refresh()
  if not DB then return end
  BuildList()
  offset = max(0, min(offset, #list - NROWS))
  for i, r in ipairs(rows) do
    local idx = i + offset
    local k = list[idx]
    if k and IsHeader(k) then
      ShowHeader(r, k)
    elseif k then
      local other = IsOther(k)
      local c = other and DB.others[k] or DB.chars[k]
      r.key = k
      r:EnableMouse(true)
      r.fill:Show(); r.edge:Show(); r.icon:Show(); r.sub:Show()
      r.text:ClearAllPoints()
      r.text:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, 0)
      r.text:SetPoint("RIGHT", r.bank, "LEFT", -2, 0)
      r.text:SetText(ToName(k)) -- full "First Surname"
      local cname = c.className or (c.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[c.class]) or ""
      if other then
        r.sub:SetText(c.level and ("Level %s %s"):format(c.level, cname) or "|cff999999Favorite|r")
      elseif c.full then
        r.sub:SetText(("Level %s %s"):format(c.level or "?", cname))
      else
        r.sub:SetText("|cffff8040Log in on this alt once to get its surname|r")
      end
      local col = RAID_CLASS_COLORS and c.class and RAID_CLASS_COLORS[c.class]
      if col then
        r.text:SetTextColor(col.r, col.g, col.b)
        r.fill:SetColorTexture(col.r, col.g, col.b, 0.22)
        r.edge:SetColorTexture(col.r, col.g, col.b, 0.9)
      else
        r.text:SetTextColor(1, 1, 1)
        r.fill:SetColorTexture(0.5, 0.5, 0.5, 0.22)
        r.edge:SetColorTexture(0.5, 0.5, 0.5, 0.9)
      end
      local tc = CLASS_ICON_TCOORDS and c.class and CLASS_ICON_TCOORDS[c.class]
      if tc then
        r.icon:SetTexture(CLASS_TEX)
        r.icon:SetTexCoord(tc[1], tc[2], tc[3], tc[4])
      elseif other then
        r.icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_1")
        r.icon:SetTexCoord(0, 1, 0, 1)
      else
        r.icon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
      end
      r.pin:SetShown(not other and idx >= pinStart and idx < pinStart + nPinned)
      r.bank:SetShown(DB.bank[k] and true or false)
      r.def:SetShown(DB.default == k)
      r:Show()
    else
      r.key = nil
      r:Hide()
    end
  end
  empty:SetShown(nAlts == 0 and nOthers == 0)
  title:SetText("Send to")
end

-- Drag to reorder pinned characters
local dragKey
local marker = panel:CreateTexture(nil, "OVERLAY")
marker:SetColorTexture(1, 0.82, 0, 0.9)
marker:SetSize(W - 16, 2)
marker:Hide()

local function DropSlot() -- 0..nPinned = insert after that many pinned
  local _, y = GetCursorPosition()
  y = y / panel:GetEffectiveScale()
  local top = rows[1]:GetTop() or 0
  local b = floor((top - y) / ROWH + 0.5) + offset -- boundary below list[b]
  return max(0, min(nPinned, b - (pinStart - 1)))
end

local function DragUpdate()
  if not dragKey then return end
  local rowsAbove = DropSlot() + (pinStart - 1) - offset
  marker:ClearAllPoints()
  marker:SetPoint("TOPLEFT", rows[1], "TOPLEFT", 0, -rowsAbove * ROWH + 1)
  marker:SetShown(rowsAbove >= 0 and rowsAbove <= NROWS)
end

local function DragFinish()
  if not dragKey then return end
  local p = DropSlot()
  local vis = {}
  for i = 1, nPinned do vis[i] = list[pinStart + i - 1] end
  local from = IndexOf(vis, dragKey)
  if from then
    table.remove(vis, from)
    if p >= from then p = p - 1 end
    table.insert(vis, p + 1, dragKey)
    local seen, pins = {}, {}
    for _, k in ipairs(vis) do pins[#pins + 1] = k; seen[k] = true end
    for _, k in ipairs(DB.pins) do if not seen[k] then pins[#pins + 1] = k end end
    DB.pins = pins
  end
  dragKey = nil
  marker:Hide()
  panel:SetScript("OnUpdate", nil)
  Refresh()
end

for i = 1, NROWS do
  local r = CreateFrame("Button", nil, panel)
  r:SetSize(W - 16, TILEH)
  r:SetPoint("TOPLEFT", 8, -30 - (i - 1) * ROWH)
  r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  r:RegisterForDrag("LeftButton")

  -- Filled tile: class-colored fill with a colored strip on the left edge
  r.fill = r:CreateTexture(nil, "BACKGROUND")
  r.fill:SetAllPoints()
  r.edge = r:CreateTexture(nil, "BORDER")
  r.edge:SetPoint("TOPLEFT")
  r.edge:SetPoint("BOTTOMLEFT")
  r.edge:SetWidth(3)
  local hl = r:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.12)

  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(TILEH - 6, TILEH - 6)
  r.icon:SetPoint("LEFT", 6, 0)

  r.pin = r:CreateTexture(nil, "OVERLAY")
  r.pin:SetSize(12, 12)
  r.pin:SetPoint("TOPLEFT", r.icon, "TOPLEFT", -4, 4)
  r.pin:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_1")

  r.def = r:CreateTexture(nil, "ARTWORK")
  r.def:SetSize(14, 14)
  r.def:SetPoint("RIGHT", -4, 0)
  r.def:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")

  r.bank = r:CreateTexture(nil, "ARTWORK")
  r.bank:SetSize(14, 14)
  r.bank:SetPoint("RIGHT", r.def, "LEFT", -2, 0)
  r.bank:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
  r.bank:SetTexCoord(0.08, 0.92, 0.08, 0.92)

  r.text = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  r.text:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, 0)
  r.text:SetPoint("RIGHT", r.bank, "LEFT", -2, 0)
  r.text:SetJustifyH("LEFT")
  r.text:SetWordWrap(false)

  r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.sub:SetPoint("BOTTOMLEFT", r.icon, "BOTTOMRIGHT", 6, 0)
  r.sub:SetPoint("RIGHT", r.bank, "LEFT", -2, 0)
  r.sub:SetJustifyH("LEFT")
  r.sub:SetWordWrap(false)
  r.sub:SetTextColor(0.85, 0.85, 0.85)

  r:SetScript("OnClick", function(self, btn)
    if not self.key or (self.dragEnd and GetTime() - self.dragEnd < 0.3) then return end
    if btn == "RightButton" then OpenMenu(self) else menu:Hide(); SetTo(self.key) end
  end)
  r:SetScript("OnDragStart", function(self)
    local idx = self.key and IndexOf(list, self.key)
    if idx and idx >= pinStart and idx < pinStart + nPinned and nPinned > 1 then
      menu:Hide()
      dragKey = self.key
      panel:SetScript("OnUpdate", DragUpdate)
    end
  end)
  r:SetScript("OnDragStop", function(self)
    if dragKey then self.dragEnd = GetTime(); DragFinish() end
  end)
  rows[i] = r
end

panel:SetScript("OnMouseWheel", function(_, d)
  offset = offset - d * 3
  Refresh()
end)

-- Own right-click menu
menu = CreateFrame("Frame", nil, UIParent, TEMPLATE)
menu:SetFrameStrata("FULLSCREEN_DIALOG")
menu:SetClampedToScreen(true)
menu:EnableMouse(true)
if menu.SetBackdrop then
  menu:SetBackdrop(BACKDROP)
  menu:SetBackdropColor(0, 0, 0, 0.95)
end
menu:Hide()
menu.items = {}
for i = 1, 5 do
  local b = CreateFrame("Button", nil, menu)
  b:SetSize(170, 18)
  b:SetPoint("TOPLEFT", 8, -8 - (i - 1) * 18)
  b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.text:SetPoint("LEFT", 4, 0)
  b:SetScript("OnClick", function(self)
    menu:Hide()
    if self.fn then self.fn() end
    Refresh()
  end)
  menu.items[i] = b
end

function OpenMenu(row)
  local k = row.key
  local pinned = IndexOf(DB.pins, k)
  local opts
  if IsOther(k) then
    opts = {
      { DB.default == k and "Stop filling To by default" or "Fill To field by default", function()
          if DB.default == k then DB.default = nil else DB.default = k; FillDefault() end
        end },
      { "Remove from Favorites", function()
          DB.others[k] = nil
          if DB.default == k then DB.default = nil end
        end },
      { "|cff808080Cancel|r", nil },
    }
  else
  opts = {
    { pinned and "Unpin" or "Pin to top", function()
        if pinned then table.remove(DB.pins, pinned) else DB.pins[#DB.pins + 1] = k end
      end },
    { DB.bank[k] and "Unmark banking alt" or "Mark as banking alt", function()
        if DB.bank[k] then
          DB.bank[k] = nil
          if DB.default == k then DB.default = nil end
        else
          DB.bank[k] = true
        end
      end },
    { DB.default == k and "Stop filling To by default" or "Fill To field by default", function()
        if DB.default == k then DB.default = nil else DB.default = k; DB.bank[k] = true; FillDefault() end
      end },
    { "Hide from list", function()
        DB.hidden[k] = true
        Print(ToName(k) .. " hidden. Type /nezzmail unhide to bring hidden characters back.")
      end },
    { "|cff808080Cancel|r", nil },
  }
  end
  for i, b in ipairs(menu.items) do
    local o = opts[i]
    if o then
      b.text:SetText(o[1])
      b.fn = o[2]
      b:Show()
    else
      b.fn = nil
      b:Hide()
    end
  end
  menu:SetSize(186, 16 + #opts * 18)
  menu:ClearAllPoints()
  menu:SetPoint("TOPLEFT", row, "TOPRIGHT", 6, 4)
  menu:Show()
end

---------------------------------------------------------------------------
-- Star beside the To field: save a player who isn't an alt to Favorites
---------------------------------------------------------------------------
local STAR_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1"

local function UnitFull(unit)
  if not UnitExists(unit) or not UnitIsPlayer(unit) or not UnitFullName then return end
  local a, b = UnitFullName(unit)
  if issecretvalue and (issecretvalue(a) or issecretvalue(b)) then return end
  if not a or a == "" then return end
  if b and b ~= "" and b ~= myRealm then return a .. " " .. b end
  return a
end

-- Remember a player's class (for colored names in the summary), and fill in
-- class and level for a favorite. Used for target, mouseover and group members.
local function Remember(name, class)
  if type(name) ~= "string" or type(class) ~= "string" or name == "" or class == "" then return end
  if issecretvalue and (issecretvalue(name) or issecretvalue(class)) then return end
  local n = Norm(name)
  if n == "" then return end
  local e = DB.seen[n]
  if not e then e = {}; DB.seen[n] = e end
  e.class, e.t = class, time()
  if name:find(" ") or not e.name then e.name = name end
end

local function Learn(unit)
  local name = UnitFull(unit)
  if not name then return end
  local className, class = UnitClass(unit)
  if issecretvalue and (issecretvalue(class) or issecretvalue(className)) then return end
  Remember(name, class)
  local o = DB.others[OtherKey(name)]
  if not o then return end
  o.full, o.class, o.className, o.level = name, class, className, UnitLevel(unit)
  if panel:IsShown() then Refresh() end
end

local function AltFor(name)
  local n = Trim(name):lower()
  for k, c in pairs(DB.chars) do
    if ToName(k):lower() == n or (c.full and c.full:lower() == n) or k:lower() == n then return k end
  end
end

local function Capitalize(s)
  return (s:gsub("^%l", string.upper):gsub(" %l", string.upper))
end

local STAR_SIZE = 12
local star = CreateFrame("Button", nil, UIParent)
star:SetSize(STAR_SIZE, STAR_SIZE)
star:SetFrameStrata("DIALOG")
star:Hide()
star.tex = star:CreateTexture(nil, "ARTWORK")
star.tex:SetAllPoints()
star.tex:SetTexture(STAR_TEX)
local starHL = star:CreateTexture(nil, "HIGHLIGHT")
starHL:SetAllPoints()
starHL:SetTexture(STAR_TEX)
starHL:SetBlendMode("ADD")
starHL:SetAlpha(0.5)
-- Own hover label (we never write to GameTooltip)
star.label = CreateFrame("Frame", nil, star, TEMPLATE)
star.label:SetFrameStrata("TOOLTIP")
star.label:SetPoint("BOTTOMLEFT", star, "TOPRIGHT", 0, 2)
if star.label.SetBackdrop then
  star.label:SetBackdrop(BACKDROP)
  star.label:SetBackdropColor(0, 0, 0, 0.95)
end
star.label.text = star.label:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
star.label.text:SetPoint("CENTER")
star.label:Hide()

local STAR_TIPS = {
  empty = "Type a name in the To field, then click to save it to Favorites",
  add = "Save %s to Favorites",
  fav = "Remove %s from Favorites",
  alt = "%s is one of your alts",
}

local function StarState()
  local box = SendMailNameEditBox
  local text = box and Trim(box:GetText()) or ""
  if text == "" then return "empty", text end
  if AltFor(text) then return "alt", text end
  if DB.others[OtherKey(text)] then return "fav", text end
  return "add", text
end

local function UpdateStar()
  local state, text = StarState()
  star.state, star.name = state, text
  star.tex:SetDesaturated(state ~= "fav")
  star.tex:SetAlpha((state == "fav" and 1) or (state == "add" and 0.8) or 0.35)
  if star.label:IsShown() then
    star.label.text:SetText(STAR_TIPS[state]:format(text))
    star.label:SetSize(star.label.text:GetStringWidth() + 16, 22)
  end
end

local function PositionStar()
  local box = SendMailNameEditBox
  if not box then star:Hide(); return end
  local r, b, t = box:GetRight(), box:GetBottom(), box:GetTop()
  if not r or not b or not t then return end
  local s = box:GetEffectiveScale() / UIParent:GetEffectiveScale()
  -- Just outside the right end of the To box, kept small and tight to the box so
  -- the postage cost to its right has room.
  local x, y = floor(r * s + 1), floor((b + t) / 2 * s)
  if x ~= star.x or y ~= star.y then
    star.x, star.y = x, y
    star:ClearAllPoints()
    star:SetPoint("LEFT", UIParent, "BOTTOMLEFT", x, y)
  end
  star:Show()
end

star:SetScript("OnEnter", function() star.label:Show(); UpdateStar() end)
star:SetScript("OnLeave", function() star.label:Hide() end)
star:SetScript("OnClick", function()
  local state, text = StarState()
  if state == "add" then
    local k = OtherKey(text)
    DB.others[k] = { full = Capitalize(text) }
    Learn("target")
    Print("Saved " .. DB.others[k].full .. " to Favorites.")
  elseif state == "fav" then
    local k = OtherKey(text)
    Print("Removed " .. (DB.others[k].full or text) .. " from Favorites.")
    DB.others[k] = nil
    if DB.default == k then DB.default = nil end
  elseif state == "alt" then
    Print(text .. " is already in your Alts list.")
  end
  UpdateStar()
  Refresh()
end)

panel:SetScript("OnHide", function()
  menu:Hide()
  dragKey = nil
  marker:Hide()
  panel:SetScript("OnUpdate", nil)
end)

-- Keep the panel beside the mail frame using screen coordinates (no anchoring to Blizzard frames).
-- Hide button on the panel, and a small tab beside the mailbox to bring it back.
local function ArrowButton(parent, page)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(24, 24)
  b:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. page .. "-Up")
  b:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. page .. "-Down")
  b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
  return b
end

local hideBtn = ArrowButton(panel, "PrevPage")
hideBtn:SetPoint("TOPRIGHT", -5, -4)

local cog = CreateFrame("Button", nil, panel)
cog:SetSize(16, 16)
cog:SetPoint("RIGHT", hideBtn, "LEFT", -2, 0)
cog:SetNormalTexture("Interface\\Icons\\Trade_Engineering")
cog:GetNormalTexture():SetTexCoord(0.08, 0.92, 0.08, 0.92)
cog:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
cog:SetScript("OnClick", function() if OpenOptions then OpenOptions() end end)
hideBtn:SetScript("OnClick", function()
  DB.panelHidden = true
  panel:Hide()
end)

local tab = CreateFrame("Frame", nil, UIParent, TEMPLATE)
tab:SetSize(34, 34)
tab:SetFrameStrata("DIALOG")
if tab.SetBackdrop then
  tab:SetBackdrop(BACKDROP)
  tab:SetBackdropColor(0, 0, 0, 0.9)
end
tab:Hide()
local showBtn = ArrowButton(tab, "NextPage")
showBtn:SetPoint("CENTER")
showBtn:SetScript("OnClick", function()
  DB.panelHidden = nil
  tab:Hide()
  panel:Show()
  Refresh()
end)

-- Keep the panel (or tab) beside the mail frame using screen coordinates.
local function Position()
  local r, t = MailFrame:GetRight(), MailFrame:GetTop()
  if not r or not t then return end
  local s = MailFrame:GetEffectiveScale() / UIParent:GetEffectiveScale()
  local x, y = floor(r * s + 2), floor(t * s)
  if x ~= panel.x or y ~= panel.y then
    panel.x, panel.y = x, y
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
    tab:ClearAllPoints()
    tab:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
  end
end

local sendWasOpen = false
local CloseMailbox -- defined with the events below
local hiddenTicks = 0

local function Tick()
  -- Backup for MAIL_CLOSED: the mail window has been gone for half a second.
  if MailFrame and not MailFrame:IsShown() then
    hiddenTicks = hiddenTicks + 1
    if hiddenTicks >= 3 and CloseMailbox then CloseMailbox("mail window hidden") end
  else
    hiddenTicks = 0
  end
  local onSend = MailFrame and MailFrame:IsShown() and SendMailFrame and SendMailFrame:IsShown()
  if onSend then
    Position()
    if not sendWasOpen then
      sendWasOpen = true
      offset = 0
      StartDefaultFill()
    end
    if GetTime() < fillUntil then FillDefault() end
    if DB.panelHidden then
      if panel:IsShown() then panel:Hide() end
      tab:Show()
    else
      tab:Hide()
      if not panel:IsShown() then panel:Show(); Refresh() end
    end
    PositionStar()
    UpdateStar()
    UpdateSubject()
  else
    sendWasOpen = false
    panel:Hide()
    tab:Hide()
    star:Hide()
  end
end

local poll = CreateFrame("Frame")
poll:Hide()
poll.t = 0
poll:SetScript("OnUpdate", function(self, e)
  self.t = self.t + e
  if self.t < 0.2 then return end
  self.t = 0
  local ok, err = pcall(Tick)
  if not ok then Report("the mail window update", err) end
end)

---------------------------------------------------------------------------
-- Transaction tracking
---------------------------------------------------------------------------
local S, seen, pendingSend, lastTake, ah, lastMoney
local inbox = {}               -- snapshot of the inbox, taken on every MAIL_INBOX_UPDATE
local moneyIn, moneyOut = {}, {} -- expected gold changes, settled against real PLAYER_MONEY changes
local reported = {}

local function Dbg(msg)
  if DB and DB.debug then Print("|cff999999" .. msg .. "|r") end
end

-- Show an error in chat once per session (every time in debug mode) instead of hiding it.
function Report(where, err)
  if (DB and DB.debug) or not reported[where] then
    reported[where] = true
    Print(("problem in %s: %s"):format(where, tostring(err)))
  end
end

local function Secret(v) return issecretvalue and issecretvalue(v) or false end
local function Num(v) if Secret(v) then return 0 end return tonumber(v) or 0 end
local function Str(v) if Secret(v) or type(v) ~= "string" then return "" end return v end

-- Item links by name. Auction sale receipts only give the item's name, so links are learned
-- from your bags while the auction house is open (before you post) and from mail items.
local function LearnLink(link)
  if type(link) ~= "string" or Secret(link) then return end
  local name = link:match("|h%[(.-)%]|h")
  if name and name ~= "" then DB.links[name:lower()] = link:match("|c%x+|Hitem:[^|]+|h%[.-%]|h|r") or link end
end

local function LinkFor(name)
  if type(name) ~= "string" or name == "" then return name end
  local link = DB.links[name:lower()]
  if link then return link end
  if GetItemInfo then
    local ok, _, l = pcall(GetItemInfo, name)
    if ok and type(l) == "string" and not Secret(l) then return l end
  end
  return name
end

-- The bags to look in: backpack and bags 0-4, plus the reagent bag (slot 5 on clients that
-- have one) unless turned off in Options (opt.reagentBag).
local REAGENT_BAG = (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or ((NUM_BAG_SLOTS or 4) + 1)
local function BagList(all)
  local t = {}
  for bag = 0, NUM_BAG_SLOTS or 4 do t[#t + 1] = bag end
  if all or not DB or DB.opt.reagentBag ~= false then t[#t + 1] = REAGENT_BAG end
  return t
end

local function LearnBags()
  local slots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
  local getLink = C_Container and C_Container.GetContainerItemLink or GetContainerItemLink
  if not slots or not getLink then return end
  for _, bag in ipairs(BagList(true)) do
    for slot = 1, slots(bag) or 0 do LearnLink(getLink(bag, slot)) end
  end
end

---------------------------------------------------------------------------
-- Attach buttons: one row above the panel ("Attach all Cloth", ...)
---------------------------------------------------------------------------
-- Categories of unbound items, chosen in Options (DB.opt.unbound[key]). Each ticked one gets its
-- own button (Trade goods shows the trade goods buttons instead), and the "unbound items" button
-- attaches all the ticked ones. Quest items, junk and profession tools are never attached.
local UNBOUND_KINDS = {
  { key = "gear", label = "BoE gear", on = true, icon = "INV_Chest_Chain" },
  { key = "trade", label = "Trade goods", on = true },
  { key = "magescrolls", label = "Mage scrolls", on = true, icon = "INV_Scroll_05" },
  { key = "writs", label = "Writs", on = true, icon = "INV_Scroll_02" },
  { key = "recipes", label = "Recipes", on = true, icon = "INV_Scroll_03" },
  { key = "gems", label = "Gems", on = true, icon = "INV_Misc_Gem_01" },
  { key = "bags", label = "Bags", on = true, icon = "INV_Misc_Bag_10" },
  { key = "crates", label = "Crates and lockboxes", on = true, icon = "INV_Box_01" },
  { key = "food", label = "Food and drink", on = false, icon = "INV_Drink_07" },
  { key = "potions", label = "Potions and flasks", on = false, icon = "INV_Potion_51" },
  { key = "consumables", label = "Other consumables", on = false, icon = "INV_Misc_Bandage_15" },
  { key = "classreagents", label = "Class reagents, poisons", on = false, icon = "INV_Misc_Ankh" },
  { key = "ammo", label = "Arrows and bullets", on = false, icon = "INV_Ammo_Arrow_02" },
  { key = "other", label = "Everything else", on = true, icon = "INV_Misc_QuestionMark" },
}
local NEVER_SENT = { tools = "profession tool", quest = "quest item", junk = "junk" }

do
  -- Trade goods (item class 7) by subclass. The English subtype names are a fallback
  -- in case Forever numbers the subclasses differently.
  local CATS = {
    -- itemNames: for clients that file every trade good as plain "Trade Goods" (as the original
    -- game did), the item's own name decides.
    { label = "Cloth", sub = 5, names = { Cloth = true }, icon = "Trade_Tailoring",
      itemNames = { "[Cc]loth$", "^Bolt of " } },
    { label = "Leather", sub = 6, names = { Leather = true }, icon = "INV_Misc_LeatherScrap_03",
      itemNames = { "Leather", " Hide$", " Scales?$" } },
    { label = "Metal & Stone", sub = 7, names = { ["Metal & Stone"] = true }, icon = "Trade_Mining",
      itemNames = { " Ore$", " Bar$", "^Rough Stone$", "^Coarse Stone$", "^Heavy Stone$", "^Solid Stone$",
        "^Dense Stone$", "^Elemental Flux$" } },
    { label = "Herbs", sub = 9, names = { Herb = true, Herbs = true }, icon = "Trade_Herbalism" },
    { label = "Enchanting", sub = 12, names = { Enchanting = true }, icon = "Trade_Engraving",
      itemNames = { " Dust$", " Essence$", "[^d] Shard$", "^Nexus Crystal$" } }, -- not "Blood Shard"
    { label = "Cooking", sub = 8, names = { Cooking = true, Meat = true }, icon = "INV_Misc_Food_15",
      itemNames = { "Meat$", " Flank$", " Haunch$", " Ribs?$", " Egg$", "^Chunk of ", " Steak$", "Venison",
        " Wing$", "Tenderloin", " Liver$", " Snout$", " Flesh$", " Spider Leg$", "Lizard Tail$", "Intestines$",
        "Spices$", "^Deviate Fish$", "Murloc Fin$", "Crawler Claw$" } },
    { label = "Other trade goods", other = true, icon = "INV_Misc_Gear_01" },
  }
  local OTHER = CATS[#CATS]
  for _, c in ipairs(CATS) do c.trade = true end
  -- One button per unbound category (except Trade goods, which the buttons above cover).
  local KINDCAT = {}
  for _, k in ipairs(UNBOUND_KINDS) do
    if k.key ~= "trade" then
      local c = { label = k.label, kind = k.key, icon = k.icon }
      CATS[#CATS + 1] = c
      KINDCAT[k.key] = c
    end
  end
  -- Everything ticked in Options that isn't soulbound.
  local ALL = { label = "unbound items", tip = "Attach everything unbound that's ticked in Options",
    tip2 = "Right-click: choose the categories", all = true, icon = "INV_Misc_Bag_08", fixedIcon = true }
  CATS[#CATS + 1] = ALL

  -- Shown when ticked in Options (trade goods buttons follow the Trade goods tick).
  local function Ticked(c)
    local inc = DB.opt.unbound
    if c.all then return true end
    if c.trade then return inc.trade end
    return inc[c.kind]
  end
  local GetInfo = C_Container and C_Container.GetContainerItemInfo or GetContainerItemInfo
  local NumSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
  local Pickup = C_Container and C_Container.PickupContainerItem or PickupContainerItem

  local function Plain(v) if v ~= nil and not Secret(v) then return v end end

  -- Herbs by item ID, so they're found whatever class or subclass Forever files them under
  -- (some clients list herbs as plain "Trade Goods" or under Miscellaneous).
  local HERB_IDS = {}
  for _, id in ipairs({ 765, 785, 2447, 2449, 2450, 2452, 2453, 3355, 3356, 3357, 3358, 3369,
    3818, 3819, 3820, 3821, 4625, 8153, 8831, 8836, 8838, 8839, 8845, 8846, 13463, 13464,
    13465, 13466, 13467, 13468, 19726 }) do HERB_IDS[id] = true end
  local HERBS
  for _, c in ipairs(CATS) do if c.label == "Herbs" then HERBS = c end end
  local function IsHerb(link, subType)
    local id = tonumber(link:match("item:(%d+)"))
    return (id and HERB_IDS[id]) or (type(subType) == "string" and subType:find("Herb") ~= nil)
  end

  local function CatOf(link)
    if type(link) ~= "string" or not GetItemInfoInstant then return end
    local ok, _, itemType, subType, _, _, classID, subID = pcall(GetItemInfoInstant, link)
    if not ok then return end
    itemType, subType, classID, subID = Plain(itemType), Plain(subType), Plain(classID), Plain(subID)
    if IsHerb(link, subType) then return HERBS end
    if classID ~= 7 and itemType ~= "Trade Goods" and itemType ~= "Tradeskill" then return end
    for _, c in ipairs(CATS) do
      if c.sub and (subID == c.sub or (subType and c.names[subType])) then return c end
    end
    -- Only the generic "Trade Goods" subclass (as the original game filed most of them) goes by the
    -- item's name. A real subclass such as "Other" or "Parts" is trusted, and "Waylaid Supplies: …"
    -- style names (packages of something) never match.
    local name = link:match("%[(.-)%]")
    if name and (subID == 0 or subID == nil) and not name:find(":") then
      for _, c in ipairs(CATS) do
        if c.itemNames then for _, pat in ipairs(c.itemNames) do if name:find(pat) then return c end end end
      end
    end
    return OTHER
  end

  -- Profession tools: by item ID, and by name for any we've missed.
  local TOOL_IDS = {}
  for _, id in ipairs({ 2901, 756, 778, 1819, 1893, 1959, 9465, 20723, -- mining picks
    5956, 7005, 12709, 19901, 6219, 10498, 4471, 5060, 9149, -- hammer, skinning knives, spanners, tinder, thieves' tools, stone
    6218, 6339, 11130, 11145, 16207, -- enchanting rods
    6256, 6365, 6366, 6367, 12225, 19022, 19970 }) do TOOL_IDS[id] = true end -- fishing poles
  local TOOL_NAMES = { "Mining Pick", "Blacksmith Hammer", "Skinning Knife", "Spanner",
    "^Runed .+ Rod$", "Fishing Pole", "Flint and Tinder", "Thieves' Tools" }
  -- Class reagents (ankhs, powders, candles, runes, seeds, shards ...) by item ID; any other
  -- item of the Reagent class counts too, and rogue poisons by name.
  local CLASS_REAGENT_IDS = {}
  for _, id in ipairs({ 17030, 17056, 17057, 17058, -- shaman: Ankh, Light Feather, Shiny Fish Scales, Fish Oil
    17020, 17031, 17032, -- mage: Arcane Powder, Rune of Teleportation, Rune of Portals
    17033, 21177, -- paladin: Symbol of Divinity, Symbol of Kings
    17028, 17029, -- priest: Holy Candle, Sacred Candle
    6265, 5565, 16583, -- warlock: Soul Shard, Infernal Stone, Demonic Figurine
    5140, 5530, -- rogue: Flash Powder, Blinding Powder
    17034, 17035, 17036, 17037, 17038, 17026, 17021, 22147, 22148, -- druid: seeds, Wild Thornroot, Wild Berries
  }) do CLASS_REAGENT_IDS[id] = true end
  local CRATE_NAMES = { "Crate", "Lockbox", "Lock Box", "Strongbox", "Junkbox", "Footlocker", "Coffer", "Chest$", "Trunk", "Cache" }
  local function Matches(name, list)
    if not name then return end
    for _, pat in ipairs(list) do if name:find(pat) then return true end end
  end

  -- Which UNBOUND_KINDS entry an item belongs to.
  local function KindOf(link, itemID, quality, hasLoot)
    local name = link:match("%[(.-)%]")
    local itemType, subType, classID, subID
    if GetItemInfoInstant then
      local ok, _, t, st, _, _, cid, sid = pcall(GetItemInfoInstant, link)
      if ok then itemType, subType, classID, subID = Plain(t), Plain(st), Plain(cid), Plain(sid) end
    end
    if TOOL_IDS[itemID] or (classID ~= 9 and Matches(name, TOOL_NAMES)) then return "tools" end -- not "Plans: … Hammer"
    if IsHerb(link, subType) then return "trade" end -- herbs follow the Trade goods tick
    -- Forever's undeciphered mage scrolls: "Scroll: KWYJIBO" (the gibberish is in capitals;
    -- ordinary scrolls are "Scroll of ..."). Season of Discovery also used "Spell Notes: ...".
    if name and (name:find("^Scroll: [^%l]+$") or name:find("^Spell Notes: [^%l]+$")) then return "magescrolls" end
    -- Forever's crafting orders: "Craftsman's Writ: <item>" (consumables that start a quest,
    -- sold on the auction house) and the world-drop "Sealed Writ" they come out of.
    -- Any name with the word "Writ" (whatever the apostrophe or wording).
    if name and (name:find("%f[%a]Writ%f[%A]") or name:find("%f[%a]Writ$")) then return "writs" end
    if CLASS_REAGENT_IDS[itemID] or classID == 5 or itemType == "Reagent"
      or (classID == 0 and name and (name:find(" Poison$") or name:find(" Poison [IVX]+$"))) then
      return "classreagents"
    end
    if classID == 6 or itemType == "Projectile" then return "ammo" end
    if quality == 0 then return "junk" end
    if classID == 12 or itemType == "Quest" then return "quest" end
    local gear = classID == 2 or classID == 4
    if hasLoot or (not gear and classID ~= 9 and not (name and name:find("Key")) and Matches(name, CRATE_NAMES)) then
      return "crates" -- not recipes ("Plans: … Chest") or keys ("… Coffer Key")
    end
    if gear then return "gear" end
    if classID == 9 then return "recipes" end
    if classID == 3 then return "gems" end
    if classID == 1 or classID == 11 then return "bags" end -- 11: quivers and ammo pouches
    if classID == 7 then return "trade" end
    if classID == 0 then
      if subID == 5 or subType == "Food & Drink" then return "food" end
      -- Food and drink by the effect they give, first: Forever files some ales, raw fish and
      -- rations alongside the potions, or as plain "Consumable".
      local GetSpell = (C_Item and C_Item.GetItemSpell) or GetItemSpell
      if GetSpell then
        local okS, spell = pcall(GetSpell, link)
        spell = okS and Plain(spell)
        if type(spell) == "string" and (spell == "Food" or spell == "Drink" or spell:find("Refreshment") or spell == "Food & Drink") then
          return "food"
        end
      end
      local potionName = name and (name:find("Potion") or name:find("Elixir") or name:find("Flask")
        or name:find("Draught") or name:find("Remedy") or name:find("Tonic"))
      if subID == 1 or subID == 2 or subType == "Potion" or subType == "Elixir" then return "potions" end
      -- Forever files ales, rum, fish, tea and mana gems in the flask subclass too: there, and for
      -- plain "Consumable" (as the original game filed everything), only potion-like names count.
      if potionName then return "potions" end
      return "consumables"
    end
    return "other"
  end

  -- link, locked, bound, icon, quality, hasLoot, itemID for one bag slot
  -- (new table API or the old list of returns)
  local function SlotInfo(bag, slot)
    local a, _, locked, quality, _, loot, link, _, _, itemID, bound = GetInfo(bag, slot)
    if type(a) == "table" then
      local t = a
      return Plain(t.hyperlink), Plain(t.isLocked) == true, Plain(t.isBound) == true, Plain(t.iconFileID),
        Plain(t.quality), Plain(t.hasLoot) == true, Plain(t.itemID)
    end
    return Plain(link), Plain(locked) == true, Plain(bound) == true, Plain(a), Plain(quality), Plain(loot) == true, Plain(itemID)
  end

  -- Every mailable stack of each category in your bags: stacks[cat] = { {bag, slot, locked}, ... }
  -- Your bank's containers: the main bank and its bags (or the newer bank tabs), and the
  -- reagent bank where there is one. Warband (account) bank tabs are left out.
  local function BankBags()
    local t, B = {}, Enum and Enum.BagIndex
    if B then
      if B.Bank then t[#t + 1] = B.Bank end
      for i = 1, 12 do
        if B["BankBag_" .. i] then t[#t + 1] = B["BankBag_" .. i] end
        if B["CharacterBankTab_" .. i] then t[#t + 1] = B["CharacterBankTab_" .. i] end
      end
      if B.Reagentbank then t[#t + 1] = B.Reagentbank end
    end
    if #t == 0 then
      t[1] = BANK_CONTAINER or -1
      local first = (NUM_BAG_SLOTS or 4) + 1
      for i = 0, (NUM_BANKBAGSLOTS or 7) - 1 do t[#t + 1] = first + i end
    end
    return t
  end

  local function ScanBags(bagList)
    local stacks, icons = {}, {}
    for _, c in ipairs(CATS) do stacks[c] = {} end
    if not GetInfo or not NumSlots then return stacks, icons end
    for _, bag in ipairs(bagList or BagList()) do
      for slot = 1, NumSlots(bag) or 0 do
        local ok, link, locked, bound, tex, quality, loot, itemID = pcall(SlotInfo, bag, slot)
        if ok and link and not bound then
          local c = CatOf(link)
          if c then
            local t = stacks[c]
            t[#t + 1] = { bag, slot, locked }
            icons[c] = icons[c] or tex
          end
          local inc = DB.opt.unbound
          local okK, kind = pcall(KindOf, link, itemID, quality, loot)
          if okK and inc and inc[kind] and not NEVER_SENT[kind] then
            local t = stacks[ALL]
            t[#t + 1] = { bag, slot, locked }
            local kc = KINDCAT[kind]
            if kc then
              t = stacks[kc]
              t[#t + 1] = { bag, slot, locked }
              icons[kc] = icons[kc] or tex
            end
          end
        end
      end
    end
    return stacks, icons
  end

  local function FreeSendSlot()
    for i = 1, MAXSEND do if not GetSendMailItem(i) then return i end end
  end

  local function Stacks(n) return n == 1 and "1 stack" or (n .. " stacks") end

  -- Attach one stack per step, so the game has time to attach each item before the next.
  local job
  local runner = CreateFrame("Frame")
  runner:Hide()

  local function Finish(msg)
    job = nil
    runner:Hide()
    if msg then Print(msg) end
    UpdateAttach()
  end

  local function Summary(j, extra)
    local msg
    if j.done > 0 then
      msg = "Attached " .. Stacks(j.done) .. " of " .. j.cat.label .. "."
      if j.failed > 0 then msg = msg .. " The game refused " .. Stacks(j.failed) .. "." end
    else
      msg = "Couldn't attach your " .. j.cat.label .. ": the game refused " .. Stacks(j.failed) .. "."
    end
    return extra and (msg .. " " .. extra) or msg
  end

  runner:SetScript("OnUpdate", function(self, elapsed)
    self.t = (self.t or 0) + elapsed
    if self.t < 0.1 then return end
    self.t = 0
    local j = job
    if not j then return self:Hide() end
    if not (SendMailFrame and SendMailFrame:IsShown()) then return Finish() end
    if CursorHasItem() then
      if j.pending then ClearCursor(); j.failed = j.failed + 1; j.pending = nil end -- the game refused it
      return
    end
    if j.pending then j.done = j.done + 1; j.pending = nil end
    local stacks = ScanBags()
    local nextOne, left = nil, 0
    for _, st in ipairs(stacks[j.cat]) do
      local k = st[1] * 1000 + st[2]
      if not j.tried[k] and not st[3] then
        left = left + 1
        nextOne = nextOne or st
      end
    end
    if not nextOne then return Finish(Summary(j)) end
    local free = FreeSendSlot()
    if not free then
      return Finish(Summary(j, ("The letter is full (%d items): %s left. Send this one, then click again.")
        :format(MAXSEND, Stacks(left))))
    end
    j.tried[nextOne[1] * 1000 + nextOne[2]] = true
    Pickup(nextOne[1], nextOne[2])
    if not CursorHasItem() then return end -- couldn't pick it up; try the next one
    ClickSendMailItemButton(free)
    j.pending = true
  end)

  -- Which buttons each item in the letter belongs to: inLetter[cat] = { slot, ... }
  local function LetterContents()
    local inLetter = {}
    for _, c in ipairs(CATS) do inLetter[c] = {} end
    local inc = DB.opt.unbound
    for i = 1, MAXSEND do
      local link = GetSendMailItemLink and GetSendMailItemLink(i)
      if type(link) == "string" and not Secret(link) then
        local c = CatOf(link)
        if c then local t = inLetter[c]; t[#t + 1] = i end
        local id = tonumber(link:match("item:(%d+)"))
        local quality
        if GetItemInfo then
          local ok, _, _, q = pcall(GetItemInfo, link)
          if ok then quality = Plain(q) end
        end
        local okK, kind = pcall(KindOf, link, id, quality, false)
        if okK and not NEVER_SENT[kind] then
          if KINDCAT[kind] then local t = inLetter[KINDCAT[kind]]; t[#t + 1] = i end
          if inc[kind] then local t = inLetter[ALL]; t[#t + 1] = i end
        end
      end
    end
    return inLetter
  end

  -- Take one category back out of the letter, one item per step (back to the bag slot it came from).
  local rjob
  local djob -- the bank deposit job (below)
  local remover = CreateFrame("Frame")
  remover:Hide()
  remover:SetScript("OnUpdate", function(self, elapsed)
    self.t = (self.t or 0) + elapsed
    if self.t < 0.1 then return end
    self.t = 0
    local j = rjob
    if not j or not (SendMailFrame and SendMailFrame:IsShown()) then rjob = nil; self:Hide(); return UpdateAttach() end
    local slots = LetterContents()[j.cat]
    local slot = slots[1]
    if not slot or j.steps > MAXSEND then
      rjob = nil
      self:Hide()
      if j.done > 0 then Print("Took " .. Stacks(j.done) .. " of " .. j.cat.label .. " out of the letter.") end
      return UpdateAttach()
    end
    j.steps = j.steps + 1
    ClickSendMailItemButton(slot, true) -- true: back to your bags
    if CursorHasItem() then ClearCursor() end -- clients that pick it up instead: drop it back in its bag slot
    if not GetSendMailItem(slot) then j.done = j.done + 1 end
  end)

  local function Remove(c)
    if job or rjob or djob then return end
    if InCombatLockdown and InCombatLockdown() then Print("Can't change attachments in combat."); return end
    if CursorHasItem() then Print("Put down the item on your cursor first."); return end
    rjob = { cat = c, done = 0, steps = 0 }
    remover.t = 1
    remover:Show()
  end

  local function Attach(c)
    if job or rjob or djob then return end
    if not (SendMailFrame and SendMailFrame:IsShown()) then return end
    if InCombatLockdown and InCombatLockdown() then Print("Can't attach items in combat."); return end
    if CursorHasItem() then Print("Put down the item on your cursor first."); return end
    local stacks = ScanBags()
    local any
    for _, st in ipairs(stacks[c]) do if not st[3] then any = true end end
    if not any then Print("No " .. c.label .. " in your bags to attach."); return end
    if not FreeSendSlot() then Print(("The letter is already full (%d items)."):format(MAXSEND)); return end
    job = { cat = c, tried = {}, done = 0, failed = 0 }
    runner.t = 1
    runner:Show()
  end

  -- At the bank or guild bank: deposit a category from your bags, one stack per step, the same
  -- way a right-click does. Every step checks the bank is still open (and no vendor is), so an
  -- item is never used, equipped or sold by mistake.
  local bankAt -- "bank", "guild" or nil
  local UseItem = C_Container and C_Container.UseContainerItem or UseContainerItem
  local function BankName() return bankAt == "guild" and "guild bank" or "bank" end
  local function SafeAtBank(where)
    return bankAt ~= nil and bankAt == (where or bankAt) and UseItem ~= nil
      and not (MerchantFrame and MerchantFrame:IsShown())
      and not (InCombatLockdown and InCombatLockdown())
  end

  local depositor = CreateFrame("Frame")
  depositor:Hide()
  local RefreshBank -- the bank strip's refresh, set below

  local function DepositDone(msg)
    djob = nil
    depositor:Hide()
    if msg then Print(msg) end
    if RefreshBank then RefreshBank() end
  end

  local function DepositSummary(j, extra)
    local msg
    if j.done > 0 then
      msg = j.withdraw and ("Took %s of %s out of the %s."):format(Stacks(j.done), j.cat.label, j.name)
        or ("Deposited %s of %s in the %s."):format(Stacks(j.done), j.cat.label, j.name)
      if j.failed > 0 then msg = msg .. " " .. Stacks(j.failed) .. " didn't move." end
    else
      msg = j.withdraw and ("Couldn't take your %s out of the %s."):format(j.cat.label, j.name)
        or ("Couldn't deposit your %s in the %s."):format(j.cat.label, j.name)
      if not extra and j.failed > 0 then
        extra = j.withdraw and "Your bags may be full." or ("The " .. j.name .. " may be full.")
      end
    end
    return extra and (msg .. " " .. extra) or msg
  end

  depositor:SetScript("OnUpdate", function(self, elapsed)
    self.t = (self.t or 0) + elapsed
    if self.t < 0.15 then return end
    self.t = 0
    local j = djob
    if not j then return self:Hide() end
    if not SafeAtBank(j.where) then return DepositDone(j.done > 0 and DepositSummary(j, "Stopped: the " .. j.name .. " closed.") or nil) end
    local p = j.pending
    if p then
      local ok, link, locked = pcall(SlotInfo, p[1], p[2])
      if not ok or link ~= p.link then
        j.done, j.pending, j.misses = j.done + 1, nil, 0 -- it went in
      elseif locked then
        if GetTime() - p.t < 3 then return end -- still moving
        j.failed, j.pending = j.failed + 1, nil
      else
        if GetTime() - p.t < 0.6 then return end
        j.failed, j.pending, j.misses = j.failed + 1, nil, j.misses + 1 -- it stayed in your bags
        if j.misses >= 3 then
          return DepositDone(DepositSummary(j, j.withdraw and "Your bags may be full." or ("The " .. j.name .. " may be full.")))
        end
      end
    end
    for _, st in ipairs((ScanBags(j.withdraw and BankBags() or nil))[j.cat]) do
      local k = st[1] * 1000 + st[2]
      if not j.tried[k] and not st[3] then
        j.tried[k] = true
        local ok, link = pcall(SlotInfo, st[1], st[2])
        if ok and link then
          UseItem(st[1], st[2])
          j.pending = { st[1], st[2], link = link, t = GetTime() }
          return
        end
      end
    end
    DepositDone(DepositSummary(j))
  end)

  local function Deposit(c, withdraw)
    if djob then return end
    if not SafeAtBank() then
      if InCombatLockdown and InCombatLockdown() then Print("Can't deposit items in combat.") end
      return
    end
    if CursorHasItem() then Print("Put down the item on your cursor first."); return end
    djob = { cat = c, where = bankAt, name = BankName(), withdraw = withdraw, tried = {}, done = 0, failed = 0, misses = 0 }
    depositor.t = 1
    depositor:Show()
  end

  -- A strip of category buttons. mode "mail": attach to the letter (or take back out);
  -- mode "bank": deposit in the bank or guild bank.
  local SIZE, GAP = 26, 2
  local function MakeStrip(name, parent, mode)
    local o = { perRow = 8, buttons = {} }
    local strip = CreateFrame("Frame", name, parent, TEMPLATE)
    o.strip = strip
    strip:SetSize(W, SIZE + 12)
    if strip.SetBackdrop then
      strip:SetBackdrop(BACKDROP)
      strip:SetBackdropColor(0, 0, 0, 0.9)
    end

    -- Own hover label (we never write to GameTooltip)
    local label = CreateFrame("Frame", nil, strip, TEMPLATE)
    label:SetFrameStrata("TOOLTIP")
    if label.SetBackdrop then
      label:SetBackdrop(BACKDROP)
      label:SetBackdropColor(0, 0, 0, 0.95)
    end
    label.text = label:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label.text:SetPoint("CENTER")
    label.text:SetJustifyH("LEFT")
    label:Hide()
    o.label = label

    local function ShowLabel(b)
      local c = b.cat
      local text
      if mode == "withdraw" then
        if b.n > 0 then
          text = ("%s\n|cffaaaaaa%s in your bank|r"):format(
            c.all and "Take everything unbound that's ticked out of the bank" or ("Take all " .. c.label .. " out of the bank"), Stacks(b.n))
        else
          text = "|cffaaaaaaNo " .. c.label .. " in your bank|r"
        end
        if c.all then text = text .. "\n|cffaaaaaaRight-click: choose the categories|r" end
      elseif mode == "bank" then
        if b.n > 0 then
          text = ("%s in the %s\n|cffaaaaaa%s in your bags|r"):format(
            c.all and "Deposit everything unbound that's ticked" or ("Deposit all " .. c.label), BankName(), Stacks(b.n))
        else
          text = "|cffaaaaaaNo " .. c.label .. " in your bags|r"
        end
        if c.all then text = text .. "\n|cffaaaaaaRight-click: choose the categories|r" end
      else
        if b.inLetter > 0 then
          text = ("Take the %s out of this letter\n|cffaaaaaa%s attached|r"):format(c.label, Stacks(b.inLetter))
        elseif b.n > 0 then
          text = ("%s\n|cffaaaaaa%s in your bags, up to %d items per letter|r")
            :format(c.tip or ("Attach all " .. c.label), Stacks(b.n), MAXSEND)
        else
          text = "|cffaaaaaaNo " .. c.label .. " in your bags|r"
        end
        if c.tip2 then text = text .. "\n|cffaaaaaa" .. c.tip2 .. "|r" end
      end
      label.text:SetText(text)
      label:SetSize(label.text:GetStringWidth() + 16, label.text:GetStringHeight() + 12)
      label:ClearAllPoints()
      label:SetPoint("BOTTOMLEFT", b, "TOPLEFT", 0, 4)
      label:Show()
    end
    o.ShowLabel = ShowLabel

    for i, c in ipairs(CATS) do
      local b = CreateFrame("Button", nil, strip)
      b:SetSize(SIZE, SIZE)
      b.icon = b:CreateTexture(nil, "ARTWORK")
      b.icon:SetAllPoints()
      b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
      b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
      -- Gold border while some of this category is in the letter.
      b.glow = b:CreateTexture(nil, "OVERLAY")
      b.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
      b.glow:SetBlendMode("ADD")
      b.glow:SetVertexColor(1, 0.82, 0.2)
      b.glow:SetPoint("CENTER")
      b.glow:SetSize(SIZE * 1.8, SIZE * 1.8)
      b.glow:Hide()
      b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
      b.count:SetPoint("BOTTOMRIGHT", -1, 1)
      b.letter = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
      b.letter:SetPoint("TOPLEFT", 1, -1)
      b.letter:SetTextColor(1, 0.82, 0.2)
      b.cat, b.n, b.inLetter, b.mode = c, 0, 0, mode
      b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
      b:SetScript("OnClick", function(_, btn)
        if btn == "RightButton" then
          if OpenOptions then OpenOptions("Item Categories") end
        elseif mode == "bank" then
          Deposit(c)
        elseif mode == "withdraw" then
          Deposit(c, true)
        elseif b.inLetter > 0 then
          Remove(c)
        else
          Attach(c)
        end
      end)
      b:SetScript("OnEnter", function() ShowLabel(b) end)
      b:SetScript("OnLeave", function() label:Hide() end)
      o.buttons[i] = b
    end

    -- A small settings button, always the last one in the strip: opens Options on the Item Categories page.
    local COG = 16
    local cog = CreateFrame("Button", nil, strip)
    cog:SetSize(COG, COG)
    cog.icon = cog:CreateTexture(nil, "ARTWORK")
    cog.icon:SetAllPoints()
    cog.icon:SetTexture("Interface\\Icons\\Trade_Engineering")
    cog.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    cog:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    cog:SetScript("OnClick", function() if OpenOptions then OpenOptions("Item Categories") end end)
    cog:SetScript("OnEnter", function()
      label.text:SetText("Settings\n|cffaaaaaaChoose the categories and these buttons' options|r")
      label:SetSize(label.text:GetStringWidth() + 16, label.text:GetStringHeight() + 12)
      label:ClearAllPoints()
      label:SetPoint("BOTTOMLEFT", cog, "TOPLEFT", 0, 4)
      label:Show()
    end)
    cog:SetScript("OnLeave", function() label:Hide() end)
    o.cog = cog

    -- Which buttons to show: ticked categories you have in your bags or in the letter
    -- (or every ticked one, if Options says so).
    local function Wanted(b)
      if not Ticked(b.cat) then return false end
      return DB.opt.showAllCats or b.n > 0 or b.inLetter > 0
    end

    -- Lay out from the bottom left, "everything unbound" always first: each row fills left to
    -- right and new rows go on top. The strip grows or shrinks to fit (hidden when empty).
    function o.Layout()
      local shown = {}
      local all = o.buttons[#o.buttons] -- "unbound items" is the last category
      if Wanted(all) then shown[1] = all else all:Hide() end
      for i = 1, #o.buttons - 1 do
        local b = o.buttons[i]
        if Wanted(b) then shown[#shown + 1] = b else b:Hide() end
      end
      if #shown == 0 then strip:Hide(); return false end
      local nButtons = #shown
      shown[#shown + 1] = cog -- takes the next slot, after the last button
      local per = o.perRow
      local rows = math.ceil(#shown / per)
      local cols = min(per, #shown)
      strip:SetSize(cols * (SIZE + GAP) - GAP + 12, rows * (SIZE + GAP) - GAP + 12) -- only as big as its buttons
      for i, b in ipairs(shown) do
        local row, col = floor((i - 1) / per), (i - 1) % per
        local inset = i > nButtons and floor((SIZE - COG) / 2) or 0 -- the smaller cog sits in the middle of its slot
        b:ClearAllPoints()
        b:SetPoint("BOTTOMLEFT", 6 + col * (SIZE + GAP) + inset, 6 + row * (SIZE + GAP) + inset)
        b:Show()
      end
      strip:Show()
      return true
    end

    -- Counts, what's in the letter, the layout and the icons.
    function o.Refresh(stacks, icons, inLetter)
      for _, b in ipairs(o.buttons) do
        local n = 0
        for _, st in ipairs(stacks[b.cat]) do if not st[3] then n = n + 1 end end -- locked = attached or moving
        b.n, b.inLetter = n, inLetter and #inLetter[b.cat] or 0
      end
      local any = o.Layout()
      for _, b in ipairs(o.buttons) do
        local n = b.n
        b.icon:SetTexture((not b.cat.fixedIcon and icons[b.cat]) or ("Interface\\Icons\\" .. b.cat.icon))
        local active = n > 0 or b.inLetter > 0
        b.icon:SetDesaturated(not active)
        b.icon:SetAlpha(active and 1 or 0.45)
        b.count:SetText(n > 0 and n or "")
        b.letter:SetText(b.inLetter > 0 and b.inLetter or "")
        b.glow:SetShown(b.inLetter > 0)
        if b:IsShown() and b:IsMouseOver() and label:IsShown() then ShowLabel(b) end
      end
      return any
    end
    return o
  end

  -- Above the Send Mail panel.
  local mailStrip = MakeStrip("NezzurMailAttach", panel, "mail")
  mailStrip.strip:SetPoint("BOTTOMLEFT", panel, "TOPLEFT", 0, 2)

  -- Refresh the mail buttons (on panel show, whenever your bags or the letter change, and when Options change).
  UpdateAttach = function()
    if panel:IsVisible() then
      local stacks, icons = ScanBags()
      mailStrip.Refresh(stacks, icons, LetterContents())
    end
    if RefreshBank then RefreshBank() end
  end
  panel:HookScript("OnShow", function() UpdateAttach() end)

  -- While the bank or guild bank is open: deposit buttons on top of your bags (Bagnon's bag
  -- window or the game's bags), and at the bank, withdraw buttons on top of the bank window.
  -- Placed by screen coordinates and followed every frame, so they move with the window.
  local bankStrip = MakeStrip("NezzurMailDeposit", UIParent, "bank")
  local takeStrip = MakeStrip("NezzurMailWithdraw", UIParent, "withdraw")
  for _, o in ipairs({ bankStrip, takeStrip }) do
    o.strip:SetFrameStrata("DIALOG")
    o.strip:Hide()
  end

  local function BagnonWindow(id)
    local B = _G.Bagnon
    local F = type(B) == "table" and B.Frames
    if type(F) ~= "table" or type(F.Get) ~= "function" then return end
    local ok, f = pcall(F.Get, F, id)
    if ok and type(f) == "table" and f[0] and f.IsShown and f:IsShown() then return f end
  end

  local function GameBags()
    if ContainerFrameCombinedBags and ContainerFrameCombinedBags:IsShown() then return ContainerFrameCombinedBags end
    local best
    for i = 1, NUM_CONTAINER_FRAMES or 13 do
      local f = _G["ContainerFrame" .. i]
      if f and f:IsShown() and f:GetTop() and (not best or f:GetTop() > best:GetTop()) then best = f end
    end
    return best
  end

  local function BagsHost()
    if not bankAt or DB.opt.bankButtons == false then return end
    return BagnonWindow("inventory") or GameBags()
  end

  local function BankWindowHost()
    if bankAt ~= "bank" or DB.opt.bankButtons == false then return end
    return BagnonWindow("bank") or (BankFrame and BankFrame:IsShown() and BankFrame) or nil
  end

  -- Put a strip on top of its window; only touches the strip when the window has moved.
  local function Place(o, host)
    local strip = o.strip
    local l, t, w = host:GetLeft(), host:GetTop(), host:GetWidth()
    if not l or not t or not w then return end
    local sc = host:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local x, y = floor(l * sc + 0.5), floor(t * sc + 0.5) + 2
    local per = max(4, floor((floor(w * sc) - 12 + GAP) / (SIZE + GAP)))
    if per ~= o.perRow then o.perRow = per; o.Layout() end
    if x ~= o.x or y ~= o.y then
      o.x, o.y = x, y
      strip:ClearAllPoints()
      strip:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
    end
  end

  local function RefreshOne(o, host, bags)
    if not host then o.strip:Hide(); return end
    local stacks, icons = ScanBags(bags)
    if o.Refresh(stacks, icons) then o.x = nil; Place(o, host) end
  end

  RefreshBank = function()
    RefreshOne(bankStrip, BagsHost())
    RefreshOne(takeStrip, BankWindowHost(), BankBags())
  end

  -- Follow the windows every frame (cheap: two position reads, and nothing moves unless they did).
  local watch = CreateFrame("Frame")
  watch:SetScript("OnUpdate", function(self, elapsed)
    if not bankAt then return self:Hide() end
    for _, pair in ipairs({ { bankStrip, BagsHost() }, { takeStrip, BankWindowHost() } }) do
      local o, host = pair[1], pair[2]
      if not host then
        if o.strip:IsShown() then o.strip:Hide() end
        o.waiting = true
      elseif o.waiting or not o.strip:IsShown() then
        -- a window just opened: refresh at most 5 times a second until there's something to show
        self.t = (self.t or 0) + elapsed
        if self.t >= 0.2 then self.t = 0; o.waiting = nil; RefreshBank() end
      else
        Place(o, host)
      end
    end
  end)
  watch:Hide()

  -- Called from the bank and guild bank events (kept on the panel table: no room for more main-chunk locals).
  panel.SetBankAt = function(where)
    bankAt = where
    bankStrip.x, takeStrip.x = nil, nil
    if where then
      watch:Show()
      RefreshBank()
    else
      bankStrip.strip:Hide(); takeStrip.strip:Hide(); watch:Hide()
    end
  end

  -- /nezzmail item <item>: how the attach buttons see an item (for items that don't show up).
  -- Kept on the panel table: the main chunk has no room for another local.
  -- Which button an item lands on (for the offline tests: they run every known item through it).
  panel.Classify = function(link, itemID, quality)
    local c = CatOf(link)
    local ok, kind = pcall(KindOf, link, itemID, quality, false)
    return c and c.label or nil, ok and kind or nil
  end

  panel.ItemReport = function(query)
    local qname = (query:match("%[(.-)%]") or query):lower()
    local qid = tonumber(query:match("item:(%d+)"))
    local found, sample, bound, inReagentBag = 0, nil, 0, false
    if GetInfo and NumSlots then
      local bags = {}
      for bag = 0, NUM_BAG_SLOTS or 4 do bags[#bags + 1] = bag end
      bags[#bags + 1] = (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or ((NUM_BAG_SLOTS or 4) + 1)
      for i, bag in ipairs(bags) do
        for slot = 1, NumSlots(bag) or 0 do
          local ok, link, _, isBound, _, quality, loot, itemID = pcall(SlotInfo, bag, slot)
          local name = ok and link and link:match("%[(.-)%]")
          if name and (name:lower() == qname or (qid and itemID == qid)) then
            found = found + 1
            if isBound then bound = bound + 1 end
            if i == #bags then inReagentBag = true end
            sample = sample or { link = link, quality = quality, loot = loot, id = itemID }
          end
        end
      end
    end
    local link = (sample and sample.link) or (query:find("|Hitem:") and query) or nil
    if not link then
      Print("No item called \"" .. query .. "\" in your bags. Shift-click the item into the command: /nezzmail item [item]")
      return
    end
    local itemType, subType, classID, subID
    if GetItemInfoInstant then
      local ok, _, t, st, _, _, cid, sid = pcall(GetItemInfoInstant, link)
      if ok then itemType, subType, classID, subID = Plain(t), Plain(st), Plain(cid), Plain(sid) end
    end
    local spell
    local GetSpell = (C_Item and C_Item.GetItemSpell) or GetItemSpell
    if GetSpell then local okS, sp = pcall(GetSpell, link); spell = okS and Plain(sp) or nil end
    Print(("%s: %s / %s (class %s, subclass %s)%s."):format(link, tostring(itemType), tostring(subType),
      tostring(classID), tostring(subID), type(spell) == "string" and (", use: " .. spell) or ""))
    if found == 0 then
      print("   Not in your bags right now (counts only items in your bags).")
    else
      print(("   In your bags: %s%s%s."):format(Stacks(found),
        bound > 0 and (", " .. bound .. " soulbound (never attached)") or "",
        inReagentBag and (DB.opt.reagentBag == false and ", some in the reagent bag (turned off in Options)" or ", some in the reagent bag") or ""))
    end
    local c = CatOf(link)
    print("   Trade goods button: " .. (c and c.label or "none"))
    local okK, kind = pcall(KindOf, link, sample and sample.id or qid, sample and sample.quality, sample and sample.loot)
    if okK then
      if NEVER_SENT[kind] then
        print("   Never attached: it's a " .. NEVER_SENT[kind] .. ".")
      else
        local label = kind
        for _, k in ipairs(UNBOUND_KINDS) do if k.key == kind then label = k.label end end
        print(("   Category: \"%s\" (%s in Options)"):format(label,
          DB.opt.unbound[kind] and "ticked" or "|cffff6060not ticked|r"))
      end
    end
  end
end

local function NewSession()
  S = { inM = {}, outM = {}, inI = {}, outI = {}, sales = {} }
  seen = {}
  wipe(moneyIn)
  wipe(moneyOut)
  pendingSend, lastTake = nil, nil
  lastMoney = GetMoney()
end

local function AddMoney(t, label, amt)
  if not S or not amt or amt <= 0 then return end
  local e = t[label]
  if not e then e = { amt = 0, n = 0 }; t[label] = e end
  e.amt = e.amt + amt
  e.n = e.n + 1
end

local function AddItem(t, note, link, count)
  if not S or not link then return end
  count = (type(count) == "number" and count > 0) and count or 1
  t[note] = t[note] or {}
  t[note][link] = (t[note][link] or 0) + count
  return { t = t, note = note, link = link, count = count }
end

-- Auction mail subjects from Blizzard's own (localized) strings
local PATS = {}
local function Pat(g)
  if type(g) ~= "string" then return nil end
  local p = g:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
  p = p:gsub("%%%%s", ".+")
  return "^" .. p
end
local function BuildPatterns()
  PATS = {
    { "ah_expired", Pat(AUCTION_EXPIRED_MAIL_SUBJECT) },
    { "ah_canceled", Pat(AUCTION_REMOVED_MAIL_SUBJECT) },
    { "ah_outbid", Pat(AUCTION_OUTBID_MAIL_SUBJECT) },
    { "ah_sold", Pat(AUCTION_SOLD_MAIL_SUBJECT) },
    { "ah_won", Pat(AUCTION_WON_MAIL_SUBJECT) },
    { "cod", Pat(COD_PAYMENT) },
  }
end

local function Classify(i, sender, subject)
  if GetInboxInvoiceInfo then
    local ok, inv = pcall(GetInboxInvoiceInfo, i)
    if ok and not Secret(inv) then
      if inv == "seller" or inv == "seller_temp_invoice" then return "ah_sold" end
      if inv == "buyer" then return "ah_won" end
    end
  end
  for _, p in ipairs(PATS) do
    if p[2] and subject:find(p[2]) then return p[1] end
  end
  if sender:find(AUCTION_HOUSE or "Auction House", 1, true) then return "ah" end
  return "player"
end

local MONEY_LABEL = {
  ah_sold = "Auction sales", ah_outbid = "Outbid refunds", ah = "Auction house",
  ah_expired = "Auction house", ah_canceled = "Auction house", ah_won = "Auction house",
  cod = "COD payments received",
}
local ITEM_LABEL = {
  ah_won = "Won at auction", ah_expired = "Expired auctions", ah_canceled = "Canceled auctions",
  ah_sold = "Auction house", ah_outbid = "Auction house", ah = "Auction house",
}

local function ReadMail(i)
  local _, _, sender, subject, money, cod, _, itemCount = GetInboxHeaderInfo(i)
  sender, subject = Str(sender), Str(subject)
  if sender == "" then sender = "?" end
  local e = { sender = sender, subject = subject, money = Num(money), cod = Num(cod), items = {} }
  e.kind = Classify(i, sender, subject)
  if e.kind == "ah_sold" and GetInboxInvoiceInfo then
    -- type, item, buyer, bid, buyout, deposit, consignment (the auction house cut), delay, eta h, eta m, count
    local ok, inv, item, buyer, bid, _, deposit, cut, _, _, _, count = pcall(GetInboxInvoiceInfo, i)
    if ok and inv == "seller" then
      item = Str(item)
      if item == "" then item = subject:match(": (.+)$") or "?" end
      e.sale = { item = item,
        buyer = Str(buyer), price = Num(bid), deposit = Num(deposit), cut = Num(cut), count = Num(count) }
    end
  end
  if Num(itemCount) > 0 then
    for a = 1, MAXRECV do
      local name, _, _, count = GetInboxItem(i, a)
      if name and not Secret(name) then
        local link = GetInboxItemLink and GetInboxItemLink(i, a)
        e.items[a] = { link = (type(link) == "string" and not Secret(link)) and link or name, count = Num(count) }
        LearnLink(link)
      end
    end
  end
  return e
end

local function Snapshot()
  wipe(inbox)
  local n = Num(GetInboxNumItems and GetInboxNumItems())
  for i = 1, n do
    local ok, e = pcall(ReadMail, i)
    if ok then inbox[i] = e else Report("reading the inbox", e); break end
  end
end

local function Mail(i)
  i = tonumber(i)
  if not i then return end
  local e = inbox[i]
  if not e then
    local ok, r = pcall(ReadMail, i)
    if ok then e = r; inbox[i] = r else Report("reading mail", r) end
  end
  return e
end

local function Expect(queue, label, amt)
  if amt and amt > 0 then
    local x = { label = label, amt = amt }
    queue[#queue + 1] = x
    return x
  end
end

-- A real gold change: credit the expected entries it covers (exact amount first, then in order);
-- anything left over is still counted, under a general label.
local function Settle(queue, delta, dest, fallback)
  for i, x in ipairs(queue) do
    if x.amt == delta then
      table.remove(queue, i)
      AddMoney(dest, x.label, delta)
      return
    end
  end
  local i = 1
  while queue[i] and delta > 0 do
    local x = queue[i]
    if x.amt <= delta then
      delta = delta - x.amt
      AddMoney(dest, x.label, x.amt)
      table.remove(queue, i)
    else
      i = i + 1
    end
  end
  if delta > 0 then AddMoney(dest, fallback, delta) end
end

-- One auction sale: " [Item] x5 sold for 12g, 2g 40s each (you got 11g 40s) to Buyer"
local function SaleLine(r, when)
  local what = r.count > 1 and (r.item .. " x" .. r.count) or r.item
  local each = r.count > 1 and r.price > 0 and (", " .. Coins(floor(r.price / r.count), true) .. " each") or ""
  local line = (" %s%s sold for %s%s"):format(when or "", what, Coins(r.price, true), each)
  if r.net > 0 and r.net ~= r.price then line = line .. " (you got " .. Coins(r.net, true) .. ")" end
  if r.buyer and r.buyer ~= "" then line = line .. " to " .. ColorName(r.buyer) end
  return line
end

local function OnTakeMoney(i)
  if not S then return end
  local e = Mail(i)
  if not e then Dbg("TakeInboxMoney(" .. tostring(i) .. "): mail not found"); return end
  Dbg(("TakeInboxMoney(%s): %s from %s [%s]"):format(i, Coins(e.money), e.sender, e.kind))
  if e.money <= 0 or seen["m" .. i] then return end
  seen["m" .. i] = true
  Expect(moneyIn, MONEY_LABEL[e.kind] or ("From " .. e.sender), e.money)
  if e.sale then
    local r = { t = time(), item = LinkFor(e.sale.item), count = e.sale.count, price = e.sale.price, net = e.money,
      cut = e.sale.cut, deposit = e.sale.deposit, buyer = e.sale.buyer, char = myName }
    S.sales[#S.sales + 1] = r
    local log = DB.sales
    log[#log + 1] = r
    while #log > 500 do table.remove(log, 1) end
    if DB.opt.sales then print(PREFIX .. ":" .. SaleLine(r)) end
  end
end

-- Failed (expired) auctions, per item: how many times, and the lowest price that didn't sell.
-- The price comes from the moment you post (the expired mail doesn't carry it), so posts are
-- remembered for a few days and matched to the expired item when you collect it.
local POST_KEEP = 4 * 86400

local function ItemID(link)
  if type(link) ~= "string" or Secret(link) then return end
  return tonumber(link:match("item:(%d+)"))
end

local function RememberPost(link, count, price, stacks)
  local id = ItemID(link)
  count, price = Num(count), Num(price)
  if not id or count <= 0 then return end
  local list = DB.posts[id] or {}
  DB.posts[id] = list
  local now = time()
  for _ = 1, max(1, Num(stacks)) do list[#list + 1] = { t = now, count = count, price = price } end
  while #list > 50 do table.remove(list, 1) end
  Dbg(("posted %s x%d at %s"):format(link, count, Coins(price)))
end

local function PrunePosts()
  local cutoff = time() - POST_KEEP
  for id, list in pairs(DB.posts) do
    for i = #list, 1, -1 do if list[i].t < cutoff then table.remove(list, i) end end
    if #list == 0 then DB.posts[id] = nil end
  end
end

-- The oldest remembered post of this item, preferring one with the same stack size.
local function TakePost(id, count)
  local list = DB.posts[id]
  if not list then return end
  local pick
  for i, p in ipairs(list) do if p.count == count then pick = i; break end end
  pick = pick or 1
  local p = table.remove(list, pick)
  if #list == 0 then DB.posts[id] = nil end
  return p
end

local function RecordFail(link, count)
  local id = ItemID(link) or ItemID(LinkFor(link)) -- a plain name when the mail gave no link
  if not id then return end
  local f = DB.fails[id] or { n = 0 }
  DB.fails[id] = f
  f.n, f.last = f.n + 1, time()
  local p = TakePost(id, count)
  if p and p.price > 0 and p.count > 0 then
    local each = p.price / p.count
    if not f.low or each < f.low then f.low, f.lowCount, f.lowTotal = each, p.count, p.price end
  end
  Dbg(("expired: %s x%d (%s)"):format(link, count, p and Coins(p.price) or "price not seen"))
end

-- Posting hooks: whichever auction API this client has.
local function SellSlotLink()
  local name
  if GetAuctionSellItemInfo then name = GetAuctionSellItemInfo() end
  if type(name) ~= "string" or Secret(name) then return end
  return LinkFor(name)
end

local function LocationLink(loc)
  if C_Item and C_Item.GetItemLink and loc then
    local ok, l = pcall(C_Item.GetItemLink, loc)
    if ok then return l end
  end
end

local function HookPosting()
  if type(StartAuction) == "function" then
    hooksecurefunc("StartAuction", function(minBid, buyout, _, stackSize, numStacks)
      local ok, err = pcall(function()
        local price = Num(buyout) > 0 and Num(buyout) or Num(minBid)
        RememberPost(SellSlotLink(), stackSize or 1, price, numStacks)
      end)
      if not ok then Report("StartAuction", err) end
    end)
  end
  local AH = C_AuctionHouse
  if AH and type(AH.PostItem) == "function" then
    hooksecurefunc(AH, "PostItem", function(loc, _, quantity, bid, buyout)
      local ok, err = pcall(function()
        local price = Num(buyout) > 0 and Num(buyout) or Num(bid)
        RememberPost(LocationLink(loc), quantity or 1, price)
      end)
      if not ok then Report("PostItem", err) end
    end)
  end
  if AH and type(AH.PostCommodity) == "function" then
    hooksecurefunc(AH, "PostCommodity", function(loc, _, quantity, unitPrice)
      local ok, err = pcall(function()
        RememberPost(LocationLink(loc), quantity or 1, Num(unitPrice) * Num(quantity))
      end)
      if not ok then Report("PostCommodity", err) end
    end)
  end
end

-- Our own small box under the item tooltip (we never write to GameTooltip itself).
local failTip = CreateFrame("Frame", "NezzurMailFailTip", UIParent, TEMPLATE)
failTip:SetFrameStrata("TOOLTIP")
failTip:SetClampedToScreen(true)
failTip:Hide()
if failTip.SetBackdrop then
  failTip:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } })
  failTip:SetBackdropColor(0.06, 0.06, 0.1, 0.92)
  failTip:SetBackdropBorderColor(0.6, 0.6, 0.7, 1)
end
failTip.line1 = failTip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
failTip.line1:SetPoint("TOPLEFT", 9, -8)
failTip.line1:SetJustifyH("LEFT")
failTip.line2 = failTip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
failTip.line2:SetPoint("TOPLEFT", failTip.line1, "BOTTOMLEFT", 0, -3)
failTip.line2:SetJustifyH("LEFT")

local function PlaceFailTip()
  local owner = failTip.owner
  if not owner or not owner:IsShown() then failTip:Hide(); return end
  local l, b, w = owner:GetLeft(), owner:GetBottom(), owner:GetWidth()
  if not l or not b or not w then return end
  local s = owner:GetEffectiveScale() / UIParent:GetEffectiveScale()
  local width = max(floor(w * s), floor(max(failTip.line1:GetStringWidth(), failTip.line2:GetStringWidth()) + 18))
  failTip:SetSize(width, 40)
  failTip:ClearAllPoints()
  failTip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", floor(l * s), floor(b * s) + 1)
end
failTip:SetScript("OnUpdate", PlaceFailTip)

local function ShowFailTip(tooltip, id)
  local f = DB.opt.failTips and id and DB.fails[id]
  if not f then
    if failTip.owner == tooltip then failTip:Hide() end
    return
  end
  failTip.owner = tooltip
  failTip.line1:SetText(("|cff3fc7ebNezzur's Mail:|r failed at auction %d time%s"):format(f.n, f.n == 1 and "" or "s"))
  if f.low then
    local each = Coins(floor(f.low + 0.5), true)
    local text = "Lowest failed price: " .. each .. ((f.lowCount or 1) > 1 and " each" or "")
    if (f.lowCount or 1) > 1 then text = text .. " (" .. f.lowCount .. " for " .. Coins(f.lowTotal, true) .. ")" end
    failTip.line2:SetText(text)
  else
    failTip.line2:SetText("|cff999999Lowest failed price: not recorded|r")
  end
  failTip:Show()
  PlaceFailTip()
end

local function HookTooltips()
  if not (TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall) then
    Dbg("TooltipDataProcessor doesn't exist in this client: no failed-auction tooltips")
    return
  end
  local allTypes = TooltipDataProcessor.AllTypes or "ALL"
  local itemType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item
  TooltipDataProcessor.AddTooltipPostCall(allTypes, function(tooltip, data)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    local ok, err = pcall(function()
      local id
      if data and not Secret(data) and data.type == itemType and not Secret(data.id) then id = tonumber(data.id) end
      ShowFailTip(tooltip, id)
    end)
    if not ok then Report("item tooltip", err) end
  end)
end

local function OnTakeItem(i, a)
  if not S then return end
  a = tonumber(a)
  local e = Mail(i)
  local it = e and a and e.items[a]
  Dbg(("TakeInboxItem(%s, %s): %s"):format(tostring(i), tostring(a), it and it.link or "no item found"))
  if not it or seen["i" .. i .. ":" .. a] then return end
  seen["i" .. i .. ":" .. a] = true
  lastTake = AddItem(S.inI, ITEM_LABEL[e.kind] or ("From " .. e.sender), it.link, it.count)
  if e.kind == "ah_expired" then RecordFail(it.link, it.count) end
  if lastTake then lastTake.key = "i" .. i .. ":" .. a end
  if e.cod > 0 and not seen["c" .. i] then
    seen["c" .. i] = true
    Expect(moneyOut, "COD paid to " .. e.sender, e.cod)
  end
end

local function OnAutoLoot(i)
  Dbg("AutoLootMailItem(" .. tostring(i) .. ")")
  OnTakeMoney(i)
  local e = Mail(i)
  if e then for a in pairs(e.items) do OnTakeItem(i, a) end end
end

local function CaptureSend(recipient)
  if not S then return end
  local money = Num(GetSendMailMoney and GetSendMailMoney())
  local cod = Num(GetSendMailCOD and GetSendMailCOD())
  if money == 0 and cod == 0 then
    local m = SendCopper()
    if IsCOD() then cod = m else money = m end
  end
  local to = Str(recipient)
  local p = { to = to ~= "" and to or "?", money = money, cod = cod, items = {} }
  p.postage = Num(GetSendMailPrice and GetSendMailPrice())
  for i = 1, MAXSEND do
    local name, _, _, count = GetSendMailItem(i)
    if name and not Secret(name) then
      local link = GetSendMailItemLink and GetSendMailItemLink(i)
      p.items[#p.items + 1] = { link = (type(link) == "string" and not Secret(link)) and link or name, count = Num(count) }
    end
  end
  p.exp = { Expect(moneyOut, "To " .. p.to, p.money), Expect(moneyOut, "Postage", p.postage) }
  pendingSend = p
  Dbg(("SendMail to %s: %s, postage %s, %d item(s)"):format(p.to, Coins(p.money), Coins(p.postage), #p.items))
end

local function CommitSend()
  local p = pendingSend
  pendingSend = nil
  if not p or not S then return end
  local note = "To " .. p.to .. (p.cod > 0 and (" (COD " .. Coins(p.cod) .. ")") or "")
  for _, it in ipairs(p.items) do AddItem(S.outI, note, it.link, it.count) end
end

local function CancelSend()
  local p = pendingSend
  pendingSend = nil
  if not p then return end
  for _, x in pairs(p.exp) do
    for i, y in ipairs(moneyOut) do if y == x then table.remove(moneyOut, i); break end end
  end
end

local function Hook(name, fn)
  if type(_G[name]) ~= "function" then
    Dbg(name .. " doesn't exist in this client")
    return
  end
  hooksecurefunc(name, function(...)
    local ok, err = pcall(fn, ...)
    if not ok then Report(name, err) end
  end)
end

---------------------------------------------------------------------------
-- Summary output
---------------------------------------------------------------------------
local function Total(t)
  local s = 0
  for _, e in pairs(t) do s = s + e.amt end
  return s
end

local function MoneyLines(t, out)
  local labels = {}
  for l in pairs(t) do labels[#labels + 1] = l end
  table.sort(labels, function(a, b) return t[a].amt > t[b].amt end)
  for _, l in ipairs(labels) do
    local e = t[l]
    out[#out + 1] = ("   %s%s: %s"):format(ColorLabel(l), e.n > 1 and (" (" .. e.n .. ")") or "", Coins(e.amt, true))
  end
end

-- Item quality from the item cache, else from the link's color.
local function Quality(link)
  if GetItemInfo then
    local ok, _, _, q = pcall(GetItemInfo, link)
    if ok and type(q) == "number" then return q end
  end
  local hex = type(link) == "string" and link:match("^|c(%x%x%x%x%x%x%x%x)")
  if hex and ITEM_QUALITY_COLORS then
    hex = ("|c" .. hex):lower()
    for q, c in pairs(ITEM_QUALITY_COLORS) do
      if type(c) == "table" and type(c.hex) == "string" and c.hex:lower() == hex then return q end
    end
  end
end

-- The group an item counts under in the tighter summary:
-- weapons and armor by quality ("Uncommon Weapons"), everything else by type ("Metal & Stone").
local function GroupOf(link)
  local itemType, subType, classID
  if GetItemInfoInstant then
    local ok, _, t, st, _, _, cid = pcall(GetItemInfoInstant, link)
    if ok then itemType, subType, classID = t, st, cid end
  end
  if classID == 2 or classID == 4 then
    local base = classID == 2 and "Weapons" or "Armor"
    local q = Quality(link)
    local qn = q and _G["ITEM_QUALITY" .. q .. "_DESC"]
    local label = qn and (qn .. " " .. base) or base
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    if c and c.hex then label = c.hex .. label .. "|r" end
    return label
  end
  if type(subType) == "string" and subType ~= "" and subType ~= "Other" and subType ~= itemType then return subType end
  if type(itemType) == "string" and itemType ~= "" then return itemType end
  return "Other items"
end

local function ItemLines(t, out, mode)
  if mode == "hide" then return end
  local notes = {}
  for n in pairs(t) do notes[#notes + 1] = n end
  table.sort(notes)
  for _, n in ipairs(notes) do
    local parts = {}
    if mode == "count" then
      local total = 0
      for _, c in pairs(t[n]) do if c > 0 then total = total + c end end
      if total > 0 then parts[1] = total .. (total == 1 and " item" or " items") end
    elseif mode == "grouped" then
      local groups, order = {}, {}
      for link, c in pairs(t[n]) do
        if c > 0 then
          local g = GroupOf(link)
          if not groups[g] then groups[g] = 0; order[#order + 1] = g end
          groups[g] = groups[g] + c
        end
      end
      table.sort(order, function(a, b) return groups[a] > groups[b] end)
      for _, g in ipairs(order) do parts[#parts + 1] = groups[g] .. "x " .. g end
    else
      for link, c in pairs(t[n]) do
        if c > 0 then parts[#parts + 1] = c > 1 and (link .. " x" .. c) or link end
      end
      table.sort(parts)
    end
    for i = 1, #parts, 6 do
      out[#out + 1] = ("   %s: %s"):format(ColorLabel(n), table.concat(parts, ", ", i, min(i + 5, #parts)))
    end
  end
end

local function Signed(c)
  if c == 0 then return "0" end
  return (c > 0 and "+" or "-") .. Coins(math.abs(c), true)
end

local function HasItems(t)
  for _, links in pairs(t) do
    for _, c in pairs(links) do if c > 0 then return true end end
  end
  return false
end

-- The summary lines for a session, using the current options (also used by /nezzmail last).
local function BuildSummary(sess)
  local o = DB.opt
  local showGold, showItems = o.gold ~= "hide", o.items ~= "hide"
  local inT, outT = Total(sess.inM), Total(sess.outM)
  local hasIn = (showGold and inT > 0) or (showItems and HasItems(sess.inI))
  local hasOut = (showGold and outT > 0) or (showItems and HasItems(sess.outI))
  if not hasIn and not hasOut then return nil end
  local out = { PREFIX .. " mailbox summary" }
  local function Section(title, total, sign, money, items)
    local head = title
    if showGold then head = head .. " " .. (total > 0 and Signed(sign * total) or "no gold") end
    out[#out + 1] = head
    if showGold and o.gold == "detail" then MoneyLines(money, out) end
    ItemLines(items, out, o.items)
  end
  if hasIn then Section("|cff20ff20Incoming:|r", inT, 1, sess.inM, sess.inI) end
  if hasOut then Section("|cffff4040Outgoing:|r", outT, -1, sess.outM, sess.outI) end
  if showGold and inT > 0 and outT > 0 then out[#out + 1] = "|cffffd100Net:|r " .. Signed(inT - outT) end
  return out
end

local function PrintSummary()
  if not S then return end
  DB.lastS = S
  DB.last = nil -- (0.3.x saved the printed lines; now the session itself is kept)
  local out = BuildSummary(S)
  if not out then Dbg("mailbox closed: nothing to report"); return end
  if DB.opt.summary then for _, l in ipairs(out) do print(l) end end
end

local function PrintAH()
  if not ah or (ah.spent == 0 and ah.back == 0) then return end
  local out = { PREFIX .. " auction house summary" }
  if ah.spent > 0 then out[#out + 1] = "   |cffff4040Spent|r (bids, buyouts, deposits): " .. Coins(ah.spent, true) end
  if ah.back > 0 then out[#out + 1] = "   |cff20ff20Refunded:|r " .. Coins(ah.back, true) end
  out[#out + 1] = "   Sales, won items and expired auctions arrive by mail and show in the mailbox summary."
  DB.lastAH = out
  if DB.opt.ah then for _, l in ipairs(out) do print(l) end end
end

local function PrintSales(n)
  local log = DB.sales
  n = min(tonumber(n) or 20, #log)
  if n == 0 then Print("No auction sales logged yet. Sales are logged as you collect them from the mailbox."); return end
  local total = 0
  Print(("last %d auction sale%s:"):format(n, n == 1 and "" or "s"))
  for k = #log - n + 1, #log do
    local r = log[k]
    total = total + r.price
    print("  " .. SaleLine(r, "|cff999999" .. date("%m/%d %H:%M", r.t) .. "|r  "))
  end
  print("   Total: " .. Coins(total, true))
end

local function PrintLast()
  local any = false
  if DB.lastS then
    local out = BuildSummary(DB.lastS)
    if out then any = true; for _, l in ipairs(out) do print(l) end end
  end
  if DB.lastAH then any = true; for _, l in ipairs(DB.lastAH) do print(l) end end
  if not any then Print("No summary to show yet.") end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
local mailOpen = false

local handlers = {}

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  NezzurMailDB = NezzurMailDB or {}
  DB = NezzurMailDB
  DB.chars = DB.chars or {}
  DB.pins = DB.pins or {}
  DB.bank = DB.bank or {}
  DB.hidden = DB.hidden or {}
  DB.others = DB.others or {}
  DB.seen = DB.seen or {}
  DB.sales = DB.sales or {}
  DB.links = DB.links or {}
  DB.fails = DB.fails or {}
  DB.posts = DB.posts or {}
  DB.opt = DB.opt or {}
  if DB.summary ~= nil then DB.opt.summary = DB.summary; DB.summary = nil end -- 0.3.x setting
  for k, v in pairs({ summary = true, ah = true, sales = true, gold = "detail", items = "names", reagentBag = true, failTips = true, showAllCats = false, bankButtons = true }) do
    if DB.opt[k] == nil then DB.opt[k] = v end
  end
  DB.opt.unbound = DB.opt.unbound or {}
  DB.opt.unbound.tools, DB.opt.unbound.quest, DB.opt.unbound.junk = nil, nil, nil -- never attached now
  for _, k in ipairs(UNBOUND_KINDS) do
    if DB.opt.unbound[k.key] == nil then DB.opt.unbound[k.key] = k.on end
  end
end

local guildScanned = 0

local function ScanGuild()
  if not IsInGuild or not IsInGuild() or not GetNumGuildMembers or not GetGuildRosterInfo then return end
  if GetTime() - guildScanned < 60 then return end
  guildScanned = GetTime()
  local n = GetNumGuildMembers() or 0
  for i = 1, n do
    local ok, name, _, _, _, _, _, _, _, _, _, class = pcall(GetGuildRosterInfo, i)
    if ok then Remember(name, class) end
  end
end

local function ScanGroup()
  local prefix, count = "party", 4
  if IsInRaid and IsInRaid() then prefix, count = "raid", 40 end
  for i = 1, count do
    local u = prefix .. i
    if UnitExists(u) then Learn(u) end
  end
end

function handlers.PLAYER_LOGIN()
  -- Forget players not seen for 180 days.
  local cutoff = time() - 180 * 86400
  for n, e in pairs(DB.seen) do
    if type(e) ~= "table" or (e.t or 0) < cutoff then DB.seen[n] = nil end
  end
  RegisterMe()
  BuildPatterns()
  Hook("SendMail", CaptureSend)
  Hook("TakeInboxMoney", OnTakeMoney)
  Hook("TakeInboxItem", OnTakeItem)
  Hook("AutoLootMailItem", OnAutoLoot)
  HookPosting()
  HookTooltips()
  PrunePosts()
end

function handlers.PLAYER_LEVEL_UP(level)
  if myKey and DB.chars[myKey] then DB.chars[myKey].level = level end
end

function handlers.PLAYER_TARGET_CHANGED()
  Learn("target")
end

function handlers.UPDATE_MOUSEOVER_UNIT()
  Learn("mouseover")
end

function handlers.GROUP_ROSTER_UPDATE()
  ScanGroup()
end

function handlers.GUILD_ROSTER_UPDATE()
  ScanGuild()
end

local function Finish()
  if not S then return end
  Dbg("writing the mailbox summary")
  local ok, err = pcall(PrintSummary)
  if not ok then Report("the summary", err) end
  S = nil
end

function handlers.MAIL_SHOW()
  if mailOpen then Dbg("MAIL_SHOW again (mailbox already open)"); return end
  mailOpen = true
  hiddenTicks = 0
  Finish()
  NewSession()
  Snapshot()
  local n = 0
  for _ in pairs(inbox) do n = n + 1 end
  Dbg(("mailbox opened (MAIL_SHOW): %d mail(s) in the inbox, you have %s"):format(n, Coins(GetMoney())))
  lastAuto = nil
  poll:Show()
end

function CloseMailbox(why)
  if not mailOpen then return end
  mailOpen = false
  hiddenTicks = 0
  poll:Hide()
  sendWasOpen = false
  tab:Hide()
  star:Hide()
  panel:Hide()
  Dbg(("mailbox closed (%s): summary in 1 second"):format(why))
  -- Give the last gold change a moment to arrive before printing.
  C_Timer.After(1, function() if not mailOpen then Finish() end end)
end

function handlers.MAIL_CLOSED()
  CloseMailbox("MAIL_CLOSED")
end

function handlers.MAIL_INBOX_UPDATE()
  if not S then return end
  if seen then wipe(seen) end
  lastTake = nil
  Snapshot()
end

function handlers.MAIL_SEND_SUCCESS()
  CommitSend()
  StartDefaultFill(2)
end

function handlers.MAIL_FAILED()
  CancelSend()
end

function handlers.UI_ERROR_MESSAGE(a, b)
  local msg = type(a) == "string" and a or b
  if lastTake and (msg == ERR_INV_FULL or msg == ERR_ITEM_MAX_COUNT) then
    local t = lastTake
    t.t[t.note][t.link] = (t.t[t.note][t.link] or 0) - t.count
    if seen and t.key then seen[t.key] = nil end
    lastTake = nil
  end
end

function handlers.AUCTION_HOUSE_SHOW()
  ah = { money = GetMoney(), spent = 0, back = 0 }
  LearnBags()
end

-- Bank and guild bank: show the deposit buttons on your bags while one is open.
local function AtBank(where) if panel.SetBankAt then panel.SetBankAt(where) end end
function handlers.BANKFRAME_OPENED() AtBank("bank") end
function handlers.BANKFRAME_CLOSED() AtBank(nil) end
function handlers.GUILDBANKFRAME_OPENED() AtBank("guild") end
function handlers.GUILDBANKFRAME_CLOSED() AtBank(nil) end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(kind)
  local T = Enum and Enum.PlayerInteractionType
  if T and kind == T.GuildBanker then AtBank("guild") elseif T and kind == T.Banker then AtBank("bank") end
end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(kind)
  local T = Enum and Enum.PlayerInteractionType
  if T and (kind == T.GuildBanker or kind == T.Banker) then AtBank(nil) end
end

function handlers.MAIL_SEND_INFO_UPDATE()
  if UpdateAttach then UpdateAttach() end -- attachments changed: refresh the highlights
end

function handlers.BAG_UPDATE_DELAYED()
  if ah then LearnBags() end -- items moved into your bags while the auction house is open
  if UpdateAttach then UpdateAttach() end
end

function handlers.PLAYER_MONEY()
  local m = GetMoney()
  if S then
    local d = m - (lastMoney or m)
    lastMoney = m
    if d > 0 then
      Settle(moneyIn, d, S.inM, "Other mail money")
    elseif d < 0 then
      Settle(moneyOut, -d, S.outM, "Other mail costs")
    end
    if d ~= 0 then Dbg("gold changed by " .. (d > 0 and "+" or "-") .. Coins(math.abs(d))) end
  end
  if ah then
    local d = m - ah.money
    if d < 0 then ah.spent = ah.spent - d else ah.back = ah.back + d end
    ah.money = m
  end
end

function handlers.AUCTION_HOUSE_CLOSED()
  PrintAH()
  ah = nil
end

for name in pairs(handlers) do pcall(ev.RegisterEvent, ev, name) end
ev:SetScript("OnEvent", function(_, event, ...)
  local ok, err = pcall(handlers[event], ...)
  if not ok then Report(event, err) end
end)

---------------------------------------------------------------------------
-- Options window (our own frame; not registered with Blizzard's Settings)
---------------------------------------------------------------------------
-- Built inside its own function: the main chunk is close to Lua's 200-local limit.
;(function()
  -- Laid out like the game's own Options window: title bar, category list on the left,
  -- page title with a divider, label + checkbox rows, red Defaults and Close buttons.
  -- The game's frame templates and textures are used where the client has them.
  local WIN_W, WIN_H, SIDE_W = 700, 470, 180

  local function TryFrame(kind, name, parent, templates)
    for _, tpl in ipairs(templates) do
      local ok, fr = pcall(CreateFrame, kind, name, parent, tpl)
      if ok and fr then return fr, tpl end
      if name then name = name .. "_" end
    end
    return CreateFrame(kind, name, parent), nil
  end
  local function HasAtlas(a)
    return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(a) ~= nil
  end
  local function Atlas(tex, a, r, g, b, alpha)
    if HasAtlas(a) then tex:SetAtlas(a) else tex:SetColorTexture(r, g, b, alpha) end
  end
  local function Font(name, fallback) return _G[name] and name or fallback end
  -- Give a button an atlas image through a texture object (Forever's buttons have no
  -- SetNormalAtlas / SetCheckedAtlas methods).
  local function AtlasTex(btn, layer, atlas, blend)
    local t = btn:CreateTexture(nil, layer)
    t:SetAtlas(atlas)
    t:SetAllPoints()
    if blend then t:SetBlendMode(blend) end
    return t
  end

  local f, frameTpl = TryFrame("Frame", "NezzurMailOptions", UIParent,
    { "DefaultPanelFlatTemplate", "BasicFrameTemplateWithInset", "BackdropTemplate" })
  f:SetSize(WIN_W, WIN_H)
  f:SetPoint("CENTER")
  f:SetFrameStrata("DIALOG")
  f:SetToplevel(true)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  local under = f:CreateTexture(nil, "BACKGROUND", nil, -8) -- keeps the window fully opaque
  under:SetPoint("TOPLEFT", 4, -4)
  under:SetPoint("BOTTOMRIGHT", -4, 4)
  under:SetColorTexture(0.05, 0.05, 0.06, 1)
  if frameTpl == "BackdropTemplate" then -- no panel template in this client: plain dialog border
    f:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", edgeSize = 32,
      insets = { left = 11, right = 12, top = 12, bottom = 11 } })
  end
  f:Hide()

  -- Title in the template's title bar, else our own.
  local titled
  if f.SetTitle then titled = pcall(f.SetTitle, f, "Nezzur's Mail") end
  if not titled then
    local tt = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
    if not tt then
      tt = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      tt:SetPoint("TOP", 0, -6)
    end
    tt:SetText("Nezzur's Mail")
  end
  if not rawget(f, "CloseButton") then
    local x = TryFrame("Button", nil, f, { "UIPanelCloseButtonDefaultAnchors", "UIPanelCloseButton" })
    x:SetPoint("TOPRIGHT", 1, 0)
  end

  -- Inset areas: category list and page.
  local function Inset(l, t, r, b)
    local fr = TryFrame("Frame", nil, f, { "InsetFrameTemplate" })
    fr:SetPoint("TOPLEFT", l, t)
    fr:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", r, b)
    local bg = fr:CreateTexture(nil, "BACKGROUND", nil, -7)
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.35)
    return fr
  end
  local side = Inset(10, -30, 10 + SIDE_W, 40)
  local content = Inset(16 + SIDE_W, -30, WIN_W - 10, 40)

  local closeBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  closeBtn:SetSize(110, 22)
  closeBtn:SetPoint("BOTTOMRIGHT", -12, 12)
  closeBtn:SetText(CLOSE or "Close")
  closeBtn:SetScript("OnClick", function() f:Hide() end)

  local controls, pages, page, y = {}, {}, nil, 0
  local LABEL_X, BOX_X, STEP_X, ROW = 28, 330, 150, 30

  local function Checkbox(parent)
    local b = CreateFrame("CheckButton", nil, parent)
    b:SetSize(26, 26)
    if HasAtlas("checkbox-minimal") and HasAtlas("checkmark-minimal") then
      b:SetNormalTexture(AtlasTex(b, "ARTWORK", "checkbox-minimal"))
      b:SetCheckedTexture(AtlasTex(b, "OVERLAY", "checkmark-minimal"))
      b:SetHighlightTexture(AtlasTex(b, "HIGHLIGHT", "checkbox-minimal", "ADD"))
    else
      b:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
      b:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
      b:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
      b:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
    end
    return b
  end

  local function Page(title, defaults)
    page = CreateFrame("Frame", nil, content)
    page:SetAllPoints()
    page:Hide()
    page.title = title
    pages[#pages + 1] = page
    local h = page:CreateFontString(nil, "OVERLAY", Font("GameFontHighlightHuge", "GameFontHighlightLarge"))
    h:SetPoint("TOPLEFT", 18, -16)
    h:SetText(title)
    local line = page:CreateTexture(nil, "ARTWORK")
    line:SetPoint("TOPLEFT", 14, -46)
    line:SetPoint("TOPRIGHT", -14, -46)
    line:SetHeight(HasAtlas("Options_HorizontalDivider") and 2 or 1)
    Atlas(line, "Options_HorizontalDivider", 0.6, 0.6, 0.6, 0.35)
    if defaults then
      local d = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
      d:SetSize(110, 22)
      d:SetPoint("TOPRIGHT", -14, -14)
      d:SetText(DEFAULTS or "Defaults")
      d:SetScript("OnClick", function()
        defaults()
        if UpdateAttach then UpdateAttach() end
        OptionsRefresh()
      end)
    end
    y = -60
  end

  local function Section(text)
    y = y - 8
    local fs = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    fs:SetPoint("TOPLEFT", 18, y)
    fs:SetText(text)
    y = y - 30
  end

  -- A row: label on the left, checkbox in the column (col 1/2 = two-column grid).
  local function CheckRow(text, get, set, col)
    local lx, bx = LABEL_X, BOX_X
    if col then lx, bx = col == 1 and 28 or 262, col == 1 and 208 or 442 end
    local l = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    l:SetPoint("TOPLEFT", lx, y - 6)
    l:SetText(text)
    local b = Checkbox(page)
    b:SetPoint("TOPLEFT", bx, y)
    b:SetScript("OnClick", function(self)
      set(self:GetChecked() and true or false)
      if UpdateAttach then UpdateAttach() end
      OptionsRefresh()
    end)
    b.update = function() b:SetChecked(get() and true or false) end
    controls[#controls + 1] = b
    if not col or col == 2 then y = y - (col and 28 or ROW) end
  end

  -- A choice with arrows on each side, like the game's own selectors; example underneath.
  local function Stepper(text, key, choices)
    local l = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    l:SetPoint("TOPLEFT", LABEL_X, y - 6)
    l:SetText(text)
    local box = CreateFrame("Frame", nil, page)
    box:SetSize(200, 24)
    box:SetPoint("TOPLEFT", STEP_X, y - 1)
    local bg = box:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    Atlas(bg, "charactercreate-customize-dropdownbox", 0.15, 0.15, 0.17, 1)
    local value = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    value:SetPoint("CENTER")
    local function Arrow(dir)
      local a = CreateFrame("Button", nil, page)
      a:SetSize(24, 24)
      local atlas = dir < 0 and "charactercreate-customize-backbutton" or "charactercreate-customize-nextbutton"
      if HasAtlas(atlas) then
        a:SetNormalTexture(AtlasTex(a, "ARTWORK", atlas))
        a:SetHighlightTexture(AtlasTex(a, "HIGHLIGHT", atlas, "ADD"))
      else
        local pg = dir < 0 and "PrevPage" or "NextPage"
        a:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. pg .. "-Up")
        a:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. pg .. "-Down")
        a:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
      end
      a:SetScript("OnClick", function()
        local idx = 1
        for i, c in ipairs(choices) do if DB.opt[key] == c[1] then idx = i end end
        idx = (idx - 1 + dir) % #choices + 1
        DB.opt[key] = choices[idx][1]
        OptionsRefresh()
      end)
      return a
    end
    Arrow(-1):SetPoint("RIGHT", box, "LEFT", -2, 0)
    Arrow(1):SetPoint("LEFT", box, "RIGHT", 2, 0)
    local ex = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ex:SetPoint("TOPLEFT", LABEL_X, y - 32)
    ex:SetPoint("RIGHT", page, "RIGHT", -18, 0)
    ex:SetJustifyH("LEFT")
    controls[#controls + 1] = { update = function()
      for _, c in ipairs(choices) do
        if DB.opt[key] == c[1] then
          value:SetText(c[2])
          ex:SetText(c[3] and ("e.g. " .. c[3]) or "")
        end
      end
    end }
    y = y - 58
  end

  local function Button(text, width, onClick)
    local b = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetPoint("TOPLEFT", LABEL_X - 4, y - 10)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    y = y - 42
  end

  -- Chat
  Page("Chat", function() DB.opt.summary, DB.opt.ah, DB.opt.sales = true, true, true end)
  Section("Show in chat")
  CheckRow("Summary when I close the mailbox",
    function() return DB.opt.summary end, function(v) DB.opt.summary = v end)
  CheckRow("Summary when I close the auction house",
    function() return DB.opt.ah end, function(v) DB.opt.ah = v end)
  CheckRow("Each auction sale as I collect it",
    function() return DB.opt.sales end, function(v) DB.opt.sales = v end)
  Button("Show last summary", 170, function() PrintLast() end)

  -- Summary detail
  Page("Summary detail", function() DB.opt.gold, DB.opt.items = "detail", "names" end)
  Section("Mailbox summary")
  Stepper("Gold", "gold", {
    { "detail", "Every source", "Auction sales (6): 140g, To Bank Alt: 50g, Postage: 60c" },
    { "total", "Totals only", "Incoming: +152g 30s   Outgoing: -50g 60c" },
    { "hide", "Don't show" },
  })
  Stepper("Items", "items", {
    { "names", "Every item by name", "[Linen Cloth] x20, [Copper Ore] x55, [Bronze Axe]" },
    { "grouped", "Grouped by type", "4x Uncommon Weapons, 55x Metal & Stone, 20x Cloth" },
    { "count", "Number of items", "79 items" },
    { "hide", "Don't show" },
  })

  -- Item Categories
  Page("Item Categories", function()
    DB.opt.reagentBag, DB.opt.showAllCats, DB.opt.bankButtons = true, false, true
    for _, k in ipairs(UNBOUND_KINDS) do DB.opt.unbound[k.key] = k.on end
  end)
  CheckRow("Include items in my reagent bag",
    function() return DB.opt.reagentBag end, function(v) DB.opt.reagentBag = v end)
  CheckRow("Always show ALL category filter buttons",
    function() return DB.opt.showAllCats end, function(v) DB.opt.showAllCats = v end)
  CheckRow("Deposit and withdraw buttons at the bank",
    function() return DB.opt.bankButtons end, function(v) DB.opt.bankButtons = v end)
  Section("Categories (each gets a button; \"unbound items\" takes them all)")
  for i, k in ipairs(UNBOUND_KINDS) do
    CheckRow(k.label, function() return DB.opt.unbound[k.key] end,
      function(v) DB.opt.unbound[k.key] = v end, (i - 1) % 2 + 1)
  end

  -- General
  Page("General", function() DB.panelHidden, DB.debug, DB.opt.failTips = nil, nil, true end)
  CheckRow("Show the alt panel beside Send Mail",
    function() return not DB.panelHidden end, function(v) DB.panelHidden = (not v) or nil end)
  CheckRow("Failed auctions on item tooltips",
    function() return DB.opt.failTips end, function(v) DB.opt.failTips = v end)
  CheckRow("Debug messages in chat",
    function() return DB.debug end, function(v) DB.debug = v or nil end)

  -- Category list on the left, like the game's Options.
  local header = CreateFrame("Frame", nil, side)
  header:SetSize(SIDE_W - 8, 28)
  header:SetPoint("TOPLEFT", 4, -6)
  local hbg = header:CreateTexture(nil, "BACKGROUND")
  hbg:SetAllPoints()
  Atlas(hbg, "Options_CategoryHeader_1", 0.25, 0.18, 0.08, 0.9)
  local htext = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
  htext:SetPoint("LEFT", 12, 0)
  htext:SetText("Nezzur's Mail")

  local items, current = {}, 1
  local function ShowPage(id)
    current = id
    for i, pg in ipairs(pages) do pg:SetShown(i == id) end
    for i, it in ipairs(items) do
      it.sel:SetShown(i == id)
      it.text:SetTextColor(i == id and 1 or 1, i == id and 1 or 0.82, i == id and 1 or 0)
    end
    OptionsRefresh()
  end
  for i, pg in ipairs(pages) do
    local it = CreateFrame("Button", nil, side)
    it:SetSize(SIDE_W - 8, 22)
    it:SetPoint("TOPLEFT", 4, -38 - (i - 1) * 24)
    it.sel = it:CreateTexture(nil, "BACKGROUND")
    it.sel:SetAllPoints()
    Atlas(it.sel, "Options_List_Active", 1, 0.82, 0, 0.18)
    local hl = it:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    Atlas(hl, "Options_List_Hover", 1, 1, 1, 0.08)
    it.text = it:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    it.text:SetPoint("LEFT", 28, 0)
    it.text:SetText(pg.title)
    it:SetScript("OnClick", function() ShowPage(i) end)
    items[i] = it
  end
  f:SetScript("OnShow", function() ShowPage(current) end)

  OptionsRefresh = function()
    if not DB or not f:IsShown() then return end
    for _, c in ipairs(controls) do c.update() end
  end

  OpenOptions = function(title)
    if title then -- open on a page by title (e.g. "Item Categories" from the category buttons)
      for i, pg in ipairs(pages) do if pg.title == title then current = i end end
      if f:IsShown() then ShowPage(current); OptionsRefresh(); return end
    elseif f:IsShown() then f:Hide(); return end
    f:Show()
    OptionsRefresh()
  end
end)()

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
SLASH_NEZZURMAIL1, SLASH_NEZZURMAIL2 = "/nezzmail", "/nezzurmail"
SLASH_NEZZURMAIL3 = "/nmail" -- old command, kept working but no longer shown anywhere
SlashCmdList.NEZZURMAIL = function(msg)
  local cmd, arg = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "last" then
    PrintLast()
  elseif cmd == "sales" then
    PrintSales(arg)
  elseif cmd == "options" or cmd == "config" or cmd == "o" then
    OpenOptions()
  elseif cmd == "summary" then
    DB.opt.summary = not DB.opt.summary
    Print("Mailbox summary " .. (DB.opt.summary and "on." or "off."))
    if OptionsRefresh then OptionsRefresh() end
  elseif cmd == "unhide" then
    wipe(DB.hidden)
    Print("All hidden characters are back in the list.")
    Refresh()
  elseif cmd == "forget" and arg ~= "" then
    local a = arg:lower()
    for k, c in pairs(DB.chars) do
      if k:lower() == a or c.name:lower() == a or (c.full and c.full:lower() == a) then
        DB.chars[k], DB.bank[k], DB.hidden[k] = nil, nil, nil
        local p = IndexOf(DB.pins, k)
        if p then table.remove(DB.pins, p) end
        if DB.default == k then DB.default = nil end
        Print("Forgot " .. k .. ".")
        Refresh()
        return
      end
    end
    Print("No character called " .. arg .. ".")
  elseif cmd == "item" and arg ~= "" then
    panel.ItemReport(arg)
  elseif cmd == "panel" then
    DB.panelHidden = not DB.panelHidden or nil
    Print("Alt panel " .. (DB.panelHidden and "hidden" or "shown") .. " on the Send Mail tab.")
  elseif cmd == "debug" then
    DB.debug = not DB.debug or nil
    Print("Debug " .. (DB.debug and "on: mail actions and gold changes are shown in chat." or "off."))
    if OptionsRefresh then OptionsRefresh() end
  else
    Print("commands:")
    print("   /nezzmail options  - open the options window")
    print("   /nezzmail last  - show the last mailbox and auction house summaries")
    print("   /nezzmail sales [N]  - show your last N auction sales (20 by default)")
    print("   /nezzmail summary  - turn the mailbox summary on or off")
    print("   /nezzmail panel  - hide or show the alt panel")
    print("   /nezzmail unhide  - show hidden characters again")
    print("   /nezzmail forget Name  - remove a deleted character")
    print("   /nezzmail item [item]  - shift-click an item: how the attach buttons see it")
  end
end
