-- ============================================================
--  SettingSpecs.lua
--  Descrição única das opções que aparecem em mais de um lugar (a janela
--  /wu e a caixa de opções do Edit Mode): tipo, rótulo e limites.
--  Quem exibe a opção (ConfigWindow, Positioner) só consulta aqui, então
--  os limites e textos não ficam duplicados.
--    kind = "slider"   (min, max, step, format)
--         | "checkbox"
--         | "color"    (valor guardado como { r, g, b })
--         | "dropdown" (values = { { id, label }, ... })
-- ============================================================

local _, ns = ...
local L = ns.L

local Specs = {}
ns.SettingSpecs = Specs

local SPECS = {
    -- Barra de voo
    ["bar.scale"]       = { kind = "slider", label = L["Scale"], min = 0.5, max = 2, step = 0.05, format = "%.2f" },
    ["bar.width"]       = { kind = "slider", label = L["Width"], min = 100, max = 500, step = 5, format = "%d" },
    ["bar.height"]      = { kind = "slider", label = L["Height"], min = 10, max = 60, step = 1, format = "%d" },
    ["bar.fontSize"]    = { kind = "slider", label = L["Text size"], min = 8, max = 24, step = 1, format = "%d" },
    ["bar.borderSize"]  = { kind = "slider", label = L["Border thickness"], min = 0, max = 16, step = 1, format = "%d" },
    ["bar.classColor"]  = { kind = "checkbox", label = L["Class color"] },
    ["bar.drain"]       = { kind = "checkbox", label = L["Drain bar (like a channel)"] },
    ["bar.fillColor"]   = { kind = "color", label = L["Bar color"] },
    ["bar.borderColor"] = { kind = "color", label = L["Border color"] },

    -- Seletor de trinkets
    ["trinkets.scale"]         = { kind = "slider", label = L["Scale"], min = 0.5, max = 2, step = 0.05, format = "%.2f" },
    ["trinkets.slotSize"]      = { kind = "slider", label = L["Button size"], min = 28, max = 64, step = 2, format = "%d" },
    ["trinkets.gap"]           = { kind = "slider", label = L["Button spacing"], min = 0, max = 24, step = 1, format = "%d" },
    ["trinkets.columns"]       = { kind = "slider", label = L["Grid columns"], min = 3, max = 8, step = 1, format = "%d" },
    ["trinkets.itemSize"]      = { kind = "slider", label = L["Icon size"], min = 24, max = 64, step = 2, format = "%d" },
    ["trinkets.itemGap"]       = { kind = "slider", label = L["Icon spacing"], min = 0, max = 16, step = 1, format = "%d" },
    ["trinkets.showItemLevel"] = { kind = "checkbox", label = L["Show item level on icons"] },
    ["trinkets.hideInCombat"]  = { kind = "checkbox", label = L["Hide the selector in combat"] },
    ["trinkets.orientation"]   = { kind = "dropdown", label = L["Layout"], values = {
        { id = "vertical",   label = L["Vertical"] },
        { id = "horizontal", label = L["Horizontal"] },
    } },

    -- Barra de recurso
    ["resource.scale"]         = { kind = "slider", label = L["Scale"], min = 0.5, max = 2, step = 0.05, format = "%.2f" },
    ["resource.width"]         = { kind = "slider", label = L["Width"], min = 60, max = 500, step = 5, format = "%d" },
    ["resource.height"]        = { kind = "slider", label = L["Height"], min = 4, max = 60, step = 1, format = "%d" },
    ["resource.fontSize"]      = { kind = "slider", label = L["Text size"], min = 8, max = 24, step = 1, format = "%d" },
    ["resource.borderSize"]    = { kind = "slider", label = L["Border thickness"], min = 0, max = 16, step = 1, format = "%d" },
    ["resource.fillColor"]     = { kind = "color", label = L["Bar color"] },
    ["resource.visibility"]    = { kind = "dropdown", label = L["Visibility"], values = {
        { id = "always",         label = L["Always"] },
        { id = "combat",         label = L["In combat"] },
        { id = "combatOrTarget", label = L["In combat or with a hostile target"] },
    } },
    ["resource.colorMode"]     = { kind = "dropdown", label = L["Color"], values = {
        { id = "power", label = L["Resource color"] },
        { id = "class", label = L["Class color"] },
        { id = "fixed", label = L["Fixed color"] },
    } },
    ["resource.text"]          = { kind = "dropdown", label = L["Text"], values = {
        { id = "none",    label = L["No text"] },
        { id = "value",   label = L["Current value"] },
        { id = "both",    label = L["Current / maximum"] },
        { id = "percent", label = L["Percentage"] },
    } },
    ["resource.comboPoints"]   = { kind = "checkbox", label = L["Combo points"] },
    ["resource.comboPosition"] = { kind = "dropdown", label = L["Combo points position"], values = {
        { id = "above", label = L["Above the bar"] },
        { id = "below", label = L["Below the bar"] },
    } },
    ["resource.comboHeight"]   = { kind = "slider", label = L["Combo points height"], min = 4, max = 30, step = 1, format = "%d" },
    ["resource.comboSpacing"]  = { kind = "slider", label = L["Combo points spacing"], min = 0, max = 10, step = 1, format = "%d" },
    ["resource.comboGap"]      = { kind = "slider", label = L["Distance from the bar"], min = 0, max = 20, step = 1, format = "%d" },

    -- Swing timer (visual das barras nativas)
    ["swing.fontSize"]      = { kind = "slider", label = L["Text size"], min = 6, max = 20, step = 1, format = "%d" },
    ["swing.borderSize"]    = { kind = "slider", label = L["Border thickness"], min = 0, max = 8, step = 1, format = "%d" },
    ["swing.colorMode"]     = { kind = "dropdown", label = L["Color"], values = {
        { id = "native", label = L["Game colors"] },
        { id = "class",  label = L["Class color"] },
        { id = "custom", label = L["Custom colors"] },
    } },
    ["swing.titleOffsetX"]  = { kind = "slider", label = L["Horizontal offset"], min = -50, max = 50, step = 1, format = "%d" },
    ["swing.titleOffsetY"]  = { kind = "slider", label = L["Vertical offset"], min = -50, max = 50, step = 1, format = "%d" },
    ["swing.titlePosition"] = { kind = "dropdown", label = L["Bar title"], values = {
        { id = "left",   label = L["Left"] },
        { id = "center", label = L["Center"] },
        { id = "right",  label = L["Right"] },
        { id = "hidden", label = L["Hidden"] },
    } },
    ["swing.fillDirection"] = { kind = "dropdown", label = L["Fill direction"], values = {
        { id = "leftToRight", label = L["Left to right"] },
        { id = "rightToLeft", label = L["Right to left"] },
    } },
}

--- Descrição da opção (nil se o caminho não estiver registrado).
function Specs:Get(path)
    return SPECS[path]
end
