-- ============================================================
--  SwingSkin.lua
--  Visual do WU sobre o swing timer nativo do Forever: textura, borda,
--  cores (do jogo, da classe ou escolhidas), cor fora de alcance, fonte,
--  faísca, sentido do preenchimento e tempo crescente.
--  Posição, tamanho, escala, opacidade, visibilidade e "mostrar título /
--  tempo" continuam no Edit Mode nativo: aqui só se pinta a barra.
--  O jogo reaplica o próprio visual a cada golpe, troca de alcance e
--  saída do Edit Mode; por isso os ganchos (hooksecurefunc) repintam
--  depois dele. Nada é escondido com Hide (só SetAlpha) e nada é
--  calculado com valores secretos (a duração e a fração vêm da barra).
--  Desligado, o visual nativo volta na hora.
-- ============================================================

local _, ns = ...

local Skin = {}
ns.SwingSkin = Skin

local Native = ns.SwingNative
local BACKDROP = BackdropTemplateMixin and "BackdropTemplate" or nil
local FALLBACK_FONT = "Fonts\\FRIZQT__.TTF"

-- Métodos do frame nativo depois dos quais o jogo pode ter repintado a barra
local FRAME_METHODS = {
    "InitializeBarPresentation", "ApplyRangePresentation", "SetOutOfRange", "UpdateRangeState",
    "UpdateShownState", "ResetSwingTimer", "OnEditModeExit", "UpdateFramePositions",
    "UpdateSystemSettingWidth", "UpdateSystemSettingHeight", "UpdateSystemSettingScale",
    "UpdateSystemSettingOpacity", "UpdateSystemSettingShowBarTitle", "UpdateSystemSettingShowTime",
    "UpdateSystemSettingVisibility",
}
local BAR_METHODS = { "SetStatusBarTexture", "SetStatusBarColor", "SetReverseFill", "SetPoint", "SetSize", "SetHeight" }
local FILL_METHODS = { "SetAtlas", "SetTexture", "SetVertexColor" }
local LABEL_METHODS = { "SetFont", "SetFontObject", "SetPoint", "SetAlpha" }
local LABEL_INSET = 10 -- distância do texto até a ponta da barra (a mesma do jogo)

local skins = {}      -- [frame] = { key, holder, bg, saved }
local hooked = {}     -- [objeto] = true (ganchos instalados uma vez só)
local applying = false
local ready = false

local function Cfg(key) return ns.Config:Get("swing." .. key) end

local function ColorOf(path)
    local c = ns.Config:Get(path)
    if type(c) ~= "table" then c = ns.Config:Default(path) end
    return c.r or 1, c.g or 1, c.b or 1
end

local function FontPath()
    local ok, path = pcall(function() return GameFontHighlight and GameFontHighlight:GetFont() end)
    return (ok and type(path) == "string") and path or FALLBACK_FONT
end

--- O WU deve pintar as barras? (ligado e sem o BetterCooldownManager mexendo nelas)
function Skin:Active()
    return Cfg("enabled") == true and not Native:OtherSkinActive()
end

--- Cor da barra `key`: fora de alcance, do jogo, da classe ou a escolhida.
function Skin:BarColor(key, frame)
    if Cfg("outOfRange") and frame and Native:OutOfRange(frame) then return ColorOf("swing.outOfRangeColor") end
    local mode = Cfg("colorMode")
    if mode == "class" then
        local _, classFile = ns.SafeCall(UnitClass, "player")
        local c = classFile and ns.ClassColors:Get(classFile)
        if c then return c.r, c.g, c.b end
    elseif mode == "custom" then
        return ColorOf("swing.colors." .. key)
    end
    return Native:Color(key)
end

-- ----------------------------------------------------------------
-- Guardar e devolver o visual nativo
-- ----------------------------------------------------------------

local function SavePoints(region)
    local points = {}
    for i = 1, (region:GetNumPoints() or 0) do points[i] = { region:GetPoint(i) } end
    return points
end

local function RestorePoints(region, points)
    region:ClearAllPoints()
    for _, p in ipairs(points) do region:SetPoint(unpack(p)) end
end

local function Save(parts)
    local saved = { alpha = {}, fonts = {} }
    saved.points = SavePoints(parts.bar)
    saved.width, saved.height = parts.bar:GetWidth(), parts.bar:GetHeight()
    saved.labelPoints = {}
    for _, name in ipairs({ "background", "border", "shadow", "pip", "title" }) do
        if parts[name] then saved.alpha[name] = parts[name]:GetAlpha() or 1 end
    end
    for _, name in ipairs({ "time", "title" }) do
        if parts[name] then
            saved.fonts[name] = { parts[name]:GetFont() }
            saved.labelPoints[name] = SavePoints(parts[name])
        end
    end
    return saved
end

-- ----------------------------------------------------------------
-- Pintura
-- ----------------------------------------------------------------

local function Holder(frame)
    local holder = CreateFrame("Frame", nil, frame, BACKDROP)
    holder:SetAllPoints(frame)
    holder.bg = holder:CreateTexture(nil, "BACKGROUND")
    holder.bg:SetColorTexture(0, 0, 0, 0.55)
    return holder
end

--- Borda do catálogo na caixa; devolve a espessura (a barra fica recuada nela).
local function ApplyBorder(holder)
    local catalog = ns.StyleCatalog
    local border = catalog:Find(catalog.borders, Cfg("border"))
    local size = 0
    if holder.SetBackdrop then
        if border.edgeFile and Cfg("borderSize") > 0 then
            size = Cfg("borderSize")
            local r, g, b = ColorOf("swing.borderColor")
            pcall(holder.SetBackdrop, holder, { edgeFile = border.edgeFile, edgeSize = size })
            pcall(holder.SetBackdropBorderColor, holder, r, g, b, 1)
        else
            pcall(holder.SetBackdrop, holder, nil)
        end
    end
    return size
end

local function Fill(bar)
    local ok, fill = pcall(bar.GetStatusBarTexture, bar)
    return ok and type(fill) == "table" and fill or nil
end

--- Tempo crescente: já percorrido do golpe (duração × fração da barra).
local function CountUpText(frame, label)
    local duration, fraction = Native:Duration(frame), Native:Fraction(frame)
    if not (duration and fraction) then return end
    pcall(label.SetFormattedText, label, "%.1f", duration * fraction)
end

--- Título ("Main Hand"...) na posição escolhida; à direita, o tempo vai para a esquerda.
local function PlaceLabels(frame, parts, saved)
    local title, time, position = parts.title, parts.time, Cfg("titlePosition")
    if time then
        if position == "right" then
            time:ClearAllPoints()
            time:SetPoint("LEFT", frame, "LEFT", LABEL_INSET, 0)
        else
            RestorePoints(time, saved.labelPoints.time)
        end
    end
    if not title then return end
    if position == "hidden" then title:SetAlpha(0) return end
    title:SetAlpha(saved.alpha.title or 1)
    local anchor = position == "center" and "CENTER" or (position == "right" and "RIGHT" or "LEFT")
    local inset = anchor == "LEFT" and LABEL_INSET or (anchor == "RIGHT" and -LABEL_INSET or 0)
    title:ClearAllPoints()
    title:SetPoint(anchor, frame, anchor, inset + (Cfg("titleOffsetX") or 0), Cfg("titleOffsetY") or 0)
    if title.SetJustifyH then title:SetJustifyH(anchor) end
end

local Hook -- declarada abaixo (Apply instala os ganchos da textura nova)

local function Apply(skin, frame)
    local parts = Native:Parts(frame)
    local bar = parts.bar
    if not bar then return end
    skin.saved = skin.saved or Save(parts)
    skin.holder = skin.holder or Holder(frame)
    local holder = skin.holder
    holder:SetFrameLevel(math.max(0, (frame:GetFrameLevel() or 1)))
    holder:Show()

    for _, name in ipairs({ "background", "border", "shadow" }) do
        if parts[name] then parts[name]:SetAlpha(0) end
    end

    local inset = ApplyBorder(holder)
    bar:ClearAllPoints()
    bar:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -inset)
    bar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
    bar:SetFrameLevel((holder:GetFrameLevel() or 0) + 1)
    holder.bg:ClearAllPoints()
    holder.bg:SetAllPoints(bar)

    bar:SetStatusBarTexture(ns.StyleCatalog:TexturePath(Cfg("texture")))
    local fill = Fill(bar)
    if fill then
        Hook(fill, FILL_METHODS, frame)
        if fill.SetVertexColor then fill:SetVertexColor(1, 1, 1, 1) end
    end
    bar:SetStatusBarColor(Skin:BarColor(skin.key, frame))
    local reverse = Cfg("fillDirection") == "rightToLeft"
    if bar.SetReverseFill then bar:SetReverseFill(reverse) end
    if parts.pip then parts.pip:SetAlpha((Cfg("showSpark") and not reverse) and 1 or 0) end

    for _, name in ipairs({ "time", "title" }) do
        local label = parts[name]
        if label then pcall(label.SetFont, label, FontPath(), Cfg("fontSize"), "OUTLINE") end
    end
    PlaceLabels(frame, parts, skin.saved)
    if Cfg("countUp") and parts.time then CountUpText(frame, parts.time) end
end

local function Restore(skin, frame)
    local parts, saved = Native:Parts(frame), skin.saved
    if skin.holder then skin.holder:Hide() end
    if not (parts.bar and saved) then return end
    local bar = parts.bar
    RestorePoints(bar, saved.points)
    if saved.width and saved.height then bar:SetSize(saved.width, saved.height) end
    if bar.SetReverseFill then bar:SetReverseFill(false) end
    bar:SetStatusBarColor(1, 1, 1)
    local atlas = rawget(frame, "barTexture")
    local fill = Fill(bar)
    if fill and type(atlas) == "string" and fill.SetAtlas then pcall(fill.SetAtlas, fill, atlas) end
    for name, alpha in pairs(saved.alpha) do
        if parts[name] then parts[name]:SetAlpha(alpha) end
    end
    for name, points in pairs(saved.labelPoints) do
        if parts[name] then RestorePoints(parts[name], points) end
    end
    if parts.title and parts.title.SetJustifyH then parts.title:SetJustifyH("LEFT") end
    for name, font in pairs(saved.fonts) do
        if parts[name] and font[1] then pcall(parts[name].SetFont, parts[name], unpack(font)) end
    end
    skin.saved = nil
    -- O próprio jogo refaz a cor e o alcance dele
    for _, method in ipairs({ "InitializeBarPresentation", "ApplyRangePresentation" }) do
        if type(frame[method]) == "function" then pcall(frame[method], frame) end
    end
end

--- Repinta (ou devolve ao nativo) uma barra.
local function Update(frame)
    local skin = skins[frame]
    if not skin or applying then return end
    applying = true -- os ganchos ignoram o que o próprio WU muda aqui
    if Skin:Active() then
        pcall(Apply, skin, frame)
    elseif skin.saved then
        pcall(Restore, skin, frame)
    end
    applying = false
end

-- ----------------------------------------------------------------
-- Ganchos
-- ----------------------------------------------------------------

--- Repinta `owner` depois de `methods` de `object` (só quando o WU está pintando).
function Hook(object, methods, owner)
    if hooked[object] then return end
    hooked[object] = true
    for _, method in ipairs(methods) do
        if type(object[method]) == "function" then
            hooksecurefunc(object, method, function()
                if applying or not Skin:Active() then return end
                if skins[owner] and skins[owner].saved then Update(owner) end
            end)
        end
    end
end

local textHooked = {} -- [rótulo do tempo] = true

local function HookTimeText(frame, label)
    if textHooked[label] then return end
    textHooked[label] = true
    local function OnText()
        if applying or not (Cfg("countUp") and Skin:Active()) then return end
        applying = true
        pcall(CountUpText, frame, label)
        applying = false
    end
    for _, method in ipairs({ "SetText", "SetFormattedText" }) do
        if type(label[method]) == "function" then hooksecurefunc(label, method, OnText) end
    end
end

local function Track(key, frame)
    if skins[frame] then return end
    skins[frame] = { key = key }
    local parts = Native:Parts(frame)
    Hook(frame, FRAME_METHODS, frame)
    if parts.bar then Hook(parts.bar, BAR_METHODS, frame) end
    local fill = parts.bar and Fill(parts.bar)
    if fill then Hook(fill, FILL_METHODS, frame) end
    for _, name in ipairs({ "background", "border", "shadow", "pip" }) do
        if parts[name] then Hook(parts[name], { "SetAlpha" }, frame) end
    end
    for _, name in ipairs({ "time", "title" }) do
        if parts[name] then Hook(parts[name], LABEL_METHODS, frame) end
    end
    if parts.time then HookTimeText(frame, parts.time) end
end

--- Repinta todas as barras nativas que existirem (ou devolve o visual do jogo).
function Skin:Refresh()
    if not ready then return end
    for _, key in ipairs(Native.KEYS) do
        local frame = Native:Frame(key)
        if type(frame) == "table" then
            if self:Active() or skins[frame] then Track(key, frame) end
            Update(frame)
        end
    end
end

--- As barras estão com o visual do WU agora?
function Skin:IsApplied(key)
    local frame = Native:Frame(key)
    return frame ~= nil and skins[frame] ~= nil and skins[frame].saved ~= nil
end

-- ----------------------------------------------------------------
-- Ligações
-- ----------------------------------------------------------------

ns.Bus:Subscribe("READY", function()
    Native:OnReady(function()
        ready = true
        local manager = rawget(_G, "EditModeManagerFrame")
        if type(manager) == "table" and type(manager.ExitEditMode) == "function" then
            hooksecurefunc(manager, "ExitEditMode", function() Skin:Refresh() end)
        end
        Skin:Refresh()
    end)
end)

ns.Bus:Subscribe("CONFIG_CHANGED", function(path)
    if path == "swing" or path:find("^swing%.") then Skin:Refresh() end
end)

ns.Bus:Subscribe("EDITMODE_EXIT", function() Skin:Refresh() end)
