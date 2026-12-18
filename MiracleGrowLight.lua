MiracleGrowLight = {
    Settings={
        mode={0, 0, 0, 0}
    },
    version = "1.3.8"
}

local MiracleGrowLight = MiracleGrowLight;
local windowName = "MiracleGrowLight";
local realPlot = 0;
local sinceUpdated = 0;

-- After harvesting, RoR may briefly report the plot as empty before the
-- harvest transaction is fully finished.  Prevent planting during that window.
local harvestPlantDelay = { 0, 0, 0, 0 };
local HARVEST_PLANT_DELAY = 0.5;
local growthStages = {
    [1] = { kind = GameData.CultivationTypes.SOIL,     icon = "Dirt" },
    [2] = { kind = GameData.CultivationTypes.WATERCAN, icon = "WaterDrop" },
    [3] = { kind = GameData.CultivationTypes.NUTRIENT, icon = "GreenCross" }
}
local SUPPLY_RETRY_SECONDS = 3
local supplyClock, nextSupplyRetry = 0, 0
local supplyChecks = {}

local modeNames = {
    "Automatic",
    "Liniments",
    "Off",
    "First"
}

function MiracleGrowLight.onHover()
    local max=GameData.TradeSkillLevels[GameData.TradeSkills.CULTIVATION] or 0;
    local currentPlants = L"";
    local modes=L"";
    Tooltips.CreateTextOnlyTooltip ( SystemData.MouseOverWindow.name )
    Tooltips.SetTooltipText( 1, 1, L"Status")
    local out={};
    for i=1,4 do
        local unlocked = 50 * tonumber(i) - 50;
        if max > unlocked then
            if modes ~= L"" then
                modes = modes..L", "
            end
            modes = modes..towstring(modeNames[MiracleGrowLight.Settings.mode[i] +1])
            local plotData = GetCultivationInfo(i)
            local currentPlant = plotData["PlantName"]
            if currentPlant ~= L"" and currentPlant ~= nil then
            	if not out[currentPlant] then
            		out[currentPlant] = 1;
            	else 
            		out[currentPlant] = out[currentPlant] + 1;
            	end
            end
        end
    end
    for name,amount in pairs(out) do
    	if currentPlants ~= L"" then
    		currentPlants = currentPlants..L", "
    	end
        if amount > 1 then
            currentPlants = currentPlants..amount..L"x "
        end
        currentPlants = currentPlants..(name:gsub(L" Seed", L""))
    end
    Tooltips.SetTooltipText( 2, 1, L"Plots: "..currentPlants)
    Tooltips.SetTooltipText( 3, 1, L"Modes: "..modes)
    Tooltips.SetTooltipText( 4, 1, L"Cultivation: "..max)
    Tooltips.Finalize()
    local rootWidth,rootHeight = WindowGetDimensions("Root")
    local mglX,mglY = WindowGetScreenPosition(windowName)
    local anchor = nil
    if mglX*2 > rootWidth then
        anchor = { Point = "topleft",  RelativeTo = windowName, RelativePoint = "topright",   XOffset = -10, YOffset = 0 }
    else
        anchor = { Point = "topright",  RelativeTo = windowName, RelativePoint = "topleft",   XOffset = 10, YOffset = 0 }
    end
    Tooltips.AnchorTooltip( anchor )
end

function MiracleGrowLight.onZone()
    if GameData.TradeSkillLevels[GameData.TradeSkills.CULTIVATION] == 0 then
        WindowSetShowing(windowName, false)
    else
        WindowSetShowing(windowName, true)
        CultivationWindow.UpdateAllPlots()
    end
end

local function getSeed(items, max)
    local i=1;
    local out={};
    local positions = {}
    for index,itemdata in pairs(items) do
        if itemdata.cultivationType==GameData.CultivationTypes.SPORE or itemdata.cultivationType==GameData.CultivationTypes.SEED then
            if max >= itemdata.craftingSkillRequirement then
                if positions[itemdata.name] then
                    out[positions[itemdata.name]].item.stackCount = out[positions[itemdata.name]].item.stackCount + itemdata.stackCount;
                else
                    out[i]={invIndex=index,item=itemdata};
                    positions[itemdata.name] = i;
                    i=i+1;
                end
            end
        end
    end
    table.sort(out, function(a,b)
        if a["item"].craftingSkillRequirement == b["item"].craftingSkillRequirement then
            return a["item"].stackCount>b["item"].stackCount;
        end
        return a["item"].craftingSkillRequirement<b["item"].craftingSkillRequirement
    end)
    return out[1];
end

local function getLiniment(items, max)
    if max < 200 then
        return nil;
    end
    local i=1;
    local out={};
    for index,itemdata in pairs(items) do
        if itemdata.cultivationType==GameData.CultivationTypes.SPORE or itemdata.cultivationType==GameData.CultivationTypes.SEED then
            if itemdata.rarity >= 4 then -- blue or higher
                out[i]={invIndex=index}
                i=i+1;
            end
        end
    end
    if #out > 0 then
        return out[math.random(#out)];
    end
end
local function getFirst(items, max)
    for index,itemdata in pairs(items) do
        if itemdata.cultivationType==GameData.CultivationTypes.SPORE or itemdata.cultivationType==GameData.CultivationTypes.SEED then
            return {invIndex=index}
        end
    end
    return nil;
end

local function supplySlotEmpty(cul, stage)
    local slot = cul.Additives and cul.Additives[stage.kind]
    -- The current cultivation window checks id. Older clients expose uniqueID.
    return slot and (slot.id or slot.uniqueID) == 0
end

-- Build one snapshot for all plots needing supplies in this update.
-- Keep private counts so the last item in a stack cannot be assigned twice.
local function getSupplies(max)
    local supplies = {}
    for _, stage in ipairs(growthStages) do
        supplies[stage.kind] = {}
    end
    for _, bag in ipairs({EA_Window_Backpack.TYPE_CRAFTING, EA_Window_Backpack.TYPE_INVENTORY}) do
        local items = EA_Window_Backpack.GetItemsFromBackpack(bag)
        for slot, item in pairs(items or {}) do
            local list = supplies[item.cultivationType]
            local level = item.craftingSkillRequirement or 0
            if list and item.uniqueID ~= 0 and (item.stackCount or 0) > 0 and level <= max then
                list[#list + 1] = { bag = bag, slot = slot, level = level, count = item.stackCount }
            end
        end
    end
    return supplies
end

local function takeSupply(list)
    local best
    for _, item in ipairs(list) do
        if item.count > 0 and (not best or item.level < best.level) then
            best = item
        end
    end
    if best then
        best.count = best.count - 1
    end
    return best
end

function MiracleGrowLight.OnUpdate(elapsed)
    supplyClock = supplyClock + elapsed
    for i=1,4 do
        if harvestPlantDelay[i] > 0 then
            harvestPlantDelay[i] = harvestPlantDelay[i] - elapsed
            if harvestPlantDelay[i] < 0 then
                harvestPlantDelay[i] = 0
            end
        end
    end

    sinceUpdated = sinceUpdated + elapsed
    if (sinceUpdated < 0.75) then
        return -- update in reasonable steps only
    end
    sinceUpdated = 0
    local max=GameData.TradeSkillLevels[GameData.TradeSkills.CULTIVATION] or 0;
    if max == 0 then
        return
    end
    local isSeedless = false
    local supplies
    -- Freeze the decision for this pass so every due plot shares the same retry.
    local retryDue = supplyClock >= nextSupplyRetry
    for i=1,4 do
    	local unlocked = 50 * tonumber(i) - 50;
    	if unlocked > max then
    		return
    	end
        local cul = GetCultivationInfo(i);
        if not cul or not cul.StageNum then
            return
        end
        local stage = growthStages[cul.StageNum]
        local check = supplyChecks[i]
        if check and check.stage ~= cul.StageNum then
            supplyChecks[i] = nil
            check = nil
        end
        WindowSetShowing(windowName.."Plant"..i.."Button",true)
        WindowSetShowing(windowName.."Plant"..i.."Harvest",false)
        LabelSetText(windowName.."Plant"..i.."Time",cul.TotalTimer..L"");
        if stage then
            local empty = supplySlotEmpty(cul, stage)
            DynamicImageSetTextureSlice(windowName.."Plant"..i.."ButtonIcon", empty and stage.icon.."-Slot" or stage.icon)
            if empty and not cul.Locked and harvestPlantDelay[i] <= 0
                and MiracleGrowLight.Settings.mode[i] ~= 2 and GameData.Player.hitPoints.current > 0
                and (not check or (retryDue and supplyClock >= check.retryAt)) then
                -- Check a new stage immediately. Throttle both missing stock and
                -- unconfirmed requests, even if the backpack is completely empty.
                if check then
                    nextSupplyRetry = supplyClock + SUPPLY_RETRY_SECONDS
                end
                supplyChecks[i] = { stage = cul.StageNum, retryAt = supplyClock + SUPPLY_RETRY_SECONDS }
                supplies = supplies or getSupplies(max)
                local item = takeSupply(supplies[stage.kind])
                if item then
                    AddCraftingItem(3, i, item.slot, item.bag)
                end
            end
        elseif cul.StageNum==4 then
            WindowSetShowing(windowName.."Plant"..i.."Harvest",true)
            WindowSetShowing(windowName.."Plant"..i.."Button",false)
            DynamicImageSetTextureSlice(windowName.."Plant"..i.."HarvestIcon","Square-4");
        elseif cul.StageNum==0 or cul.StageNum == 255 then
        	DynamicImageSetTextureSlice(windowName.."Plant"..i.."ButtonIcon","Black-Slot");
            if harvestPlantDelay[i] <= 0 and MiracleGrowLight.Settings.mode[i] ~= 2 and not isSeedless and GameData.Player.hitPoints.current > 0 then
                local items=DataUtils.GetCraftingItems();
                local seed=getSeed(items, max);
                local liniment = nil
                local first = nil
                if MiracleGrowLight.Settings.mode[i] == 1 then
                    liniment=getLiniment(items, max);
                elseif MiracleGrowLight.Settings.mode[i] == 3 then
                    first=getFirst(items, max);
                end
            	if liniment~=nil then
                    AddCraftingItem( 3, i, liniment.invIndex, EA_Window_Backpack.TYPE_CRAFTING )    
                elseif first~=nil then
                    AddCraftingItem( 3, i, first.invIndex, EA_Window_Backpack.TYPE_CRAFTING )    
                elseif seed~=nil then
    	            AddCraftingItem( 3, i, seed.invIndex, EA_Window_Backpack.TYPE_CRAFTING )
                else
                    isSeedless=true
    	        end
            end
        end
    end
end

function MiracleGrowLight.harvestStart()
    realPlot=GameData.Player.Cultivation.CurrentPlot
    local mouseWin = SystemData.MouseOverWindow.name
    local but = mouseWin:match("^MiracleGrowLightPlant([0-9]).*")
    but = tonumber(but)

    if but ~= nil then
        harvestPlantDelay[but] = HARVEST_PLANT_DELAY
    end

    GameData.Player.Cultivation.CurrentPlot = but
    MiracleGrowLight.onHover();
end

function MiracleGrowLight.harvestEnd()
    GameData.Player.Cultivation.CurrentPlot=realPlot
end

local function setMode(button)
    if MiracleGrowLight.Settings.mode[button] == 1 then
        LabelSetTextColor(windowName.."Plant"..button.."Time",100,100,255);--Liniments
    elseif MiracleGrowLight.Settings.mode[button] == 2 then
        LabelSetTextColor(windowName.."Plant"..button.."Time",255,180,100);--Off
    elseif MiracleGrowLight.Settings.mode[button] == 3 then
        LabelSetTextColor(windowName.."Plant"..button.."Time",100,225,100);--First Avaible Slot
    else
        MiracleGrowLight.Settings.mode[button] = 0
        LabelSetTextColor(windowName.."Plant"..button.."Time",225,225,225);--Automatic
    end
    TextLogAddEntry("Chat", SystemData.ChatLogFilters.CRAFTING, towstring("Pot "..button.." set to mode "..modeNames[MiracleGrowLight.Settings.mode[button] + 1]))
end
function MiracleGrowLight.switchMode()
    local mouseWin = SystemData.MouseOverWindow.name
    local but = mouseWin:match("^MiracleGrowLightPlant([0-9]).*")
    but = tonumber(but)
    MiracleGrowLight.Settings.mode[but] = MiracleGrowLight.Settings.mode[but] + 1
    setMode(but)
end

-- Kept because the XML may still call this on right-click.
-- Right-click no longer changes the background.
function MiracleGrowLight.switchBackground()
    return
end

function MiracleGrowLight.ToggleBackground()
    MiracleGrowLight.Settings.background = not MiracleGrowLight.Settings.background
    WindowSetShowing(windowName.."Background", MiracleGrowLight.Settings.background)

    local state = "off"
    if MiracleGrowLight.Settings.background then
        state = "on"
    end

    TextLogAddEntry("Chat", 0, towstring("MiracleGrowLight background "..state))
end

function MiracleGrowLight.SlashCommand(args)
    args = string.lower(args or "")
    args = string.gsub(args, "^%s+", "")
    args = string.gsub(args, "%s+$", "")

    if args == "background" then
        MiracleGrowLight.ToggleBackground()
    else
        TextLogAddEntry("Chat", 0, L"MiracleGrowLight: /mgl background")
    end
end


function MiracleGrowLight.InstallCraftingGuard()
    if MiracleGrowLight._OriginalAddCraftingItem ~= nil then
        return
    end

    MiracleGrowLight._OriginalAddCraftingItem = AddCraftingItem

    AddCraftingItem = function(craftingType, plotNum, backpackSlot, backpackType)
        -- Only interfere with cultivation calls.
        if craftingType == 3 and plotNum ~= nil and plotNum >= 1 and plotNum <= 4 then
            local mode = MiracleGrowLight.Settings.mode[plotNum] or 0

            -- Do not allow RoR or any cultivation UI path to plant immediately
            -- after this plot's Harvest button was clicked.
            if harvestPlantDelay[plotNum] > 0 then
                return
            end

            -- OFF: block every cultivation item insertion for this plot.
            if mode == 2 then
                return
            end

            -- LINIMENTS: restrict seeds and spores, but allow the current
            -- stage's supply from the actual bag being used.
            if mode == 1 then
                if backpackType ~= EA_Window_Backpack.TYPE_CRAFTING
                    and backpackType ~= EA_Window_Backpack.TYPE_INVENTORY then
                    return
                end
                local items = EA_Window_Backpack.GetItemsFromBackpack(backpackType)
                local itemData = items and items[backpackSlot]
                if itemData == nil then
                    return
                end
                if itemData.cultivationType == GameData.CultivationTypes.SEED
                    or itemData.cultivationType == GameData.CultivationTypes.SPORE then
                    if (itemData.rarity or 0) < 4 then
                        return
                    end
                else
                    local cul = GetCultivationInfo(plotNum)
                    local stage = cul and growthStages[cul.StageNum]
                    if not stage or stage.kind ~= itemData.cultivationType or not supplySlotEmpty(cul, stage) then
                        return
                    end
                end
            end
        end

        return MiracleGrowLight._OriginalAddCraftingItem(
            craftingType,
            plotNum,
            backpackSlot,
            backpackType
        )
    end
end

function MiracleGrowLight.Initialize()
    MiracleGrowLight.InstallCraftingGuard()
    CreateWindow(windowName.."Anchor", true)
    CreateWindow(windowName, true)
    LayoutEditor.RegisterWindow( windowName.."Anchor", towstring(windowName.." Anchor"),L"Planting interface Anchor", false, false, true, nil )
    RegisterEventHandler(SystemData.Events.LOADING_END, "MiracleGrowLight.onZone")
    if MiracleGrowLight.Settings == nil then
        MiracleGrowLight.Settings = {}
    end
    if MiracleGrowLight.Settings.mode == nil then
        MiracleGrowLight.Settings.mode = {0, 0, 0, 0}
    end
    if MiracleGrowLight.Settings.background == nil then
        MiracleGrowLight.Settings.background = false
    end
    WindowSetShowing(windowName.."Background", MiracleGrowLight.Settings.background)

    if LibSlash ~= nil and type(LibSlash.RegisterSlashCmd) == "function" then
        if LibSlash.IsSlashCmdRegistered == nil or not LibSlash.IsSlashCmdRegistered("mgl") then
            LibSlash.RegisterSlashCmd("mgl", function(args) MiracleGrowLight.SlashCommand(args) end)
        end
    end

    for i=1,4 do
        WindowSetGameActionData(windowName.."Plant"..i.."Harvest",GameData.PlayerActions.PERFORM_CRAFTING,GameData.TradeSkills.CULTIVATION,L"")
        DynamicImageSetTextureSlice(windowName.."Plant"..i.."ButtonFrame","IconFrame-1");
        DynamicImageSetTextureSlice(windowName.."Plant"..i.."HarvestFrame","IconFrame-1");
        setMode(i)
    end
    MiracleGrowLight.onZone()
end
