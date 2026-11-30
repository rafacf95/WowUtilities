-- ============================================================
--  GearWindow.lua
--  Janela do planejador de equipamento (/wu gear e botão na janela de
--  personagem): espaços na disposição da janela de personagem, boneco 3D
--  vestindo o plano, seletor de planos (novo/renomear/excluir), caixa
--  "ID ou link do item" e resumo (item level médio, quantos já tem).
--  Como pôr um item: arrastar para o espaço; selecionar o espaço e dar
--  Shift+clique num link; ou digitar o ID / colar o link na caixa.
--  Dados e regras ficam em GearPlan/GearSlots/GearItems/GearOwnership;
--  aqui só exibição e entrada do jogador. Redesenho coalescido.
-- ============================================================

local _, ns = ...
local L = ns.L

local Window = {}
ns.GearWindow = Window

local W, Skin = ns.Widgets, ns.Skin
local Slots, Plan, Items, Ownership = ns.GearSlots, ns.GearPlan, ns.GearItems, ns.GearOwnership

local WIDTH, HEIGHT = 600, 760
local SIDE = 22            -- margem lateral das colunas
local TOP = -80            -- topo das colunas de espaços
local COLUMN_HEIGHT = 8 * (ns.GearSlotButton.SIZE + 8) - 8
local COALESCE_SECONDS = 0.1
local NAME_POPUP, DELETE_POPUP = "WOWUTILITIES_GEAR_PLAN_NAME", "WOWUTILITIES_GEAR_PLAN_DELETE"
local NOTE_POPUP = "WOWUTILITIES_GEAR_NOTE"
local IMPORT_POPUP = "WOWUTILITIES_GEAR_IMPORT"
local ITEM_EVENTS = { "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT" }

local frame, model, dropdown, input, status, summary, details, charButton
local buttons = {}   -- [slotID] = botão
local selected       -- slotID selecionado (ou nil)
local queued = false

local function Enabled() return ns.Config:Get("gear.enabled") == true end

local function Say(text)
    print("|cff66ccffWowUtilities|r: " .. text)
end

local function SetStatus(text, isError)
    if not status then return end
    status:SetText(text or "")
    if isError then status:SetTextColor(1, 0.35, 0.35) else status:SetTextColor(0.6, 1, 0.6) end
end

-- ----------------------------------------------------------------
-- Seleção e entrada de itens
-- ----------------------------------------------------------------

--- Origem do item do espaço selecionado, por extenso, na área de detalhes.
local function UpdateDetails()
    if not details then return end
    local entry = selected and Plan:Get(selected)
    if not entry then details:SetText("") return end
    local info = Items:Info(entry.id, entry.link)
    local lines = ns.GearItemSources:Lines(entry.id, { fullChain = true })
    local text = string.format(L["Where to get %s:"], info.name or ("#" .. entry.id)) .. "\n"
        .. (#lines > 0 and table.concat(lines, "\n") or L["Unknown source."])
    if entry.note then text = text .. "\n" .. string.format(L["Note: %s"], entry.note) end
    details:SetText(text)
end

local function Select(slotID)
    selected = slotID
    for id, button in pairs(buttons) do button:SetSelected(id == slotID) end
    UpdateDetails()
end

local REASONS = {
    notEquipment = function() return L["This item cannot be equipped."] end,
    notFound = function() return L["Item not found."] end,
    wrongSlot = function(slotID)
        local slot = Slots:Get(slotID)
        return string.format(L["This item does not fit the %s slot."], slot and slot.label or "?")
    end,
}

--- Põe no plano o item de `text` (ID ou link), no espaço `slotID` ou no escolhido pelo tipo.
--- Devolve o espaço usado ou nil (e mostra o motivo na janela).
function Window:AddItem(text, slotID)
    local id, link = Items:Parse(text)
    if not id then
        SetStatus(L["Type an item ID or paste an item link."], true)
        return nil
    end
    local equipLoc = Items:Basic(link or id)
    if not equipLoc and not Items:Exists(id) then
        SetStatus(L["Item not found."], true)
        return nil
    end
    local slot, reason = Plan:Place({ id = id, link = link, equipLoc = equipLoc }, slotID)
    if not slot then
        SetStatus((REASONS[reason] or REASONS.notFound)(slotID), true)
        return nil
    end
    Items:Request(id)
    local info = Items:Info(id, link)
    SetStatus(string.format(L["%s added to %s."], info.name or ("#" .. id), Slots:Get(slot).label))
    if input then input:SetText("") end
    Select(nil)
    return slot
end

--- Item que está no cursor (arrastado das bolsas/banco), ou nil.
local function CursorItem()
    local fn = rawget(_G, "GetCursorInfo")
    if type(fn) ~= "function" then return nil end
    local kind, id, link = ns.SafeCall(fn)
    if kind ~= "item" or type(id) ~= "number" then return nil end
    return link or id
end

local function DropCursor(button)
    local item = CursorItem()
    if not item then return false end
    local fn = rawget(_G, "ClearCursor")
    if type(fn) == "function" then pcall(fn) end
    Window:AddItem(item, button.slot.id)
    return true
end

local ACTIONS = {
    click = function(button)
        if DropCursor(button) then return end
        if selected == button.slot.id then Select(nil) else Select(button.slot.id) end
        if selected then SetStatus(string.format(L["%s selected: Shift+click an item link or type its ID."], button.slot.label)) end
    end,
    drop = function(button) DropCursor(button) end,
    clear = function(button) Plan:Clear(button.slot.id) end,
    note = function(button) Window:EditNote(button.slot.id) end,
    useEquipped = function(button)
        local link = ns.SafeCall(GetInventoryItemLink, "player", button.slot.id)
        if link then Window:AddItem(link, button.slot.id) end
    end,
}

--- Shift+clique num link com a janela aberta: vai para a caixa (se ela tem o foco)
--- ou direto para o espaço selecionado.
local function OnInsertLink(link)
    if not (frame and frame:IsShown()) or type(link) ~= "string" or not link:find("|Hitem:", 1, true) then return end
    if input and input:HasFocus() then
        input:SetText(link)
    elseif selected then
        Window:AddItem(link, selected)
    end
end

-- ----------------------------------------------------------------
-- Desenho
-- ----------------------------------------------------------------

local function TryOnPlan()
    if not model then return end
    pcall(function()
        model:SetUnit("player")
        model:Undress()
        local plan = Plan:Active()
        for _, slot in ipairs(Slots:All()) do
            local entry = plan and plan.items[slot.id]
            if entry then model:TryOn(entry.link or ("item:" .. entry.id)) end
        end
    end)
end

local function Summary(plan)
    local total, count, planned, owned = 0, 0, 0, 0
    for _, slot in ipairs(Slots:All()) do
        local entry = plan and plan.items[slot.id]
        if entry then
            planned = planned + 1
            local info = Items:Info(entry.id, entry.link)
            if type(info.ilvl) == "number" then
                -- Arma de duas mãos conta pelos dois espaços (como no jogo)
                local weight = (slot.id == Slots.MAIN_HAND and Slots:IsTwoHand(entry.equipLoc)
                    and not plan.items[Slots.OFF_HAND]) and 2 or 1
                total, count = total + info.ilvl * weight, count + weight
            end
            if Ownership:Where(entry.id) then owned = owned + 1 end
        end
    end
    local average = count > 0 and string.format("%.1f", total / count) or "-"
    return string.format(L["Average item level: %s  |  Owned: %d of %d planned"], average, owned, planned)
end

function Window:Refresh()
    queued = false
    if not frame then return end
    local plan = Plan:Active()
    for _, slot in ipairs(Slots:All()) do
        local entry = plan and plan.items[slot.id]
        local info = entry and Items:Info(entry.id, entry.link)
        buttons[slot.id]:SetItem(info, entry and Ownership:Where(entry.id), entry and entry.note)
    end
    UpdateDetails()
    if dropdown and dropdown.Refresh then dropdown:Refresh() end
    if summary then summary:SetText(Summary(plan)) end
    ns.GearStatsPanel:Refresh()
end

local function Queue()
    if queued or not (frame and frame:IsShown()) then return end
    queued = true
    if C_Timer and C_Timer.After then C_Timer.After(COALESCE_SECONDS, function() Window:Refresh() end) else Window:Refresh() end
end

-- ----------------------------------------------------------------
-- Popups (nome do plano, excluir)
-- ----------------------------------------------------------------

local function EditBoxOf(dialog)
    if type(dialog) ~= "table" then return nil end
    if type(dialog.GetEditBox) == "function" then
        local ok, box = pcall(dialog.GetEditBox, dialog)
        if ok and type(box) == "table" then return box end
    end
    return type(dialog.editBox) == "table" and dialog.editBox or (type(dialog.EditBox) == "table" and dialog.EditBox or nil)
end

local function AcceptName(dialog, data)
    local box = EditBoxOf(dialog)
    if box and data and data.onAccept then data.onAccept(box:GetText()) end
end

local function RegisterPopups()
    if type(StaticPopupDialogs) ~= "table" or StaticPopupDialogs[NAME_POPUP] then return end
    StaticPopupDialogs[NAME_POPUP] = {
        text = "%s", button1 = OKAY or "OK", button2 = CANCEL or "Cancel",
        hasEditBox = 1, maxLetters = 40,
        OnShow = function(dialog, data)
            local box = EditBoxOf(dialog)
            if box then box:SetText(data and data.initial or ""); box:SetFocus() end
        end,
        OnAccept = AcceptName,
        EditBoxOnEnterPressed = function(box)
            local dialog = box:GetParent()
            AcceptName(dialog, dialog.data)
            dialog:Hide()
        end,
        EditBoxOnEscapePressed = function(box) box:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[NOTE_POPUP] = {
        text = "%s", button1 = OKAY or "OK", button2 = CANCEL or "Cancel",
        hasEditBox = 1, maxLetters = 200,
        OnShow = StaticPopupDialogs[NAME_POPUP].OnShow,
        OnAccept = AcceptName,
        EditBoxOnEnterPressed = StaticPopupDialogs[NAME_POPUP].EditBoxOnEnterPressed,
        EditBoxOnEscapePressed = StaticPopupDialogs[NAME_POPUP].EditBoxOnEscapePressed,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[IMPORT_POPUP] = {
        text = "%s", button1 = L["Import"], button2 = CANCEL or "Cancel",
        hasEditBox = 1, maxLetters = 4000,
        OnShow = StaticPopupDialogs[NAME_POPUP].OnShow,
        OnAccept = AcceptName,
        EditBoxOnEnterPressed = StaticPopupDialogs[NAME_POPUP].EditBoxOnEnterPressed,
        EditBoxOnEscapePressed = StaticPopupDialogs[NAME_POPUP].EditBoxOnEscapePressed,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[DELETE_POPUP] = {
        text = L["Delete the plan \"%s\"?"], button1 = L["Delete"], button2 = CANCEL or "Cancel",
        OnAccept = function(_, data) if data and data.onAccept then data.onAccept() end end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
end

local function AskName(title, initial, onAccept)
    RegisterPopups()
    if type(StaticPopup_Show) ~= "function" then return end
    StaticPopup_Show(NAME_POPUP, title, nil, { initial = initial, onAccept = onAccept })
end

function Window:NewPlan()
    AskName(L["Name of the new plan:"], "", function(name)
        if not Plan:Create(name) then SetStatus(L["Type a name for the plan."], true) end
    end)
end

function Window:RenamePlan()
    local plan = Plan:Active()
    AskName(L["New name of the plan:"], plan and plan.name or "", function(name)
        if not Plan:Rename(Plan:ActiveIndex(), name) then SetStatus(L["Type a name for the plan."], true) end
    end)
end

--- Nota do jogador no espaço (vazia apaga).
function Window:EditNote(slotID)
    local entry = Plan:Get(slotID)
    if not entry then return end
    RegisterPopups()
    if type(StaticPopup_Show) ~= "function" then return end
    local slot = Slots:Get(slotID)
    StaticPopup_Show(NOTE_POPUP, string.format(L["Note for %s (empty deletes):"], slot and slot.label or "?"), nil,
        { initial = entry.note or "", onAccept = function(text) Plan:SetNote(slotID, text) end })
end

--- Código do plano ativo numa caixa de texto já selecionada (Ctrl+C).
function Window:ExportPlan()
    local code = ns.GearPlanCode:Export()
    if not code then return end
    ns.TextWindow:Show(L["Gear plan code"], code)
end

--- Cria um plano novo a partir de um código ou de uma lista de IDs/links.
function Window:ImportText(text)
    local added, skipped, name = ns.GearPlanCode:Import(text)
    if not added then
        SetStatus(L["Paste a plan code or a list of item IDs or links."], true)
        return nil
    end
    SetStatus(string.format(L["Plan \"%s\" created: %d item(s) added, %d skipped."], name, added, skipped), skipped > 0)
    return added
end

function Window:ImportPlan()
    RegisterPopups()
    if type(StaticPopup_Show) ~= "function" then return end
    StaticPopup_Show(IMPORT_POPUP, L["Paste a plan code, or item IDs or links separated by spaces:"], nil,
        { initial = "", onAccept = function(text) Window:ImportText(text) end })
end

function Window:DeletePlan()
    if #Plan:Plans() <= 1 then
        SetStatus(L["You need at least one plan."], true)
        return
    end
    RegisterPopups()
    local plan, index = Plan:Active(), Plan:ActiveIndex()
    if type(StaticPopup_Show) ~= "function" then return end
    StaticPopup_Show(DELETE_POPUP, plan.name, nil, { onAccept = function() Plan:Delete(index) end })
end

-- ----------------------------------------------------------------
-- Montagem
-- ----------------------------------------------------------------

local function SavePosition()
    if not (ns.db and ns.db.ui) then return end
    local point, _, relPoint, x, y = frame:GetPoint(1)
    if point then ns.db.ui.gearWindow = { point = point, relPoint = relPoint, x = x, y = y } end
end

local function RestorePosition()
    frame:ClearAllPoints()
    local saved = ns.db and ns.db.ui and ns.db.ui.gearWindow
    if saved and saved.point then
        frame:SetPoint(saved.point, UIParent, saved.relPoint or saved.point, saved.x or 0, saved.y or 0)
    else
        frame:SetPoint("CENTER")
    end
end

local function PlanItems()
    local list = {}
    for i, plan in ipairs(Plan:Plans()) do list[#list + 1] = { id = i, label = plan.name } end
    return list
end

local function BuildModel()
    local ok, created = pcall(CreateFrame, "DressUpModel", nil, frame)
    if not ok or type(created) ~= "table" then return end
    model = created
    model:SetPoint("TOPLEFT", SIDE + ns.GearSlotButton.SIZE + 18, TOP)
    model:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", -(SIDE + ns.GearSlotButton.SIZE + 18), TOP - COLUMN_HEIGHT)
    -- Girar arrastando com o mouse
    local rotation, lastX = 0, nil
    model:EnableMouse(true)
    model:SetScript("OnMouseDown", function() lastX = ns.SafeCall(GetCursorPosition) end)
    model:SetScript("OnMouseUp", function() lastX = nil end)
    model:SetScript("OnUpdate", function(self)
        if not lastX then return end
        local x = ns.SafeCall(GetCursorPosition)
        if type(x) ~= "number" then return end
        rotation = rotation + (x - lastX) * 0.01
        lastX = x
        pcall(self.SetRotation, self, rotation)
    end)
end

local function BuildSlots()
    local size = ns.GearSlotButton.SIZE
    local left, right, bottom = Slots:Column("left"), Slots:Column("right"), Slots:Column("bottom")
    local leftStep = (COLUMN_HEIGHT - size) / math.max(#left - 1, 1)
    local rightStep = (COLUMN_HEIGHT - size) / math.max(#right - 1, 1)
    for i, slot in ipairs(left) do
        local b = ns.GearSlotButton:Create(frame, slot, ACTIONS)
        b:SetPoint("TOPLEFT", SIDE, TOP - (i - 1) * leftStep)
        buttons[slot.id] = b
    end
    for i, slot in ipairs(right) do
        local b = ns.GearSlotButton:Create(frame, slot, ACTIONS)
        b:SetPoint("TOPRIGHT", -SIDE, TOP - (i - 1) * rightStep)
        buttons[slot.id] = b
    end
    local spacing = size + 12
    local startX = -((#bottom - 1) * spacing) / 2
    for i, slot in ipairs(bottom) do
        local b = ns.GearSlotButton:Create(frame, slot, ACTIONS)
        b:SetPoint("TOP", frame, "TOP", startX + (i - 1) * spacing, TOP - COLUMN_HEIGHT - 14)
        buttons[slot.id] = b
    end
end

local function BuildTop()
    local label = Skin.Text(frame, L["Plan:"], "GameFontNormal")
    label:SetPoint("TOPLEFT", SIDE, -42)
    dropdown = Skin.Dropdown(frame, PlanItems, function() return Plan:ActiveIndex() end,
        function(index) Plan:Select(index) end, 190)
    dropdown:SetPoint("LEFT", label, "RIGHT", 10, 0)
    local new = W.Button(frame, L["New"], 80, function() Window:NewPlan() end)
    new:SetPoint("LEFT", dropdown, "RIGHT", 10, 0)
    local rename = W.Button(frame, L["Rename"], 90, function() Window:RenamePlan() end)
    rename:SetPoint("LEFT", new, "RIGHT", 4, 0)
    local delete = W.Button(frame, L["Delete"], 80, function() Window:DeletePlan() end)
    delete:SetPoint("LEFT", rename, "RIGHT", 4, 0)
end

local function BuildInput()
    local y = TOP - COLUMN_HEIGHT - 14 - ns.GearSlotButton.SIZE - 22
    local label = Skin.Text(frame, L["Item ID or link:"], "GameFontNormal")
    label:SetPoint("TOPLEFT", SIDE, y - 4)
    input = CreateFrame("EditBox", "WowUtilitiesGearItemInput", frame, "InputBoxTemplate")
    input:SetSize(200, 22)
    input:SetAutoFocus(false)
    input:SetPoint("LEFT", label, "RIGHT", 12, 0)
    input:SetScript("OnEnterPressed", function(self) Window:AddItem(self:GetText(), selected) end)
    input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    local add = W.Button(frame, L["Add"], 90, function() Window:AddItem(input:GetText(), selected) end)
    add:SetPoint("LEFT", input, "RIGHT", 10, 0)

    status = Skin.Text(frame, "", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", SIDE, y - 34)
    status:SetPoint("RIGHT", frame, "RIGHT", -SIDE, 0)
    status:SetJustifyH("LEFT")

    local hint = Skin.Text(frame, L["Drag items onto the slots, or select a slot and Shift+click an item link. Right-click a slot for options."], "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", SIDE, y - 54)
    hint:SetPoint("RIGHT", frame, "RIGHT", -SIDE, 0)
    hint:SetJustifyH("LEFT")

    details = Skin.Text(frame, "", "GameFontHighlightSmall")
    details:SetPoint("TOPLEFT", SIDE, y - 80)
    details:SetPoint("RIGHT", frame, "RIGHT", -SIDE, 0)
    details:SetJustifyH("LEFT")
    details:SetJustifyV("TOP")

    summary = Skin.Text(frame, "", "GameFontHighlight")
    summary:SetPoint("BOTTOMLEFT", SIDE, 48)

    local import = W.Button(frame, L["Import"], 96, function() Window:ImportPlan() end)
    import:SetPoint("BOTTOMRIGHT", -SIDE, 14)
    local export = W.Button(frame, L["Export"], 96, function() Window:ExportPlan() end)
    export:SetPoint("RIGHT", import, "LEFT", -4, 0)
    local stats = W.Button(frame, L["Stats"], 110, function() ns.GearStatsPanel:Toggle(frame) end)
    stats:SetPoint("RIGHT", export, "LEFT", -4, 0)
end

local function Build()
    frame = Skin.Window("WowUtilitiesGearWindow", L["Gear planner"], WIDTH, HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePosition() end)
    frame:Hide()
    BuildModel()
    BuildSlots()
    BuildTop()
    BuildInput()
    -- O Questie leva alguns segundos para preparar os dados após o login: a cada abertura
    -- as origens são consultadas de novo (nada fica preso a uma consulta feita cedo demais)
    frame:SetScript("OnShow", function()
        ns.GearItemSources:Reset()
        ns.GearQuestChain:Reset()
        TryOnPlan()
        Window:Refresh()
    end)
    frame:SetScript("OnHide", function() Select(nil); SetStatus("") end)
    tinsert(UISpecialFrames, "WowUtilitiesGearWindow") -- ESC fecha
    RestorePosition()
end

function Window:Show()
    if not Enabled() then
        Say(L["The gear planner is turned off. Turn it on in /wu > Gear planner."])
        return
    end
    if not frame then Build() end
    frame:Show()
end

function Window:Hide() if frame then frame:Hide() end end
function Window:IsShown() return frame ~= nil and frame:IsShown() end
function Window:Toggle() if self:IsShown() then self:Hide() else self:Show() end end

--- Partes da janela para os testes (nil antes de abrir).
function Window:Parts()
    return { frame = frame, model = model, input = input, status = status, summary = summary, details = details,
             buttons = buttons, selected = selected, characterButton = charButton }
end

-- ----------------------------------------------------------------
-- Botão na janela de personagem
-- ----------------------------------------------------------------

local function UpdateCharacterButton()
    if not charButton then return end
    if Enabled() and ns.Config:Get("gear.characterButton") then charButton:Show() else charButton:Hide() end
end

--- Põe o botão acima de tudo o que cobre a aba de personagem (o boneco 3D e os
--- espaços ganham níveis maiores que o do painel quando a aba abre).
local function RaiseCharacterButton()
    if not charButton then return end
    local level = 0
    for _, name in ipairs({ "PaperDollFrame", "PaperDollItemsFrame", "CharacterModelScene", "CharacterWristSlot" }) do
        local frame = rawget(_G, name)
        if type(frame) == "table" and type(frame.GetFrameLevel) == "function" then
            local ok, value = pcall(frame.GetFrameLevel, frame)
            if ok and type(value) == "number" and value > level then level = value end
        end
    end
    charButton:SetFrameLevel(level + 10)
end

local function BuildCharacterButton()
    -- Filho do painel da aba de personagem: só aparece nela (não em Reputação, Perícias...)
    local parent = rawget(_G, "PaperDollFrame")
    if type(parent) ~= "table" then parent = rawget(_G, "CharacterFrame") end
    if type(parent) ~= "table" or charButton then return end
    charButton = CreateFrame("Button", "WowUtilitiesGearCharacterButton", parent)
    charButton:SetSize(26, 26)
    -- Abaixo do último espaço da coluna esquerda (pulsos), canto livre da janela.
    -- A borda direita tem abas no Forever (cobriam o botão).
    local wrist = rawget(_G, "CharacterWristSlot")
    if type(wrist) == "table" then
        charButton:SetPoint("TOPLEFT", wrist, "BOTTOMLEFT", 4, -12)
    else
        charButton:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 24, 40)
    end
    RaiseCharacterButton()
    if type(parent.HookScript) == "function" then parent:HookScript("OnShow", RaiseCharacterButton) end
    charButton:SetScript("OnShow", RaiseCharacterButton)
    local icon = charButton:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()
    icon:SetTexture("Interface\\Icons\\INV_Misc_Note_01")
    local highlight = charButton:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.25)
    charButton:SetScript("OnClick", function() Window:Toggle() end)
    charButton:SetScript("OnEnter", function(self)
        if not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(L["Gear planner"], 1, 1, 1)
        GameTooltip:AddLine(L["Plan your best in slot gear."], 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    charButton:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    UpdateCharacterButton()
end

-- ----------------------------------------------------------------
-- Ligações
-- ----------------------------------------------------------------

local events = CreateFrame("Frame")
events:SetScript("OnEvent", Queue)

ns.Bus:Subscribe("READY", function()
    for _, event in ipairs(ITEM_EVENTS) do pcall(events.RegisterEvent, events, event) end
    -- O Shift+clique passa por ChatEdit_InsertLink ou, em clientes mais novos, por
    -- ChatFrameUtil.InsertLink (que podem chamar um ao outro): o mesmo link no mesmo
    -- instante só conta uma vez.
    local lastLink, lastTime
    local function Hooked(link)
        local now = ns.SafeCall(GetTime)
        if link == lastLink and now == lastTime then return end
        lastLink, lastTime = link, now
        pcall(OnInsertLink, link)
    end
    if type(rawget(_G, "ChatEdit_InsertLink")) == "function" then
        hooksecurefunc("ChatEdit_InsertLink", Hooked)
    end
    local util = rawget(_G, "ChatFrameUtil")
    if type(util) == "table" and type(util.InsertLink) == "function" then
        hooksecurefunc(util, "InsertLink", Hooked)
    end
    BuildCharacterButton()
end)

ns.Bus:Subscribe("GEAR_PLAN_CHANGED", function()
    if frame and frame:IsShown() then TryOnPlan() end
    Queue()
end)
ns.Bus:Subscribe("GEAR_OWNERSHIP_CHANGED", Queue)
ns.Bus:Subscribe("GEAR_SOURCES_CHANGED", Queue)
ns.Bus:Subscribe("CONFIG_CHANGED", function(path)
    if type(path) ~= "string" or not (path == "gear" or path:find("^gear%.")) then return end
    UpdateCharacterButton()
    if not Enabled() then Window:Hide() end
end)

ns.Commands:Register("gear", function() Window:Toggle() end, L["opens the gear planner"])
