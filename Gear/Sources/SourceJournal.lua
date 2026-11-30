-- ============================================================
--  SourceJournal.lua
--  Fonte de origem: addon externo ForeverDungeonJournal (opcional).
--  Lê ForeverDungeonJournal_NS.DB em tempo de execução, sem copiar
--  dados (ver /wu debug gear):
--    DB[página].bosses[i] = { name, npcID, loot = { {itemID, nome, ...} } }
--      (entrada com trash = true / "Trash Drops": loot[5] = mobs)
--    DB[página].quests[i] = { id, name, faction, classOnly, pickup, turnin,
--                             rewardItems = { {itemID, ...} }, additionalRewardItems }
--  Monta um índice itemID -> origens na primeira consulta.
--  Contrato das fontes: :Available(), :Lookup(itemID) -> lista de
--  { kind, place, who, npcIDs, mobs, questID, questName, giver, faction, classOnly }.
-- ============================================================

local _, ns = ...

local Source = { key = "journal" }
ns.GearSourceJournal = Source

local index -- [itemID] = { origens }

local function NS()
    local t = rawget(_G, "ForeverDungeonJournal_NS")
    if type(t) == "table" and type(t.DB) == "table" then return t end
end

function Source:Available() return NS() ~= nil end

local function Add(id, entry)
    if type(id) ~= "number" then return end
    index[id] = index[id] or {}
    table.insert(index[id], entry)
end

local function IsTrash(boss)
    if boss.trash then return true end
    local name = type(boss.name) == "string" and boss.name:lower() or ""
    return boss.npcID == nil and name:find("trash", 1, true) ~= nil
end

local function IndexBosses(page, bosses)
    for _, boss in ipairs(bosses) do
        if type(boss) == "table" and type(boss.loot) == "table" then
            local trash = IsTrash(boss)
            for _, loot in ipairs(boss.loot) do
                if type(loot) == "table" then
                    if trash then
                        Add(loot[1], { kind = "trash", place = page,
                            mobs = type(loot[5]) == "string" and loot[5] or nil })
                    else
                        Add(loot[1], { kind = "boss", place = page, who = boss.name, npcIDs = { boss.npcID } })
                    end
                end
            end
        end
    end
end

local function IndexQuests(page, quests)
    for _, quest in ipairs(quests) do
        if type(quest) == "table" then
            for _, list in ipairs({ quest.rewardItems, quest.additionalRewardItems }) do
                if type(list) == "table" then
                    for _, reward in ipairs(list) do
                        if type(reward) == "table" then
                            Add(reward[1], { kind = "quest", place = page, questID = quest.id, questName = quest.name,
                                giver = quest.turnin or quest.pickup, faction = quest.faction,
                                classOnly = quest.classOnly })
                        end
                    end
                end
            end
        end
    end
end

local function Build()
    index = {}
    local t = NS()
    if not t then return end
    -- Páginas em ordem alfabética: a mesma ordem de linhas em toda consulta
    local pages = {}
    for page in pairs(t.DB) do
        if type(page) == "string" then pages[#pages + 1] = page end
    end
    table.sort(pages)
    for _, page in ipairs(pages) do
        local data = t.DB[page]
        if type(data) == "table" then
            if type(data.bosses) == "table" then pcall(IndexBosses, page, data.bosses) end
            if type(data.quests) == "table" then pcall(IndexQuests, page, data.quests) end
        end
    end
end

function Source:Lookup(id)
    if not self:Available() then return {} end
    if not index then Build() end
    return index[id] or {}
end

--- Esquece o índice (os dados do addon mudaram ou para os testes).
function Source:Reset() index = nil end
