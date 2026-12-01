-- ============================================================
--  DebugCharFrame.lua
--  /wu debug charframe
--  Diagnóstico da janela de personagem para pôr o planejador de
--  equipamento numa aba própria: como as abas (inclusive as laterais
--  do Forever: personagem, reputação, perícias, "Statistics"...) são
--  criadas, onde ficam, que painel cada uma mostra e que funções trocam
--  de aba. Só lê; não altera nada.
--  Dica: abra a janela de personagem antes de rodar.
-- ============================================================

local _, ns = ...

local CharFrame = {}
ns.DebugCharFrame = CharFrame

local Show = ns.Debug.Show

local SUBFRAMES = { "PaperDollFrame", "PetPaperDollFrame", "ReputationFrame", "SkillFrame", "HonorFrame",
    "TokenFrame", "CharacterStatsPane", "PaperDollItemsFrame", "CharacterFrameInset", "CharacterFrameInsetRight" }
local FUNCTIONS = { "ToggleCharacter", "CharacterFrameTab_OnClick", "CharacterFrame_ShowSubFrame",
    "PanelTemplates_SetNumTabs", "PanelTemplates_SetTab", "PanelTemplates_TabResize", "PanelTemplates_UpdateTabs",
    "PaperDollFrame_SetSidebar", "CharacterFrame_Expand", "CharacterFrame_Collapse" }
local MAX_TABS, MAX_CHILDREN = 15, 60

local function Call(obj, method, ...)
    if type(obj) ~= "table" or type(obj[method]) ~= "function" then return nil end
    return ns.SafeCall(obj[method], obj, ...)
end

local function NameOf(frame)
    if type(frame) ~= "table" then return Show(frame) end
    return Show(Call(frame, "GetName") or Call(frame, "GetObjectType") or "?")
end

local function Points(frame)
    local count = Call(frame, "GetNumPoints") or 0
    local parts = {}
    for i = 1, math.min(count, 4) do
        local point, rel, relPoint, x, y = Call(frame, "GetPoint", i)
        parts[#parts + 1] = string.format("%s>%s.%s(%s,%s)", Show(point), NameOf(rel), Show(relPoint),
            Show(x and math.floor(x + 0.5)), Show(y and math.floor(y + 0.5)))
    end
    return #parts > 0 and table.concat(parts, " ") or "(no points)"
end

--- Uma linha com o essencial do frame.
local function Describe(frame)
    if type(frame) ~= "table" then return "nil" end
    local w, h = Call(frame, "GetSize")
    local text = Call(frame, "GetText")
    local icon
    for _, key in ipairs({ "Icon", "icon", "Portrait", "portrait" }) do
        local region = rawget(frame, key)
        if type(region) == "table" and type(region.GetTexture) == "function" then
            icon = Show(Call(region, "GetTexture"))
            break
        end
    end
    return string.format("%s | shown %s visible %s | %sx%s | level %s | id %s%s%s | %s",
        Show(Call(frame, "GetObjectType")), Show(Call(frame, "IsShown")), Show(Call(frame, "IsVisible")),
        Show(w and math.floor(w + 0.5)), Show(h and math.floor(h + 0.5)), Show(Call(frame, "GetFrameLevel")),
        Show(Call(frame, "GetID")), text and (" | text " .. Show(text)) or "", icon and (" | icon " .. icon) or "",
        Points(frame))
end

local function Methods(frame)
    local names = {}
    if type(frame) ~= "table" then return names end
    for key, value in pairs(frame) do
        if type(value) == "function" then names[#names + 1] = tostring(key) end
    end
    table.sort(names)
    return names
end

local function Environment(add)
    local frame = rawget(_G, "CharacterFrame")
    add("CharacterFrame: " .. Describe(frame))
    if type(frame) ~= "table" then return end
    add(string.format("  numTabs %s | selectedTab %s | protected %s | scale %s | strata %s",
        Show(rawget(frame, "numTabs")), Show(rawget(frame, "selectedTab")), Show(Call(frame, "IsProtected")),
        Show(Call(frame, "GetScale")), Show(Call(frame, "GetFrameStrata"))))
    local methods = Methods(frame)
    add(string.format("  own functions (%d): %s", #methods, table.concat(methods, ", ")))
    local tabs = rawget(frame, "Tabs")
    if type(tabs) == "table" then add("  CharacterFrame.Tabs: " .. #tabs .. " entries") end
end

local function Functions(add)
    add("")
    add("== Functions ==")
    for _, name in ipairs(FUNCTIONS) do
        add(string.format("  %-30s %s", name, type(rawget(_G, name)) == "function" and "yes" or "MISSING"))
    end
    local list = rawget(_G, "CHARACTERFRAME_SUBFRAMES")
    add("  CHARACTERFRAME_SUBFRAMES: " .. (type(list) == "table" and table.concat(list, ", ") or Show(list)))
end

local function Tabs(add)
    add("")
    add("== Tabs (CharacterFrameTabN) ==")
    local found = 0
    for i = 1, MAX_TABS do
        local tab = rawget(_G, "CharacterFrameTab" .. i)
        if type(tab) == "table" then
            found = found + 1
            add(string.format("  Tab%d: %s", i, Describe(tab)))
        end
    end
    if found == 0 then add("  (none)") end
end

local function Subframes(add)
    add("")
    add("== Subframes ==")
    for _, name in ipairs(SUBFRAMES) do
        local frame = rawget(_G, name)
        if type(frame) == "table" then
            add(string.format("  %-24s %s | parent %s", name, Describe(frame), NameOf(Call(frame, "GetParent"))))
        else
            add(string.format("  %-24s nil", name))
        end
    end
end

--- Filhos diretos da janela e, para cada um, os botões filhos (abas laterais ficam assim).
local function Children(add)
    add("")
    add("== CharacterFrame children ==")
    local frame = rawget(_G, "CharacterFrame")
    if type(frame) ~= "table" or type(frame.GetChildren) ~= "function" then add("  (unavailable)") return end
    local children = { frame:GetChildren() }
    add(string.format("  %d children", #children))
    for i = 1, math.min(#children, MAX_CHILDREN) do
        local child = children[i]
        add(string.format("  #%d %s: %s", i, NameOf(child), Describe(child)))
        if type(child.GetChildren) == "function" then
            local grand = { child:GetChildren() }
            local buttons = 0
            for _, g in ipairs(grand) do
                if Call(g, "GetObjectType") == "Button" or Call(g, "GetObjectType") == "CheckButton" then
                    buttons = buttons + 1
                    if buttons <= 12 then add(string.format("      button %s: %s", NameOf(g), Describe(g))) end
                end
            end
            if buttons > 12 then add("      ... +" .. (buttons - 12) .. " buttons") end
        end
    end
end

--- Globais com nomes de abas/painéis da janela (abas laterais do Forever).
local function Search(add)
    add("")
    add("== Globals with CharacterFrame/Statistics/SideTab in the name ==")
    local names = {}
    pcall(function()
        for key, value in pairs(_G) do
            if type(key) == "string" and type(value) == "table" then
                local lower = key:lower()
                if (lower:find("characterframe", 1, true) and (lower:find("tab", 1, true) or lower:find("side", 1, true)))
                    or lower:find("statistic", 1, true) or lower:find("sidetab", 1, true) then
                    names[#names + 1] = key
                end
            end
        end
    end)
    table.sort(names)
    for i = 1, math.min(#names, 40) do add("  " .. names[i] .. ": " .. Describe(rawget(_G, names[i]))) end
    if #names == 0 then add("  (none)") end
end

local SCRIPTS = { "OnMouseDown", "OnMouseUp", "OnClick", "OnEnter", "OnLeave", "OnShow" }

--- Campos (não funções) de uma tabela: "chave=tipo/valor".
local function DataKeys(frame, max)
    local parts = {}
    for key, value in pairs(frame) do
        if type(value) ~= "function" and key ~= 0 then
            local kind = type(value) == "table" and (Call(value, "GetObjectType") or "table") or Show(value)
            parts[#parts + 1] = tostring(key) .. "=" .. kind
        end
    end
    table.sort(parts)
    while #parts > (max or 40) do table.remove(parts) end
    return parts
end

--- Texturas e filhos de um frame (como a aba é desenhada e marca a seleção).
local function Regions(add, frame, indent)
    if type(frame.GetRegions) == "function" then
        for _, region in ipairs({ frame:GetRegions() }) do
            local w, h = Call(region, "GetSize")
            add(string.format("%sregion %s %s | shown %s | layer %s | atlas %s | texture %s | %sx%s | %s", indent,
                NameOf(region), Show(Call(region, "GetObjectType")), Show(Call(region, "IsShown")),
                Show(Call(region, "GetDrawLayer")), Show(Call(region, "GetAtlas")), Show(Call(region, "GetTexture")),
                Show(w and math.floor(w + 0.5)), Show(h and math.floor(h + 0.5)), Points(region)))
        end
    end
    if type(frame.GetChildren) == "function" then
        for _, child in ipairs({ frame:GetChildren() }) do
            add(indent .. "child " .. NameOf(child) .. ": " .. Describe(child))
        end
    end
end

local function TabInternals(add)
    add("")
    add("== Mode tabs internals ==")
    local frame = rawget(_G, "CharacterFrame")
    if type(frame) == "table" then
        add("  CharacterFrame data: " .. table.concat(DataKeys(frame, 60), ", "))
    end
    local container = rawget(_G, "CharacterFrameModeTabs")
    if type(container) == "table" then
        add("  ModeTabs data: " .. table.concat(DataKeys(container), ", "))
        local fns = Methods(container)
        add("  ModeTabs functions: " .. table.concat(fns, ", "))
    end
    for _, index in ipairs({ 1, 6 }) do
        local tab = rawget(_G, "CharacterFrameModeTab" .. index)
        if type(tab) == "table" then
            add(string.format("  ModeTab%d data: %s", index, table.concat(DataKeys(tab), ", ")))
            add(string.format("  ModeTab%d functions: %s", index, table.concat(Methods(tab), ", ")))
            local scripts = {}
            for _, script in ipairs(SCRIPTS) do
                local ok, fn = pcall(tab.GetScript, tab, script)
                scripts[#scripts + 1] = script .. "=" .. (ok and fn and "yes" or "no")
            end
            add(string.format("  ModeTab%d scripts: %s | mouse %s", index, table.concat(scripts, ", "),
                Show(Call(tab, "IsMouseEnabled"))))
            Regions(add, tab, "    ")
        end
    end
    local stats = rawget(_G, "StatisticsFrame")
    if type(stats) == "table" then
        add("  StatisticsFrame data: " .. table.concat(DataKeys(stats), ", "))
    end
end

function CharFrame:Report()
    local lines = {}
    local function add(text) lines[#lines + 1] = text end
    add("WowUtilities character frame debug (read-only; open the character window first)")
    for _, section in ipairs({ Environment, Functions, Tabs, Subframes, Children, Search, TabInternals }) do
        local ok, err = pcall(section, add)
        if not ok then add("  (section error: " .. tostring(err) .. ")") end
    end
    return lines
end

ns.Debug:Register("charframe", function()
    local ok, lines = pcall(CharFrame.Report, CharFrame)
    if not ok then lines = { "WowUtilities charframe debug failed: " .. tostring(lines) } end
    ns.Debug:Output("WowUtilities debug — character frame", lines)
end)
