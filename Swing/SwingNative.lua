-- ============================================================
--  SwingNative.lua
--  Adapter do swing timer nativo do WoW Forever (addon da Blizzard
--  "Blizzard_SwingTimer", Edit Mode "Swing Timer"). Único arquivo que
--  conhece os nomes e as peças das barras nativas (ver /wu debug swing):
--    SwingTimerMainHandFrame / OffHandFrame / RangedFrame (213x15, não
--    protegidas) com Background e Border (fundo/moldura), StatusBar
--    (0..1, valor não secreto) com o preenchimento, Pip (faísca),
--    TypeLabel/TypeLabelShadow (título) e TimeLabel (tempo).
--  O tempo do golpe é do jogo (evento PLAYER_SWING); daqui só se lê:
--  nada de UnitAttackSpeed, que vira valor secreto em combate.
-- ============================================================

local _, ns = ...

local Native = {}
ns.SwingNative = Native

--- Ordem das barras (a mesma do jogo: principal, secundária, distância).
Native.KEYS = { "mainHand", "offHand", "ranged" }

local NAMES = {
    mainHand = "SwingTimerMainHandFrame",
    offHand  = "SwingTimerOffHandFrame",
    ranged   = "SwingTimerRangedFrame",
}

-- Cores que o jogo usa para cada barra (ColorMixin) e a reserva se faltarem
local COLOR_GLOBALS = {
    mainHand = "SWING_TIMER_COLOR_MAIN_HAND",
    offHand  = "SWING_TIMER_COLOR_OFF_HAND",
    ranged   = "SWING_TIMER_COLOR_RANGED",
}
local FALLBACK_COLORS = {
    mainHand = { 1.0, 0.82, 0.0 },
    offHand  = { 0.6, 0.8, 1.0 },
    ranged   = { 0.4, 1.0, 0.4 },
}

local function Call(object, method)
    local fn = type(object) == "table" and object[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, object)
    if ok then return value end
end

function Native:Frame(key)
    return NAMES[key] and rawget(_G, NAMES[key]) or nil
end

--- As barras nativas existem (o addon da Blizzard já carregou)?
function Native:Available()
    return type(self:Frame("mainHand")) == "table"
end

--- O swing timer está ligado nas opções do jogo (Opções > Avançadas > Swing Timer)?
function Native:EnabledByGame()
    local cvar = rawget(_G, "C_CVar")
    if type(cvar) == "table" and type(cvar.GetCVarBool) == "function" then
        local ok, value = pcall(cvar.GetCVarBool, "showSwingTimer")
        if ok then return value == true end
    end
    local get = (type(cvar) == "table" and cvar.GetCVar) or rawget(_G, "GetCVar")
    if type(get) == "function" then
        local ok, value = pcall(get, "showSwingTimer")
        if ok and value ~= nil then return value == "1" end
    end
    return true
end

--- Peças de uma barra: pelos métodos do SwingTimerMixin e, na falta deles, pelas parentKeys.
function Native:Parts(frame)
    if type(frame) ~= "table" then return {} end
    local bar = Call(frame, "GetStatusBar") or rawget(frame, "StatusBar")
    return {
        bar        = bar,
        fill       = bar and Call(bar, "GetStatusBarTexture"),
        background = Call(frame, "GetBackground") or rawget(frame, "Background"),
        border     = Call(frame, "GetBorder") or rawget(frame, "Border"),
        pip        = Call(frame, "GetStatusBarPip") or (bar and rawget(bar, "Pip")),
        time       = Call(frame, "GetTimeLabel") or (bar and rawget(bar, "TimeLabel")),
        title      = Call(frame, "GetTypeLabel") or (bar and rawget(bar, "TypeLabel")),
        shadow     = Call(frame, "GetTypeLabelShadow") or (bar and rawget(bar, "TypeLabelShadow")),
    }
end

--- r, g, b que o jogo usa para a barra `key`.
function Native:Color(key)
    local color = rawget(_G, COLOR_GLOBALS[key] or "")
    if type(color) == "table" and type(color.GetRGB) == "function" then
        local ok, r, g, b = pcall(color.GetRGB, color)
        if ok and type(r) == "number" then return r, g, b end
    end
    local c = FALLBACK_COLORS[key] or FALLBACK_COLORS.mainHand
    return c[1], c[2], c[3]
end

--- Duração do golpe atual (s), sem valores secretos; nil se não souber.
function Native:Duration(frame)
    local duration = type(frame) == "table" and rawget(frame, "swingDuration")
    if type(duration) ~= "number" or ns.IsSecret(duration) then duration = Call(frame, "GetEquippedSwingDuration") end
    if type(duration) == "number" and not ns.IsSecret(duration) and duration > 0 then return duration end
    return nil
end

--- Fração do golpe já percorrida (0..1), lida da barra; nil se não der para ler.
function Native:Fraction(frame)
    local bar = self:Parts(frame).bar
    if not bar then return nil end
    local value = Call(bar, "GetValue")
    local ok, min, max = pcall(bar.GetMinMaxValues, bar)
    if not ok then return nil end
    for _, v in ipairs({ value, min, max }) do
        if type(v) ~= "number" or ns.IsSecret(v) then return nil end
    end
    if max <= min then return nil end
    return math.max(0, math.min(1, (value - min) / (max - min)))
end

--- O alvo está fora do alcance desta barra (aviso do próprio jogo)?
function Native:OutOfRange(frame)
    return type(frame) == "table" and rawget(frame, "isOutOfRange") == true
end

--- Chama `fn` quando as barras existirem (o addon da Blizzard pode carregar depois).
function Native:OnReady(fn)
    if self:Available() then fn() return end
    local waiter = CreateFrame("Frame")
    waiter:RegisterEvent("ADDON_LOADED")
    waiter:SetScript("OnEvent", function(self)
        if not Native:Available() then return end
        self:UnregisterEvent("ADDON_LOADED")
        fn()
    end)
end

-- ----------------------------------------------------------------
-- Convivência: o BetterCooldownManager também pode mexer nessas barras
-- ----------------------------------------------------------------

--- O BetterCooldownManager está carregado com o swing timer dele ligado?
--- (Lê o perfil do personagem no BCDMDB; sem o valor salvo, o padrão dele é ligado.)
function Native:OtherSkinActive()
    local addons = rawget(_G, "C_AddOns")
    local loaded = type(addons) == "table" and addons.IsAddOnLoaded or rawget(_G, "IsAddOnLoaded")
    if type(loaded) ~= "function" then return false end
    local ok, isLoaded = pcall(loaded, "BetterCooldownManager")
    if not (ok and isLoaded) then return false end
    local db = rawget(_G, "BCDMDB")
    if type(db) ~= "table" then return true end
    local name, realm = ns.SafeCall(UnitName, "player"), ns.SafeCall(GetRealmName)
    local profileName = type(db.profileKeys) == "table" and db.profileKeys[tostring(name) .. " - " .. tostring(realm)]
    local profile = type(db.profiles) == "table" and db.profiles[profileName or "Default"]
    local swing = type(profile) == "table" and profile.SwingTimer
    if type(swing) == "table" and swing.Enabled == false then return false end
    return true
end
