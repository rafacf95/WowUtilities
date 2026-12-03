-- ============================================================
--  SwingAnchor.lua
--  Âncora das barras nativas do swing timer em outro elemento do Edit
--  Mode (ns.Anchoring), uma por barra e POR LAYOUT, como as barras do WU.
--  As opções aparecem na caixa nativa do "Swing Timer" no Edit Mode
--  (LibEditMode:AddSystemSettings, sistema 29, uma lista por barra) e na
--  página /wu.
--  Com âncora, quem posiciona a barra é o WU: depois de o jogo
--  reposicioná-la (layout, saída do Edit Mode) a âncora é refeita, e
--  soltar a barra no Edit Mode só muda o deslocamento em relação ao alvo.
--  Sem âncora, a posição volta a ser a do Edit Mode do jogo. As barras
--  que o jogo prendeu nesta (ex.: a principal grudada na secundária)
--  continuam seguindo-a.
-- ============================================================

local _, ns = ...
local L = ns.L

local Anchor = {}
ns.SwingAnchor = Anchor

local Native = ns.SwingNative
local INDEX = { mainHand = 1, offHand = 2, ranged = 3 } -- Enum.EditModeSwingTimerSystemIndices
local LABELS = { mainHand = L["Main hand"], offHand = L["Off hand"], ranged = L["Ranged"] }

local anchored = {} -- [frame] = true enquanto a posição é do WU
local dragging = {} -- [frame] = true enquanto o jogador arrasta no Edit Mode
local placing = false
local HookFrame -- declarada abaixo (Place instala os ganchos na primeira vez)

local function Lib()
    local stub = rawget(_G, "LibStub")
    if stub == nil then return nil end
    local ok, lib = pcall(stub, "LibEditMode", true)
    return ok and type(lib) == "table" and lib or nil
end

local function System()
    local enum = rawget(_G, "Enum")
    local systems = type(enum) == "table" and enum.EditModeSystem
    return type(systems) == "table" and systems.SwingTimer or 29
end

local function Store(create)
    if not ns.db then return nil end
    if create then ns.db.swingAnchors = ns.db.swingAnchors or {} end
    return ns.db.swingAnchors
end

--- Nome do layout ativo do Edit Mode ("Default" sem a LibEditMode).
function Anchor:Layout()
    local lib = Lib()
    local ok, name = pcall(function() return lib and lib:GetActiveLayoutName() end)
    return (ok and type(name) == "string") and name or "Default"
end

function Anchor:Label(key) return LABELS[key] end

--- Âncora da barra `key` no layout (o ativo se omitido), ou nil.
function Anchor:Get(key, layout)
    local store = Store(false)
    local entry = store and store[layout or self:Layout()]
    return entry and entry[key] or nil
end

--- Grava (ou apaga, com nil) a âncora e reposiciona se for o layout ativo.
function Anchor:Set(key, layout, anchor)
    layout = layout or self:Layout()
    local store = Store(anchor ~= nil)
    if not store then return end
    store[layout] = store[layout] or {}
    store[layout][key] = anchor
    if next(store[layout]) == nil then store[layout] = nil end
    if layout == self:Layout() then self:Place(key) end
    ns.Bus:Fire("CONFIG_CHANGED", "swingAnchors", nil)
end

--- Ancora em `target` (nome do frame) ou desancora com nil/"none".
function Anchor:SetTarget(key, target, layout)
    if target == nil or target == "none" then return self:Set(key, layout, nil) end
    local anchor = self:Get(key, layout) or { edge = ns.Anchoring.DEFAULT_EDGE, matchWidth = false }
    if anchor.target ~= target or anchor.x == nil then
        anchor.target = target
        anchor.x, anchor.y = ns.Anchoring:DefaultOffset(anchor.edge)
    end
    self:Set(key, layout, anchor)
end

--- Muda um campo da âncora (edge, x, y, matchWidth); sem âncora, nada.
function Anchor:SetField(key, field, value, layout)
    local anchor = self:Get(key, layout)
    if not anchor then return end
    anchor[field] = value
    if field == "edge" then
        anchor.x, anchor.y = ns.Anchoring:DefaultOffset(value)
        if not ns.Anchoring:CanMatchWidth(value) then anchor.matchWidth = false end
    end
    self:Set(key, layout, anchor)
end

--- Alvos possíveis para a barra `key` (inclui as barras do WU; nunca a própria).
function Anchor:Targets(key)
    local own = {}
    local frame = Native:Frame(key)
    if frame then own[frame] = true end
    return ns.Anchoring:Targets(own, Lib(), true)
end

-- ----------------------------------------------------------------
-- Posicionar
-- ----------------------------------------------------------------

local function Scale(frame)
    local ok, scale = pcall(frame.GetScale, frame)
    return (ok and type(scale) == "number" and scale > 0) and scale or 1
end

--- Devolve a barra à posição do Edit Mode do jogo.
local function NativePosition(frame)
    for _, method in ipairs({ "ApplySystemAnchor", "UpdateFramePositions" }) do
        if type(frame[method]) == "function" and pcall(frame[method], frame) then return end
    end
end

--- Aplica a âncora da barra `key` (ou devolve a posição nativa, se ela tinha âncora).
function Anchor:Place(key)
    local frame = Native:Frame(key)
    if type(frame) ~= "table" or placing or dragging[frame] then return end
    HookFrame(key, frame)
    local anchor = not Native:OtherSkinActive() and self:Get(key) or nil
    placing = true
    if anchor and ns.Anchoring:Apply(frame, anchor, Scale(frame), function() Anchor:Place(key) end) then
        anchored[frame] = true
    elseif anchored[frame] then
        anchored[frame] = nil
        NativePosition(frame)
    end
    placing = false
end

function Anchor:PlaceAll()
    for _, key in ipairs(Native.KEYS) do self:Place(key) end
end

--- A barra está ancorada pelo WU agora?
function Anchor:IsAnchored(key)
    local frame = Native:Frame(key)
    return frame ~= nil and anchored[frame] == true
end

--- Soltou a barra no Edit Mode: o deslocamento passa a ser a posição em relação ao alvo.
local function Dropped(key, frame)
    dragging[frame] = nil
    local anchor = Anchor:Get(key)
    local target = anchor and anchored[frame] and ns.Anchoring:Resolve(anchor.target, frame)
    if target then
        local x, y = ns.Anchoring:OffsetFromPosition(frame, target, anchor)
        if x then
            if not ns.Anchoring:UsesWidth(anchor) then anchor.x = math.floor(x + 0.5) end
            anchor.y = math.floor(y + 0.5)
        end
        Anchor:Set(key, nil, anchor)
    else
        Anchor:Place(key)
    end
end

-- Depois destes métodos o jogo pode ter reposicionado a barra
local NATIVE_MOVES = { "ApplySystemAnchor", "UpdateFramePositions", "OnEditModeExit",
                       "UpdateSystemSettingScale", "UpdateSystemSettingWidth" }

local hookedFrames = {}

function HookFrame(key, frame)
    if hookedFrames[frame] then return end
    hookedFrames[frame] = true
    for _, method in ipairs(NATIVE_MOVES) do
        if type(frame[method]) == "function" then
            hooksecurefunc(frame, method, function() Anchor:Place(key) end)
        end
    end
    if type(frame.OnDragStart) == "function" then
        hooksecurefunc(frame, "OnDragStart", function() if anchored[frame] then dragging[frame] = true end end)
    end
    if type(frame.OnDragStop) == "function" then
        hooksecurefunc(frame, "OnDragStop", function() if dragging[frame] then Dropped(key, frame) end end)
    end
end

-- ----------------------------------------------------------------
-- Caixa nativa do Swing Timer no Edit Mode
-- ----------------------------------------------------------------

local function AddEditModeSettings(lib)
    if type(lib.AddSystemSettings) ~= "function" then return end
    for _, key in ipairs(Native.KEYS) do
        local list = ns.AnchorSettings:Build(lib, {
            store = {
                getAnchor = function(layout) return Anchor:Get(key, layout) end,
                setAnchor = function(layout, anchor) Anchor:Set(key, layout, anchor) end,
            },
            place = function() Anchor:Place(key) end,
            layout = function() return Anchor:Layout() end,
            exclude = function()
                local frame = Native:Frame(key)
                return frame and { [frame] = true } or {}
            end,
            includeOwn = true,
            refresh = function() end,
        })
        if list then
            for _, setting in ipairs(list) do
                setting.name = ns.EditModeLabel(setting.name)
                if type(setting.values) == "table" then
                    for _, value in ipairs(setting.values) do value.text = ns.EditModeLabel(value.text) end
                end
            end
            pcall(lib.AddSystemSettings, lib, System(), list, INDEX[key])
            if type(lib.AddSystemSettingsButtons) == "function" then
                pcall(lib.AddSystemSettingsButtons, lib, System(), {
                    { text = L["WowUtilities settings"], click = function() ns.ConfigWindow:Open("swing") end },
                }, INDEX[key])
            end
        end
    end
end

-- Layouts: a âncora acompanha a cópia, o novo nome e a remoção do layout
local function HookLayouts(lib)
    if type(lib.RegisterCallback) ~= "function" then return end
    lib:RegisterCallback("layout", function() Anchor:PlaceAll() end)
    lib:RegisterCallback("create", function(name, _, source)
        local store = Store(false)
        if store and source and store[source] then
            store[name] = {}
            for key, anchor in pairs(store[source]) do
                local copy = {}
                for k, v in pairs(anchor) do copy[k] = v end
                store[name][key] = copy
            end
        end
    end)
    lib:RegisterCallback("rename", function(old, new)
        local store = Store(false)
        if store and store[old] then store[new], store[old] = store[old], nil end
    end)
    lib:RegisterCallback("delete", function(name)
        local store = Store(false)
        if store then store[name] = nil end
    end)
end

ns.Bus:Subscribe("READY", function()
    Native:OnReady(function()
        local lib = Lib()
        if lib then
            pcall(AddEditModeSettings, lib)
            pcall(HookLayouts, lib)
        end
        Anchor:PlaceAll()
    end)
end)
