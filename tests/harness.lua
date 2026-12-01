-- ============================================================
--  harness.lua — WoW simulado + testes do WowUtilities.
--  Rodado por tests/run.py (lupa, Lua 5.1), uma vez por variação.
--  Entradas (globais definidas pelo run.py):
--    HARNESS_ROOT    pasta do addon
--    HARNESS_FILES   arquivos na ordem do .toc
--    HARNESS_VARIANT { name, locale, editmode, legacyDb, lsm, oldPicker, coin }
--  Devolve { fail = n, pass = n, lines = { ... } }.
--
--  Organização:
--    1. Núcleo do simulador (H): tempo, eventos, erros, prints.
--    2. Widgets (frames, texturas, textos) com geometria simples.
--    3. APIs do jogo (unidades, itens, bolsas, voo, tooltip...).
--    4. Variação (locale, LibEditMode, LibSharedMedia, banco legado...).
--    5. Carga do addon na ordem do .toc e boot (ADDON_LOADED).
--    6. Testes, um bloco por módulo.
--  Os testes compartilham o estado do jogo e rodam em ordem.
-- ============================================================

local VARIANT = HARNESS_VARIANT
local unpack = unpack or table.unpack

-- ================================================================
-- 1. Núcleo do simulador
-- ================================================================

local H = { now = 1000, timers = {}, errors = {}, printed = {}, all = {}, eventFrames = {} }

local originals = {} -- set(nome, valor) guarda o valor original UMA vez (restore() volta a ele)

--- Troca uma global durante um teste; restore() devolve todas ao valor original.
local function set(name, value)
    if originals[name] == nil then originals[name] = { value = rawget(_G, name) } end
    rawset(_G, name, value)
end

local function restore()
    for name, saved in pairs(originals) do rawset(_G, name, saved.value) end
    originals = {}
end

function GetTime() return H.now end
time = os.time
date = os.date

C_Timer = {
    After = function(delay, fn)
        H.timers[#H.timers + 1] = { at = H.now + (delay or 0), fn = fn, seq = #H.timers + 1 }
    end,
}

--- Avança o relógio, roda os timers vencidos (inclusive os criados por eles) e,
--- no fim, um OnUpdate dos frames visíveis (no jogo ele roda a cada quadro).
function H.advance(seconds)
    H.runTimers(seconds)
    local elapsed = seconds or 0
    for _, obj in ipairs(H.all) do
        local s = rawget(obj, "__h")
        if s.scripts and s.scripts.OnUpdate and obj:IsVisible() then H.script(obj, "OnUpdate", elapsed) end
    end
end

function H.runTimers(seconds)
    local target = H.now + (seconds or 0)
    while true do
        local best, index
        for i, timer in ipairs(H.timers) do
            if timer.at <= target and (not best or timer.at < best.at) then best, index = timer, i end
        end
        if not best then break end
        table.remove(H.timers, index)
        if best.at > H.now then H.now = best.at end
        local ok, err = pcall(best.fn)
        if not ok then H.errors[#H.errors + 1] = err end
    end
    H.now = target
end

local function ErrorHandler(err) H.errors[#H.errors + 1] = tostring(err) end
function geterrorhandler() return ErrorHandler end
function seterrorhandler() end

print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    H.printed[#H.printed + 1] = table.concat(parts, " ")
end

--- Última mensagem impressa que contém `text` (busca literal), ou nil.
function H.printedWith(text, since)
    for i = #H.printed, (since or 0) + 1, -1 do
        if H.printed[i]:find(text, 1, true) then return H.printed[i] end
    end
end

-- Utilitários globais do WoW
tinsert, tremove, tContains = table.insert, table.remove, function(t, v)
    for _, x in pairs(t) do if x == v then return true end end
    return false
end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
strsplit = function(sep, text, limit)
    local out, pos = {}, 1
    while true do
        if limit and #out == limit - 1 then break end
        local s, e = text:find(sep, pos, true)
        if not s then break end
        out[#out + 1] = text:sub(pos, s - 1)
        pos = e + 1
    end
    out[#out + 1] = text:sub(pos)
    return unpack(out)
end
strjoin = function(sep, ...) return table.concat({ ... }, sep) end
strlower, strupper, strfind, strsub, strlen, strmatch, gsub, format =
    string.lower, string.upper, string.find, string.sub, string.len, string.match, string.gsub, string.format
floor, ceil, abs, max, min, mod = math.floor, math.ceil, math.abs, math.max, math.min, math.fmod
debugstack = function() return "" end

function hooksecurefunc(a, b, c)
    local tbl, name, fn = a, b, c
    if type(a) == "string" then tbl, name, fn = _G, a, b end
    local original = tbl[name]
    assert(type(original) == "function", "hooksecurefunc: " .. tostring(name) .. " nao e funcao")
    tbl[name] = function(...)
        local r = { original(...) }
        fn(...)
        return unpack(r)
    end
end

-- ================================================================
-- 2. Widgets
-- ================================================================

local SCREEN_W, SCREEN_H = 1920, 1080
local Classes = {}

local function Class(name, parent)
    local methods = setmetatable({}, parent and { __index = Classes[parent].methods } or nil)
    Classes[name] = { methods = methods, meta = { __index = methods }, parent = parent }
    return methods
end

local function S(obj) return rawget(obj, "__h") end

local function New(kind, name, parent)
    local obj = setmetatable({ __h = {
        kind = kind, name = name, parent = parent, shown = true, points = {}, scripts = {},
        width = 0, height = 0, scale = 1, alpha = 1, level = 1, events = {}, children = {}, id = 0,
    } }, Classes[kind].meta)
    if parent and S(parent) then local kids = S(parent).children; kids[#kids + 1] = obj end
    if type(name) == "string" then rawset(_G, name, obj) end
    H.all[#H.all + 1] = obj
    return obj
end

--- Chama o script `name` do objeto (sem erro se não houver).
function H.script(obj, name, ...)
    local fn = S(obj).scripts[name]
    if fn then
        local ok, err = pcall(fn, obj, ...)
        if not ok then H.errors[#H.errors + 1] = err end
    end
end

-- ----- Region (base de tudo) -----
local Region = Class("Region")

function Region:GetName() return S(self).name end
function Region:GetObjectType() return S(self).kind end
function Region:IsObjectType(kind)
    local class = S(self).kind
    while class do
        if class == kind then return true end
        class = Classes[class].parent
    end
    return false
end
function Region:GetParent() return S(self).parent end
function Region:SetParent(parent) S(self).parent = parent end
function Region:IsShown() return S(self).shown end
function Region:IsVisible()
    local obj = self
    while obj do
        if not S(obj) or not S(obj).shown then return false end
        obj = S(obj).parent
    end
    return true
end
function Region:Show()
    local s = S(self)
    if s.shown then return end
    s.shown = true
    H.script(self, "OnShow")
end
function Region:Hide()
    local s = S(self)
    if not s.shown then return end
    s.shown = false
    H.script(self, "OnHide")
end
function Region:SetShown(flag) if flag then self:Show() else self:Hide() end end

local function Resolve(rel) if type(rel) == "string" then return rawget(_G, rel) end return rel end

function Region:SetPoint(point, rel, relPoint, x, y)
    local s = S(self)
    if type(rel) == "number" then -- SetPoint("TOPLEFT", 10, -5)
        rel, relPoint, x, y = nil, nil, rel, relPoint
    elseif type(relPoint) == "number" then -- SetPoint("TOPLEFT", frame, 10, -5)
        relPoint, x, y = nil, relPoint, x
    end
    rel = Resolve(rel) or s.parent or UIParent
    assert(type(point) == "string", "SetPoint: ponto invalido")
    for i, p in ipairs(s.points) do
        if p.point == point then table.remove(s.points, i) break end
    end
    s.points[#s.points + 1] = { point = point, rel = rel, relPoint = relPoint or point, x = x or 0, y = y or 0 }
end
function Region:SetAllPoints(rel)
    rel = Resolve(rel) or S(self).parent or UIParent
    self:ClearAllPoints()
    self:SetPoint("TOPLEFT", rel, "TOPLEFT", 0, 0)
    self:SetPoint("BOTTOMRIGHT", rel, "BOTTOMRIGHT", 0, 0)
end
function Region:ClearAllPoints() S(self).points = {} end
function Region:GetNumPoints() return #S(self).points end
function Region:GetPoint(i)
    local p = S(self).points[i or 1]
    if p then return p.point, p.rel, p.relPoint, p.x, p.y end
end
function Region:SetWidth(w) S(self).width = w end
function Region:SetHeight(h) S(self).height = h end
function Region:SetSize(w, h) S(self).width, S(self).height = w, h or w end

local function AnchorXY(rect, point)
    local x = point:find("LEFT") and rect.l or (point:find("RIGHT") and rect.r) or (rect.l + rect.r) / 2
    local y = point:find("TOP") and rect.t or (point:find("BOTTOM") and rect.b) or (rect.b + rect.t) / 2
    return x, y
end

--- Retângulo na tela { l, b, r, t } (sem considerar escala), ou nil sem pontos.
function H.rect(obj, depth)
    depth = depth or 0
    if obj == UIParent then return { l = 0, b = 0, r = SCREEN_W, t = SCREEN_H } end
    local s = S(obj)
    if not s or #s.points == 0 or depth > 30 then return nil end
    local w, h = s.width, s.height
    local left, right, top, bottom, cx, cy
    for _, p in ipairs(s.points) do
        local rr = H.rect(p.rel, depth + 1)
        if not rr then return nil end
        local ax, ay = AnchorXY(rr, p.relPoint)
        ax, ay = ax + p.x, ay + p.y
        if p.point:find("LEFT") then left = ax elseif p.point:find("RIGHT") then right = ax else cx = ax end
        if p.point:find("TOP") then top = ay elseif p.point:find("BOTTOM") then bottom = ay else cy = ay end
    end
    if left and right then w = right - left end
    if top and bottom then h = top - bottom end
    local l = left or (right and right - w) or (cx - w / 2)
    local b = bottom or (top and top - h) or (cy - h / 2)
    return { l = l, b = b, r = l + w, t = b + h }
end

function Region:GetWidth()
    local s = S(self)
    if #s.points > 1 then local r = H.rect(self); if r then return r.r - r.l end end
    return s.width
end
function Region:GetHeight()
    local s = S(self)
    if #s.points > 1 then local r = H.rect(self); if r then return r.t - r.b end end
    return s.height
end
function Region:GetSize() return self:GetWidth(), self:GetHeight() end
function Region:GetLeft() local r = H.rect(self) return r and r.l end
function Region:GetRight() local r = H.rect(self) return r and r.r end
function Region:GetTop() local r = H.rect(self) return r and r.t end
function Region:GetBottom() local r = H.rect(self) return r and r.b end
function Region:GetCenter()
    local r = H.rect(self)
    if r then return (r.l + r.r) / 2, (r.b + r.t) / 2 end
end
function Region:SetAlpha(a) S(self).alpha = a end
function Region:GetAlpha() return S(self).alpha end
function Region:SetScale(scale) S(self).scale = scale end
function Region:GetScale() return S(self).scale end
function Region:GetEffectiveScale()
    local scale, obj = 1, self
    while obj and S(obj) do scale = scale * S(obj).scale; obj = S(obj).parent end
    return scale
end
function Region:SetDrawLayer() end
function Region:IsMouseOver() return H.mouseOver == self end

-- ----- Texture -----
local Texture = Class("Texture", "Region")
function Texture:SetTexture(path) S(self).texture = path end
function Texture:GetTexture() return S(self).texture end
function Texture:SetColorTexture(r, g, b, a) S(self).color = { r, g, b, a } end
function Texture:SetVertexColor(r, g, b, a) S(self).vertex = { r, g, b, a } end
function Texture:GetVertexColor() local c = S(self).vertex or { 1, 1, 1, 1 } return unpack(c) end
function Texture:SetBlendMode() end
function Texture:SetTexCoord() end
function Texture:SetDesaturated() end
function Texture:SetAtlas(atlas) S(self).texture = atlas end

-- ----- FontString -----
local FontString = Class("FontString", "Region")
function FontString:SetText(text) S(self).text = text end
function FontString:GetText() return S(self).text end
function FontString:SetFormattedText(fmt, ...) S(self).text = string.format(fmt, ...) end
function FontString:SetFont(path, size, flags) S(self).font = { path, size, flags } return true end
function FontString:GetFont() local f = S(self).font or { "Fonts\\FRIZQT__.TTF", 12, "" } return unpack(f) end
function FontString:SetFontObject(obj) S(self).fontObject = obj end
function FontString:SetTextColor(r, g, b, a) S(self).textColor = { r, g, b, a } end
function FontString:GetTextColor() local c = S(self).textColor or { 1, 1, 1, 1 } return unpack(c) end
function FontString:SetJustifyH(v) S(self).justifyH = v end
function FontString:SetJustifyV() end
function FontString:SetWordWrap() end
function FontString:SetNonSpaceWrap() end
function FontString:SetMaxLines() end
function FontString:SetShadowOffset() end
function FontString:GetStringWidth() return #(S(self).text or "") * 6 end
function FontString:GetStringHeight()
    -- Simula a quebra de linha: ~7 px por letra, 14 px por linha (largura definida antes de medir)
    local width, text = S(self).width, tostring(S(self).text or "")
    if not width or width <= 0 then return 14 end
    return math.max(1, math.ceil(#text * 7 / width)) * 14
end

-- ----- Frame -----
local Frame = Class("Frame", "Region")
function Frame:SetScript(name, fn) S(self).scripts[name] = fn end
function Frame:GetScript(name) return S(self).scripts[name] end
function Frame:HasScript() return true end
function Frame:HookScript(name, fn)
    local old = S(self).scripts[name]
    if old then
        S(self).scripts[name] = function(...) old(...); fn(...) end
    else
        S(self).scripts[name] = fn
    end
end
function Frame:RegisterEvent(event)
    local s = S(self)
    if not s.events[event] then
        s.events[event] = true
        -- Uma entrada por frame (como no jogo, cada evento chega uma vez a cada frame)
        if not s.listed then
            s.listed = true
            H.eventFrames[#H.eventFrames + 1] = self
        end
    end
end
function Frame:UnregisterEvent(event) S(self).events[event] = nil end
function Frame:UnregisterAllEvents() S(self).events = {} end
function Frame:IsEventRegistered(event) return S(self).events[event] == true end
function Frame:CreateTexture(name, layer) return New("Texture", name, self) end
function Frame:CreateFontString(name, layer, template) return New("FontString", name, self) end
function Frame:SetFrameStrata(v) S(self).strata = v end
function Frame:GetFrameStrata() return S(self).strata or "MEDIUM" end
function Frame:SetFrameLevel(v) S(self).level = v end
function Frame:GetFrameLevel() return S(self).level end
function Frame:SetClampedToScreen() end
function Frame:SetMovable(v) S(self).movable = v end
function Frame:IsMovable() return S(self).movable == true end
function Frame:EnableMouse(v) S(self).mouse = v end
function Frame:IsMouseEnabled() return S(self).mouse == true end
function Frame:EnableMouseWheel() end
function Frame:EnableKeyboard() end
function Frame:RegisterForDrag() end
function Frame:RegisterForClicks() end
function Frame:StartMoving() end
function Frame:StopMovingOrSizing() end
function Frame:SetID(id) S(self).id = id end
function Frame:GetID() return S(self).id end
function Frame:GetChildren() return unpack(S(self).children) end
function Frame:GetNumChildren() return #S(self).children end
function Frame:SetToplevel() end
function Frame:Raise() end
function Frame:SetHitRectInsets() end

local BackdropMethods = {
    SetBackdrop = function(self, info) S(self).backdrop = info end,
    GetBackdrop = function(self) return S(self).backdrop end,
    SetBackdropColor = function(self, r, g, b, a) S(self).backdropColor = { r, g, b, a } end,
    SetBackdropBorderColor = function(self, r, g, b, a) S(self).borderColor = { r, g, b, a } end,
}

-- ----- Button / CheckButton -----
local Button = Class("Button", "Frame")
function Button:SetText(text) S(self).text = text end
function Button:GetText() return S(self).text end
function Button:Click(button)
    if S(self).enabled == false then return end
    H.script(self, "OnClick", button or "LeftButton", false)
end
function Button:Enable() S(self).enabled = true end
function Button:Disable() S(self).enabled = false end
function Button:SetEnabled(flag) S(self).enabled = flag and true or false end
function Button:IsEnabled() return S(self).enabled ~= false end
function Button:SetNormalFontObject() end
function Button:SetHighlightFontObject() end
function Button:SetDisabledFontObject() end
function Button:SetNormalTexture() end
function Button:SetPushedTexture() end
function Button:SetHighlightTexture() end
function Button:GetFontString() return nil end

local CheckButton = Class("CheckButton", "Button")
function CheckButton:SetChecked(v) S(self).checked = v and true or false end
function CheckButton:GetChecked() return S(self).checked == true end
function CheckButton:SetCheckedTexture(t) S(self).checkedTexture = t end
function CheckButton:SetDisabledCheckedTexture(t) S(self).disabledCheckedTexture = t end
function CheckButton:Click(button)
    if S(self).enabled == false then return end
    S(self).checked = not S(self).checked
    H.script(self, "OnClick", button or "LeftButton", false)
end

Class("DropdownButton", "Button")
local Dropdown = Classes.DropdownButton.methods
function Dropdown:SetupMenu(generator) S(self).generator = generator; self:GenerateMenu() end
function Dropdown:GenerateMenu()
    local root = { radios = {} }
    function root:CreateRadio(label, isSelected, onSelect)
        local description = { label = label, isSelected = isSelected, onSelect = onSelect, initializers = {} }
        function description:AddInitializer(fn) self.initializers[#self.initializers + 1] = fn end
        self.radios[#self.radios + 1] = description
        return description
    end
    function root:SetScrollMode(extent) self.scrollExtent = extent end
    S(self).generator(self, root)
    S(self).menu = root
end

-- ----- StatusBar / Slider -----
local StatusBar = Class("StatusBar", "Frame")
function StatusBar:SetMinMaxValues(a, b) S(self).min, S(self).max = a, b end
function StatusBar:GetMinMaxValues() return S(self).min, S(self).max end
function StatusBar:SetValue(v) S(self).value = v end
function StatusBar:GetValue() return S(self).value end
function StatusBar:SetStatusBarTexture(path) S(self).barTexture = path end
function StatusBar:GetStatusBarTexture() return S(self).barTexture end
function StatusBar:SetStatusBarColor(r, g, b) S(self).barColor = { r, g, b } end
function StatusBar:GetStatusBarColor() return unpack(S(self).barColor or { 1, 1, 1 }) end

local Slider = Class("Slider", "Frame")
function Slider:SetMinMaxValues(a, b) S(self).min, S(self).max = a, b end
function Slider:GetMinMaxValues() return S(self).min, S(self).max end
function Slider:SetValueStep(v) S(self).step = v end
function Slider:SetObeyStepOnDrag() end
function Slider:SetOrientation() end
function Slider:SetThumbTexture(path)
    S(self).thumb = S(self).thumb or New("Texture", nil, self)
    S(self).thumb:SetTexture(path)
end
function Slider:GetThumbTexture() return S(self).thumb end
function Slider:GetValue() return S(self).value end
local function SetSliderValue(self, v, userInput)
    local s = S(self)
    if s.min then v = math.max(s.min, math.min(s.max, v)) end
    if s.value == v then return end
    s.value = v
    H.script(self, "OnValueChanged", v, userInput)
end
function Slider:SetValue(v) SetSliderValue(self, v, false) end
--- Simula o jogador arrastando o slider.
function H.slide(slider, v) SetSliderValue(slider, v, true) end

-- ----- EditBox / ScrollFrame / Cooldown -----
local EditBox = Class("EditBox", "Frame")
function EditBox:SetText(text)
    S(self).text = text
    H.script(self, "OnTextChanged", false)
end
function EditBox:GetText() return S(self).text or "" end
function EditBox:SetMultiLine() end
function EditBox:SetAutoFocus() end
function EditBox:SetFontObject() end
function EditBox:SetFocus() S(self).focus = true end
function EditBox:ClearFocus() S(self).focus = false end
function EditBox:HasFocus() return S(self).focus == true end
function EditBox:HighlightText() S(self).highlighted = true end
function EditBox:SetMaxLetters() end
function EditBox:SetTextInsets() end
function EditBox:Insert(text) self:SetText((S(self).text or "") .. text) end

local ScrollFrame = Class("ScrollFrame", "Frame")
function ScrollFrame:SetScrollChild(child) S(self).child = child end
function ScrollFrame:GetScrollChild() return S(self).child end
function ScrollFrame:SetVerticalScroll() end

local Cooldown = Class("Cooldown", "Frame")
function Cooldown:SetCooldown(start, duration) S(self).cooldown = { start, duration } end
function Cooldown:Clear() S(self).cooldown = nil end
function Cooldown:SetDrawEdge() end
function Cooldown:SetHideCountdownNumbers() end

-- ----- GameTooltip -----
-- Boneco 3D (só o que o diagnóstico do planejador de equipamento consulta)
local DressUpModel = Class("DressUpModel", "Frame")
for _, method in ipairs({ "SetUnit", "Dress", "SetAutoDress", "SetRotation", "SetPosition" }) do
    DressUpModel[method] = function() end
end
-- Guarda o que foi vestido (planejador de equipamento)
function DressUpModel:Undress() S(self).worn = {} end
function DressUpModel:TryOn(item) S(self).worn = S(self).worn or {}; table.insert(S(self).worn, item) end
function DressUpModel:Worn() return S(self).worn or {} end
-- Cena 3D com o ator do jogador (como a janela de personagem; ver /wu debug charframe)
local ModelScene = Class("ModelScene", "Frame")
function ModelScene:TransitionToModelSceneID(id)
    S(self).sceneID = id
    local camera = { zoom = 10 }
    function camera:GetZoomDistance() return self.zoom end
    function camera:SetZoomDistance(d) self.zoom = d end
    rawset(self, "activeCamera", camera)
end
function ModelScene:GetPlayerActor()
    if not S(self).sceneID then return nil end
    if not S(self).actor then
        local actor = { worn = {}, yaw = 0, animations = 0 }
        function actor:SetModelByUnit(unit) self.unit = unit end
        function actor:Undress() self.worn = {} end
        function actor:TryOn(item) table.insert(self.worn, item) end
        function actor:SetYaw(yaw) self.yaw = yaw end
        function actor:GetYaw() return self.yaw end
        function actor:SetSheathed(flag) self.sheathed = flag end
        function actor:SetAnimation() self.animations = self.animations + 1 end
        function actor:Worn() return self.worn end
        S(self).actor = actor
    end
    return S(self).actor
end

local Tooltip = Class("GameTooltip", "Frame")
function Tooltip:SetOwner(owner) S(self).owner = owner; S(self).lines = {} end
function Tooltip:ClearLines() S(self).lines = {} end
local function SyncLines(self)
    local name = S(self).name
    if not name then return end
    for i, text in ipairs(S(self).lines) do
        local region = rawget(_G, name .. "TextLeft" .. i) or New("FontString", name .. "TextLeft" .. i, self)
        region:SetText(text)
    end
end
function Tooltip:AddLine(text) local l = S(self).lines; l[#l + 1] = text; SyncLines(self) end
function Tooltip:AddDoubleLine(a) self:AddLine(a) end
function Tooltip:NumLines() return #(S(self).lines or {}) end
function Tooltip:SetHyperlink(link) S(self).hyperlink = link end
function Tooltip:SetInventoryItem(unit, slot)
    S(self).lines = {}
    for _, text in ipairs(H.inventoryTooltip(slot, unit) or {}) do self:AddLine(text) end
end
function Tooltip:GetUnit()
    local unit = H.tooltipUnit
    local data = unit and H.units[unit]
    return data and data.name, unit
end
function Tooltip:SetUnit(unit) H.tooltipUnit = unit end

-- ----- CreateFrame -----
function CreateFrame(kind, name, parent, template)
    if not Classes[kind] or kind == "Region" or kind == "Texture" or kind == "FontString" then
        error("CreateFrame: tipo desconhecido " .. tostring(kind), 2)
    end
    local obj = New(kind, name, parent)
    if type(template) == "string" and template:find("BackdropTemplate") then
        for key, fn in pairs(BackdropMethods) do rawset(obj, key, fn) end
    end
    if type(template) == "string" and not VARIANT.noTemplates then
        for each in template:gmatch("[^,%s]+") do
            if H.templates[each] then H.templates[each](obj) end
        end
    end
    return obj
end

-- Templates da Blizzard simulados (só as peças que o addon usa; ver /wu debug ui).
-- Variações com noTemplates ficam sem eles para testar os fallbacks do Skin.
H.templates = {
    SettingsFrameTemplate = function(obj)
        obj.NineSlice = New("Frame", nil, obj)
        obj.NineSlice.Text = New("FontString", nil, obj.NineSlice)
        obj.Bg = New("Frame", nil, obj)
        obj.ClosePanelButton = New("Button", nil, obj)
    end,
    TooltipBackdropTemplate = function(obj) obj.NineSlice = New("Frame", nil, obj) end,
    ScrollFrameTemplate = function(obj) obj.ScrollBar = New("Frame", nil, obj) end,
    ColorSwatchTemplate = function(obj)
        obj.Color = New("Texture", nil, obj)
        obj.SwatchBg = New("Texture", nil, obj)
        obj.InnerBorder = New("Texture", nil, obj)
    end,
    MinimalSliderWithSteppersTemplate = function(obj)
        obj.Slider = New("Slider", nil, obj)
        obj.RightText = New("FontString", nil, obj)
        local callbacks = {}
        function obj:Init(value, minValue, maxValue, steps, formatters)
            self.formatters = formatters
            self.Slider:SetMinMaxValues(minValue, maxValue)
            self.Slider:SetValue(value)
        end
        function obj:RegisterCallback(event, fn, owner) callbacks[#callbacks + 1] = { fn = fn, owner = owner } end
        function obj:SetValue(v) self.Slider:SetValue(v) end
        function obj:GetValue() return self.Slider:GetValue() end
        function obj:SetEnabled(flag) self.enabled = flag end
        obj.Slider:SetScript("OnValueChanged", function(_, value)
            local format = obj.formatters and obj.formatters[MinimalSliderWithSteppersMixin.Label.Right]
            if format then obj.RightText:SetText(format(value)) end
            for _, c in ipairs(callbacks) do c.fn(c.owner, value) end
        end)
    end,
}
if not VARIANT.noTemplates then
    MinimalSliderWithSteppersMixin = { Event = { OnValueChanged = "OnValueChanged" }, Label = { Right = "Right" } }
    C_Texture = { GetAtlasInfo = function(name) return { width = 16, height = 16, file = name } end }
end

--- Procura o primeiro objeto criado que satisfaz `pred`.
function H.find(pred)
    for _, obj in ipairs(H.all) do
        local ok, hit = pcall(pred, obj)
        if ok and hit then return obj end
    end
end

--- FontString com exatamente esse texto (opcionalmente dentro de `ancestor`).
function H.findText(text, kind)
    return H.find(function(o) return S(o).kind == (kind or "FontString") and S(o).text == text end)
end

-- ================================================================
-- 3. APIs do jogo
-- ================================================================

UIParent = New("Frame", "UIParent")
UIParent:SetSize(SCREEN_W, SCREEN_H)
WorldFrame = New("Frame", "WorldFrame")
UISpecialFrames = {}
SlashCmdList = {}
BackdropTemplateMixin = {}
CANCEL = "Cancel"
UNKNOWNOBJECT = "Unknown"
FACTION_HORDE, FACTION_ALLIANCE = "Horde", "Alliance"
ENCHANTED_TOOLTIP_LINE = "Enchanted: %s"
DELETE_ITEM_CONFIRM_STRING = "DELETE"
NUM_BAG_SLOTS = 4
ITEM_QUALITY_COLORS = {
    [0] = { r = 0.62, g = 0.62, b = 0.62 }, [1] = { r = 1, g = 1, b = 1 },
    [2] = { r = 0.12, g = 1, b = 0 }, [3] = { r = 0, g = 0.44, b = 0.87 },
    [4] = { r = 0.64, g = 0.21, b = 0.93 }, [5] = { r = 1, g = 0.5, b = 0 },
}

local function FontObject(size)
    return { GetFont = function() return "Fonts\\FRIZQT__.TTF", size, "" end }
end
for _, name in ipairs({ "GameFontNormal", "GameFontNormalLarge", "GameFontHighlight", "GameFontHighlightSmall",
                        "GameFontDisableSmall", "GameFontNormalSmall", "NumberFontNormal",
                        "NumberFontNormalSmall", "ChatFontNormal" }) do
    _G[name] = FontObject(12)
end

function CreateColor(r, g, b, a)
    return { r = r, g = g, b = b, a = a or 1, GetRGB = function(c) return c.r, c.g, c.b end }
end

Enum = {
    TooltipDataType = { Item = 0, Unit = 2 },
    TransmogCollectionType = { Head = 1, Shoulder = 2, Back = 3, Chest = 4, Shirt = 5, Tabard = 6,
                               Wrist = 7, Hands = 8, Waist = 9, Legs = 10, Feet = 11, Wand = 12 },
    ItemClass = { Weapon = 2, Armor = 4 },
    PowerType = { Mana = 0, Rage = 1, Focus = 2, Energy = 3, ComboPoints = 4 },
    StatusBarInterpolation = { Immediate = 0, ExponentialEaseOut = 1 },
}

H.postCalls = {}
TooltipDataProcessor = {
    AddTooltipPostCall = function(kind, fn)
        H.postCalls[kind] = H.postCalls[kind] or {}
        table.insert(H.postCalls[kind], fn)
    end,
}

GameTooltip = CreateFrame("GameTooltip", "GameTooltip", UIParent)
GameTooltip.NineSlice = { SetBorderColor = function(self, r, g, b, a) self.color = { r, g, b, a } end }

--- Monta a tooltip de unidade com essas linhas e roda os post-calls (como o jogo).
function H.showUnitTooltip(unit, lines)
    H.tooltipUnit = unit
    GameTooltip:SetOwner(UIParent)
    for _, text in ipairs(lines) do GameTooltip:AddLine(text) end
    for _, fn in ipairs(H.postCalls[Enum.TooltipDataType.Unit] or {}) do
        local ok, err = pcall(fn, GameTooltip, {})
        if not ok then H.errors[#H.errors + 1] = err end
    end
end

-- ----- Unidades -----
H.units = {
    player = { name = "Tester", guid = "Player-1-0001", class = "Warrior", classFile = "WARRIOR",
               faction = "Horde", factionName = "Horde", isPlayer = true, classification = "normal" },
    mouseover = { name = "Thrall", guid = "Player-1-0002", class = "Shaman", classFile = "SHAMAN",
                  faction = "Horde", factionName = "Horde", isPlayer = true, pvpName = "Warchief Thrall",
                  classification = "normal" },
}
local function U(unit) return H.units[unit] end
function UnitExists(unit) return U(unit) ~= nil end
function UnitName(unit) local u = U(unit) if u then return u.name, u.realm end end
function UnitFullName(unit) local u = U(unit) if u then return u.name, u.realm end end
function UnitPVPName(unit) local u = U(unit) return u and u.pvpName end
function GetUnitName(unit) local u = U(unit) return u and u.name end
function UnitGUID(unit) local u = U(unit) return u and u.guid end
function GetPlayerInfoByGUID(guid)
    for _, u in pairs(H.units) do
        if u.guid == guid then return u.class, u.classFile, "Orc", "Orc", 2, u.name, u.realm end
    end
end
function UnitFactionGroup(unit) local u = U(unit) if u then return u.faction, u.factionName end end
function UnitIsVisible(unit) return U(unit) ~= nil end
function UnitIsPlayer(unit) local u = U(unit) return u ~= nil and u.isPlayer == true end
function UnitClass(unit) local u = U(unit) if u then return u.class, u.classFile end end
function UnitClassification(unit) local u = U(unit) return u and u.classification end
function UnitLevel() return 60 end
function UnitOnTaxi() return H.onTaxi == true end
function InCombatLockdown() return H.combat == true end
function GetLocale() return VARIANT.locale end

-- ----- Itens -----
H.items = {
    [1001] = { name = "Helm of Testing", equipLoc = "INVTYPE_HEAD", ilvl = 200, quality = 4, classID = 4, subClassID = 4 },
    [1002] = { name = "Healing Potion", equipLoc = "INVTYPE_NON_EQUIP_IGNORE", ilvl = 5, quality = 1, classID = 0, subClassID = 1 },
    [1003] = { name = "Chestguard", equipLoc = "INVTYPE_CHEST", ilvl = 210, quality = 3, classID = 4, subClassID = 4 },
    [1004] = { name = "Trinket A", equipLoc = "INVTYPE_TRINKET", ilvl = 180, quality = 3, classID = 4, subClassID = 0 },
    [1005] = { name = "Trinket B", equipLoc = "INVTYPE_TRINKET", ilvl = 190, quality = 4, classID = 4, subClassID = 0 },
    [1006] = { name = "Trinket C", equipLoc = "INVTYPE_TRINKET", ilvl = 170, quality = 2, classID = 4, subClassID = 0 },
    [1007] = { name = "Band", equipLoc = "INVTYPE_FINGER", ilvl = 150, quality = 2, classID = 4, subClassID = 0 },
    [1008] = { name = "Cloth Robe", equipLoc = "INVTYPE_ROBE", ilvl = 100, quality = 2, classID = 4, subClassID = 1 },
    [1009] = { name = "Leather Vest", equipLoc = "INVTYPE_CHEST", ilvl = 100, quality = 2, classID = 4, subClassID = 2 },
    [1010] = { name = "Great Hammer", equipLoc = "INVTYPE_2HWEAPON", ilvl = 220, quality = 4, classID = 2, subClassID = 5 },
    [1011] = { name = "Tower Shield", equipLoc = "INVTYPE_SHIELD", ilvl = 205, quality = 3, classID = 4, subClassID = 6 },
    [1012] = { name = "Short Sword", equipLoc = "INVTYPE_WEAPON", ilvl = 200, quality = 3, classID = 2, subClassID = 7 },
}
H.enchantNames = { [1888] = "+4 All Stats" }

function H.link(id, enchant)
    local item = H.items[id]
    return string.format("|cffffffff|Hitem:%d:%d::::::::60:::::|h[%s]|h|r", id, enchant or 0, item.name)
end
local function ItemOf(link)
    if type(link) == "number" then return H.items[link], link end
    local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    return id and H.items[id], id
end

C_Item = {
    GetItemInfoInstant = function(link)
        local item, id = ItemOf(link)
        if not item then return nil end
        return id, "Armor", "Misc", item.equipLoc, "icon" .. id, item.classID, item.subClassID
    end,
    GetDetailedItemLevelInfo = function(link)
        local item = ItemOf(link)
        return item and item.ilvl
    end,
    GetItemInfo = function(link)
        local item = ItemOf(link)
        if item then return item.name, link, item.quality, item.ilvl end
    end,
    EquipItemByName = function(link, slot)
        for bag, slots in pairs(H.bags) do
            for i, entry in pairs(slots) do
                if H.link(entry.id, entry.enchant) == link then
                    slots[i] = H.inv[slot]
                    H.inv[slot] = entry
                    return
                end
            end
        end
    end,
}

-- Bolsas: H.bags[bag][slot] = { id, enchant }; inventário: H.inv[slot] = { id, enchant }
H.bags = { [0] = { [1] = { id = 1001 }, [2] = { id = 1002 }, [3] = { id = 1004 }, [4] = { id = 1005 } } }
H.inv = { [1] = { id = 1001 }, [5] = { id = 1003, enchant = 1888 }, [11] = { id = 1007 }, [13] = { id = 1006 } }

local function BagEntry(bag, slot) return H.bags[bag] and H.bags[bag][slot] end
C_Container = {
    GetContainerNumSlots = function(bag) return H.bags[bag] and 16 or 0 end,
    GetContainerItemLink = function(bag, slot)
        local e = BagEntry(bag, slot)
        return e and H.link(e.id, e.enchant)
    end,
    GetContainerItemInfo = function(bag, slot)
        local e = BagEntry(bag, slot)
        if e then return { itemID = e.id, quality = H.items[e.id].quality, hyperlink = H.link(e.id, e.enchant) } end
    end,
    GetContainerItemCooldown = function() return 0, 0, 1 end,
    PickupContainerItem = function() end,
}
-- Inventário de outra unidade (inspeção): H.unitInv[unit]; sem entrada, usa o do jogador.
H.unitInv = {}
local function Inv(unit) return (unit and unit ~= "player" and H.unitInv[unit]) or H.inv end
function GetInventoryItemLink(unit, slot) local e = Inv(unit)[slot] return e and H.link(e.id, e.enchant) end
function GetInventoryItemQuality(unit, slot) local e = Inv(unit)[slot] return e and H.items[e.id].quality end
function GetInventoryItemTexture(unit, slot) local e = Inv(unit)[slot] return e and ("icon" .. e.id) end
function GetInventoryItemCooldown() return 0, 0, 1 end
function GetInventoryItemID(unit, slot) local e = Inv(unit)[slot] return e and e.id end
function PickupInventoryItem() end
function CursorHasItem() return false end
H.cursor = nil -- { id, link }: item "no cursor" (arrastado)
function GetCursorInfo() if H.cursor then return "item", H.cursor.id, H.cursor.link end end
function ChatEdit_InsertLink() return false end
CharacterFrame = CreateFrame("Frame", "CharacterFrame", UIParent)
-- Aba de personagem: o boneco 3D fica num nível acima do painel (como no jogo)
PaperDollFrame = CreateFrame("Frame", "PaperDollFrame", CharacterFrame)
CharacterModelScene = CreateFrame("Frame", "CharacterModelScene", PaperDollFrame)
CharacterModelScene:SetFrameLevel(50)
-- Abas laterais do Forever (ver /wu debug charframe): ModeTabs.Tabs, frameName, SetChecked,
-- ShowSubFrame / OnModeTabClicked trocam o painel e marcam a aba.
ReputationFrame = CreateFrame("Frame", "ReputationFrame", CharacterFrame)
ReputationFrame:Hide()
CharacterFrameRightPaneToggleButton = CreateFrame("Button", "CharacterFrameRightPaneToggleButton", CharacterFrame)
CharacterFrameRightPaneToggleButton:EnableMouse(true)
CharacterStatsPaneScrollBox = CreateFrame("Frame", "CharacterStatsPaneScrollBox", CharacterFrame)
PaperDollSidebarTabs = CreateFrame("Frame", "PaperDollSidebarTabs", CharacterFrame)
do
    local container = CreateFrame("Frame", "CharacterFrameModeTabs", CharacterFrame)
    container.Tabs = {}
    local panels = { "PaperDollFrame", "ReputationFrame", "TokenFrame", "PVPRankFrame", "SkillsFrame", "StatisticsFrame" }
    for i, name in ipairs(panels) do
        local tab = CreateFrame("Frame", "CharacterFrameModeTab" .. i, container)
        tab.frameName = name
        function tab:SetChecked(flag) S(self).checked = flag end
        function tab:IsChecked() return S(self).checked == true end
        if i == 1 then tab:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
        else tab:SetPoint("TOPLEFT", container.Tabs[i - 1], "BOTTOMLEFT", 0, -2) end
        container.Tabs[i] = tab
    end
    container.Tabs[1]:SetChecked(true)
    CharacterFrame.ModeTabs = container
    CharacterFrame.TitleContainer = CreateFrame("Frame", nil, CharacterFrame)
    CharacterFrame.TitleContainer.TitleText = CharacterFrame.TitleContainer:CreateFontString(nil, "OVERLAY")
    CharacterFrame.TitleContainer.TitleText:SetText("Tester")
    CharacterFrame.PortraitContainer = CreateFrame("Frame", nil, CharacterFrame)
    CharacterFrame.PortraitContainer:SetFrameLevel(400)
    CharacterFrame.activeSubframe = "PaperDollFrame"
    function CharacterFrame:ShowSubFrame(name)
        for _, panel in ipairs(panels) do
            local frame = rawget(_G, panel)
            if frame then if panel == name then frame:Show() else frame:Hide() end end
        end
        for _, tab in ipairs(container.Tabs) do tab:SetChecked(tab.frameName == name) end
        -- Como o jogo: a lista de atributos e os icones do painel direito so na aba de personagem
        for _, piece in ipairs({ CharacterStatsPaneScrollBox, PaperDollSidebarTabs, CharacterFrameRightPaneToggleButton }) do
            if name == "PaperDollFrame" then piece:Show() else piece:Hide() end
        end
        -- Como o jogo: o titulo muda para o do painel
        if self.TitleContainer then self.TitleContainer.TitleText:SetText(name == "PaperDollFrame" and "Tester" or name) end
        self.activeSubframe = name
    end
    function CharacterFrame:OnModeTabClicked(tab) self:ShowSubFrame(tab.frameName) end
    function CharacterFrame:UpdateTabLayout() end
end
function ToggleCharacter() if CharacterFrame:IsShown() then CharacterFrame:Hide() else CharacterFrame:Show() end end
function ClearCursor() H.cursor = nil end

function H.inventoryTooltip(slot, unit)
    local e = Inv(unit)[slot]
    if not e then return nil end
    local lines = { H.items[e.id].name }
    if e.enchant and e.enchant ~= 0 then lines[#lines + 1] = ENCHANTED_TOOLTIP_LINE:format(H.enchantNames[e.enchant]) end
    return lines
end
C_TooltipInfo = {
    GetInventoryItem = function(unit, slot)
        local lines = {}
        for _, text in ipairs(H.inventoryTooltip(slot, unit) or {}) do lines[#lines + 1] = { leftText = text } end
        return { lines = lines }
    end,
}

H.professions = {} -- índices; GetProfessionInfo devolve skillLine 333 para o índice 7
function GetProfessions() return unpack(H.professions) end
function GetProfessionInfo(index)
    if index == 7 then return "Enchanting", 1, 300, 300, 0, 0, 333 end
    return "Mining", 1, 300, 300, 0, 0, 186
end

-- ----- Recursos (barra de recurso) -----
-- No jogo o valor atual é secreto; aqui é um número comum (a barra não faz contas com ele).
H.power = { type = 1, token = "RAGE", values = { [1] = 40 }, max = { [1] = 100, [4] = 5 } }
function UnitPowerType() return H.power.type, H.power.token end
function UnitPower(_, t) return H.power.values[t or H.power.type] or 0 end
function UnitPowerMax(_, t) return H.power.max[t or H.power.type] or 0 end
function UnitPowerPercent(_, t, _, curve)
    local max = UnitPowerMax("player", t)
    local fraction = max > 0 and UnitPower("player", t) / max or 0
    return curve and fraction * 100 or fraction
end
CurveConstants = { ScaleTo100 = {} }
PowerBarColor = {
    MANA = { r = 0, g = 0, b = 1 }, RAGE = { r = 1, g = 0, b = 0 }, ENERGY = { r = 1, g = 1, b = 0 },
    [0] = { r = 0, g = 0, b = 1 }, [1] = { r = 1, g = 0, b = 0 }, [3] = { r = 1, g = 1, b = 0 },
}
function UnitAffectingCombat() return H.combat == true end
function UnitCanAttack(_, unit) local u = H.units[unit] return u ~= nil and u.hostile == true end
function UnitIsDead() return false end

-- ----- Dinheiro / vendedor -----
H.money = 10000
function GetMoney() return H.money end
function RepairAllItems() end
if VARIANT.coin then
    C_CurrencyInfo = { GetCoinTextureString = function(copper) return "COIN(" .. copper .. ")" end }
end

-- ----- Voo -----
H.taxi = {
    nodes = {
        { name = "Orgrimmar, Durotar", type = "CURRENT", x = 0.5, y = 0.5 },
        { name = "Crossroads, The Barrens", type = "REACHABLE", x = 0.5, y = 0.8 },
        { name = "Booty Bay, Stranglethorn", type = "REACHABLE", x = 0.5, y = 1.2 },
    },
    routes = { [2] = { { 1, 2 } }, [3] = { { 1, 2 }, { 2, 3 } } },
}
function NumTaxiNodes() return #H.taxi.nodes end
function TaxiNodeName(i) return H.taxi.nodes[i] and H.taxi.nodes[i].name end
function TaxiNodeGetType(i) return H.taxi.nodes[i] and H.taxi.nodes[i].type end
function TaxiNodePosition(i) local n = H.taxi.nodes[i] if n then return n.x, n.y end end
function GetNumRoutes(i) return #(H.taxi.routes[i] or {}) end
function TaxiGetNodeSlot(dest, hop, isSource)
    local leg = H.taxi.routes[dest] and H.taxi.routes[dest][hop]
    if leg then return isSource and leg[1] or leg[2] end
end
function TakeTaxiNode() end
function TaxiRequestEarlyLanding() end
function TaxiNodeOnButtonEnter() end

-- ----- Popups / metadados / addons -----
StaticPopupDialogs = {}
function StaticPopup_Show(which, a1, a2, data)
    local info = StaticPopupDialogs[which]
    if not info then return nil end
    local dialog = CreateFrame("Frame", nil, UIParent)
    dialog.which, dialog.data = which, data
    dialog.editBox = CreateFrame("EditBox", nil, dialog)
    dialog.button1 = CreateFrame("Button", nil, dialog)
    if info.OnShow then info.OnShow(dialog, data) end
    dialog.editBox:SetScript("OnTextChanged", function(box) if info.EditBoxOnTextChanged then info.EditBoxOnTextChanged(box) end end)
    H.popup = dialog
    return dialog
end

C_AddOns = {
    IsAddOnLoaded = function() return false end,
    GetAddOnMetadata = function(addon, field)
        if field == "Version" then return "@project-version@" end
        if field == "Author" then return "rafacf95" end
    end,
}

-- ----- Seletor de cor -----
H.pickerColor = { 0.2, 0.4, 0.6 }
ColorPickerFrame = CreateFrame("Frame", "ColorPickerFrame", UIParent)
ColorPickerFrame:Hide()
function ColorPickerFrame:GetColorRGB() return unpack(H.pickerColor) end
if VARIANT.oldPicker then
    function ColorPickerFrame:SetColorRGB(r, g, b) H.pickerColor = { r, g, b } end
else
    function ColorPickerFrame:SetupColorPickerAndShow(info) self.info = info; self:Show() end
end

--- Simula o jogador escolhendo uma cor no seletor aberto.
function H.pickColor(r, g, b)
    H.pickerColor = { r, g, b }
    if ColorPickerFrame.info then ColorPickerFrame.info.swatchFunc() else ColorPickerFrame.func() end
end

-- ----- Janelas da Blizzard usadas como alvo de âncora e pelos itens -----
PlayerFrame = CreateFrame("Frame", "PlayerFrame", UIParent)
PlayerFrame:SetSize(232, 100)
PlayerFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100, -100)
MainActionBar = CreateFrame("Frame", "MainActionBar", UIParent)
MainActionBar:SetSize(500, 45)
MainActionBar:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 20)
EditModeManagerFrame = { registeredSystemFrames = { PlayerFrame, MainActionBar } }

-- Janela de personagem
PaperDollItemsFrame = CreateFrame("Frame", "PaperDollItemsFrame", UIParent)
local SLOT_IDS = {
    Head = 1, Neck = 2, Shoulder = 3, Back = 15, Chest = 5, Shirt = 4, Tabard = 19, Wrist = 9, Hands = 10,
    Waist = 6, Legs = 7, Feet = 8, Finger0 = 11, Finger1 = 12, Trinket0 = 13, Trinket1 = 14,
    MainHand = 16, SecondaryHand = 17, Ranged = 18,
}
for name, id in pairs(SLOT_IDS) do
    local button = CreateFrame("Button", "Character" .. name .. "Slot", PaperDollItemsFrame)
    button:SetID(id)
end
function PaperDollItemSlotButton_Update(button) end

-- Bolsas (ContainerFrame1 aberta, com 4 botões do bag 0)
local bagFrame = CreateFrame("Frame", "ContainerFrame1", UIParent)
bagFrame.buttons = {}
for slot = 1, 4 do
    local button = CreateFrame("Button", nil, bagFrame)
    button:SetID(slot)
    function button:GetBagID() return 0 end
    bagFrame.buttons[slot] = button
end
function bagFrame:EnumerateValidItems()
    local i = 0
    return function()
        i = i + 1
        if self.buttons[i] then return i, self.buttons[i] end
    end
end
function bagFrame:UpdateItems() end
local closedBag = CreateFrame("Frame", "ContainerFrame2", UIParent)
closedBag:Hide()
function ContainerFrame_GenerateFrame() end

-- Coleção de aparências (criada sob demanda; ver testes de Wardrobe)
C_TransmogCollection = {
    GetAppearanceSources = function(visualID)
        local map = { [1] = 1008, [2] = 1009, [3] = 1001 }
        if map[visualID] then return { { itemID = map[visualID], isCollected = true } } end
        return {}
    end,
}

-- ================================================================
-- 4. Variação
-- ================================================================

H.libs = {}

if VARIANT.editmode then
    local lib = { SettingType = { Dropdown = 0, Checkbox = 1, Slider = 2, ColorPicker = 3, Divider = 4 },
                  frameSelections = {}, frames = {}, settings = {}, callbacks = {}, refreshes = 0, layout = "Modern" }
    function lib:AddFrame(frame, callback, default, name)
        self.frames[frame] = { callback = callback, default = default, name = name }
        self.frameSelections[frame] = CreateFrame("Frame", nil, frame)
    end
    function lib:AddFrameSettings(frame, list) self.settings[frame] = list end
    function lib:RefreshFrameSettings() self.refreshes = self.refreshes + 1 end
    function lib:RegisterCallback(event, fn)
        self.callbacks[event] = self.callbacks[event] or {}
        table.insert(self.callbacks[event], fn)
    end
    function lib:GetActiveLayoutName() return self.layout end
    function lib:Fire(event, ...)
        for _, fn in ipairs(self.callbacks[event] or {}) do fn(...) end
    end
    --- Opção do Edit Mode de `frame` cujo nome é `name`.
    function lib:Setting(frame, name)
        for _, setting in ipairs(self.settings[frame] or {}) do
            if setting.name == name then return setting end
        end
    end
    H.libs.LibEditMode = lib
    H.lem = lib
end

if VARIANT.lsm then
    H.libs["LibSharedMedia-3.0"] = {
        List = function(_, kind) return kind == "statusbar" and { "Smooth" } or {} end,
        Fetch = function(_, kind, name) return "Interface\\LSM\\" .. name end,
    }
end

if next(H.libs) then
    LibStub = setmetatable({}, { __call = function(_, name, silent)
        local lib = H.libs[name]
        if not lib and not silent then error("Cannot find a library instance of " .. tostring(name)) end
        return lib
    end })
end

if VARIANT.legacyDb then
    WowUtilitiesDB = {
        bar = { fillColor = "gold", borderColor = "pink", width = 300 },
        taxiTimes = { ["A|B"] = { seconds = 42, count = 1, hops = 1 } },
    }
end

-- ================================================================
-- 5. Carga do addon
-- ================================================================

local results = { fail = 0, pass = 0, lines = {} }

local function test(name, fn)
    local before = #H.errors
    local ok, err = pcall(fn)
    restore()
    if ok and #H.errors > before then
        ok, err = false, "erro capturado pelo geterrorhandler: " .. tostring(H.errors[before + 1])
    end
    if ok then
        results.pass = results.pass + 1
        results.lines[#results.lines + 1] = "ok " .. name
    else
        results.fail = results.fail + 1
        results.lines[#results.lines + 1] = "FALHOU " .. name .. ": " .. tostring(err)
    end
end

local function eq(actual, expected, what)
    if actual ~= expected then
        error(string.format("%s: esperado %q, veio %q", what or "valor", tostring(expected), tostring(actual)), 2)
    end
end
local function near(actual, expected, what, tolerance)
    if type(actual) ~= "number" or math.abs(actual - expected) > (tolerance or 0.01) then
        error(string.format("%s: esperado ~%s, veio %s", what or "valor", tostring(expected), tostring(actual)), 2)
    end
end
local function check(value, what)
    if not value then error((what or "condicao") .. " falsa", 2) end
end
local function has(text, piece, what)
    if type(text) ~= "string" or not text:find(piece, 1, true) then
        error(string.format("%s: %q nao contem %q", what or "texto", tostring(text), tostring(piece)), 2)
    end
end

--- Dispara um evento do jogo para os frames registrados.
function H.fire(event, ...)
    for _, frame in ipairs(H.eventFrames) do
        if S(frame).events[event] then H.script(frame, "OnEvent", event, ...) end
    end
end

local ns = {}
local loadOk = true
test("carga: arquivos do .toc", function()
    for i = 1, #HARNESS_FILES do
        local file = HARNESS_FILES[i]
        local chunk, err = loadfile(HARNESS_ROOT .. "/" .. file)
        if not chunk then loadOk = false; error("sintaxe em " .. file .. ": " .. tostring(err)) end
        local ok, runErr = pcall(chunk, "WowUtilities", ns)
        if not ok then loadOk = false; error("erro ao carregar " .. file .. ": " .. tostring(runErr)) end
    end
end)
if not loadOk then return results end

test("boot: ADDON_LOADED inicializa a configuracao e dispara READY", function()
    local ready = false
    ns.Bus:Subscribe("READY", function() ready = true end)
    H.fire("ADDON_LOADED", "OutroAddon")
    check(not ready, "READY com outro addon")
    H.fire("ADDON_LOADED", "WowUtilities")
    check(ready, "READY disparado")
    check(ns.db == WowUtilitiesDB, "ns.db e o SavedVariables")
    H.fire("PLAYER_LOGIN")
    H.fire("PLAYER_ENTERING_WORLD")
    H.advance(1)
end)

local L = ns.L

-- ================================================================
-- 6. Testes
-- ================================================================

-- ----- Núcleo -----
test("core: FormatTime e PlaceName", function()
    eq(ns.FormatTime(75), "1:15", "75s")
    eq(ns.FormatTime(0), "0:00", "zero")
    eq(ns.FormatTime(-3), "0:00", "negativo")
    eq(ns.PlaceName("Booty Bay, Stranglethorn"), "Booty Bay", "com zona")
    eq(ns.PlaceName("Ironforge"), "Ironforge", "sem zona")
    eq(ns.PlaceName(nil), nil, "nil")
end)

test("core: SafeCall devolve todos os retornos e engole erros", function()
    local a, b, c, d = ns.SafeCall(function() return 1, 2, 3, 4 end)
    eq(d, 4, "quarto retorno")
    eq(ns.SafeCall(function() error("x") end), nil, "erro vira nil")
    eq(ns.Safe(function() error("x") end), nil, "Safe com erro")
end)

test("core: Bus isola erro de um assinante", function()
    local after = false
    ns.Bus:Subscribe("TEST_EVENT", function() error("boom") end)
    ns.Bus:Subscribe("TEST_EVENT", function() after = true end)
    local before = #H.errors
    ns.Bus:Fire("TEST_EVENT")
    check(after, "segundo assinante chamado")
    eq(#H.errors, before + 1, "erro enviado ao geterrorhandler")
    table.remove(H.errors) -- erro esperado
end)

-- ----- Configuração -----
test("config: padroes, Set dispara CONFIG_CHANGED uma vez, ResetSection", function()
    eq(ns.Config:Get("trinkets.columns"), 5, "padrao")
    eq(ns.Config:Get("nao.existe"), nil, "caminho inexistente")
    local fired = {}
    ns.Bus:Subscribe("CONFIG_CHANGED", function(path, value) fired[#fired + 1] = path end)
    ns.Config:Set("vendor.showZero", true)
    ns.Config:Set("vendor.showZero", true) -- igual: nao dispara
    eq(#fired, 1, "disparos")
    eq(fired[1], "vendor.showZero", "caminho")
    eq(ns.Config:Get("vendor.showZero"), true, "valor novo")
    ns.Config:ResetSection("vendor")
    eq(ns.Config:Get("vendor.showZero"), false, "depois do reset")
    local d = ns.Config:Default("bar.fillColor")
    d.r = 0
    eq(ns.Config:Default("bar.fillColor").r, 1, "Default devolve copia")
end)

test("config: SettingSpecs descreve as opcoes compartilhadas", function()
    local spec = ns.SettingSpecs:Get("bar.width")
    eq(spec.kind, "slider", "tipo")
    eq(spec.min, 100, "minimo")
    eq(ns.SettingSpecs:Get("nao.existe"), nil, "inexistente")
end)

if VARIANT.legacyDb then
    test("config: banco legado migra cores e tempos de voo", function()
        local c = ns.Config:Get("bar.fillColor")
        eq(type(c), "table", "cor migrada")
        eq(c.r, 1.0, "gold.r")
        eq(c.g, 0.7, "gold.g")
        eq(type(ns.Config:Get("bar.borderColor")), "table", "cor desconhecida volta ao padrao")
        eq(ns.Config:Get("bar.width"), 300, "valor antigo preservado")
        eq(ns.Config:Get("bar.height"), 20, "faltante preenchido")
        eq(ns.TaxiDatabase:Get("A", "B").seconds, 42, "tempos movidos para o idioma")
    end)
end

-- ----- Idioma -----
test("locale: traducao conforme o idioma do cliente", function()
    if VARIANT.locale == "ptBR" then
        eq(L["Flight"], "Voo", "ptBR")
    else
        eq(L["Flight"], "Flight", "cai no ingles")
    end
    eq(L["Chave sem traducao"], "Chave sem traducao", "chave desconhecida")
end)

test("locale: abreviacao de encantamentos", function()
    local A = ns.EnchantAbbreviation
    eq(A:Format("+4 All Stats", "full"), "+4 All Stats", "full")
    eq(A:Format("+4 All Stats", "value"), "+4", "value")
    if VARIANT.locale == "enUS" then
        eq(A:Format("+4 All Stats", "short"), "+4 All", "short enUS")
        eq(A:Format("+15 Agility", "short"), "+15 Agi", "palavra inteira")
    elseif VARIANT.locale == "ptBR" then
        eq(A:Format("+15 Agilidade", "short"), "+15 Agi", "short ptBR")
    else
        eq(A:Format("+4 All Stats", "short"), "+4 All Stats", "sem lista: inalterado")
    end
end)

-- ----- Tooltip -----
test("tooltip: nome, classe e faccao coloridos", function()
    H.showUnitTooltip("mouseover", { "Thrall", "Level 60 Shaman (Player)", "Horde" })
    eq(GameTooltipTextLeft1:GetText(), "|cff0070deWarchief Thrall|r", "nome com titulo")
    eq(GameTooltipTextLeft2:GetText(), "Level 60 |cff0070deShaman (Player)|r", "classe")
    eq(GameTooltipTextLeft3:GetText(), "|cffff2020Horde|r", "faccao")
end)

test("tooltip: opcoes desligadas nao mexem nas linhas", function()
    ns.Config:Set("tooltip.name", false)
    ns.Config:Set("tooltip.faction", false)
    H.showUnitTooltip("mouseover", { "Thrall", "Level 60 Shaman (Player)", "Horde" })
    eq(GameTooltipTextLeft1:GetText(), "Thrall", "nome intacto")
    eq(GameTooltipTextLeft3:GetText(), "Horde", "faccao intacta")
    ns.Config:Set("tooltip.name", true)
    ns.Config:Set("tooltip.faction", true)
end)

test("tooltip: borda de NPC elite e reset ao limpar", function()
    H.units.npc = { name = "Ogre", isPlayer = false, classification = "elite" }
    H.showUnitTooltip("npc", { "Ogre", "Level 60 Elite" })
    local c = GameTooltip.NineSlice.color
    eq(c[1], 1.0, "dourada r")
    eq(c[2], 0.82, "dourada g")
    H.script(GameTooltip, "OnTooltipCleared")
    eq(GameTooltip.NineSlice.color[2], 1, "voltou ao padrao")
    H.units.npc.classification = "rare"
    H.showUnitTooltip("npc", { "Ogre" })
    eq(GameTooltip.NineSlice.color[1], 0.78, "prateada")
    H.script(GameTooltip, "OnHide")
end)

-- ----- Voo -----
test("taxi: voo gravado do inicio ao fim, com a barra", function()
    TakeTaxiNode(2)
    H.fire("PLAYER_CONTROL_LOST")
    H.onTaxi = true
    H.advance(0.3)
    check(ns.TaxiRecorder:IsFlying(), "em voo")
    local bar = WowUtilitiesFlightBar
    check(bar:IsShown(), "barra visivel")
    H.script(bar, "OnUpdate", 0.1)
    eq(bar.label:GetText(), L["Recording flight time"], "rotulo sem tempo conhecido")
    H.advance(60)
    H.onTaxi = false
    H.fire("PLAYER_CONTROL_GAINED")
    check(not ns.TaxiRecorder:IsFlying(), "pousou")
    local entry = ns.TaxiDatabase:Get("Orgrimmar, Durotar", "Crossroads, The Barrens")
    near(entry.seconds, 60, "duracao gravada", 0.5)
    eq(entry.hops, 1, "trechos")
    H.advance(1)
    H.script(bar, "OnUpdate", 0.1)
    check(not bar:IsShown(), "barra some depois do fade")
end)

test("taxi: voo curto ou abortado nao grava", function()
    local count = ns.TaxiDatabase:Count()
    TakeTaxiNode(3)
    H.fire("PLAYER_CONTROL_LOST")
    H.onTaxi = true
    H.advance(0.3)
    H.advance(2)
    H.onTaxi = false
    H.fire("PLAYER_CONTROL_GAINED")
    eq(ns.TaxiDatabase:Count(), count, "voo de 2s descartado")
    TakeTaxiNode(3)
    H.fire("PLAYER_CONTROL_LOST")
    H.onTaxi = true
    H.advance(0.3)
    TaxiRequestEarlyLanding()
    H.advance(30)
    H.onTaxi = false
    H.fire("PLAYER_CONTROL_GAINED")
    eq(ns.TaxiDatabase:Count(), count, "voo abortado descartado")
    H.advance(1)
end)

test("taxi: estimativas medida, por trechos e por distancia", function()
    local s, kind = ns.TaxiEstimator:ForNode(2)
    near(s, 60, "medido", 0.5)
    eq(kind, "measured", "tipo medido")
    s, kind = ns.TaxiEstimator:ForNode(3) -- trecho 1 medido + trecho 2 pela distancia
    near(s, 140, "estimado", 1)
    eq(kind, "estimate", "tipo estimado")
    ns.TaxiDatabase:Record("Crossroads, The Barrens", "Booty Bay, Stranglethorn", 90, 1, 0.4)
    s = ns.TaxiEstimator:ForNode(3)
    near(s, 150, "soma dos trechos", 1)
end)

test("taxi: media movel ao gravar de novo", function()
    ns.TaxiDatabase:Record("X", "Y", 100, 1, 1)
    ns.TaxiDatabase:Record("X", "Y", 200, 1, 1)
    near(ns.TaxiDatabase:Get("X", "Y").seconds, 150, "media")
    eq(ns.TaxiDatabase:Get("X", "Y").count, 2, "contagem")
end)

test("taxi: tooltip do mapa mostra a duracao", function()
    local button = CreateFrame("Button", nil, UIParent)
    button:SetID(2)
    GameTooltip:SetOwner(UIParent)
    TaxiNodeOnButtonEnter(button)
    has(GameTooltipTextLeft1:GetText(), "1:00", "linha da duracao")
    button:SetID(1) -- o no atual nao recebe linha
    GameTooltip:SetOwner(UIParent)
    TaxiNodeOnButtonEnter(button)
    eq(GameTooltip:NumLines(), 0, "no atual")
end)

test("taxi: /wu taxi lista e o clear pede confirmacao", function()
    local mark = #H.printed
    SlashCmdList.WOWUTILITIES("taxi")
    has(H.printed[mark + 1], string.format(L["%d route(s) recorded."], ns.TaxiDatabase:Count()), "contagem")
    SlashCmdList.WOWUTILITIES("taxi clear")
    local dialog = H.popup
    check(dialog, "popup aberto")
    check(not dialog.button1:IsEnabled(), "botao travado sem a palavra")
    dialog.editBox:SetText("delete")
    check(dialog.button1:IsEnabled(), "palavra destrava (sem diferenciar maiusculas)")
    dialog.editBox:SetText("errado")
    StaticPopupDialogs[dialog.which].OnAccept(dialog, dialog.data)
    check(ns.TaxiDatabase:Count() > 0, "palavra errada nao apaga")
    dialog.editBox:SetText("DELETE")
    StaticPopupDialogs[dialog.which].OnAccept(dialog, dialog.data)
    eq(ns.TaxiDatabase:Count(), 0, "apagado")
    mark = #H.printed
    check(not ns.TaxiClearConfirm:Request(), "sem rotas nao abre")
    has(H.printed[mark + 1], L["No recorded routes to delete."], "aviso")
end)

-- ----- Vendedor -----
test("vendor: resumo ao fechar com venda, reparo e compra", function()
    H.money = 10000
    H.fire("MERCHANT_SHOW")
    H.money = 10500; H.fire("PLAYER_MONEY")
    RepairAllItems()
    H.money = 10300; H.fire("PLAYER_MONEY")
    H.advance(2)
    H.money = 10200; H.fire("PLAYER_MONEY")
    local mark = #H.printed
    H.fire("MERCHANT_CLOSED")
    local line = H.printed[mark + 1]
    has(line, L["Sold"], "venda")
    has(line, L["Repair"], "reparo")
    has(line, L["Bought"], "compra")
    has(line, L["Net"], "saldo")
    if VARIANT.coin then
        has(line, "COIN(500)", "formato nativo")
        has(line, "COIN(200)", "saldo nativo")
    else
        has(line, "5s", "formato manual")
        has(line, "2s", "saldo manual")
    end
end)

test("vendor: modo por transacao agrupa e desligado nao imprime", function()
    ns.Config:Set("vendor.perTransaction", true)
    ns.Config:Set("vendor.onClose", false)
    H.fire("MERCHANT_SHOW")
    local mark = #H.printed
    H.money = H.money + 100; H.fire("PLAYER_MONEY")
    H.money = H.money + 100; H.fire("PLAYER_MONEY")
    H.advance(0.5)
    eq(#H.printed, mark + 1, "uma mensagem para duas vendas")
    H.fire("MERCHANT_CLOSED")
    eq(#H.printed, mark + 1, "sem resumo ao fechar")
    ns.Config:Set("vendor.enabled", false)
    H.fire("MERCHANT_SHOW")
    H.money = H.money + 100; H.fire("PLAYER_MONEY")
    H.advance(0.5)
    H.fire("MERCHANT_CLOSED")
    eq(#H.printed, mark + 1, "desligado")
    ns.Config:ResetSection("vendor")
end)

test("vendor: formato manual de moedas", function()
    if VARIANT.coin then return end
    eq(ns.MoneyFormat:Coins(12345), "|cffffd7001g|r |cffc7c7cf23s|r |cffeda55f45c|r", "ouro, prata, cobre")
    eq(ns.MoneyFormat:Coins(0), "|cffeda55f0c|r", "zero")
    eq(ns.MoneyFormat:Coins(-200), "|cffc7c7cf2s|r", "valor absoluto")
end)

-- ----- Barra de voo e posicionamento -----
local bar = WowUtilitiesFlightBar

test("bar: estilo segue a configuracao", function()
    ns.Config:Set("bar.width", 320)
    eq(bar:GetWidth(), 320, "largura")
    ns.Config:Set("bar.scale", 1.5)
    eq(bar:GetScale(), 1.5, "escala")
    ns.Config:Set("bar.classColor", true)
    local r, g, b = bar.status:GetStatusBarColor()
    eq(r, 0.78, "cor de guerreiro")
    ns.Config:ResetSection("bar")
    eq(bar:GetWidth(), 250, "reset")
end)

if VARIANT.lsm then
    test("bar: texturas do LibSharedMedia", function()
        local found
        for _, t in ipairs(ns.StyleCatalog:Textures()) do if t.id == "lsm:Smooth" then found = t end end
        check(found, "textura lsm listada")
        ns.Config:Set("bar.texture", "lsm:Smooth")
        eq(bar.status:GetStatusBarTexture(), "Interface\\LSM\\Smooth", "textura aplicada")
        ns.Config:ResetSection("bar")
    end)
end

test("bar: textura desconhecida cai na primeira", function()
    eq(ns.StyleCatalog:TexturePath("nao-existe"), "Interface\\TargetingFrame\\UI-StatusBar", "padrao")
end)

if VARIANT.editmode then
    local lem = H.lem

    test("editmode: barra registrada com as opcoes do SettingSpecs", function()
        eq(ns.Positioner:Mode(), "editmode", "modo")
        check(lem.frames[bar], "AddFrame")
        check(ns.Positioner.IsEditedInEditMode("bar.width"), "largura no Edit Mode")
        check(not ns.Positioner.IsEditedInEditMode("bar.texture"), "textura so na /wu")
        check(ns.Positioner.HasEditModeSettings(), "ha opcoes")
        local width = lem:Setting(bar, L["Width"])
        check(width, "opcao Largura")
        eq(width.minValue, 100, "limite do SettingSpecs")
        width.set("Modern", 400)
        eq(ns.Config:Get("bar.width"), 400, "Edit Mode grava na configuracao")
        eq(bar:GetWidth(), 400, "barra redimensionada")
        local refreshes = lem.refreshes
        ns.Config:Set("bar.width", 250)
        check(lem.refreshes > refreshes, "mudanca na /wu atualiza o Edit Mode")
        local color = lem:Setting(bar, L["Bar color"])
        color.set("Modern", CreateColor(0.1, 0.2, 0.3))
        eq(ns.Config:Get("bar.fillColor").g, 0.2, "cor")
    end)

    test("editmode: posicao por layout e callbacks de layout", function()
        lem.frames[bar].callback(bar, "Modern", "CENTER", 10, 20)
        local point, _, x, y = ns.Config:GetBarPosition("Modern")
        eq(point, "CENTER", "ponto")
        eq(x, 10, "x")
        lem:Fire("layout", "Modern")
        local p, rel, relPoint, px, py = bar:GetPoint(1)
        eq(p, "CENTER", "aplicado")
        eq(rel, UIParent, "relativo")
        lem:Fire("create", "Copia", nil, "Modern")
        eq(ns.db.positions.Copia.x, 10, "copiado")
        lem:Fire("rename", "Copia", "Copia2")
        check(ns.db.positions.Copia == nil and ns.db.positions.Copia2, "renomeado")
        lem:Fire("delete", "Copia2")
        eq(ns.db.positions.Copia2, nil, "apagado")
    end)

    test("editmode: enter/exit mostra a barra", function()
        lem:Fire("enter")
        check(bar:IsShown(), "visivel no Edit Mode")
        lem:Fire("exit")
        check(not bar:IsShown(), "escondida ao sair")
    end)

    test("anchor: ancorar a barra no PlayerFrame e ajustar largura", function()
        local target = lem:Setting(bar, L["Anchor to"])
        local ids = {}
        for _, v in ipairs(target.values()) do ids[v.value] = true end
        check(ids.PlayerFrame and ids.MainActionBar, "alvos do Edit Mode")
        check(not ids.WowUtilitiesFlightBar, "a propria barra fora da lista")
        target.set("Modern", "PlayerFrame")
        local p, rel, relPoint, x, y = bar:GetPoint(1)
        eq(rel, PlayerFrame, "ancorada")
        eq(p, "TOP", "ponto proprio")
        eq(relPoint, "BOTTOM", "ponto do alvo")
        eq(y, -2, "deslocamento padrao")
        lem:Setting(bar, L["Match width"]).set("Modern", true)
        eq(bar:GetNumPoints(), 2, "dois pontos")
        eq(bar:GetWidth(), 232, "largura do alvo")
        check(lem:Setting(bar, L["Width"]).disabled("Modern"), "largura travada")
        lem:Setting(bar, L["Anchor side"]).set("Modern", "LEFT")
        eq(ns.Config:GetBarAnchor("Modern").matchWidth, false, "lado sem largura desliga o ajuste")
        lem:Setting(bar, ns.EditModeLabel(L["Vertical offset"])).set("Modern", 7)
        local _, _, _, _, vy = bar:GetPoint(1)
        eq(vy, 7, "deslocamento vertical")
    end)

    test("anchor: arrastar ancorado recalcula o deslocamento", function()
        lem:Setting(bar, L["Anchor side"]).set("Modern", "BELOW")
        bar:ClearAllPoints()
        bar:SetPoint("TOP", PlayerFrame, "BOTTOM", 15, -30) -- onde o jogador soltou
        lem.frames[bar].callback(bar, "Modern", "CENTER", 0, 0)
        local anchor = ns.Config:GetBarAnchor("Modern")
        eq(anchor.x, 15, "x")
        eq(anchor.y, -30, "y")
        eq(ns.Config:GetBarPosition("Modern"), "CENTER", "posicao livre preservada")
    end)

    test("anchor: alvo ausente ou circular cai na posicao normal", function()
        ns.Config:SetBarAnchor("Modern", { target = "NaoExiste", edge = "BELOW", x = 0, y = -2 })
        lem:Fire("layout", "Modern")
        local _, rel = bar:GetPoint(1)
        eq(rel, UIParent, "alvo ausente")
        PlayerFrame:ClearAllPoints()
        PlayerFrame:SetPoint("TOP", bar, "BOTTOM", 0, 0)
        eq(ns.Anchoring:Resolve("PlayerFrame", bar), nil, "circular rejeitado")
        PlayerFrame:ClearAllPoints()
        PlayerFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 100, -100)
        lem:Setting(bar, L["Anchor to"]).set("Modern", "none")
        eq(ns.Config:GetBarAnchor("Modern"), nil, "ancora removida")
    end)

    test("editmode: seletor de trinkets tem as proprias opcoes", function()
        local frame = ns.TrinketSelector:Frame()
        eq(ns.TrinketSelector.positioner:Mode(), "editmode", "modo")
        check(lem:Setting(frame, L["Grid columns"]), "colunas")
        check(not lem:Setting(frame, L["Anchor to"]), "sem ancora (anchorable desligado)")
    end)
else
    test("drag: sem LibEditMode a barra usa o modo arrastar", function()
        eq(ns.Positioner:Mode(), "drag", "modo")
        local p, rel, relPoint, x, y = bar:GetPoint(1)
        eq(p, "BOTTOM", "ponto padrao")
        eq(y, 220, "altura padrao")
        check(not ns.Positioner.HasEditModeSettings(), "sem opcoes travadas")
        ns.Positioner:SetUnlocked(true)
        check(ns.Positioner:IsUnlocked(), "destravado")
        check(bar:IsShown(), "visivel para arrastar")
        bar:ClearAllPoints()
        bar:SetPoint("CENTER", UIParent, "CENTER", 30, 40)
        H.script(bar, "OnDragStop")
        local point, _, px, py = ns.Config:GetBarPosition("Default")
        eq(point, "CENTER", "ponto salvo")
        eq(px, 30, "x salvo")
        ns.Positioner:SetUnlocked(false)
        check(not bar:IsShown(), "escondida ao travar")
    end)
end

-- ----- Barra de recurso -----
local resource = ns.ResourceBar
local function RFrame() return resource:Frame() end
local function PlayerAs(classFile, powerType, token)
    H.units.player.classFile = classFile
    H.power.type, H.power.token = powerType, token
end
local function Filled(point) local r, g = point.fill:GetVertexColor() return r == 1 and g == 0.96 end
local function ShownPoints()
    local n = 0
    for _, point in ipairs(RFrame().points) do if point:IsShown() then n = n + 1 end end
    return n
end
local function ResetResource()
    ns.Config:ResetSection("resource")
    ns.Config:Set("resource.enabled", true)
end

test("resource: desligada por padrao; ligada mostra a rage do guerreiro", function()
    local f = RFrame()
    check(f, "frame criado")
    check(not f:IsShown(), "desligada por padrao")
    ns.Config:Set("resource.enabled", true)
    check(f:IsShown(), "visivel ao ligar")
    eq(f.status:GetValue(), 40, "valor da rage")
    eq(select(2, f.status:GetMinMaxValues()), 100, "maximo")
    eq(f.text:GetText(), "40", "texto com o valor")
    local r, g = f.status:GetStatusBarColor()
    check(r == 1 and g == 0, "cor da rage do jogo")
    check(not f.combo:IsShown(), "guerreiro sem pontos de combo")
    eq(f:GetHeight(), 18, "so a barra")
end)

test("resource: texto, cores e eventos de recurso", function()
    local f = RFrame()
    ns.Config:Set("resource.text", "both")
    eq(f.text:GetText(), "40 / 100", "atual / maximo")
    ns.Config:Set("resource.text", "percent")
    eq(f.text:GetText(), "40%", "porcentagem")
    ns.Config:Set("resource.text", "none")
    eq(f.text:GetText(), "", "sem texto")
    H.power.values[1] = 75
    H.fire("UNIT_POWER_FREQUENT", "player", "RAGE")
    eq(f.status:GetValue(), 75, "evento do jogador atualiza")
    H.power.values[1] = 10
    H.fire("UNIT_POWER_FREQUENT", "party1", "RAGE")
    eq(f.status:GetValue(), 75, "evento de outra unidade ignorado")
    ns.Config:Set("resource.colorMode", "class")
    local c = ns.ClassColors:Get("WARRIOR")
    eq((f.status:GetStatusBarColor()), c.r, "cor da classe")
    ns.Config:Set("resource.colorMode", "fixed")
    eq((select(3, f.status:GetStatusBarColor())), 1, "cor fixa")
    H.power.values[1] = 40
    ResetResource()
end)

test("resource: ladino tem energia e pontos de combo", function()
    local f = RFrame()
    PlayerAs("ROGUE", 3, "ENERGY")
    H.power.values[3], H.power.max[3], H.power.values[4] = 80, 100, 3
    H.fire("UNIT_DISPLAYPOWER", "player")
    eq(f.status:GetValue(), 80, "energia")
    eq((select(2, f.status:GetStatusBarColor())), 1, "amarelo da energia")
    check(f.combo:IsShown(), "pontos de combo")
    eq(f:GetHeight(), 18 + 8 + 2, "barra + pontos")
    eq(ShownPoints(), 5, "cinco pontos")
    check(Filled(f.points[3]) and not Filled(f.points[4]), "tres cheios")
    H.power.values[4] = 5
    H.fire("UNIT_POWER_FREQUENT", "player", "COMBO_POINTS")
    check(Filled(f.points[5]), "cinco cheios")
    eq((f.main:GetPoint(1)), "BOTTOMLEFT", "pontos acima da barra")
    ns.Config:Set("resource.comboSpacing", 6)
    eq(f:GetHeight(), 18 + 8 + 2, "espaco entre os pontos nao afasta da barra")
    local _, _, _, x2 = f.points[2]:GetPoint(1)
    local each = f.points[1]:GetWidth()
    eq(x2, each + 6, "espaco entre os pontos")
    ns.Config:Set("resource.comboGap", 10)
    eq(f:GetHeight(), 18 + 8 + 10, "distancia da barra separada")
    ns.Config:Set("resource.comboPosition", "below")
    eq((f.main:GetPoint(1)), "TOPLEFT", "pontos abaixo da barra")
    ns.Config:Set("resource.comboPoints", false)
    check(not f.combo:IsShown(), "pontos desligados")
    eq(f:GetHeight(), 18, "so a barra")
    PlayerAs("WARRIOR", 1, "RAGE")
    H.power.values[4] = 0
    ResetResource()
end)

test("resource: druida segue a forma", function()
    local f = RFrame()
    H.power.values[0], H.power.max[0] = 1500, 3000
    PlayerAs("DRUID", 0, "MANA")
    H.fire("UPDATE_SHAPESHIFT_FORM")
    eq(f.status:GetValue(), 1500, "mana na forma normal")
    check(not f.combo:IsShown(), "sem pontos fora da forma de felino")
    PlayerAs("DRUID", 3, "ENERGY")
    H.fire("UPDATE_SHAPESHIFT_FORM")
    check(f.combo:IsShown(), "pontos na forma de felino")
    PlayerAs("DRUID", 1, "RAGE")
    H.fire("UNIT_DISPLAYPOWER", "player")
    eq(f.status:GetValue(), 40, "rage na forma de urso")
    check(not f.combo:IsShown(), "sem pontos na forma de urso")
    PlayerAs("WARRIOR", 1, "RAGE")
    H.fire("UNIT_DISPLAYPOWER", "player")
end)

test("resource: visibilidade em combate, com alvo hostil e pre-visualizacao", function()
    local f = RFrame()
    ns.Config:Set("resource.visibility", "combat")
    check(not f:IsShown(), "fora de combate")
    H.combat = true
    H.fire("PLAYER_REGEN_DISABLED")
    check(f:IsShown(), "em combate")
    H.combat = false
    H.fire("PLAYER_REGEN_ENABLED")
    check(not f:IsShown(), "saiu de combate")
    ns.Config:Set("resource.visibility", "combatOrTarget")
    H.units.target = { name = "Boar", guid = "Creature-1", hostile = true, classification = "normal" }
    H.fire("PLAYER_TARGET_CHANGED")
    check(f:IsShown(), "alvo hostil")
    H.units.target = nil
    H.fire("PLAYER_TARGET_CHANGED")
    check(not f:IsShown(), "sem alvo")
    resource:Preview(true)
    check(f:IsShown(), "pre-visualizacao")
    resource:Preview(false)
    check(not f:IsShown(), "fim da pre-visualizacao")
    ns.Config:Set("resource.enabled", false)
    resource:Preview(true)
    check(not f:IsShown(), "desligada nao aparece nem na pre-visualizacao")
    resource:Preview(false)
    ResetResource()
end)

if VARIANT.editmode then
    test("resource: opcoes, ancora e pre-visualizacao no Edit Mode", function()
        local lem, f = H.lem, RFrame()
        ns.Config:Set("resource.visibility", "combat")
        eq(resource.positioner:Mode(), "editmode", "modo")
        check(lem:Setting(f, ns.EditModeLabel(L["Combo points position"])), "opcao dos pontos de combo")
        if VARIANT.locale == "ptBR" then
            check(lem:Setting(f, "Posição dos pontos"), "rotulo curto no Edit Mode (ptBR)")
            check(not lem:Setting(f, L["Combo points position"]), "texto completo fica so na janela /wu")
        else
            eq(ns.EditModeLabel(L["Combo points position"]), L["Combo points position"], "sem rotulo curto fora do ptBR")
        end
        check(lem:Setting(f, L["Anchor to"]), "ancoravel")
        lem:Setting(f, L["Width"]).set("Modern", 300)
        eq(ns.Config:Get("resource.width"), 300, "largura pelo Edit Mode")
        check(not f:IsShown(), "escondida fora de combate")
        lem:Fire("enter")
        check(f:IsShown(), "aparece no Edit Mode")
        lem:Fire("exit")
        check(not f:IsShown(), "some ao sair")
        lem.frames[f].callback(f, "Modern", "CENTER", 5, 6)
        eq(ns.db.resourcePositions.Modern.x, 5, "posicao propria por layout")
        eq(ns.db.positions.Modern and ns.db.positions.Modern.x == 5, false, "nao mexe na barra de voo")
        ResetResource()
    end)
else
    test("resource: arrastar sem LibEditMode", function()
        local f = RFrame()
        ns.Config:Set("resource.visibility", "combat")
        eq(resource.positioner:Mode(), "drag", "modo")
        check(not f:IsShown(), "escondida fora de combate")
        resource:SetUnlocked(true)
        check(resource:IsUnlocked() and f:IsShown(), "destravada e visivel")
        check(not ns.FlightCastBar:IsPreviewing() and not WowUtilitiesFlightBar:IsShown(), "barra de voo nao aparece")
        f:ClearAllPoints()
        f:SetPoint("CENTER", UIParent, "CENTER", 30, 40)
        H.script(f, "OnDragStop")
        eq(ns.db.resourcePositions.Default.x, 30, "posicao salva")
        resource:SetUnlocked(false)
        check(not f:IsShown(), "escondida ao travar")
        resource:ResetPosition()
        local _, _, _, _, y = f:GetPoint(1)
        eq(y, 180, "posicao padrao")
        ResetResource()
    end)
end

test("resource: pagina na janela /wu e pre-visualizacao desligada ao fechar", function()
    ns.ConfigWindow:Toggle()
    ns.ConfigWindow:Select("resource")
    eq(ns.ConfigWindow:Current(), "resource", "pagina aberta")
    check(H.findText(L["Show the resource bar"]), "opcao de ligar")
    check(ns.ConfigWindow:Control("resource.comboHeight"), "controle dos pontos de combo")
    resource:Preview(true)
    ns.ConfigWindow:Select("tooltip") -- os testes de UI seguintes comecam da primeira pagina
    WowUtilitiesConfig:Hide()
    check(not resource:IsPreviewing(), "fechar a janela desliga a pre-visualizacao")
    ResetResource()
    ns.Config:Set("resource.enabled", false)
end)

-- ----- Itens: bolsas e personagem -----
test("items: nivel de item nas bolsas, so para equipamento", function()
    H.advance(0.5)
    local helm, potion = ContainerFrame1.buttons[1], ContainerFrame1.buttons[2]
    eq(rawget(helm, "wuitemLevel"):GetText(), "200", "elmo")
    check(rawget(potion, "wuitemLevel") == nil, "pocao sem texto")
    local r, g, b = rawget(helm, "wuitemLevel"):GetTextColor()
    eq(r, 0.64, "cor da qualidade epica")
    ns.Config:Set("items.itemLevel.colorMode", "fixed")
    ns.Config:Set("items.itemLevel.color", { r = 0.5, g = 0.5, b = 0.5 })
    eq((rawget(helm, "wuitemLevel"):GetTextColor()), 0.5, "cor fixa")
    ns.Config:Set("items.itemLevel.enabled", false)
    eq(rawget(helm, "wuitemLevel"):GetText(), "", "desligado limpa")
    ns.Config:ResetSection("items")
    H.advance(0.5)
    eq(rawget(helm, "wuitemLevel"):GetText(), "200", "religado")
end)

test("items: nivel de item no banco (BankPanel), com opcao propria", function()
    -- Banco do Forever: pool de botoes; cada um diz a bolsa (aba) e o espaco
    local panel = CreateFrame("Frame", "BankPanel", UIParent)
    set("BankPanel", panel)
    local buttons = {}
    local function NewButton(bag, slot)
        local b = CreateFrame("Button", nil, panel)
        b.bag, b.slot = bag, slot
        function b:GetBankTabID() return self.bag end
        function b:GetContainerSlotID() return self.slot end
        function b:Refresh() end
        buttons[#buttons + 1] = b
        return b
    end
    local helm, potion = NewButton(6, 1), NewButton(6, 2)
    function panel:EnumerateValidItems() return ipairs(buttons) end
    function panel:RefreshBankPanel() end
    H.bags[6] = { [1] = { id = 1001 }, [2] = { id = 1002 } }
    panel:Show()
    H.fire("BANKFRAME_OPENED")
    H.advance(0.5)
    eq(rawget(helm, "wuitemLevelBank"):GetText(), "200", "elmo no banco")
    check(rawget(potion, "wuitemLevelBank") == nil, "pocao sem texto")
    eq((rawget(helm, "wuitemLevelBank"):GetTextColor()), 0.64, "cor da qualidade (opcao das bolsas)")

    ns.Config:Set("items.itemLevel.anchor", "TOPLEFT")
    eq((rawget(helm, "wuitemLevelBank"):GetPoint(1)), "TOPLEFT", "canto igual ao das bolsas")

    H.bags[6] = { [2] = { id = 1001 } } -- elmo movido para o espaco 2
    helm:Refresh(); potion:Refresh()
    eq(rawget(helm, "wuitemLevelBank"):GetText(), "", "espaco vazio limpo")
    eq(rawget(potion, "wuitemLevelBank"):GetText(), "200", "repinta no Refresh do botao")

    ns.Config:Set("items.itemLevel.bank", false)
    eq(rawget(potion, "wuitemLevelBank"):GetText(), "", "opcao do banco desligada limpa")
    eq(rawget(ContainerFrame1.buttons[1], "wuitemLevel"):GetText(), "200", "bolsas continuam")
    ns.Config:Set("items.itemLevel.bank", true)
    eq(rawget(potion, "wuitemLevelBank"):GetText(), "200", "religado")
    ns.Config:Set("items.itemLevel.enabled", false)
    eq(rawget(potion, "wuitemLevelBank"):GetText(), "", "desligar as bolsas desliga o banco")

    ns.Config:ResetSection("items")
    H.bags[6] = nil
    panel:Hide()
    set("BankPanel", nil)
end)

test("items: nivel e encantamento na janela de personagem", function()
    H.advance(0.5)
    eq(rawget(CharacterHeadSlot, "wucharacterLevel"):GetText(), "200", "nivel do elmo")
    eq(rawget(CharacterHeadSlot, "wuenchant"):GetText(), L["No enchant"], "elmo sem encantamento")
    local chest = rawget(CharacterChestSlot, "wuenchant"):GetText()
    if VARIANT.locale == "enUS" then eq(chest, "+4 All", "abreviado") else has(chest, "+4", "nome do encantamento") end
    check(rawget(CharacterFinger0Slot, "wuenchant") == nil, "anel nao conta por padrao")
    H.professions = { 7 } -- Encantamento
    ns.Config:Set("items.characterEnchants.countRings", true)
    eq(rawget(CharacterFinger0Slot, "wuenchant"):GetText(), L["No enchant"], "anel conta para encantador")
    ns.Config:Set("items.characterEnchants.showEnchanted", false)
    eq(rawget(CharacterChestSlot, "wuenchant"):GetText(), "", "so os que faltam")
    ns.Config:Set("items.characterEnchants.enabled", false)
    eq(rawget(CharacterHeadSlot, "wuenchant"):GetText(), "", "desligado")
    ns.Config:ResetSection("items")
    H.professions = {}
end)

test("items: hook do PaperDollItemSlotButton_Update repinta o slot", function()
    H.inv[1] = { id = 1003 }
    PaperDollItemSlotButton_Update(CharacterHeadSlot)
    eq(rawget(CharacterHeadSlot, "wucharacterLevel"):GetText(), "210", "repintado")
    H.inv[1] = { id = 1001 }
    PaperDollItemSlotButton_Update(CharacterHeadSlot)
end)

test("items: nivel e encantamento na janela de inspecao (carrega depois)", function()
    H.units.target = { name = "Acanon", guid = "Player-1-0003", class = "Paladin", classFile = "PALADIN",
                       faction = "Alliance", factionName = "Alliance", isPlayer = true, classification = "normal" }
    H.unitInv.target = { [1] = { id = 1003, enchant = 1888 }, [5] = { id = 1001 }, [11] = { id = 1007 } }
    check(not ns.InspectSlots:IsInstalled(), "nao instala antes da janela existir")

    -- Blizzard_InspectUI carrega sob demanda (nomes globais restaurados ao fim do teste)
    for _, name in ipairs({ "InspectFrame", "InspectPaperDollItemsFrame", "InspectPaperDollItemSlotButton_Update" }) do set(name, nil) end
    local frame = CreateFrame("Frame", "InspectFrame", UIParent)
    frame.unit = "target"
    local items = CreateFrame("Frame", "InspectPaperDollItemsFrame", frame)
    for name, id in pairs(SLOT_IDS) do
        set("Inspect" .. name .. "Slot", nil)
        CreateFrame("Button", "Inspect" .. name .. "Slot", items):SetID(id)
    end
    set("InspectPaperDollItemSlotButton_Update", function() end)
    H.fire("ADDON_LOADED", "Blizzard_InspectUI")
    check(ns.InspectSlots:IsInstalled(), "instalado quando a janela carrega")
    H.advance(0.5)

    local function Level(button) local t = rawget(button, "wuinspectLevel") return t and t:GetText() end
    local function Enchant(button) local t = rawget(button, "wuenchant") return t and t:GetText() end
    eq(Level(InspectHeadSlot), "210", "nivel do item do outro jogador")
    has(Enchant(InspectHeadSlot), "+4", "encantamento do outro jogador")
    eq(Enchant(InspectChestSlot), L["No enchant"], "peito sem encantamento")
    eq(Enchant(InspectFinger0Slot), nil, "anel nao conta por padrao")
    eq(rawget(CharacterHeadSlot, "wucharacterLevel"):GetText(), "200", "janela de personagem segue o jogador")

    H.professions = {} -- sem Encantamento: na inspecao o anel segue so a opcao
    ns.Config:Set("items.characterEnchants.inspectCountRings", true)
    eq(Enchant(InspectFinger0Slot), L["No enchant"], "anel conta na inspecao")
    check(rawget(CharacterFinger0Slot, "wuenchant") == nil or Enchant(CharacterFinger0Slot) == "", "personagem nao muda")

    H.unitInv.target[1] = { id = 1001 }
    H.fire("INSPECT_READY", "Player-9-9999")
    H.advance(0.5)
    eq(Level(InspectHeadSlot), "210", "INSPECT_READY de outro jogador e ignorado")
    H.fire("INSPECT_READY", "Player-1-0003")
    H.advance(0.5)
    eq(Level(InspectHeadSlot), "200", "INSPECT_READY do jogador da janela repinta")

    H.unitInv.target[1] = { id = 1003 }
    InspectPaperDollItemSlotButton_Update(InspectHeadSlot)
    eq(Level(InspectHeadSlot), "210", "gancho repinta o slot")

    ns.Config:Set("items.characterLevel.inspect", false)
    eq(Level(InspectHeadSlot), "", "item level desligado so na inspecao")
    eq(rawget(CharacterHeadSlot, "wucharacterLevel"):GetText(), "200", "personagem mantem o item level")
    ns.Config:Set("items.characterEnchants.inspect", false)
    eq(Enchant(InspectHeadSlot), "", "encantamento desligado so na inspecao")
    eq(Enchant(CharacterHeadSlot), L["No enchant"], "personagem mantem o encantamento")
    ns.Config:Set("items.characterEnchants.inspect", true)
    ns.Config:Set("items.characterEnchants.enabled", false)
    eq(Enchant(InspectHeadSlot), "", "desligar o recurso desliga as duas janelas")
    ns.Config:ResetSection("items")
    H.units.target, H.unitInv.target = nil, nil
end)

test("items: id do encantamento no link", function()
    eq(ns.EnchantInfo:Id(H.link(1003, 1888)), 1888, "com encantamento")
    eq(ns.EnchantInfo:Id(H.link(1003)), 0, "sem")
    eq(ns.EnchantInfo:Id("lixo"), nil, "link invalido")
end)

-- ----- Coleção de aparências -----
test("wardrobe: filtro de armadura na janela de colecao", function()
    local items = CreateFrame("Frame", nil, UIParent)
    items.transmogLocation = {}
    items.activeCategory = Enum.TransmogCollectionType.Chest
    items.visuals = { { visualID = 1 }, { visualID = 2 }, { visualID = 3 }, { visualID = 99, isHideVisual = true } }
    function items:GetActiveCategory() return self.activeCategory end
    function items:SetActiveCategory(c) self.activeCategory = c end
    function items:FilterVisuals() self.filteredVisualsList = { unpack(self.visuals) } end
    function items:RefreshVisualsList() self:FilterVisuals() end
    function items:UpdateItems() end
    items.WeaponDropdown = CreateFrame("Frame", nil, items)
    items.WeaponDropdown:SetSize(160, 20)
    items.WeaponDropdown:SetPoint("TOPRIGHT", items, "TOPRIGHT", -10, -10)
    WardrobeCollectionFrame = { ItemsCollectionFrame = items }
    H.fire("ADDON_LOADED", "Blizzard_Collections")
    check(ns.WardrobeIntegration:IsInstalled(), "instalado")
    eq(ns.WardrobeIntegration.dropdownStyle, "blizzard", "menu da Blizzard")

    ns.Config:Set("wardrobe.armorFilter", "plate")
    items:FilterVisuals()
    eq(#items.filteredVisualsList, 2, "placa + esconder item")
    eq(items.filteredVisualsList[1].visualID, 3, "placa")
    ns.Config:Set("wardrobe.armorFilter", "cloth")
    items:FilterVisuals()
    eq(items.filteredVisualsList[1].visualID, 1, "tecido")
    items:SetActiveCategory(12) -- arma: sem filtro e sem menu
    items:FilterVisuals()
    eq(#items.filteredVisualsList, 4, "arma sem filtro")
    ns.Config:Set("wardrobe.enabled", false)
    items:SetActiveCategory(Enum.TransmogCollectionType.Chest)
    items:FilterVisuals()
    eq(#items.filteredVisualsList, 4, "desligado")
    ns.Config:ResetSection("wardrobe")
end)

-- ----- Berloques -----
test("trinkets: seletor mostra o equipado e lista as bolsas por nivel", function()
    local frame = ns.TrinketSelector:Frame()
    check(frame:IsShown(), "seletor visivel")
    local slot13 = ns.TrinketSelector:SlotButton(13)
    eq(slot13.entry.itemID, 1006, "equipado no 13")
    slot13:Click()
    check(ns.TrinketSelector:IsOpen(), "grade aberta")
    local buttons = ns.TrinketSelector:ItemButtons()
    eq(buttons[1].entry.itemID, 1005, "maior nivel primeiro")
    eq(buttons[2].entry.itemID, 1004, "segundo")
    eq(buttons[1].ilvl:GetText(), "190", "nivel no icone")
end)

test("trinkets: clicar equipa e confirma a troca", function()
    local buttons = ns.TrinketSelector:ItemButtons()
    local mark = #H.printed
    buttons[1]:Click()
    eq(H.inv[13].id, 1005, "equipado")
    check(not ns.TrinketSelector:IsOpen(), "grade fechada")
    H.advance(1.5)
    eq(#H.printed, mark, "sem aviso de falha")
end)

test("trinkets: combate escurece, esconde e bloqueia", function()
    local frame = ns.TrinketSelector:Frame()
    H.combat = true
    H.fire("PLAYER_REGEN_DISABLED")
    eq(frame:GetAlpha(), 0.6, "escurecido")
    ns.TrinketSelector:SlotButton(14):Click()
    check(not ns.TrinketSelector:IsOpen(), "nao abre em combate")
    ns.Config:Set("trinkets.hideInCombat", true)
    check(not frame:IsShown(), "escondido em combate")
    H.combat = false
    H.fire("PLAYER_REGEN_ENABLED")
    check(frame:IsShown(), "volta depois do combate")
    eq(frame:GetAlpha(), 1, "opaco")
    ns.Config:ResetSection("trinkets")
end)

test("trinkets: disposicao horizontal e item que saiu da bolsa", function()
    ns.Config:Set("trinkets.orientation", "horizontal")
    local frame = ns.TrinketSelector:Frame()
    eq(frame:GetWidth(), 2 * 40 + 6, "largura horizontal")
    local mark = #H.printed
    local ok, reason = ns.TrinketSwapper:Equip({ bag = 0, slot = 9, link = "x" }, 13)
    eq(reason, "moved", "item sumiu")
    has(H.printed[mark + 1], L["That item is no longer in that bag slot."], "aviso")
    ns.Config:ResetSection("trinkets")
end)

-- ----- Janela /wu -----
local Window = ns.ConfigWindow
local PAGE_TITLES = { tooltip = "Tooltip", items = "Items", wardrobe = "Wardrobe",
                      flight = "Flight", vendor = "Vendor", trinkets = "Trinkets" }

--- Botão da lista de categorias com esse título.
local function CategoryButton(title)
    return H.find(function(o)
        local label = S(o).kind == "Button" and rawget(o, "Label")
        return label and S(label).text == title
    end)
end

--- Slider interno do controle (template da Blizzard ou fallback).
local function InnerSlider(control)
    return rawget(control, "Slider") or H.find(function(o) return S(o).kind == "Slider" and S(o).parent == control end)
end

test("ui: /wu abre a janela e a lista de categorias troca as paginas", function()
    SlashCmdList.WOWUTILITIES("")
    local frame = WowUtilitiesConfig
    check(frame:IsShown(), "janela aberta")
    eq(frame.skinned == true, not VARIANT.noTemplates, "moldura do painel de Opcoes")
    eq(Window:Current(), "tooltip", "primeira pagina")
    for id, key in pairs(PAGE_TITLES) do
        local button = CategoryButton(L[key])
        check(button, "categoria " .. key)
        button:Click()
        eq(Window:Current(), id, "pagina " .. key)
    end
    check(CategoryButton(L["Interface"]) == nil and H.findText(L["Interface"]), "grupo Interface")
    check(H.findText(L["Tools"]), "grupo Ferramentas")
    check(H.find(function(o)
        return S(o).kind == "FontString" and type(S(o).text) == "string" and S(o).text:find("dev", 1, true)
            and S(o).text:find("rafacf95", 1, true)
    end), "rodape com versao dev")
    check(H.findText(string.format(L["© %d %s. All rights reserved."], 2026, "rafacf95")), "rodape com os direitos")
end)

test("ui: caixa de selecao grava a configuracao", function()
    local box = Window:Control("items.itemLevel.enabled")
    check(box, "caixa encontrada")
    check(box:GetChecked(), "marcada")
    box:Click()
    eq(ns.Config:Get("items.itemLevel.enabled"), false, "desligado")
    box:Click()
    eq(ns.Config:Get("items.itemLevel.enabled"), true, "religado")
end)

test("ui: slider e menu gravam a configuracao", function()
    local columns = Window:Control("trinkets.columns")
    H.slide(InnerSlider(columns), 7)
    eq(ns.Config:Get("trinkets.columns"), 7, "colunas")
    ns.Config:Set("ui.allowWindowEdit", true) -- com o Edit Mode, a disposicao fica travada na /wu
    local layout = Window:Control("trinkets.orientation")
    local menu = S(layout).menu
    if menu then -- menu da Blizzard (WowStyle1DropdownTemplate)
        local picked
        for _, radio in ipairs(menu.radios) do if radio.label == L["Horizontal"] then picked = radio end end
        check(picked, "opcao Horizontal")
        picked.onSelect()
    else -- fallback: lista propria
        local button = H.find(function(o) return S(o).parent == layout and rawget(o, "arrow") end)
        H.script(button, "OnMouseUp")
        local row = H.find(function(o)
            return S(o).kind == "Button" and rawget(o, "text") and S(rawget(o, "text")).text == L["Horizontal"] and o:IsShown()
        end)
        row:Click()
    end
    eq(ns.Config:Get("trinkets.orientation"), "horizontal", "disposicao")
    ns.Config:ResetSection("trinkets")
    ns.Config:Set("ui.allowWindowEdit", false)
end)

test("ui: menu de textura mostra a pre-visualizacao", function()
    if VARIANT.noTemplates then return end
    local texture = Window:Control("bar.texture")
    local first = S(texture).menu.radios[1]
    eq(#first.initializers, 1, "textura de exemplo na opcao")
end)

test("ui: seletor de cor grava a cor e desativa com a borda desligada", function()
    local swatch = Window:Control("tooltip.eliteColor")
    if VARIANT.noTemplates then
        H.script(H.find(function(o) return S(o).parent == swatch and rawget(o, "color") end), "OnMouseUp")
    else
        swatch:Click()
    end
    H.pickColor(0.25, 0.5, 0.75)
    eq(ns.Config:Get("tooltip.eliteColor").g, 0.5, "cor gravada")
    ns.Config:Set("tooltip.eliteBorder", false)
    check(swatch:GetAlpha() < 1, "cor desativada com a borda desligada")
    ns.Config:ResetSection("tooltip")
    eq(swatch:GetAlpha(), 1, "reativada")
end)

test("ui: opcoes do Edit Mode travadas, salvo com Forcar edicao", function()
    local width = Window:Control("bar.width")
    local force = Window:Control(L["Force edit"])
    ns.Config:Set("ui.allowWindowEdit", false)
    if VARIANT.editmode then
        check(width:GetAlpha() < 1, "travado")
        check(force:GetParent():IsShown(), "caixa Forcar edicao visivel")
        force:Click()
        eq(ns.Config:Get("ui.allowWindowEdit"), true, "forcar edicao")
        eq(width:GetAlpha(), 1, "liberado")
        ns.Config:Set("ui.allowWindowEdit", false)
    else
        eq(width:GetAlpha(), 1, "sem Edit Mode nunca trava")
        check(not force:GetParent():IsShown(), "sem Forcar edicao")
    end
end)

test("ui: Defaults restaura so a pagina aberta, com confirmacao", function()
    CategoryButton(L["Flight"]):Click()
    ns.Config:Set("bar.width", 300)
    ns.Config:Set("vendor.showZero", true)
    local defaults = H.find(function(o) return S(o).kind == "Button" and S(o).text == L["Defaults"] end)
    defaults:Click()
    local dialog = H.popup
    check(dialog and dialog.which == "WOWUTILITIES_RESET_PAGE", "confirmacao aberta")
    eq(ns.Config:Get("bar.width"), 300, "nada muda antes de confirmar")
    StaticPopupDialogs[dialog.which].OnAccept(dialog, dialog.data)
    eq(ns.Config:Get("bar.width"), 250, "barra restaurada")
    eq(ns.Config:Get("vendor.showZero"), true, "outra pagina intacta")
    ns.Config:ResetSection("vendor")
end)

test("ui: lista longa (texturas) abre com rolagem", function()
    local long = {}
    for i = 1, 40 do long[i] = { id = "t" .. i, label = "Texture " .. i } end
    local value = "t1"
    local dropdown = ns.Skin.Dropdown(UIParent, function() return long end,
        function() return value end, function(id) value = id end)
    local short = ns.Skin.Dropdown(UIParent, { { id = "a", label = "A" } },
        function() return "a" end, function() end)
    if VARIANT.noTemplates then
        check(dropdown and short, "fallback sem template")
        return
    end
    eq(S(dropdown).menu.scrollExtent, 15 * 20, "menu longo rola")
    eq(#S(dropdown).menu.radios, 40, "todos os itens")
    eq(S(short).menu.scrollExtent, nil, "menu curto sem rolagem")
end)

test("ui: posicao da janela fica salva", function()
    local frame = WowUtilitiesConfig
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40, -50)
    H.script(frame, "OnDragStop")
    eq(ns.db.ui.window.point, "TOPLEFT", "ponto salvo")
    eq(ns.db.ui.window.x, 40, "x salvo")
end)

test("ui: lista de tempos de voo se atualiza", function()
    CategoryButton(L["Flight"]):Click()
    ns.TaxiDatabase:Record("P", "Q", 30, 1, 1)
    Window:Refresh()
    check(H.findText(string.format(L["Recorded routes: %d"], ns.TaxiDatabase:Count())), "contagem de rotas")
end)

test("ui: fechar a janela desliga a pre-visualizacao", function()
    ns.FlightCastBar:Preview(true)
    check(ns.FlightCastBar:IsPreviewing(), "pre-visualizando")
    WowUtilitiesConfig:Hide()
    check(not ns.FlightCastBar:IsPreviewing(), "desligada")
end)

test("ui: grade de berloques e janela de texto usam a moldura da Blizzard", function()
    eq(rawget(WowUtilitiesTrinketFlyout, "NineSlice") ~= nil, not VARIANT.noTemplates, "grade com moldura de tooltip")
end)

test("ui: /wu com comando desconhecido mostra a ajuda", function()
    local mark = #H.printed
    SlashCmdList.WOWUTILITIES("naoexiste")
    has(H.printed[mark + 1], L["WowUtilities — commands:"], "ajuda")
    check(H.printedWith("/wu taxi", mark), "lista o taxi")
end)

-- ----- Planejador de equipamento -----
local GearPlan, GearWindow, GearSlots = ns.GearPlan, ns.GearWindow, ns.GearSlots

local function ResetGear()
    ns.db.gearPlans, ns.db.gearBank = nil, nil
    H.cursor = nil
    GearWindow:Hide()
end

test("gear: espacos e regra de encaixe", function()
    eq(#GearSlots:All(), 17, "17 espacos (sem camisa e tabardo)")
    eq(#GearSlots:Column("left"), 6, "coluna esquerda")
    eq(#GearSlots:Column("right"), 8, "coluna direita")
    eq(#GearSlots:Column("bottom"), 3, "armas embaixo")
    check(GearSlots:Fits("INVTYPE_ROBE", 5), "manto no peito")
    check(GearSlots:Fits("INVTYPE_WEAPON", 17), "arma de uma mao na secundaria")
    check(not GearSlots:Fits("INVTYPE_2HWEAPON", 17), "duas maos so na principal")
    eq(#GearSlots:Candidates("INVTYPE_NON_EQUIP_IGNORE"), 0, "pocao nao entra")
end)

test("gear: ID e link digitados", function()
    eq((ns.GearItems:Parse("16727")), 16727, "ID")
    eq((ns.GearItems:Parse("  42 ")), 42, "ID com espacos")
    local id, link = ns.GearItems:Parse("|cnIQ3:|Hitem:1005::::::::60:::::|h[Trinket B]|h|r")
    eq(id, 1005, "ID do link do Forever (cor |cnIQ3:)")
    has(link, "|Hitem:1005:", "link guardado")
    eq(ns.GearItems:Parse("abc"), nil, "texto invalido")
    eq(ns.GearItems:Parse("0"), nil, "zero invalido")
end)

test("gear: planos por personagem (criar, renomear, selecionar, excluir)", function()
    ResetGear()
    local plans = GearPlan:Plans()
    eq(#plans, 1, "comeca com um plano")
    eq(plans[1].name, L["BiS"], "plano padrao")
    eq(GearPlan:Create("  Phase 1  "), 2, "novo plano")
    eq(GearPlan:Active().name, "Phase 1", "nome sem espacos e selecionado")
    eq(GearPlan:Create("   "), nil, "nome vazio recusado")
    check(GearPlan:Rename(2, "Raid"), "renomeado")
    check(GearPlan:Select(1), "volta ao primeiro")
    check(GearPlan:Delete(2), "excluido")
    eq(#GearPlan:Plans(), 1, "sobrou um")
    check(not GearPlan:Delete(1), "o ultimo nao e excluido")
    check(ns.db.gearPlans[GearPlan.CharacterKey()], "guardado pelo personagem")
    -- Outro personagem tem planos proprios
    GearPlan:Place({ id = 1001, equipLoc = "INVTYPE_HEAD" })
    local name = H.units.player.name
    H.units.player.name = "Alt"
    eq(#GearPlan:Plans(), 1, "outro personagem")
    eq(GearPlan:Get(1), nil, "sem itens do outro")
    H.units.player.name = name
    eq(GearPlan:Get(1).id, 1001, "itens do primeiro mantidos")
    -- Defaults da pagina nao apagam planos
    ns.Config:ResetSection("gear")
    eq(GearPlan:Get(1).id, 1001, "planos fora das opcoes")
end)

test("gear: duas maos, escudo e aneis no espaco certo", function()
    ResetGear()
    eq(GearPlan:Place({ id = 1012, equipLoc = "INVTYPE_WEAPON" }), 16, "uma mao vai para a principal")
    eq(GearPlan:Place({ id = 1011, equipLoc = "INVTYPE_SHIELD" }), 17, "escudo na secundaria")
    eq(GearPlan:Place({ id = 1010, equipLoc = "INVTYPE_2HWEAPON" }), 16, "duas maos")
    eq(GearPlan:Get(17), nil, "duas maos limpa a secundaria")
    eq(GearPlan:Place({ id = 1011, equipLoc = "INVTYPE_SHIELD" }), 17, "escudo de novo")
    eq(GearPlan:Get(16), nil, "secundaria tira a de duas maos")
    eq(GearPlan:Place({ id = 1007, equipLoc = "INVTYPE_FINGER" }), 11, "primeiro anel")
    eq(GearPlan:Place({ id = 1007, equipLoc = "INVTYPE_FINGER" }), 12, "segundo anel no espaco livre")
    local slot, reason = GearPlan:Place({ id = 1001, equipLoc = "INVTYPE_HEAD" }, 5)
    eq(slot, nil, "capacete no peito recusado")
    eq(reason, "wrongSlot", "motivo")
    slot, reason = GearPlan:Place({ id = 1002, equipLoc = "INVTYPE_NON_EQUIP_IGNORE" })
    eq(reason, "notEquipment", "pocao recusada")
end)

test("gear: janela abre, adiciona por ID, link, arrastar e Shift+clique", function()
    ResetGear()
    SlashCmdList.WOWUTILITIES("gear")
    check(GearWindow:IsShown(), "/wu gear abre")
    local parts = GearWindow:Parts()
    -- Por ID na caixa (Enter)
    parts.input:SetText("1001")
    H.script(parts.input, "OnEnterPressed")
    eq(GearPlan:Get(1).id, 1001, "capacete pelo ID")
    has(parts.status:GetText(), string.format(L["%s added to %s."], "Helm of Testing", L["Head"]), "mensagem")
    eq(parts.input:GetText(), "", "caixa limpa")
    -- ID que nao existe e item que nao se equipa
    eq(GearWindow:AddItem("999999"), nil, "inexistente")
    has(parts.status:GetText(), L["Item not found."], "aviso de inexistente")
    eq(GearWindow:AddItem("1002"), nil, "pocao")
    has(parts.status:GetText(), L["This item cannot be equipped."], "aviso de nao equipavel")
    -- Espaco selecionado + ID que nao cabe nele
    H.script(parts.buttons[5], "OnClick", "LeftButton")
    eq(GearWindow:Parts().selected, 5, "peito selecionado")
    eq(GearWindow:AddItem("1001", GearWindow:Parts().selected), nil, "capacete nao cabe no peito")
    has(parts.status:GetText(), string.format(L["This item does not fit the %s slot."], L["Chest"]), "aviso do espaco")
    -- Shift+clique num link com o espaco selecionado
    ChatEdit_InsertLink(H.link(1003))
    eq(GearPlan:Get(5).id, 1003, "peito pelo Shift+clique")
    eq(GearWindow:Parts().selected, nil, "selecao limpa")
    -- Shift+clique com a caixa em foco: o link vai para a caixa
    parts.input:SetFocus()
    ChatEdit_InsertLink(H.link(1005))
    eq(parts.input:GetText(), H.link(1005), "link na caixa")
    parts.input:ClearFocus()
    -- Arrastar das bolsas
    H.cursor = { id = 1004, link = H.link(1004) }
    H.script(parts.buttons[14], "OnReceiveDrag")
    eq(GearPlan:Get(14).id, 1004, "berloque arrastado")
    eq(H.cursor, nil, "cursor limpo")
    -- Clique com item no cursor tambem poe o item
    H.cursor = { id = 1007, link = H.link(1007) }
    H.script(parts.buttons[11], "OnClick", "LeftButton")
    eq(GearPlan:Get(11).id, 1007, "anel pelo clique com cursor")
    -- Desenho: icone, nivel e boneco vestido
    GearWindow:Refresh()
    eq(parts.buttons[1].ilvl:GetText(), "200", "nivel do capacete")
    eq(parts.buttons[1].info.id, 1001, "item no botao")
    has(table.concat(parts.actor:Worn(), " "), "item:1004", "boneco veste o plano")
    eq(parts.scene:GetFrameLevel() ~= nil, true, "cena criada")
    eq(S(parts.scene).sceneID, 595, "mesma cena da janela de personagem")
    eq(parts.actor.unit, "player", "ator e o jogador")
    eq(parts.actor.sheathed, false, "armas a mostra")
    eq(parts.scene.activeCamera.zoom, 10 * 0.78, "camera mais perto (boneco maior)")
    GearWindow:Hide(); GearWindow:Show()
    eq(parts.scene.activeCamera.zoom, 10 * 0.78, "zoom nao acumula ao reabrir")
    -- Girar arrastando: muda so o angulo do ator, sem animacao
    local cursorX = 100
    set("GetCursorPosition", function() return cursorX, 0 end)
    H.script(parts.scene, "OnMouseDown")
    cursorX = 150
    H.script(parts.scene, "OnUpdate")
    H.script(parts.scene, "OnMouseUp")
    eq(parts.actor:GetYaw(), 0.5, "girou pelo angulo")
    eq(parts.actor.animations, 0, "sem animacao de virar")
    eq(parts.buttons[2].info, nil, "espaco vazio")
    GearWindow:Hide()
end)

test("gear: ja tenho (equipado, bolsas e banco lembrado)", function()
    ResetGear()
    local own = ns.GearOwnership
    eq(own:Where(1001), "equipped", "capacete equipado")
    eq(own:Where(1002), "bags", "pocao nas bolsas")
    eq(own:Where(1009), nil, "nao tem")
    check(not own:BankKnown(), "banco ainda nao visto")
    H.bags[6] = { [1] = { id = 1009 } }
    H.fire("BANKFRAME_OPENED")
    H.advance(0.3)
    eq(own:Where(1009), "bank", "no banco")
    H.bags[6] = nil
    H.fire("BANKFRAME_CLOSED")
    H.fire("BAG_UPDATE_DELAYED")
    H.advance(0.3)
    eq(own:Where(1009), "bank", "lembrado depois de fechar")
    -- Resumo conta o que ja tem (duas maos conta pelos dois espacos)
    GearPlan:Place({ id = 1001, equipLoc = "INVTYPE_HEAD" })
    GearPlan:Place({ id = 1010, equipLoc = "INVTYPE_2HWEAPON" })
    GearWindow:Show()
    GearWindow:Refresh()
    has(GearWindow:Parts().summary:GetText(),
        string.format(L["Average item level: %s  |  Owned: %d of %d planned"], "213.3", 1, 2), "resumo com media e posse")
    check(GearWindow:Parts().buttons[1].check:IsShown(), "marca de ja tenho")
    check(not GearWindow:Parts().buttons[16].check:IsShown(), "sem marca")
    GearWindow:Hide()
end)

test("gear: novo plano, renomear e excluir pela janela (popups)", function()
    ResetGear()
    GearWindow:Show()
    GearWindow:NewPlan()
    H.popup.editBox:SetText("Phase 2")
    StaticPopupDialogs[H.popup.which].OnAccept(H.popup, H.popup.data)
    eq(GearPlan:Active().name, "Phase 2", "criado pelo popup")
    GearWindow:RenamePlan()
    eq(H.popup.editBox:GetText(), "Phase 2", "nome atual no popup")
    H.popup.editBox:SetText("Raid")
    StaticPopupDialogs[H.popup.which].OnAccept(H.popup, H.popup.data)
    eq(GearPlan:Active().name, "Raid", "renomeado")
    GearWindow:DeletePlan()
    StaticPopupDialogs[H.popup.which].OnAccept(H.popup, H.popup.data)
    eq(#GearPlan:Plans(), 1, "excluido")
    GearWindow:DeletePlan()
    has(GearWindow:Parts().status:GetText(), L["You need at least one plan."], "nao exclui o ultimo")
    GearWindow:Hide()
end)

test("gear: aba Planejador na janela de personagem (abrir, trocar de aba, fechar)", function()
    ResetGear()
    CharacterFrame:Show()
    CharacterFrame:ShowSubFrame("PaperDollFrame")
    -- Nenhum Show/Hide do addon nos paineis da Blizzard nem abrir a janela (taint)
    local blizzardCalls = {}
    for _, frame in ipairs({ PaperDollFrame, ReputationFrame, CharacterStatsPaneScrollBox, PaperDollSidebarTabs,
                             CharacterFrameRightPaneToggleButton }) do
        local show, hide = frame.Show, frame.Hide
        rawset(frame, "Show", function(self, ...) blizzardCalls[#blizzardCalls + 1] = "Show"; return show(self, ...) end)
        rawset(frame, "Hide", function(self, ...) blizzardCalls[#blizzardCalls + 1] = "Hide"; return hide(self, ...) end)
    end
    local toggled = 0
    set("ToggleCharacter", function() toggled = toggled + 1 end)
    local tab = ns.GearTab:Button()
    check(tab, "aba criada")
    eq(tab:GetParent(), CharacterFrameModeTabs, "junto das abas laterais")
    local point, relativeTo, relPoint, x, y = tab:GetPoint(1)
    eq(relativeTo, CharacterFrameModeTab6, "abaixo da Statistics")
    eq(relPoint, "BOTTOMLEFT", "ancora embaixo")
    eq(y, -2, "mesmo espaco das outras")
    check(tab:IsShown(), "aba visivel")
    -- Abrir pela aba: painel ativo e pecas da aba de personagem ficam transparentes
    H.script(tab, "OnClick")
    check(ns.GearTab:IsOpen(), "planejador aberto")
    check(GearWindow:IsShown(), "conteudo visivel")
    eq(GearWindow:Parts().frame:GetParent(), ns.GearTab:Host(), "conteudo dentro da janela de personagem")
    check(ns.GearTab:Host():GetFrameLevel() < CharacterFrame.PortraitContainer:GetFrameLevel(), "abaixo do retrato da classe")
    check(ns.GearTab:Host():GetFrameLevel() > CharacterModelScene:GetFrameLevel(), "acima dos paineis")
    eq(PaperDollFrame:GetAlpha(), 0, "painel de personagem transparente")
    eq(CharacterStatsPaneScrollBox:GetAlpha(), 0, "lista de atributos transparente")
    eq(PaperDollSidebarTabs:GetAlpha(), 0, "icones do painel direito transparentes")
    eq(CharacterFrameRightPaneToggleButton:GetAlpha(), 0, "botao de recolher transparente")
    check(not CharacterFrameRightPaneToggleButton:IsMouseEnabled(), "botao de recolher sem clique")
    check(not CharacterFrameModeTab1:IsChecked(), "outras abas desmarcadas")
    check(tab.SelectedTexture:IsShown(), "nossa aba marcada")
    eq(CharacterFrame.TitleContainer.TitleText:GetText(), L["Gear planner"], "titulo do planejador")
    -- Disposicao como na aba de personagem: 43 px entre espacos; pulsos na 8a posicao
    local function Y(slotID) return select(5, GearWindow:Parts().buttons[slotID]:GetPoint(1)) end
    eq(Y(1), -48, "cabeca no topo")
    eq(Y(2) - Y(1), -43, "espacos proximos")
    eq(Y(9), -48 - 7 * 43, "pulsos na mesma altura da aba de personagem")
    eq(Y(14), Y(9), "berloque 2 alinhado com os pulsos")
    check(Y(16) < Y(9) - 38, "armas abaixo das colunas")
    eq(#blizzardCalls, 0, "abrir nao chama Show/Hide nos paineis da Blizzard")
    -- Outra aba: a janela troca o painel; o planejador fecha e devolve a opacidade
    CharacterFrame:OnModeTabClicked(CharacterFrameModeTab2)
    check(not ns.GearTab:IsOpen(), "fechou ao trocar de aba")
    check(not GearWindow:IsShown(), "conteudo escondido")
    check(ReputationFrame:IsShown(), "reputacao aberta")
    check(CharacterFrameModeTab2:IsChecked(), "aba de reputacao marcada")
    eq(CharacterFrame.TitleContainer.TitleText:GetText(), "ReputationFrame", "titulo da reputacao mantido")
    check(not tab.SelectedTexture:IsShown(), "nossa aba desmarcada")
    eq(PaperDollFrame:GetAlpha(), 1, "opacidade devolvida")
    check(CharacterFrameRightPaneToggleButton:IsMouseEnabled(), "clique do botao devolvido")
    -- Voltar para o painel que estava "ativo" por baixo: so a opacidade volta
    CharacterFrame:ShowSubFrame("PaperDollFrame")
    H.script(tab, "OnClick")
    CharacterFrame:OnModeTabClicked(CharacterFrameModeTab1)
    check(PaperDollFrame:IsShown() and PaperDollFrame:GetAlpha() == 1, "personagem de volta, opaco")
    -- Fechar a janela de personagem fecha o planejador
    H.script(tab, "OnClick")
    CharacterFrame:Hide()
    check(not ns.GearTab:IsOpen(), "fechou com a janela")
    eq(PaperDollFrame:GetAlpha(), 1, "personagem opaco ao reabrir")
    eq(CharacterFrame.TitleContainer.TitleText:GetText(), "Tester", "titulo devolvido")
    check(CharacterFrameModeTab1:IsChecked(), "aba de personagem marcada de novo")
    -- /wu gear e /bis: com a janela aberta, alternam a aba; fechada, abrem a janela propria
    -- (o addon nunca abre a janela de personagem)
    SlashCmdList.WOWUTILITIES("gear")
    eq(toggled, 0, "nao abriu a janela de personagem")
    check(not ns.GearTab:IsOpen(), "sem a janela de personagem, sem a aba")
    check(GearWindow:Parts().window:IsShown(), "abriu a janela propria")
    SlashCmdList.WOWUTILITIES("gear")
    check(not GearWindow:IsShown(), "/wu gear de novo fecha")
    eq(SLASH_WOWUTILITIESBIS1, "/bis", "comando /bis registrado")
    CharacterFrame:Show()
    SlashCmdList.WOWUTILITIESBIS("")
    check(ns.GearTab:IsOpen(), "/bis com a janela aberta abre a aba")
    check(not GearWindow:Parts().window:IsShown(), "janela propria fechada")
    SlashCmdList.WOWUTILITIESBIS("")
    check(not ns.GearTab:IsOpen(), "/bis de novo fecha")
    eq(toggled, 0, "em nenhum momento abriu a janela de personagem")
    for _, frame in ipairs({ PaperDollFrame, ReputationFrame, CharacterStatsPaneScrollBox, PaperDollSidebarTabs,
                             CharacterFrameRightPaneToggleButton }) do
        rawset(frame, "Show", nil); rawset(frame, "Hide", nil)
    end
end)

test("gear: opcoes da aba e do planejador (sem aba abre em janela propria)", function()
    ResetGear()
    local tab = ns.GearTab:Button()
    ns.Config:Set("gear.characterButton", false)
    check(not tab:IsShown(), "aba escondida pela opcao")
    GearWindow:Show()
    check(GearWindow:IsShown(), "abriu mesmo sem a aba")
    check(GearWindow:Parts().window and GearWindow:Parts().window:IsShown(), "em janela propria")
    eq(GearWindow:Parts().frame:GetParent(), GearWindow:Parts().window, "conteudo na janela propria")
    GearWindow:Hide()
    ns.Config:Set("gear.characterButton", true)
    check(tab:IsShown(), "aba de volta")
    GearWindow:Show()
    check(ns.GearTab:IsOpen(), "volta a abrir na aba")
    ns.Config:Set("gear.enabled", false)
    check(not GearWindow:IsShown(), "desligar fecha o planejador")
    check(not tab:IsShown(), "desligar esconde a aba")
    local mark = #H.printed
    GearWindow:Show()
    check(not GearWindow:IsShown(), "desligado nao abre")
    check(H.printedWith(L["The gear planner is turned off. Turn it on in /wu > Gear planner."], mark), "aviso")
    ns.Config:Set("gear.enabled", true)
    ns.ConfigWindow:Toggle()
    ns.ConfigWindow:Select("gear")
    eq(ns.ConfigWindow:Current(), "gear", "pagina na /wu")
    check(ns.ConfigWindow:Control("gear.enabled"), "opcao de ligar")
    ns.ConfigWindow:Select("tooltip")
    ns.ConfigWindow:Toggle()
end)

-- ----- Planejador: de onde vem cada item -----
local Sources = ns.GearItemSources

--- Addons de dados falsos: ForeverDungeonJournal e Questie.
local function FakeDataAddons()
    set("ForeverDungeonJournal_NS", { DB = {
        Scholomance = {
            bosses = {
                { name = "Darkmaster Gandling", npcID = 1853, loot = { { 1001, "Helm of Testing", "Head, Plate", 4 } } },
                { name = "Trash Drops", trash = true,
                  loot = { { 1003, "Chestguard", "Chest, Plate", 3, "Risen Warrior / Risen Protector" } } },
            },
            quests = {
                { id = 4974, name = "For The Horde!", faction = "Horde", turnin = "Thrall, Orgrimmar",
                  rewardItems = { { 1004, "Trinket A", 3 } } },
                { id = 5102, name = "General Drakkisath's Demise", faction = "Alliance",
                  rewardItems = { { 1004, "Trinket A", 3 } } },
                { id = 84198, name = "Saving the Best for Last", faction = "Both", classOnly = "PALADIN",
                  rewardItems = { { 1005, "Trinket B", 4 } } },
            },
        },
        ["Upper Blackrock Spire"] = {
            bosses = { { name = "Guard A", npcID = 1, loot = { { 1001 } } }, { name = "Guard B", npcID = 2, loot = { { 1001 } } } },
        },
    } })
    local npcs = {
        [1853] = { name = "Darkmaster Gandling", zoneID = 2057 },
        [10486] = { name = "Risen Warrior", zoneID = 2057 },
        [10408] = { name = "Rockwing Gargoyle", zoneID = 2017 },
        [500] = { name = "Quartermaster Zigris", zoneID = 2017 },
        [9000] = { name = "Thrall" },
    }
    local items = {
        [1001] = { npcDrops = { 1853 } },
        [1003] = { npcDrops = { 10486, 10408 } },
        [1004] = { questRewards = { 4974 } },
        [1006] = { npcDrops = { 1, 2, 3, 4, 5, 6, 7 } },
        [1007] = { vendors = { 500 } },
        [1012] = { questRewards = { 7000 } },
    }
    local quests = {
        [4974] = { name = "For The Horde!", finishedBy = { { 9000 } } },
        [7000] = { name = "Alliance Only", requiredRaces = 77 }, -- 77 = raças da Aliança
    }
    local db = {
        QueryItemSingle = function(id, key) return items[id] and items[id][key] end,
        QueryNPCSingle = function(id, key) return npcs[id] and npcs[id][key] end,
        QueryQuestSingle = function(id, key) return quests[id] and quests[id][key] end,
        QueryObjectSingle = function() end,
    }
    set("QuestieLoader", { ImportModule = function(_, name) if name == "QuestieDB" then return db end end })
    set("C_Map", { GetAreaInfo = function(id) return ({ [2057] = "Scholomance", [2017] = "Stratholme" })[id] end })
    set("UnitRace", function() return "Orc", "Orc", 2 end) -- Orc: bit 2 (Horda)
    ns.GearSourceJournal:Reset()
    Sources:Reset()
end

local function Joined(id) return table.concat(Sources:Lines(id), " | ") end

test("gear: origem pelo ForeverDungeonJournal e pelo Questie, sem repetir", function()
    FakeDataAddons()
    eq(Joined(1001), string.format(L["%s — %s"], "Scholomance", "Darkmaster Gandling") .. " | "
        .. string.format(L["%s — %s"], "Upper Blackrock Spire", "Guard A, Guard B"), "bosses juntos por dungeon, Questie nao repete")
    eq(Joined(1003), string.format(L["%s — trash (%s)"], "Scholomance", "Risen Warrior / Risen Protector") .. " | "
        .. string.format(L["Drop: %s"], "Rockwing Gargoyle") .. " (Stratholme)", "trash e drop de outra zona")
    eq(Joined(1004), string.format(L["Quest: %s"], "For The Horde!") .. " (Thrall, Orgrimmar)", "so a quest da Horda, sem repetir")
    eq(Joined(1005), "", "quest de outra classe oculta")
    eq(Joined(1006), string.format(L["World drop (%d creatures)"], 7), "drop do mundo resumido")
    eq(Joined(1007), string.format(L["Vendor: %s"], "Quartermaster Zigris") .. " (Stratholme)", "vendedor com zona")
    eq(Joined(1012), "", "quest so da Alianca pelo Questie oculta")
    -- Quest concluida ganha a marca
    set("C_QuestLog", { IsQuestFlaggedCompleted = function(id) return id == 4974 end })
    has(Joined(1004), "ReadyCheck-Ready", "marca de concluida")
    -- Desligar o diario: o Questie assume
    ns.Config:Set("gear.sourceJournal", false)
    eq(Joined(1001), string.format(L["Drop: %s"], "Darkmaster Gandling") .. " (Scholomance)", "so o Questie")
    ns.Config:Set("gear.sourceJournal", true)
    -- Sem os addons: nada e sem erro
    set("ForeverDungeonJournal_NS", nil)
    set("QuestieLoader", nil)
    ns.GearSourceJournal:Reset()
    Sources:Reset()
    eq(Joined(1001), "", "sem fontes externas")
    check(not Sources:JournalDetected() and not Sources:QuestieDetected(), "nao detectados")
    ns.GearSourceJournal:Reset()
    Sources:Reset()
end)

test("gear: origem aprendida jogando (saque e registro de quests)", function()
    ns.db.gearLearned = nil
    Sources:Reset()
    -- Saque de uma criatura alvo numa instancia
    H.units.target = { name = "Ragged Ghoul", guid = "Creature-0-1-2-3-555-0001", classification = "normal" }
    set("GetInstanceInfo", function() return "Stratholme", "party" end)
    set("GetNumLootItems", function() return 2 end)
    set("GetLootSlotLink", function(slot) return slot == 1 and H.link(1009) or H.link(1002) end)
    set("GetLootSourceInfo", function() return "Creature-0-1-2-3-555-0001", 1 end)
    H.fire("LOOT_OPENED")
    eq(Joined(1009), string.format(L["Looted from %s"], "Ragged Ghoul") .. " (Stratholme)", "saque aprendido")
    eq(ns.db.gearLearned[1002], nil, "pocao nao e guardada")
    -- Saque de outro corpo (GUID diferente do alvo): nao atribui
    set("GetLootSourceInfo", function() return "Creature-0-1-2-3-999-0002", 1 end)
    set("GetLootSlotLink", function() return H.link(1008) end)
    H.fire("LOOT_OPENED")
    eq(ns.db.gearLearned[1008], nil, "sem atribuir ao alvo errado")
    H.units.target = nil
    -- Registro de quests
    set("C_QuestLog", {
        GetNumQuestLogEntries = function() return 1 end,
        GetInfo = function() return { questID = 55, title = "Red Silk Bandanas" } end,
    })
    set("GetNumQuestLogRewards", function() return 1 end)
    set("GetNumQuestLogChoices", function() return 0 end)
    set("GetQuestLogRewardInfo", function(i, qid) if qid == 55 then return nil, nil, 1, 0, nil, 1012 end end)
    H.fire("QUEST_LOG_UPDATE")
    H.advance(2.1)
    eq(Joined(1012), string.format(L["Quest: %s"], "Red Silk Bandanas"), "quest aprendida do registro")
    -- Desligar o aprendizado esconde e para de coletar
    ns.Config:Set("gear.sourceLearned", false)
    eq(Joined(1009), "", "aprendido desligado")
    ns.Config:Set("gear.sourceLearned", true)
    ns.db.gearLearned = nil
    Sources:Reset()
end)

test("gear: chain de quests pelo diario, com passo do Forever e quest equivalente", function()
    FakeDataAddons()
    local journal = rawget(_G, "ForeverDungeonJournal_NS")
    journal.QUEST_PREREQ_CHAINS = { [4974] = {
        { id = 98325, name = "Blood and Thunder" },
        { id = 4903, name = "Warlord's Command", needsDungeon = true },
    } }
    journal.QUEST_PREREQ_DETAILS = { [4903] = { pickup = "Rexxar, Desolace" } }
    journal.QUEST_DONE_BY = { [98325] = { 98326 } }
    local done = { [98326] = true }
    set("C_QuestLog", { IsQuestFlaggedCompleted = function(id) return done[id] == true end })
    ns.GearQuestChain:Reset()
    Sources:Reset()
    local lines = Sources:Lines(1004)
    eq(#lines, 2, "quest + resumo da chain")
    eq(lines[2], "   " .. string.format(L["Chain: %d of %d done — next: %s"], 1, 3, "Warlord's Command" .. L[" (dungeon)"])
        .. " (Rexxar, Desolace)", "resumo: feito pela equivalente, proximo com quem entrega")
    local full = Sources:Lines(1004, { fullChain = true })[2]
    has(full, L["Chain:"], "chain inteira")
    has(full, "ReadyCheck-Ready:0|t|cff40d0401. Blood and Thunder|r", "passo feito")
    has(full, "|cffffd1002. Warlord's Command", "proximo em destaque")
    has(full, "3. For The Horde!", "ultimo passo e a quest do item")
    -- Tudo feito
    done[4903], done[4974] = true, true
    eq(Sources:Lines(1004)[2], "   " .. string.format(L["Chain complete (%d steps)"], 3), "chain completa")
    -- Opcao desligada: so a linha da quest
    ns.Config:Set("gear.showChains", false)
    eq(#Sources:Lines(1004), 1, "sem chain com a opcao desligada")
    ns.Config:Set("gear.showChains", true)
    ns.GearQuestChain:Reset()
    ns.GearSourceJournal:Reset()
    Sources:Reset()
end)

test("gear: chain pelo Questie quando o diario nao tem a quest", function()
    FakeDataAddons()
    -- Questie: 6000 <- 5999 (iniciada por Thrall); item 1011 vem da 6000
    local loader = rawget(_G, "QuestieLoader")
    local db = loader:ImportModule("QuestieDB")
    local items, quests = db.QueryItemSingle, db.QueryQuestSingle
    db.QueryItemSingle = function(id, key)
        if id == 1011 and key == "questRewards" then return { 6000 } end
        return items(id, key)
    end
    db.QueryQuestSingle = function(id, key)
        local extra = {
            [6000] = { name = "Final Step", preQuestSingle = { 5999 } },
            [5999] = { name = "First Step", startedBy = { { 9000 } } },
        }
        if extra[id] then return extra[id][key] end
        return quests(id, key)
    end
    set("C_QuestLog", { IsQuestFlaggedCompleted = function() return false end })
    ns.GearQuestChain:Reset()
    Sources:Reset()
    local lines = Sources:Lines(1011)
    eq(lines[1], string.format(L["Quest: %s"], "Final Step"), "quest pelo Questie")
    eq(lines[2], "   " .. string.format(L["Chain: %d of %d done — next: %s"], 0, 2, "First Step") .. " (Thrall)",
        "chain montada pelo Questie")
    -- Quest sem passos anteriores: sem linha de chain
    eq(#Sources:Lines(1007), 1, "vendedor sem chain")
    ns.GearQuestChain:Reset()
    ns.GearSourceJournal:Reset()
    Sources:Reset()
end)

test("gear: origem so na coluna da direita: dungeon em destaque e cartoes dos bosses", function()
    ns.db.gearPlans = nil
    FakeDataAddons()
    -- Diario: nivel/lugar da dungeon, nivel e RARE do boss, retrato e abrir no boss
    local journalNS = rawget(_G, "ForeverDungeonJournal_NS")
    journalNS.DB.Scholomance.level, journalNS.DB.Scholomance.location = "58-60", "Western Plaguelands"
    journalNS.DB.Scholomance.bosses[1].rare = true
    journalNS.BOSS_LEVELS = { Scholomance = { ["Darkmaster Gandling"] = 61 } }
    function journalNS.SetBossPortrait(texture, page, boss)
        texture:SetTexture(boss.trash and "trash-icon" or ("portrait:" .. boss.name))
        return true
    end
    local opened
    function journalNS.OpenBossPage(page, index) opened = { page = page, index = index } end
    local journal = CreateFrame("Frame", "ForeverDungeonJournalFrame", UIParent)
    set("ForeverDungeonJournalFrame", journal)
    journal:Hide()
    function journalNS.ToggleJournal() journal:Show() end
    ns.GearSourceJournal:Reset()
    Sources:Reset()

    GearWindow:Show()
    GearWindow:AddItem("1001")
    GearWindow:AddItem("1004")
    H.advance(0.2) -- redesenho agrupado
    local parts = GearWindow:Parts()
    -- Tooltip do espaco: sem a origem
    H.script(parts.buttons[1], "OnEnter")
    local lines = table.concat(S(GameTooltip).lines, "\n")
    check(not lines:find("Darkmaster Gandling", 1, true), "origem fora da tooltip")
    has(lines, L["Select the slot to see where to get it."], "dica de selecionar")
    -- Selecionado: dungeon em destaque, cartao do boss com retrato, nivel e RARE
    H.script(parts.buttons[1], "OnClick", "LeftButton")
    local View = ns.GearSourceView
    local header = View:Headers()[1]
    eq(header.name:GetText(), "Scholomance", "dungeon em destaque")
    -- O titulo e medido depois de receber a largura (texto que quebra em 2 linhas nao fica por baixo)
    local _, _, _, _, titleY = header.name:GetPoint(1)
    check(titleY <= -(28 + 8), "dungeon abaixo do titulo de duas linhas")
    eq(header.info:GetText(), "LV 58-60  ·  Western Plaguelands", "nivel e lugar da dungeon")
    local rows = View:Rows()
    eq(#rows, 3, "Gandling e os dois guardas da outra dungeon")
    eq(View:Headers()[2].name:GetText(), "Upper Blackrock Spire", "segunda dungeon em destaque")
    eq(rows[1].name:GetText(), "Darkmaster Gandling", "nome do boss")
    eq(rows[1].level:GetText(), "61", "nivel do boss")
    eq(rows[1].rare:GetText(), L["RARE"], "boss raro")
    eq(rows[1].portrait:GetTexture(), "portrait:Darkmaster Gandling", "retrato do diario")
    -- Clicar abre o diario no boss
    H.script(rows[1], "OnClick")
    check(journal:IsShown(), "diario aberto")
    eq(opened and opened.page, "Scholomance", "na dungeon")
    eq(opened and opened.index, 1, "no boss")
    -- Trash: cartao com o icone de trash e os mobs
    GearWindow:AddItem("1003")
    H.advance(0.2)
    H.script(parts.buttons[5], "OnClick", "LeftButton")
    rows = View:Rows()
    eq(rows[1].name:GetText(), L["Trash"], "cartao de trash")
    eq(rows[1].portrait:GetTexture(), "trash-icon", "icone de trash")
    H.script(rows[1], "OnClick")
    eq(opened.index, 2, "abre no trash")
    -- Quest: texto embaixo (sem cartao)
    H.script(parts.buttons[13], "OnClick", "LeftButton")
    eq(#View:Rows(), 0, "quest nao vira cartao")
    has(View:Text(), "For The Horde!", "quest em texto")
    -- Nota pelo popup: aparece na tooltip e na coluna
    GearWindow:EditNote(13)
    H.popup.editBox:SetText("  Ask the guild  ")
    StaticPopupDialogs[H.popup.which].OnAccept(H.popup, H.popup.data)
    eq(GearPlan:Get(13).note, "Ask the guild", "nota guardada")
    H.advance(0.2)
    has(View:Text(), "Ask the guild", "nota na coluna")
    H.script(parts.buttons[13], "OnEnter")
    has(table.concat(S(GameTooltip).lines, "\n"), string.format(L["Note: %s"], "Ask the guild"), "nota na tooltip")
    GearPlan:SetNote(13, "   ")
    eq(GearPlan:Get(13).note, nil, "nota apagada")
    -- Item sem origem conhecida
    GearWindow:AddItem("1009")
    H.advance(0.2)
    H.script(parts.buttons[5], "OnClick", "LeftButton")
    has(View:Text(), L["Unknown source."], "origem desconhecida")
    -- Sem addon de dados: explica como ter as origens
    set("ForeverDungeonJournal_NS", nil)
    set("QuestieLoader", nil)
    ns.GearSourceJournal:Reset()
    Sources:Reset()
    GearWindow:Refresh()
    has(View:Text(), L["Install the Dungeon Journal or Questie addon to see where items come from. Items you loot or get from quests will also show here as you play."], "dica sem addons")
    GearWindow:Hide()
    ns.GearSourceJournal:Reset()
    Sources:Reset()
end)

-- ----- Planejador: atributos e exportar/importar -----
local function FakeStats()
    local stats = {
        [1001] = { ITEM_MOD_STRENGTH_SHORT = 10 },
        [1003] = { ITEM_MOD_STRENGTH_SHORT = 5, ITEM_MOD_STAMINA_SHORT = 8 },
        [1009] = { ITEM_MOD_STRENGTH_SHORT = 12, ITEM_MOD_STAMINA_SHORT = 3, RESISTANCE0_NAME = 100 },
        [1007] = { ITEM_MOD_INTELLECT_SHORT = 4 },
        [1010] = { ITEM_MOD_STRENGTH_SHORT = 20, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 50.5 },
    }
    local item = C_Item
    set("C_Item", setmetatable({ GetItemStats = function(link)
        local id = tonumber(tostring(link):match("item:(%d+)"))
        return stats[id] or {}
    end }, { __index = item }))
    set("ITEM_MOD_STRENGTH_SHORT", "Strength")
    set("ITEM_MOD_STAMINA_SHORT", "Stamina")
    set("ITEM_MOD_INTELLECT_SHORT", "Intellect")
    set("RESISTANCE0_NAME", "Armor")
end

test("gear: soma dos atributos do plano e diferenca para o equipado", function()
    ns.db.gearPlans = nil
    FakeStats()
    -- Equipado (mock): 1001 cabeca, 1003 peito, 1007 anel, 1006 berloque
    GearPlan:Place({ id = 1001, equipLoc = "INVTYPE_HEAD" })
    GearPlan:Place({ id = 1009, equipLoc = "INVTYPE_CHEST" })
    GearPlan:Place({ id = 1010, equipLoc = "INVTYPE_2HWEAPON" })
    local rows, dps = ns.GearStats:Rows()
    eq(rows[1].label, "Strength", "forca primeiro, nome do jogo")
    eq(rows[1].plan, 42, "forca do plano")
    eq(rows[1].delta, 27, "forca a mais que o equipado")
    eq(rows[2].label, "Stamina", "vigor")
    eq(rows[2].delta, -5, "vigor a menos")
    eq(rows[3].label, "Intellect", "intelecto so no equipado")
    eq(rows[3].plan, 0, "intelecto fora do plano")
    eq(rows[4].label, "Armor", "armadura")
    eq(dps.plan, 50.5, "dps da arma a parte")
    for _, row in ipairs(rows) do check(row.key ~= "ITEM_MOD_DAMAGE_PER_SECOND_SHORT", "dps fora da soma") end
    -- Painel
    GearWindow:Show()
    GearWindow:ToggleStats()
    check(ns.GearStatsPanel:IsShown(), "painel aberto")
    local lines = ns.GearStatsPanel:Lines()
    eq(lines[1].label, "Strength", "linha da forca")
    eq(lines[1].value, "42 |cff40d040(+27)|r", "valor e diferenca em verde")
    eq(lines[2].value, "3 |cffff5050(-5)|r", "perda em vermelho")
    eq(lines[#lines].label, L["Weapon damage per second"], "dps no fim")
    eq(lines[#lines].value, "50.5 |cff40d040(+50.5)|r", "dps com uma casa")
    -- Plano vazio
    GearPlan:Clear(1); GearPlan:Clear(5); GearPlan:Clear(16)
    ns.GearStatsPanel:Refresh()
    eq(ns.GearStatsPanel:Lines()[1].value, "0 |cffff5050(-15)|r", "plano vazio mostra a perda")
    GearWindow:ToggleStats()
    check(not ns.GearStatsPanel:IsShown(), "painel fechado")
    GearWindow:Hide()
end)

test("gear: exportar e importar planos (codigo e lista de itens)", function()
    ns.db.gearPlans = nil
    local Code = ns.GearPlanCode
    GearPlan:Place({ id = 1001, equipLoc = "INVTYPE_HEAD" })
    GearPlan:Place({ id = 1009, equipLoc = "INVTYPE_CHEST" })
    GearPlan:Place({ id = 1010, equipLoc = "INVTYPE_2HWEAPON" })
    local code = Code:Export()
    eq(code, "WU1:" .. L["BiS"] .. ":1=1001;5=1009;16=1010", "codigo do plano")
    -- Ida e volta: cria um plano novo com nome livre
    local added, skipped, name = Code:Import(code)
    eq(added, 3, "itens importados")
    eq(skipped, 0, "nada pulado")
    eq(name, L["BiS"] .. " (2)", "nome sem repetir")
    eq(#GearPlan:Plans(), 2, "plano novo")
    eq(GearPlan:Active().name, name, "plano novo selecionado")
    eq(GearPlan:Get(16).id, 1010, "arma no espaco certo")
    -- Nome com caracteres do formato
    GearPlan:Rename(GearPlan:ActiveIndex(), "A:B;50%")
    code = Code:Export()
    has(code, "WU1:A%3AB%3B50%25:", "nome escapado")
    eq(Code:Parse(code).name, "A:B;50%", "nome de volta")
    -- Lista de IDs e links: cada item no espaco do seu tipo
    added, skipped, name = Code:Import("1004, 1005 " .. H.link(1007) .. " 999999 1002")
    eq(added, 3, "berloques e anel")
    eq(skipped, 2, "inexistente e pocao pulados")
    eq(name, L["Imported"], "nome padrao")
    eq(GearPlan:Get(13).id, 1004, "primeiro berloque")
    eq(GearPlan:Get(14).id, 1005, "segundo berloque")
    eq(GearPlan:Get(11).id, 1007, "anel pelo link")
    -- Texto invalido
    eq(Code:Import("hello there"), nil, "texto invalido")
    eq(#GearPlan:Plans(), 3, "nenhum plano criado pelo invalido")
    -- Pela janela: exportar abre a caixa de texto; importar mostra o resultado
    GearWindow:Show()
    GearWindow:ExportPlan()
    local edit = H.find(function(o) return S(o).kind == "EditBox" and S(o).parent == WowUtilitiesTextWindowScroll end)
    has(edit:GetText(), "WU1:", "codigo na caixa de texto")
    GearWindow:ImportPlan()
    H.popup.editBox:SetText("1003")
    StaticPopupDialogs[H.popup.which].OnAccept(H.popup, H.popup.data)
    has(GearWindow:Parts().status:GetText(), string.format(L["Plan \"%s\" created: %d item(s) added, %d skipped."],
        L["Imported"] .. " (2)", 1, 0), "mensagem da importacao")
    eq(GearWindow:ImportText("nada"), nil, "invalido pela janela")
    has(GearWindow:Parts().status:GetText(), L["Paste a plan code or a list of item IDs or links."], "aviso do invalido")
    GearWindow:Hide()
end)

-- ----- Diagnósticos -----
test("debug: /wu debug ui descreve o painel de Opcoes e os templates", function()
    local panel = CreateFrame("Frame", nil, UIParent)
    panel:SetSize(920, 730)
    panel.CategoryList = CreateFrame("Frame", nil, panel)
    panel.CategoryList.Title = panel.CategoryList:CreateFontString(nil, "OVERLAY")
    panel.CategoryList.Title:SetText("Gameplay")
    set("SettingsPanel", panel)
    local lines = ns.DebugUI:Report()
    local text = table.concat(lines, "\n")
    has(text, "SettingsPanel: present", "painel encontrado")
    has(text, "CategoryList: Frame", "arvore do painel")
    has(text, "text=\"Gameplay\"", "texto das fontes")
    has(text, "UIPanelButtonTemplate (Button): OK", "template testado")
    has(text, "MinimalScrollBar (EventFrame): FAIL", "tipo inexistente nao quebra o relatorio")
    check(not text:find("failed", 1, true), "relatorio sem falha")
end)

test("debug: /wu debug inspect le a janela de inspecao e os itens da unidade", function()
    local frame = CreateFrame("Frame", nil, UIParent)
    frame.unit = "mouseover"
    set("InspectFrame", frame)
    local head = CreateFrame("Button", nil, frame)
    head:SetID(1)
    set("InspectHeadSlot", head)
    local lines = ns.DebugInspect:Report("")
    local text = table.concat(lines, "\n")
    has(text, "== Unit: mouseover (from InspectFrame.unit) ==", "unidade da janela")
    has(text, "InspectHeadSlot              GetID 1 (expected 1)", "botao encontrado")
    has(text, "Slot buttons found: 1 of 19", "contagem de botoes")
    has(text, "InspectFrame values: unit=mouseover", "campo unit listado")
    has(text, "INSPECT_READY: valid", "evento registrado")
    has(text, " 1 Head          item 1001", "item lido")
    has(text, "enchantID 1888 | modern: 2 lines, enchant +4 All Stats | scan: 2 lines, enchant +4 All Stats", "encantamento lido")
    check(not text:find("failed", 1, true), "relatorio sem falha")
    has(table.concat(ns.DebugInspect:Report("player"), "\n"), "(from argument)", "unidade pelo argumento")
    set("InspectFrame", nil); set("InspectHeadSlot", nil)
end)

test("debug: /wu debug power le recursos, pontos de combo, cores e eventos", function()
    set("UnitPowerType", function() return 3, "ENERGY" end)
    set("UnitPower", function(_, t) return ({ [3] = 80, [4] = 3 })[t] or 0 end)
    set("UnitPowerMax", function(_, t) return ({ [3] = 100, [4] = 5 })[t] or 0 end)
    set("GetComboPoints", function() return 3 end)
    set("PowerBarColor", { ENERGY = { r = 1, g = 1, b = 0 } })
    H.fire("UNIT_POWER_FREQUENT", "player", "ENERGY")
    local text = table.concat(ns.DebugPower:Report(), "\n")
    has(text, "UnitPowerType: 3 (ENERGY)", "tipo atual")
    has(text, " 3 Energy           80 / 100", "energia")
    has(text, "Types with max > 0: 2", "so tipos com maximo")
    has(text, "GetComboPoints(player, target) 3", "combo pelo GetComboPoints")
    has(text, "UnitPower(player, 4) 3 | UnitPowerMax 5", "combo pelo UnitPower")
    has(text, "ENERGY         1, 1, 0", "cor do jogo")
    has(text, "PowerBarColor present", "tabela de cores")
    has(text, "raw UnitPower(player, 3) 80 (type number)", "valor cru")
    has(text, "StatusBar:SetValue(raw) ok", "barra aceita o valor")
    has(text, "FontString:SetFormattedText(\"%d / %d\", raw, max) ok", "texto aceita o valor")
    check(text:find("UNIT_POWER_FREQUENT%s+%d+ | %d+ | player, ENERGY"), "evento contado")
    check(not text:find("failed", 1, true), "relatorio sem falha")
end)

test("debug: /wu debug bank le a janela do banco, as bolsas e os itens", function()
    local bank = CreateFrame("Frame", "BankFrame", UIParent)
    set("BankFrame", bank)
    bank:Show()
    local item = CreateFrame("Button", "BankFrameItem1", bank)
    item:SetID(1)
    set("BankFrameItem1", item)
    H.bags[-1] = { [2] = { id = 1001 } }
    H.fire("BANKFRAME_OPENED")
    local text = table.concat(ns.DebugBank:Report(), "\n")
    has(text, "Bank window open: yes", "banco aberto")
    has(text, "BankFrame: IsShown true", "frame do banco")
    has(text, "BankFrameItemN globals: 1 (first 1, last 1)", "botoes por nome")
    has(text, "child#1", "filho listado")
    has(text, "bag  -1 (BANK_CONTAINER): 16 slots, 1 items", "bolsa principal")
    has(text, "bag   5 (bank bag 1)", "bolsas do banco")
    has(text, "bag -1 slot 2:", "item de exemplo")
    check(text:find("BANKFRAME_OPENED%s+%d+ |"), "evento contado")
    check(not text:find("section error", 1, true), "secoes sem erro")
    H.bags[-1] = nil
    bank:Hide()
    set("BankFrame", nil); set("BankFrameItem1", nil)
end)

test("debug: /wu debug swing le velocidade, eventos e a linha do tempo dos golpes", function()
    set("UnitAttackSpeed", function() return 2.6, 1.8 end)
    ns.DebugSwing:Clear()
    H.fire("UNIT_COMBAT", "target", "WOUND", "", 120, 1)
    H.advance(2.6)
    H.fire("UNIT_COMBAT", "target", "WOUND", "", 118, 1)
    H.fire("UNIT_COMBAT", "party1", "WOUND", "", 50, 1) -- outra unidade: fora da linha do tempo
    H.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 78)
    local text = table.concat(ns.DebugSwing:Report(), "\n")
    has(text, "UnitAttackSpeed(player)        2.6 | 1.8", "velocidade crua")
    has(text, "arithmetic on main hand speed: ok", "conta com a velocidade")
    has(text, "+2.60s since last UNIT_COMBAT target", "intervalo entre golpes")
    check(not text:find("UNIT_COMBAT (party1", 1, true), "so jogador e alvo na linha do tempo")
    has(text, "UNIT_SPELLCAST_SUCCEEDED (player, Cast-1, 78)", "magia na linha do tempo")
    check(not text:find("section error", 1, true), "secoes sem erro")

    -- Busca: global/frame, API C_ e CVar com "swing" ou "autoattack" no nome
    local frame = CreateFrame("Frame", "PlayerSwingTimerFrame", UIParent)
    set("PlayerSwingTimerFrame", frame)
    set("C_TestCombat", { GetAutoAttackInfo = function() end })
    local oldConsole, oldCVar = rawget(_G, "C_Console"), rawget(_G, "C_CVar")
    set("C_Console", { GetAllCommands = function()
        return { { command = "showSwingTimer", commandType = 0, help = "Shows the swing timer" }, { command = "nameplateShowAll" } }
    end })
    set("C_CVar", { GetCVar = function(name) return name == "showSwingTimer" and "1" or nil end,
                    GetCVarDefault = function() return "0" end })
    text = table.concat(ns.DebugSwing:Report(), "\n")
    has(text, "PlayerSwingTimerFrame = Frame frame (IsShown true)", "frame encontrado")
    has(text, "C_TestCombat.GetAutoAttackInfo (function)", "API C_ encontrada")
    has(text, "Console commands / CVars (1 of 2):", "so as CVars do termo")
    has(text, "showSwingTimer | value 1 | default 0 | type 0 | help Shows the swing timer", "CVar com valor")
    set("PlayerSwingTimerFrame", nil); set("C_TestCombat", nil)
    set("C_Console", oldConsole); set("C_CVar", oldCVar)

    ns.DebugSwing:Clear()
    has(table.concat(ns.DebugSwing:Report(), "\n"), "(empty)", "clear zera a linha do tempo")
    set("UnitAttackSpeed", nil)
end)

test("debug: /wu debug gear le dungeons, saque, origem dos itens, quests e o boneco", function()
    -- Localizador de Grupos: 1 dungeon e 1 raid
    set("GetLFGDungeonInfo", function(id)
        if id == 18 then return "Deadmines", 1, 0, 15, 25, 20, 15, 25, 0, 0, "", 1, 5 end
        if id == 48 then return "Molten Core", 2, 0, 60, 60, 60, 60, 60, 0, 0, "", 9, 40 end
    end)
    set("GetLFGDungeonNumEncounters", function() return 6 end)
    set("GetInstanceInfo", function() return "Deadmines", "party", 1, "Normal", 5, 0, false, 36 end)
    -- Coleção de aparências e tooltip: origem do item
    local transmog = C_TransmogCollection
    set("C_TransmogCollection", {
        GetAppearanceSources = transmog.GetAppearanceSources,
        GetItemInfo = function() return 7, 70 end,
        GetSourceInfo = function() return { sourceType = 1, itemID = 1001 } end,
        GetAppearanceSourceDrops = function() return { { instance = "Deadmines", encounter = "Rhahk'Zor" } } end,
    })
    set("TRANSMOG_SOURCE_1", "Boss Drop")
    set("C_TooltipInfo", { GetHyperlink = function()
        return { lines = { { leftText = "Helm" }, { leftText = "Binds when picked up" }, { leftText = "Head", rightText = "Plate" } } }
    end })
    set("C_LootTest", { GetLootThing = function() end })
    -- Quests: concluídas, registro com questline e janela do NPC
    local questLog = rawget(_G, "C_QuestLog")
    set("C_QuestLog", {
        GetAllCompletedQuestIDs = function() return { 1, 2, 3 } end,
        GetNumQuestLogEntries = function() return 1 end,
        GetInfo = function() return { questID = 55, title = "Red Silk Bandanas", level = 17 } end,
    })
    set("C_QuestLine", {
        GetQuestLineInfo = function() return { questLineID = 9, questLineName = "Defias" } end,
        GetQuestLineQuests = function() return { 54, 55, 56 } end,
    })
    set("GetQuestID", function() return 55 end)
    set("GetTitleText", function() return "Red Silk Bandanas" end)
    set("GetNumQuestChoices", function() return 1 end)
    set("GetNumQuestRewards", function() return 0 end)
    set("GetQuestItemLink", function() return H.link(1002) end)
    H.fire("QUEST_DETAIL")
    -- Recompensas lidas do registro pelo questID
    set("GetNumQuestLogRewards", function() return 1 end)
    set("GetNumQuestLogChoices", function() return 0 end)
    set("GetQuestLogRewardInfo", function(i, id) if id == 55 then return "Bandana", 1, 1, 2, true, 1006, 20 end end)
    set("GetQuestLogItemLink", function(kind, i, id) if id == 55 then return H.link(1006) end end)
    -- Questie: drops do item e chain da quest
    local questieDB = {
        itemKeys = { name = 1, npcDrops = 2, vendors = 3 },
        questKeys = { name = 1, preQuestSingle = 2, nextQuestInChain = 3 },
        npcKeys = { name = 1, zoneID = 2 },
        QueryItemSingle = function(id, key)
            if id ~= 1004 then return nil end
            return ({ name = "Shiny Helm", npcDrops = { 644 } })[key]
        end,
        QueryQuestSingle = function(id, key)
            if id ~= 55 then return nil end
            return ({ name = "Red Silk Bandanas", preQuestSingle = { 54 }, nextQuestInChain = 56 })[key]
        end,
        QueryNPCSingle = function(id, key) return ({ name = "Rhahk'Zor", zoneID = 1581 })[key] end,
    }
    set("QuestieLoader", { ImportModule = function(self, name) if name == "QuestieDB" then return questieDB end end })
    -- ForeverDungeonJournal: addon externo com loot por boss
    set("ForeverDungeonJournal_Toggle", function() end)
    set("ForeverDungeonJournal_NS", {
        ChainStepLabel = function() end,
        DB = { Scholomance = { level = "58-60", bosses = { { name = "Gandling", npcID = 644, loot = { { 1004, "Trinket A", "Trinket", "Misc", 3 } } } } } },
        QUEST_PREREQ_DETAILS = { [97413] = { name = "Step" } },
        QUEST_PREREQ_CHAINS = { [55] = { 54, 55, 56 } },
        BAKED_PORTRAITS = { [644] = "Interface\\Portraits\\Gandling" },
        BakedPortraitPath = function(id) if id == 644 then return "Interface\\Portraits\\Gandling" end end,
    })
    local addons = C_AddOns
    set("C_AddOns", setmetatable({
        GetNumAddOns = function() return 2 end,
        GetAddOnInfo = function(i)
            if i == 1 then return "ForeverDungeonJournal", "Forever Dungeon Journal" end
            if i == 2 then return "Details", "Details!" end
        end,
    }, { __index = addons }))
    -- Saque de um boss e o encontro
    local oldGUID = rawget(_G, "UnitGUID")
    set("UnitGUID", function(unit) if unit == "target" then return "Creature-0-1-2-3-644-0000AB" end return oldGUID and oldGUID(unit) end)
    set("GetNumLootItems", function() return 1 end)
    set("GetLootSlotLink", function() return H.link(1004) end)
    set("GetLootSourceInfo", function() return "Creature-0-1-2-3-644-0000AB", 1 end)
    H.fire("LOOT_OPENED")
    H.fire("ENCOUNTER_END", 2741, "Rhahk'Zor", 1, 5, 1)

    -- Link no formato do Forever: cor "|cnIQ3:" (o 3 não pode virar item)
    ns.DebugGear:SetProbes("q55 1004 |cnIQ3:|Hitem:1005::::::::60:::::|h[Leather Vest]|h|r")
    local text = table.concat(ns.DebugGear:Report(), "\n")
    has(text, "Encounter Journal (EJ_GetNumTiers): absent", "sem Diario")
    has(text, "#18 Deadmines | type 1/0 | levels 15-25 | expansion 0 | difficulty 1 | players 5 | bosses 6", "dungeon do LFG")
    has(text, "#48 Molten Core | type 2/0", "raid do LFG")
    has(text, "total entries: 2", "total de entradas")
    has(text, "C_LootTest.GetLootThing", "busca de APIs por nome")
    has(text, "transmog: appearance 7 | source 70", "aparencia do item")
    has(text, "sourceType=1", "tipo de origem")
    has(text, "encounter=Rhahk'Zor", "local do drop")
    has(text, "TRANSMOG_SOURCE_n: 1=Boss Drop", "nomes dos tipos")
    has(text, "tooltip: Binds when picked up // Head | Plate", "linhas da tooltip")
    has(text, "probe 1004", "item por ID")
    has(text, "probe item:1005", "item por link")
    has(text, "completed quests: 3", "quests concluidas")
    has(text, "quest #55 Red Silk Bandanas (level 17)", "quest do registro")
    has(text, "quests in line: 54, 55, 56", "questline")
    has(text, "QUEST_DETAIL quest #55 Red Silk Bandanas", "janela do NPC")
    has(text, "choice 1: " .. H.link(1002), "recompensa da janela")
    has(text, "in Deadmines | party | difficulty 1 Normal | instance #36", "instancia do saque")
    has(text, "(npc 644,", "criatura do saque")
    has(text, "slot 1: " .. H.link(1004) .. " | source npc 644", "item do saque")
    has(text, "ENCOUNTER_END (2741, Rhahk'Zor, 1, 5, 1) in Deadmines", "encontro com boss")
    check(not text:find("probe 3:", 1, true), "cor do link do Forever nao vira item")
    check(not text:find("probe 55", 1, true), "q55 e quest, nao item")
    has(text, "NS.QUEST_PREREQ_CHAINS: 1 entries", "tabela de chains do diario")
    has(text, "FDJ QUEST_PREREQ_CHAINS[55] = {54, 55, 56}", "chain da quest no diario")
    has(text, "Questie chain: 1. nil #54 > 2. Red Silk Bandanas #55 < > 3. nil #56", "chain pelo Questie")
    has(text, "reward 1: Bandana | 1 | 1 | 2 | true | 1006 | 20 | link " .. H.link(1006), "recompensa pelo questID")
    has(text, "itemKeys: name, npcDrops, vendors", "campos de item do Questie")
    has(text, "item 1004: name=Shiny Helm; npcDrops={644}", "drop pelo Questie")
    has(text, "npc 644: name Rhahk'Zor | zone 1581", "NPC do drop")
    has(text, "quest 55: name=Red Silk Bandanas; preQuestSingle={54}; nextQuestInChain=56", "chain pelo Questie")
    has(text, "addon #1 ForeverDungeonJournal (Forever Dungeon Journal)", "addon do diario encontrado")
    check(not text:find("addon #2 Details", 1, true), "so addons de dungeon journal")
    has(text, "global functions: ForeverDungeonJournal_Toggle", "funcoes do diario")
    has(text, "NS functions (2): BakedPortraitPath, ChainStepLabel", "funcoes do namespace")
    has(text, "DB dungeons (1): Scholomance", "dungeons do diario")
    has(text, "[bosses] 1 entries; [1] = name=Gandling, npcID=644 | tables: loot(1)", "estrutura do boss")
    has(text, "QUEST_PREREQ_DETAILS: 1 entries", "pre-requisitos de quest")
    has(text, "NS[DB][Scholomance][bosses][1][loot][1][1] in {1004, Trinket A, Trinket, Misc, 3}", "item achado no diario")
    has(text, "up 3: name=Gandling, npcID=644 | tables: loot(1)", "boss do item")
    has(text, "== ForeverDungeonJournal portraits and navigation ==", "secao de retratos")
    has(text, "NS.BAKED_PORTRAITS: 1 entries", "tabela de retratos")
    has(text, "sample: page Scholomance | boss Gandling | item 1004", "boss da amostra")
    has(text, "BakedPortraitPath(644) -> Interface\\Portraits\\Gandling", "retrato pelo npcID")
    has(text, "  slot 1 (head): ", "item equipado")
    has(text, "DressUpModel methods: SetUnit, Undress, TryOn, Dress, SetItemTransmogInfo MISSING", "metodos do boneco")
    check(not text:find("section error", 1, true), "secoes sem erro")

    for _, name in ipairs({ "GetLFGDungeonInfo", "GetLFGDungeonNumEncounters", "GetInstanceInfo",
        "TRANSMOG_SOURCE_1", "C_TooltipInfo", "C_LootTest", "C_QuestLine", "GetQuestID", "GetTitleText",
        "GetNumQuestChoices", "GetNumQuestRewards", "GetQuestItemLink", "GetNumLootItems", "GetLootSlotLink",
        "GetLootSourceInfo" }) do
        set(name, nil)
    end
    set("UnitGUID", oldGUID)
    set("C_TransmogCollection", transmog)
    set("C_QuestLog", questLog)
    ns.DebugGear:SetProbes("")
end)

test("debug: /wu debug charframe descreve abas e paineis da janela de personagem", function()
    local tab = CreateFrame("Button", "CharacterFrameTab1", CharacterFrame)
    set("CharacterFrameTab1", tab)
    tab:SetPoint("TOPLEFT", CharacterFrame, "TOPRIGHT", 2, -40)
    local modeTab = CreateFrame("Frame", "CharacterFrameModeTab1", CharacterFrame)
    set("CharacterFrameModeTab1", modeTab)
    modeTab:SetScript("OnMouseUp", function() end)
    modeTab.Icon = modeTab:CreateTexture(nil, "ARTWORK")
    local text = table.concat(ns.DebugCharFrame:Report(), "\n")
    has(text, "CharacterFrame: Frame", "janela descrita")
    has(text, "Tab1: Button", "aba listada")
    has(text, "TOPLEFT>CharacterFrame.TOPRIGHT(2,-40)", "ancora da aba")
    has(text, "PaperDollFrame", "painel de personagem")
    has(text, "ToggleCharacter", "funcoes de troca")
    has(text, "ModeTab1 scripts: OnMouseDown=no, OnMouseUp=yes", "scripts da aba lateral")
    has(text, "ModeTab1 data: Icon=Texture", "campos da aba lateral")
    has(text, "== 3D model scenes ==", "secao do boneco 3D")
    has(text, "CharacterModelScene: Frame", "cena da janela de personagem")
    has(text, "template ModelSceneMixinTemplate:", "teste de template de cena")
    check(not text:find("section error", 1, true), "secoes sem erro")
end)

test("addon: nenhum frame ouve COMBAT_LOG_EVENT_UNFILTERED (acao protegida no Forever)", function()
    for _, frame in ipairs(H.eventFrames) do
        check(not S(frame).events.COMBAT_LOG_EVENT_UNFILTERED, "frame registrou o log de combate")
    end
end)

for _, sub in ipairs({ "player", "bags", "character", "enchants", "editmode", "anchors", "trinkets", "wardrobe", "ui", "inspect", "power", "bank", "swing", "gear", "charframe" }) do
    test("debug: /wu debug " .. sub .. " gera o relatorio sem falhar", function()
        SlashCmdList.WOWUTILITIES("debug " .. sub)
        local edit = H.find(function(o) return S(o).kind == "EditBox" and S(o).parent == WowUtilitiesTextWindowScroll end)
        check(edit, "janela de texto")
        local text = edit:GetText()
        check(#text > 0, "relatorio vazio")
        check(not text:find("failed", 1, true), "relatorio falhou: " .. (text:match("[^\n]*failed[^\n]*") or text:sub(1, 300)))
    end)
end

test("final: nenhum erro pendente no geterrorhandler", function()
    H.advance(5)
end)

return results
