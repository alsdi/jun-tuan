--[[
    Legiones (placeId 16170480672) ESP + Aimbot
    适配本游戏：无 Humanoid、无 Roblox Teams，使用 EntityController / MatchState。
    UI：WindUI（Neumorph Dark），RightShift 打开/关闭窗口。
    透视：方框 + Highlight 高亮 + 血条 + 名字/距离/连线；可切换是否显示友方。
    自瞄：枪械仅在开镜/瞄准(ADS)时触发；近战未开镜按近战 FOV + 索敌距离锁定并使用独立平滑度；
          近战开镜(ADS)改用枪械自瞄逻辑（枪械 FOV 与平滑度）；支持头部/身体、忽略友方、墙后识别、
          切换目标、按子弹速度与重力预测移动目标位置；选敌模式可切换：
          “自动锁定最近敌人”开启 = 按离自己最近选敌并自动切换；
          关闭 = 按离屏幕准心最近选敌，锁定后不因其他目标更近而自动切换，目标进掩体/失效后才重选。
          镜头会保持角色在视野内并让角色朝向瞄准方向。
    额外功能：静默瞄准（重定向 Shot 方向，相机不跟随）、无限子弹、高跳、无冷却闪避。
    配置自动保存到 legiones_esp_aimbot_config.json，下次启动脚本自动沿用。
]]

local old = (getgenv and getgenv().LegionesHelper) or nil
if old and old.destroy then pcall(old.destroy) end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

local function safeRequire(module)
    if not module then return nil end
    local ok, result = pcall(require, module)
    if ok then return result end
    return nil
end

local EntityController = safeRequire(ReplicatedStorage:FindFirstChild("Client")
    and ReplicatedStorage.Client:FindFirstChild("Controllers")
    and ReplicatedStorage.Client.Controllers:FindFirstChild("EntityController"))
local MatchState = safeRequire(ReplicatedStorage:FindFirstChild("Client")
    and ReplicatedStorage.Client:FindFirstChild("State")
    and ReplicatedStorage.Client.State:FindFirstChild("MatchState"))
local WeaponCatalog = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Data")
    and ReplicatedStorage.Shared.Data:FindFirstChild("WeaponCatalog"))
local NetworkClient = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Network")
    and ReplicatedStorage.Shared.Network:FindFirstChild("Client"))
local WeaponController = safeRequire(ReplicatedStorage:FindFirstChild("Client")
    and ReplicatedStorage.Client:FindFirstChild("Controllers")
    and ReplicatedStorage.Client.Controllers:FindFirstChild("WeaponController"))
local MovementController = safeRequire(ReplicatedStorage:FindFirstChild("Client")
    and ReplicatedStorage.Client:FindFirstChild("Controllers")
    and ReplicatedStorage.Client.Controllers:FindFirstChild("MovementController"))
local CharacterMovementConstants = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Constants")
    and ReplicatedStorage.Shared.Constants:FindFirstChild("CharacterMovementConstants"))

if not EntityController or not Drawing then
    warn("[LegionesHelper] 缺少 EntityController 或 Drawing 支持，脚本未启动")
    return
end
if not MatchState then
    warn("[LegionesHelper] MatchState 不可用，队伍过滤将停用")
end

local CONFIG_FILE = "legiones_esp_aimbot_config.json"

local DEFAULT_CONFIG = {
    ESP = true,
    AIM = false,
    SHOW_ALLIES = false,   -- 透视是否显示友方
    SHOW_BOX = true,       -- 透视是否显示方框
    SHOW_HIGHLIGHT = true, -- 透视是否显示 Highlight 高亮
    SHOW_NAME_DISTANCE = true, -- 透视是否显示顶栏名称与距离
    SHOW_HP = true,
    SHOW_LINE = true,
    AIM_IGNORE_ALLY = true,
    AUTO_LOCK_NEAREST = true, -- true=按离自己最近选敌并自动切换；false=锁定离准心最近目标，不因其他目标更近而自动切换
    AIM_PART = "Head",     -- Head / Body
    FOV = 220,             -- 枪械及近战开镜的屏幕像素半径
    AIM_SMOOTH = 0.45,     -- 枪械/近战开镜平滑度：0.05 最快 ~ 1 最平滑（越大越慢）
    WALL_RECOGNITION = true, -- 墙后识别：无视墙体遮挡锁定墙后目标
    AIM_ADS_ONLY = true,   -- 枪械仅在开镜/瞄准(ADS)时自瞄；近战未开镜不受限
    MELEE_SMOOTH = 0.45,   -- 近战未开镜平滑度：0.05 最快 ~ 1 最平滑（越大越慢）
    MELEE_FOV = 300,       -- 近战未开镜的屏幕像素半径
    MELEE_RANGE = 300,     -- 近战未开镜索敌最大距离（studs）
    PREDICT_AIM = true,    -- 预测瞄准：枪械/近战开镜时按子弹速度/重力计算提前量
    LOCK_STRENGTH = 0.5,   -- 锁定强度：1 完全锁定；越低越容易被手动转视角带偏，停手后自动拉回；0 不自动修正
    SILENT_AIM = false,    -- 静默瞄准：重定向 Shot 包的 Direction/AimPoint，不改相机
    INFINITE_AMMO = false, -- 无限子弹：本地绕过武器弹药检查
    HIGH_JUMP = false,     -- 高跳
    JUMP_POWER_MULT = 2.0, -- 高跳力度倍数
    NO_DASH_COOLDOWN = false, -- 无冷却闪避
}

local Config = {}
for key, value in pairs(DEFAULT_CONFIG) do
    Config[key] = value
end

local function loadSavedConfig()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return false end
    local fileOk, exists = pcall(isfile, CONFIG_FILE)
    if not fileOk or not exists then return false end
    local readOk, raw = pcall(readfile, CONFIG_FILE)
    if not readOk or type(raw) ~= "string" or #raw == 0 then return false end
    local decodeOk, data = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not decodeOk or type(data) ~= "table" then return false end

    local boolKeys = {
        "ESP", "AIM", "SHOW_ALLIES", "SHOW_HP", "SHOW_LINE",
        "SHOW_BOX", "SHOW_HIGHLIGHT", "SHOW_NAME_DISTANCE",
        "AIM_IGNORE_ALLY", "AUTO_LOCK_NEAREST", "WALL_RECOGNITION", "AIM_ADS_ONLY", "PREDICT_AIM",
        "SILENT_AIM", "INFINITE_AMMO", "HIGH_JUMP", "NO_DASH_COOLDOWN",
    }
    for _, key in ipairs(boolKeys) do
        if type(data[key]) == "boolean" then
            Config[key] = data[key]
        end
    end
    if data.AIM_PART == "Head" or data.AIM_PART == "Body" then
        Config.AIM_PART = data.AIM_PART
    end

    local function applyNumber(key, minValue, maxValue, integer)
        local n = tonumber(data[key])
        if n == nil or n ~= n then return end
        if integer then n = math.floor(n + 0.5) end
        Config[key] = math.clamp(n, minValue, maxValue)
    end
    applyNumber("FOV", 40, 800, false)
    applyNumber("AIM_SMOOTH", 0.05, 1, false)
    applyNumber("MELEE_SMOOTH", 0.05, 1, false)
    applyNumber("MELEE_FOV", 40, 1600, true)
    applyNumber("MELEE_RANGE", 1, 500, true)
    applyNumber("LOCK_STRENGTH", 0, 1, false)
    applyNumber("JUMP_POWER_MULT", 1, 8, false)
    return true
end

loadSavedConfig()

local saveQueued = false
local function saveConfig()
    if type(writefile) ~= "function" then return false end
    local ok, err = pcall(function()
        writefile(CONFIG_FILE, HttpService:JSONEncode(Config))
    end)
    if not ok then
        warn("[LegionesHelper] 保存配置失败: " .. tostring(err))
    end
    return ok
end

local function scheduleSave()
    if saveQueued then return end
    saveQueued = true
    task.delay(0.2, function()
        saveQueued = false
        saveConfig()
    end)
end

local function configSignature()
    return table.concat({
        tostring(Config.ESP), tostring(Config.AIM), tostring(Config.SHOW_ALLIES),
        tostring(Config.SHOW_BOX), tostring(Config.SHOW_HIGHLIGHT), tostring(Config.SHOW_NAME_DISTANCE),
        tostring(Config.SHOW_HP), tostring(Config.SHOW_LINE), tostring(Config.AIM_IGNORE_ALLY),
        tostring(Config.AUTO_LOCK_NEAREST), tostring(Config.AIM_PART), tostring(Config.FOV), tostring(Config.AIM_SMOOTH),
        tostring(Config.WALL_RECOGNITION), tostring(Config.AIM_ADS_ONLY),
        tostring(Config.MELEE_SMOOTH), tostring(Config.MELEE_FOV),
        tostring(Config.MELEE_RANGE), tostring(Config.PREDICT_AIM),
        tostring(Config.LOCK_STRENGTH),
        tostring(Config.SILENT_AIM), tostring(Config.INFINITE_AMMO),
        tostring(Config.HIGH_JUMP), tostring(Config.JUMP_POWER_MULT),
        tostring(Config.NO_DASH_COOLDOWN),
    }, "|")
end

local lastConfigSignature = configSignature()

--------------------------------------------------------------------------------
-- 实体/属性/队伍工具
--------------------------------------------------------------------------------
local function getProp(entity, key)
    if not entity or not entity.Properties then return nil end
    local ok, value = pcall(function()
        return entity.Properties:Get(key)
    end)
    if ok then return value end
    return nil
end

local function getState(entity, key)
    if not entity or not entity.States then return false end
    local ok, value = pcall(function()
        return entity.States:Has(key)
    end)
    return ok and value == true
end

local function isAlive(entity)
    local hp = getProp(entity, "Health")
    if type(hp) ~= "number" or hp <= 0 then return false end
    return not (getState(entity, "Dead") or getState(entity, "Executed"))
end

local function isTargetable(entity)
    if not isAlive(entity) then return false end
    if getState(entity, "Downed") or getState(entity, "Ragdoll") or getState(entity, "BeingExecuted") then
        return false
    end
    return true
end

local function getLocalEntity()
    local ok, entity = pcall(EntityController.GetLocalEntity)
    if ok then return entity end
    return nil
end

local function getAllEntities()
    local ok, list = pcall(EntityController.GetAll)
    if ok and type(list) == "table" then return list end
    return {}
end

local function teamOf(userId)
    if not MatchState or type(userId) ~= "number" then return nil end
    local ok, team = pcall(MatchState.GetTeam, userId)
    if ok then return team end
    return nil
end

local function userIdOf(entity)
    local uid = getProp(entity, "EntityUserId")
    if type(uid) == "number" then return uid end
    return nil
end

local function targetPartOf(entity)
    local character = entity and entity.Character
    if character then
        local head = character:FindFirstChild("Head")
        if head and head:IsA("BasePart") then return head end
        local torso = character:FindFirstChild("UpperTorso")
        if torso and torso:IsA("BasePart") then return torso end
    end
    local root = entity and entity.RootPart
    if root and root:IsA("BasePart") then return root end
    return nil
end

local function aimPartOf(entity)
    local character = entity and entity.Character
    if not character then return nil end
    if Config.AIM_PART == "Body" then
        local torso = character:FindFirstChild("UpperTorso")
            or character:FindFirstChild("Torso")
            or character:FindFirstChild("LowerTorso")
        if torso and torso:IsA("BasePart") then return torso end
    else
        local head = character:FindFirstChild("Head")
        if head and head:IsA("BasePart") then return head end
        local torso = character:FindFirstChild("UpperTorso")
        if torso and torso:IsA("BasePart") then return torso end
    end
    local root = entity.RootPart
    if root and root:IsA("BasePart") then return root end
    return nil
end

local function getWeaponInfo(entity)
    local weaponId = getProp(entity, "CurrentWeapon")
    local definition = nil
    if WeaponCatalog and type(weaponId) == "string" then
        local ok, result = pcall(WeaponCatalog.Get, weaponId)
        if ok and type(result) == "table" then definition = result end
    end

    local components = definition and definition.Components
    local isMelee = definition ~= nil and (
        (type(components) == "table" and components.Melee ~= nil)
        or definition.MeleeIdentity ~= nil
    )
    local ranged = definition and definition.Ranged
    local projectileSpeed = nil
    local projectileGravity = 0
    if type(ranged) == "table" then
        if type(ranged.ProjectileSpeed) == "number" and ranged.ProjectileSpeed > 0 then
            projectileSpeed = ranged.ProjectileSpeed
        end
        if type(ranged.ProjectileGravity) == "number" then
            projectileGravity = ranged.ProjectileGravity
        end
    end

    return {
        id = weaponId,
        definition = definition,
        isMelee = isMelee,
        equipped = getProp(entity, "WeaponEquipped") ~= false,
        aimed = getProp(entity, "WeaponAim") == true,
        projectileSpeed = projectileSpeed,
        projectileGravity = projectileGravity,
    }
end

local function getAimReady(entity)
    if not entity or not isAlive(entity) then return false, nil end
    local info = getWeaponInfo(entity)
    if not info.equipped then return false, info end
    if info.isMelee then return true, info end
    if Config.AIM_ADS_ONLY and not info.aimed then return false, info end
    return true, info
end

local function getMeleeFreeAim(aimReady, info)
    return aimReady == true and info ~= nil and info.isMelee == true and info.aimed ~= true
end

local function getAimFov(meleeMode)
    return meleeMode and Config.MELEE_FOV or Config.FOV
end

-- 平滑度数值越大，镜头越慢、越平滑；按帧率无关的指数平滑计算。
-- 时间常数上限约 0.10 秒，保证最高档也不会拖沓，避免转准星要等太久。
local function smoothingAlpha(dt, amount)
    local strength = math.clamp(tonumber(amount) or 0.45, 0.05, 1)
    local tau = 0.004 + strength * 0.10
    return 1 - math.exp(-math.clamp(dt, 0, 0.1) / tau)
end

local lastBaseLook = nil
local manualInfluence = 0
local lastLockWeight = 1

-- 方向与 yaw/pitch 互转，用于把玩家的手动转动叠加到当前瞄准方向上。
local function lookToAngles(look)
    local v = look.Unit
    return math.atan2(-v.X, -v.Z), math.asin(math.clamp(v.Y, -1, 1))
end

local function anglesToLook(yaw, pitch)
    local cp = math.cos(pitch)
    return Vector3.new(-math.sin(yaw) * cp, math.sin(pitch), -math.cos(yaw) * cp)
end

local function wrapAngle(a)
    return (a + math.pi) % (math.pi * 2) - math.pi
end

-- 计算游戏底层相机相对上一帧的转动，供手动视角输入使用。
-- 不再把相机与底层绝对方向做逐帧混合，避免锁定强度较低时来回拉扯。
local function updateBaseLookDelta(dt, gameLook)
    local frameDt = math.clamp(dt, 0.001, 0.1)
    if not gameLook then
        lastBaseLook = nil
        return 0, 0
    end
    local yaw, pitch = lookToAngles(gameLook)
    if not lastBaseLook then
        lastBaseLook = gameLook
        manualInfluence = manualInfluence * math.exp(-frameDt / 0.10)
        return 0, 0
    end
    local lastYaw, lastPitch = lookToAngles(lastBaseLook)
    local dYaw = wrapAngle(yaw - lastYaw)
    local dPitch = pitch - lastPitch
    local dot = math.clamp(lastBaseLook:Dot(gameLook), -1, 1)
    local turnRate = math.deg(math.acos(dot)) / frameDt
    local raw = math.clamp((turnRate - 6) / 120, 0, 1)
    manualInfluence = math.max(raw, manualInfluence * math.exp(-frameDt / 0.10))
    lastBaseLook = gameLook
    return dYaw, dPitch
end

local function applyLookDelta(look, dYaw, dPitch, scale)
    if not look or not scale or scale <= 0 then return look end
    if (dYaw or 0) == 0 and (dPitch or 0) == 0 then return look end
    local yaw, pitch = lookToAngles(look)
    yaw = wrapAngle(yaw + (dYaw or 0) * scale)
    pitch = math.clamp(pitch + (dPitch or 0) * scale, -1.45, 1.45)
    return anglesToLook(yaw, pitch)
end

local function setAimFacing(localEntity, lookDir)
    local loco = localEntity and localEntity.Locomotion
    if not loco or type(loco.SetFacingDirection) ~= "function" or not lookDir then return end
    local flat = Vector3.new(lookDir.X, 0, lookDir.Z)
    if flat.Magnitude > 0.001 then
        pcall(loco.SetFacingDirection, loco, flat.Unit, true)
    end
end

-- 让第三人称相机绕着角色旋转，保持角色在原本的屏幕位置，避免机器人转动相机后
-- 角色被甩出画面。第一人称或没有角色部件时只更新相机朝向。
local function applyAimCamera(camera, localEntity, lookDir, orbit)
    if not lookDir then return end
    local current = camera.CFrame
    if not orbit then
        camera.CFrame = CFrame.lookAt(current.Position, current.Position + lookDir)
        return
    end
    local head = localEntity and (localEntity.Head or localEntity.RootPart)
    if not head or not head.Parent then
        camera.CFrame = CFrame.lookAt(current.Position, current.Position + lookDir)
        return
    end
    local pivot = head.Position
    local focus = camera.Focus and camera.Focus.Position
    if focus and (focus - head.Position).Magnitude <= 6 then
        pivot = focus
    end
    local ok, newCF = pcall(function()
        local lookCF = CFrame.lookAt(pivot, pivot + current.LookVector)
        local aimCF = CFrame.lookAt(pivot, pivot + lookDir)
        local rel = lookCF:PointToObjectSpace(current.Position)
        if rel.Magnitude < 0.5 then
            return CFrame.lookAt(current.Position, current.Position + lookDir)
        end
        local newPos = aimCF:PointToWorldSpace(rel)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { localEntity.Character }
        params.RespectCanCollide = true
        local hit = workspace:Raycast(pivot, newPos - pivot, params)
        if hit then
            local delta = newPos - pivot
            if delta.Magnitude > 0.001 then
                local safeDist = math.max(0.5, (hit.Position - pivot).Magnitude - 0.25)
                newPos = pivot + delta.Unit * safeDist
            end
        end
        return CFrame.lookAt(newPos, newPos + lookDir)
    end)
    if ok then camera.CFrame = newCF end
end

local function nameOf(entity, uid)
    local player = uid and Players:GetPlayerByUserId(uid)
    if player then return player.DisplayName end
    local character = entity and entity.Character
    return character and character.Name or "?"
end

--------------------------------------------------------------------------------
-- ESP（Drawing + Highlight）
--------------------------------------------------------------------------------
local Drawings = {}
local Highlights = {}

local function buildDrawing()
    local d = {}

    local box = Drawing.new("Square")
    box.Filled = false
    box.Thickness = 1.5
    box.Visible = false
    d.box = box

    local hpBg = Drawing.new("Square")
    hpBg.Filled = true
    hpBg.Color = Color3.fromRGB(20, 20, 24)
    hpBg.Transparency = 0.25
    hpBg.Visible = false
    d.hpBg = hpBg

    local hpFill = Drawing.new("Square")
    hpFill.Filled = true
    hpFill.Color = Color3.fromRGB(80, 240, 120)
    hpFill.Transparency = 0
    hpFill.Visible = false
    d.hpFill = hpFill

    local text = Drawing.new("Text")
    text.Center = true
    text.Outline = true
    text.OutlineColor = Color3.fromRGB(0, 0, 0)
    text.Size = 13
    text.Font = Enum.Font.GothamBold.Value
    text.Visible = false
    d.text = text

    local line = Drawing.new("Line")
    line.Thickness = 1
    line.Transparency = 0.35
    line.Visible = false
    d.line = line

    d.lastSeen = os.clock()
    return d
end

local function ensureDrawing(entity)
    local d = Drawings[entity]
    if not d then
        d = buildDrawing()
        Drawings[entity] = d
    end
    return d
end

local function hideDrawing(d)
    d.box.Visible = false
    d.hpBg.Visible = false
    d.hpFill.Visible = false
    d.text.Visible = false
    d.line.Visible = false
end

local function destroyDrawing(entity)
    local d = Drawings[entity]
    if not d then return end
    for _, object in pairs(d) do
        if typeof(object) ~= "number" then
            pcall(function() object:Destroy() end)
        end
    end
    Drawings[entity] = nil
end

local function destroyHighlight(entity)
    local hl = Highlights[entity]
    if hl then
        pcall(function() hl:Destroy() end)
        Highlights[entity] = nil
    end
end

local function ensureHighlight(entity)
    local character = entity and entity.Character
    if not character then return nil end
    local hl = Highlights[entity]
    if hl and (hl.Parent == nil or hl.Adornee ~= character) then
        pcall(function() hl:Destroy() end)
        hl = nil
        Highlights[entity] = nil
    end
    if not hl then
        hl = Instance.new("Highlight")
        hl.Name = "LegionesHelperHighlight"
        hl.FillTransparency = 0.70
        hl.OutlineTransparency = 0
        hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        hl.Adornee = character
        hl.Parent = character
        Highlights[entity] = hl
    end
    hl.Enabled = true
    return hl
end

local function updateESP()
    local camera = workspace.CurrentCamera
    if not camera then return end

    local viewport = camera.ViewportSize
    local screenCenter = Vector2.new(viewport.X * 0.5, viewport.Y * 0.5)
    local localEntity = getLocalEntity()
    local localTeam = teamOf(LocalPlayer.UserId)
    local now = os.clock()
    local seen = {}

    for _, entity in pairs(getAllEntities()) do
        if entity ~= localEntity and entity.Character and entity.RootPart
            and entity.Character.Parent and entity.RootPart.Parent and isAlive(entity) then
            local uid = userIdOf(entity)
            local team = teamOf(uid)
            local isAlly = localTeam ~= nil and team ~= nil and team == localTeam

            if not isAlly or Config.SHOW_ALLIES then
                local head = targetPartOf(entity)
                local root = entity.RootPart
                if head and root then
                    local topPos = head.Position + Vector3.new(0, 0.55, 0)
                    local bottomPos = root.Position - Vector3.new(0, 3.1, 0)
                    local topPx = camera:WorldToViewportPoint(topPos)
                    local bottomPx = camera:WorldToViewportPoint(bottomPos)
                    local headPx = camera:WorldToViewportPoint(head.Position)

                    if topPx.Z > 0 and bottomPx.Z > 0 and headPx.Z > 0 then
                        local topY = math.min(topPx.Y, bottomPx.Y)
                        local bottomY = math.max(topPx.Y, bottomPx.Y)
                        local boxHeight = math.max(bottomY - topY, 8)
                        local boxWidth = math.max(boxHeight * 0.55, 5)
                        local centerX = (topPx.X + bottomPx.X) * 0.5
                        local left = centerX - boxWidth * 0.5

                        local color
                        if localTeam ~= nil and team ~= nil then
                            color = isAlly and Color3.fromRGB(80, 255, 130) or Color3.fromRGB(255, 70, 70)
                        else
                            color = Color3.fromRGB(255, 200, 60)
                        end

                        local d = ensureDrawing(entity)

                        d.box.Visible = Config.SHOW_BOX
                        d.box.Color = color
                        d.box.Position = Vector2.new(left, topY)
                        d.box.Size = Vector2.new(boxWidth, boxHeight)
                        d.box.Thickness = 1.5

                        if Config.SHOW_HIGHLIGHT then
                            local hl = ensureHighlight(entity)
                            if hl then
                                hl.FillColor = color
                                hl.OutlineColor = color
                                hl.FillTransparency = 0.72
                                hl.OutlineTransparency = 0
                                hl.Enabled = true
                            end
                        else
                            local hl = Highlights[entity]
                            if hl then hl.Enabled = false end
                        end

                        local hp = getProp(entity, "Health") or 0
                        local maxHp = getProp(entity, "MaxHealth") or 0
                        local hpFrac = 0
                        if type(maxHp) == "number" and maxHp > 0 and type(hp) == "number" then
                            hpFrac = math.clamp(hp / maxHp, 0, 1)
                        end
                        if Config.SHOW_HP and hpFrac > 0 then
                            local barX = left + boxWidth + 3
                            local barW = 3
                            d.hpBg.Visible = true
                            d.hpBg.Position = Vector2.new(barX, topY)
                            d.hpBg.Size = Vector2.new(barW, boxHeight)

                            d.hpFill.Visible = true
                            d.hpFill.Color = hpFrac > 0.35 and Color3.fromRGB(70, 240, 110)
                                or Color3.fromRGB(255, 90, 70)
                            d.hpFill.Position = Vector2.new(barX, bottomY - boxHeight * hpFrac)
                            d.hpFill.Size = Vector2.new(barW, boxHeight * hpFrac)
                        else
                            d.hpBg.Visible = false
                            d.hpFill.Visible = false
                        end

                        local distance = math.floor((head.Position - camera.CFrame.Position).Magnitude + 0.5)
                        local label = string.format("%s  %d%s", nameOf(entity, uid), distance,
                            team and ("  [" .. tostring(team) .. "]") or "")
                        d.text.Visible = Config.SHOW_NAME_DISTANCE
                        d.text.Text = label
                        d.text.Color = color
                        d.text.Position = Vector2.new(centerX, topY - 15)
                        d.text.Size = 13

                        if Config.SHOW_LINE then
                            d.line.Visible = true
                            d.line.Color = color
                            d.line.From = Vector2.new(screenCenter.X, viewport.Y)
                            d.line.To = Vector2.new(centerX, bottomY)
                        else
                            d.line.Visible = false
                        end

                        d.lastSeen = now
                        seen[entity] = true
                    end
                end
            end
        end
    end

    for entity, d in pairs(Drawings) do
        if not seen[entity] then
            hideDrawing(d)
            local hl = Highlights[entity]
            if hl then hl.Enabled = false end
            if now - (d.lastSeen or 0) > 10 then
                destroyDrawing(entity)
                destroyHighlight(entity)
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Aimbot
--------------------------------------------------------------------------------
local fovCircle = Drawing.new("Circle")
fovCircle.Thickness = 1.5
fovCircle.NumSides = 64
fovCircle.Filled = false
fovCircle.Color = Color3.fromRGB(0, 255, 210)
fovCircle.Transparency = 0.55
fovCircle.Visible = false

local activeTarget = nil
local activeTargetEntry = nil
local activeTargetSince = 0
local activeTargetLastSeen = 0
local manualTarget = nil
local nextTargetRequested = false
local lastAutoLockNearest = nil
local TARGET_SWITCH_MIN_LEAD = 4       -- 新目标至少近 4 studs 才自动切换
local TARGET_SWITCH_REL_LEAD = 0.10    -- 且至少近 10%
local TARGET_SWITCH_HOLD = 0.45        -- 锁定后至少保持 0.45 秒
local TARGET_LOST_GRACE = 0.45         -- 目标短暂消失在候选里时继续跟 0.45 秒
local lastESPUpdate = 0
-- 我们的瞄准方向。不能每帧从 camera.CFrame.LookVector 继续，
-- 因为游戏相机每一帧都会先把方向重置回它自己的视角。
local aimLook = nil

-- 墙后识别关闭时，用射线检测目标是否被墙体遮挡；开启时直接无视墙体。
local function hasLineOfSight(camera, localEntity, targetEntity, targetPart)
    if not targetPart or not targetPart.Parent then return false end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local filter = {}
    if localEntity and localEntity.Character then
        table.insert(filter, localEntity.Character)
    end
    if targetEntity and targetEntity.Character then
        table.insert(filter, targetEntity.Character)
    end
    params.FilterDescendantsInstances = filter
    params.RespectCanCollide = true

    local origin = camera.CFrame.Position
    local hit = workspace:Raycast(origin, targetPart.Position - origin, params)
    return hit == nil
end

local function getTargetVelocity(entity, part)
    local root = entity and entity.RootPart
    local source = nil
    if root and root:IsA("BasePart") then
        source = root
    elseif part and part:IsA("BasePart") then
        source = part
    end
    if not source then return Vector3.zero end

    local ok, velocity = pcall(function()
        return source.AssemblyLinearVelocity
    end)
    if ok and typeof(velocity) == "Vector3" then return velocity end
    return Vector3.zero
end

-- 按子弹飞行时间做提前量；同时用 Ranged.ProjectileGravity 补偿子弹下坠。
-- 游戏内公式：pos(t) = origin + dir * speed * t + Y * (gravity * t^2 * 0.5)
local function predictAimPosition(camera, entity, part, projectileSpeed, projectileGravity)
    if not part or not part.Parent then return nil end
    local position = part.Position
    if not Config.PREDICT_AIM or type(projectileSpeed) ~= "number" or projectileSpeed <= 0 then
        return position
    end

    local origin = camera.CFrame.Position
    local velocity = getTargetVelocity(entity, part)
    local gravity = type(projectileGravity) == "number" and projectileGravity or 0
    local distance = (position - origin).Magnitude
    local travel = math.clamp(distance / projectileSpeed, 0, 3)

    for _ = 1, 4 do
        local future = position + velocity * travel
            + Vector3.new(0, gravity * travel * travel * 0.5, 0)
        local nextTravel = (future - origin).Magnitude / projectileSpeed
        if math.abs(nextTravel - travel) < 0.0005 then
            travel = math.clamp(nextTravel, 0, 3)
            break
        end
        travel = math.clamp(nextTravel, 0, 3)
    end

    return position + velocity * travel
        + Vector3.new(0, gravity * travel * travel * 0.5, 0)
end

local function buildAimCandidates(camera, center, localEntity, localTeam, meleeMode)
    local candidates = {}
    local origin = camera.CFrame.Position
    local look = camera.CFrame.LookVector
    local viewport = camera.ViewportSize
    local fovLimit = getAimFov(meleeMode)
    local localRangeOrigin = (localEntity and localEntity.RootPart
        and localEntity.RootPart.Parent and localEntity.RootPart.Position) or origin

    for _, entity in pairs(getAllEntities()) do
        if entity ~= localEntity and entity.Character and entity.Character.Parent
            and entity.RootPart and entity.RootPart.Parent and isTargetable(entity) then
            local teamOk = true
            if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
                local entityTeam = teamOf(userIdOf(entity))
                if entityTeam ~= nil and entityTeam == localTeam then
                    teamOk = false
                end
            end
            if teamOk then
                local part = aimPartOf(entity)
                if part then
                    local wallOk = true
                    if not Config.WALL_RECOGNITION then
                        local ok, visible = pcall(hasLineOfSight, camera, localEntity, entity, part)
                        wallOk = ok and visible == true
                    end
                    if wallOk then
                        local position = part.Position
                        local targetRoot = entity.RootPart
                        local targetPos = (targetRoot and targetRoot.Parent and targetRoot.Position) or position
                        local selfDistance = (targetPos - localRangeOrigin).Magnitude
                        local rangeOk = (not meleeMode) or selfDistance <= Config.MELEE_RANGE
                        local toTarget = position - origin
                        if rangeOk and toTarget:Dot(look) > 0 then
                            local px = camera:WorldToViewportPoint(position)
                            if px.Z > 0 then
                                local offset = Vector2.new(px.X, px.Y) - center
                                local dist = offset.Magnitude
                                local insideViewport = px.X >= 0 and px.X <= viewport.X
                                    and px.Y >= 0 and px.Y <= viewport.Y
                                if (not meleeMode and dist <= fovLimit)
                                    or (meleeMode and insideViewport and dist <= fovLimit) then
                                    table.insert(candidates, {
                                        entity = entity,
                                        part = part,
                                        position = position,
                                        dist = dist,
                                        selfDistance = selfDistance,
                                    })
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local sortByCrosshair = Config.AUTO_LOCK_NEAREST ~= true
    table.sort(candidates, function(a, b)
        if sortByCrosshair then
            if a.dist == b.dist then
                return a.selfDistance < b.selfDistance
            end
            return a.dist < b.dist
        end
        if a.selfDistance == b.selfDistance then
            return a.dist < b.dist
        end
        return a.selfDistance < b.selfDistance
    end)
    return candidates
end

-- 当前目标短暂掉出候选列表时，用缓存 part 继续跟随一小段时间，
-- 避免单目标丢一帧候选就回弹或重新锁定。
local function makeFallbackTargetEntry(camera, localEntity, localTeam, entity, meleeMode, previous)
    if not entity or not entity.Character or not entity.Character.Parent then return nil end
    if not isTargetable(entity) then return nil end
    if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
        local entityTeam = teamOf(userIdOf(entity))
        if entityTeam ~= nil and entityTeam == localTeam then return nil end
    end
    local part = aimPartOf(entity) or (previous and previous.part)
    if not part or not part.Parent then return nil end
    local root = entity.RootPart
    local localRoot = localEntity and localEntity.RootPart
    local localPos = (localRoot and localRoot.Parent and localRoot.Position)
        or camera.CFrame.Position
    local targetPos = (root and root.Parent and root.Position) or part.Position
    local selfDistance = (targetPos - localPos).Magnitude
    if meleeMode and selfDistance > Config.MELEE_RANGE then return nil end
    local toTarget = part.Position - camera.CFrame.Position
    if toTarget.Magnitude <= 0.001 or toTarget:Dot(camera.CFrame.LookVector) <= 0 then
        return nil
    end
    return {
        entity = entity,
        part = part,
        position = part.Position,
        dist = previous and previous.dist or 0,
        selfDistance = selfDistance,
    }
end

--------------------------------------------------------------------------------
-- 额外功能：静默瞄准 / 无限子弹 / 高跳 / 无冷却闪避
--------------------------------------------------------------------------------
local BASE_PLAYER_JUMP_POWER = 45
local BASE_GROUND_JUMP_POWER = 40
local featureRuntime = {
    silentAimHook = false,
    silentAimHookMode = nil,
    infiniteAmmoHook = false,
    infiniteAmmoHookMode = nil,
    dashCooldownHook = false,
    silentRedirects = 0,
    lastShot = nil,
}
local originalWeaponCommandFire = nil
local originalAmmoGetter = nil
local originalAmmoGetterClone = nil
local originalGetDashCooldown = nil
local dashCooldownTable = nil
local featureErrorWarned = false

local function isShotAction(action)
    return action == 1 or action == "Shot" or action == "1"
end

local function getSilentAimTarget()
    local camera = workspace.CurrentCamera
    if not camera then return nil end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then return nil end
    local localTeam = teamOf(LocalPlayer.UserId)
    local entry = nil
    if activeTarget and isTargetable(activeTarget) then
        local part = aimPartOf(activeTarget)
        if part and part.Parent then
            entry = { entity = activeTarget, part = part, position = part.Position }
        end
    end
    if not entry then
        local center = Vector2.new(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
        local candidates = buildAimCandidates(camera, center, localEntity, localTeam, false)
        entry = candidates[1]
    end
    if not entry then return nil end
    if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
        local entityTeam = teamOf(userIdOf(entry.entity))
        if entityTeam ~= nil and entityTeam == localTeam then return nil end
    end
    return entry
end

local function handleOutgoingWeaponCommand(payload)
    if type(payload) ~= "table" then return end
    if not isShotAction(payload.Action) then return end

    local last = {
        at = os.clock(),
        action = payload.Action,
        sequence = payload.Sequence,
        requestSequence = payload.RequestSequence,
        shotOrdinal = payload.ShotOrdinal,
        redirected = false,
    }
    featureRuntime.lastShot = last
    if not Config.SILENT_AIM then return end

    local ok, err = pcall(function()
        local camera = workspace.CurrentCamera
        if not camera then return end
        local localEntity = getLocalEntity()
        local target = getSilentAimTarget()
        if not target then return end
        local info = localEntity and getWeaponInfo(localEntity)
        local speed = info and info.projectileSpeed or nil
        local gravity = info and info.projectileGravity or 0
        local origin = (typeof(payload.Origin) == "Vector3" and payload.Origin) or camera.CFrame.Position
        local aimPosition = predictAimPosition(camera, target.entity, target.part, speed, gravity)
            or target.part.Position
        local delta = aimPosition - origin
        if delta.Magnitude < 0.001 then return end
        payload.Direction = delta.Unit
        payload.AimPoint = aimPosition
        last.redirected = true
        last.targetUserId = userIdOf(target.entity)
        last.targetName = nameOf(target.entity, userIdOf(target.entity))
        featureRuntime.silentRedirects = featureRuntime.silentRedirects + 1
    end)
    if not ok and not featureErrorWarned then
        featureErrorWarned = true
        warn("[LegionesHelper] silent aim hook error: " .. tostring(err))
    end
end

local function installFeatureRuntime()
    if NetworkClient and type(NetworkClient.WeaponCommand) == "table" then
        local event = NetworkClient.WeaponCommand
        local original = event.Fire
        if type(original) == "function" then
            originalWeaponCommandFire = original
            local function hookedFire(payload, ...)
                local ok, err = pcall(handleOutgoingWeaponCommand, payload)
                if not ok and not featureErrorWarned then
                    featureErrorWarned = true
                    warn("[LegionesHelper] silent aim wrapper error: " .. tostring(err))
                end
                return original(payload, ...)
            end
            local ok = pcall(function()
                event.Fire = hookedFire
            end)
            featureRuntime.silentAimHook = ok and event.Fire == hookedFire
            if featureRuntime.silentAimHook then
                featureRuntime.silentAimHookMode = "table"
            end
        end
    end

    if WeaponController and type(WeaponController.Trigger) == "function" then
        local ok, up = pcall(getupvalues, WeaponController.Trigger)
        if ok and type(up) == "table" and type(up[6]) == "function" then
            local testOk, value = pcall(up[6])
            if testOk and type(value) == "number" then
                originalAmmoGetter = up[6]
                local hooked = false
                -- v_u_180 被 WeaponController 内多个闭包各自引用；只替换 Trigger 的
                -- upvalue 只能绕过 Trigger 自身的弹药检查，射击/自动装填路径仍会用
                -- 原始弹药值。优先对函数本身做 hookfunction，让所有引用同时生效。
                if type(hookfunction) == "function" and type(clonefunction) == "function" then
                    local cloneOk, clone = pcall(clonefunction, originalAmmoGetter)
                    if cloneOk and type(clone) == "function" then
                        originalAmmoGetterClone = clone
                        local function ammoGetter(...)
                            local current = clone(...)
                            if Config.INFINITE_AMMO then
                                return math.max(tonumber(current) or 0, 9999)
                            end
                            return current
                        end
                        local hookOk = pcall(hookfunction, originalAmmoGetter, ammoGetter)
                        if hookOk then
                            featureRuntime.infiniteAmmoHook = true
                            featureRuntime.infiniteAmmoHookMode = "global"
                            hooked = true
                        end
                    end
                end
                if not hooked then
                    local function ammoGetter()
                        local current = originalAmmoGetter()
                        if Config.INFINITE_AMMO then
                            return math.max(tonumber(current) or 0, 9999)
                        end
                        return current
                    end
                    local setOk = pcall(setupvalue, WeaponController.Trigger, 6, ammoGetter)
                    if setOk then
                        featureRuntime.infiniteAmmoHook = true
                        featureRuntime.infiniteAmmoHookMode = "upvalue"
                    end
                end
            end
        end
    end

    if MovementController then
        local ok, up = pcall(getupvalues, MovementController.Begin)
        if ok and type(up) == "table" then
            for _, value in ipairs(up) do
                if type(value) == "table"
                    and type(rawget(value, "Dash")) == "number"
                    and type(rawget(value, "Slide")) == "number" then
                    dashCooldownTable = value
                    break
                end
            end
        end
        if type(MovementController.GetDashCooldown) == "function" then
            originalGetDashCooldown = MovementController.GetDashCooldown
            local function getDashCooldown(entity)
                local kind, readyAt, duration = originalGetDashCooldown(entity)
                if Config.NO_DASH_COOLDOWN then
                    readyAt = 0
                end
                return kind, readyAt, duration
            end
            local ok2 = pcall(function()
                MovementController.GetDashCooldown = getDashCooldown
            end)
            featureRuntime.dashCooldownHook = ok2 and MovementController.GetDashCooldown == getDashCooldown
        end
    end
end

local function updateFeatureRuntime()
    if CharacterMovementConstants then
        local multiplier = 1
        if Config.HIGH_JUMP then
            multiplier = math.clamp(tonumber(Config.JUMP_POWER_MULT) or 2, 1, 8)
        end
        local playerPower = BASE_PLAYER_JUMP_POWER * multiplier
        local groundPower = BASE_GROUND_JUMP_POWER * multiplier
        if CharacterMovementConstants.PlayerJumpPower ~= playerPower then
            pcall(function()
                CharacterMovementConstants.PlayerJumpPower = playerPower
            end)
        end
        if CharacterMovementConstants.GroundJumpPower ~= groundPower then
            pcall(function()
                CharacterMovementConstants.GroundJumpPower = groundPower
            end)
        end
    end

    if dashCooldownTable and Config.NO_DASH_COOLDOWN then
        pcall(function()
            dashCooldownTable.Dash = 0
        end)
    end
end

local function cleanupFeatureRuntime()
    if featureRuntime.silentAimHook and NetworkClient and NetworkClient.WeaponCommand then
        pcall(function()
            NetworkClient.WeaponCommand.Fire = originalWeaponCommandFire
        end)
        featureRuntime.silentAimHook = false
    end
    if featureRuntime.infiniteAmmoHook then
        if featureRuntime.infiniteAmmoHookMode == "global" and originalAmmoGetter and originalAmmoGetterClone and type(hookfunction) == "function" then
            pcall(hookfunction, originalAmmoGetter, originalAmmoGetterClone)
        elseif WeaponController and originalAmmoGetter then
            pcall(setupvalue, WeaponController.Trigger, 6, originalAmmoGetter)
        end
        featureRuntime.infiniteAmmoHook = false
        featureRuntime.infiniteAmmoHookMode = nil
    end
    if featureRuntime.dashCooldownHook and MovementController and originalGetDashCooldown then
        pcall(function()
            MovementController.GetDashCooldown = originalGetDashCooldown
        end)
        featureRuntime.dashCooldownHook = false
    end
    if CharacterMovementConstants then
        pcall(function()
            CharacterMovementConstants.PlayerJumpPower = BASE_PLAYER_JUMP_POWER
            CharacterMovementConstants.GroundJumpPower = BASE_GROUND_JUMP_POWER
        end)
    end
end

installFeatureRuntime()

local function getFeatureDebug()
    return {
        silentAimEnabled = Config.SILENT_AIM == true,
        silentAimHook = featureRuntime.silentAimHook,
        infiniteAmmoEnabled = Config.INFINITE_AMMO == true,
        infiniteAmmoHook = featureRuntime.infiniteAmmoHook,
        infiniteAmmoHookMode = featureRuntime.infiniteAmmoHookMode,
        highJumpEnabled = Config.HIGH_JUMP == true,
        jumpPowerMult = Config.JUMP_POWER_MULT,
        noDashCooldownEnabled = Config.NO_DASH_COOLDOWN == true,
        dashCooldownHook = featureRuntime.dashCooldownHook,
        dashCooldownTable = dashCooldownTable ~= nil,
        silentRedirects = featureRuntime.silentRedirects,
        lastShot = featureRuntime.lastShot,
        currentDashReadyAt = dashCooldownTable and dashCooldownTable.Dash or nil,
        playerJumpPower = CharacterMovementConstants and CharacterMovementConstants.PlayerJumpPower or nil,
    }
end

local function render(dt)
    local signature = configSignature()
    if signature ~= lastConfigSignature then
        lastConfigSignature = signature
        scheduleSave()
    end
    local camera = workspace.CurrentCamera
    if not camera then return end
    Camera = camera
    
    -- 游戏相机在 Camera.Value+1 已经写入本帧视角；读取它相对上一帧的转角，
    -- 按 (1 - 锁定强度) 把手动转视角叠加到自动瞄准方向上。相机不再和
    -- 底层视角做绝对方向混合，避免低锁定强度时来回拉扯、候选忽隐忽现。
    local baseCFrame = camera.CFrame
    local gameLook = baseCFrame.LookVector
    local manualDYaw, manualDPitch = updateBaseLookDelta(dt, gameLook)
    local lockStrength = math.clamp(tonumber(Config.LOCK_STRENGTH) or 0.5, 0, 1)
    local manualScale = 1 - lockStrength
    lastLockWeight = lockStrength

    local localEntity = getLocalEntity()
    local localAlive = localEntity ~= nil and isAlive(localEntity)
    local notFeatureOk, featureErr = pcall(updateFeatureRuntime)
    if not notFeatureOk and not featureErrorWarned then
        featureErrorWarned = true
        warn("[LegionesHelper] feature runtime error: " .. tostring(featureErr))
    end
    local viewport = camera.ViewportSize
    local center = Vector2.new(viewport.X * 0.5, viewport.Y * 0.5)

    local aimReady = false
    local weaponInfo = nil
    if Config.AIM and localAlive then
        aimReady, weaponInfo = getAimReady(localEntity)
    end
    local meleeMode = getMeleeFreeAim(aimReady, weaponInfo)

    local autoLockNearest = Config.AUTO_LOCK_NEAREST == true
    if lastAutoLockNearest ~= nil and lastAutoLockNearest ~= autoLockNearest then
        activeTarget = nil
        activeTargetEntry = nil
        activeTargetSince = 0
        activeTargetLastSeen = 0
        manualTarget = nil
        nextTargetRequested = false
        aimLook = nil
    end
    lastAutoLockNearest = autoLockNearest

    fovCircle.Visible = aimReady
    if fovCircle.Visible then
        fovCircle.Position = center
        fovCircle.Radius = getAimFov(meleeMode)
    end

    if aimReady then
        if lockStrength <= 0 then
            aimLook = nil
        elseif aimLook then
            aimLook = applyLookDelta(aimLook, manualDYaw, manualDPitch, manualScale)
        end

        -- 用完整的瞄准方向做候选投影；不再混入手动视角，避免候选时隐时现。
        local previewApplied = false
        if aimLook then
            applyAimCamera(camera, localEntity, aimLook, meleeMode)
            previewApplied = true
        end
        local localTeam = teamOf(LocalPlayer.UserId)
        local candidates = buildAimCandidates(camera, center, localEntity, localTeam, meleeMode)
        local n = #candidates

        local targetEntry = nil
        local targetIndex = nil
        local now = os.clock()

        if n > 0 or activeTarget then
            local nearest = candidates[1]
            local activeEntry = nil
            local activeIndex = nil
            if activeTarget then
                for i, candidate in ipairs(candidates) do
                    if candidate.entity == activeTarget then
                        activeEntry = candidate
                        activeIndex = i
                        activeTargetLastSeen = now
                        activeTargetEntry = candidate
                        break
                    end
                end
                if not activeEntry then
                    -- 仅“自动锁定最近敌人”模式使用短暂丢锁宽限；
                    -- 准心锁定模式下目标进入掩体/消失就立刻重选准心最近目标。
                    if autoLockNearest and activeTargetEntry and now - activeTargetLastSeen <= TARGET_LOST_GRACE then
                        activeEntry = makeFallbackTargetEntry(
                            camera, localEntity, localTeam, activeTarget, meleeMode, activeTargetEntry
                        )
                        if activeEntry then activeTargetEntry = activeEntry end
                    end
                    if not activeEntry then
                        activeTarget = nil
                        activeTargetEntry = nil
                        activeTargetSince = 0
                        activeTargetLastSeen = 0
                    end
                end
            end
            if manualTarget and manualTarget ~= activeTarget then
                manualTarget = nil
            end

            if activeEntry then
                targetEntry = activeEntry
                targetIndex = activeIndex
                -- 自动锁定最近敌人开启时，至少保持 TARGET_SWITCH_HOLD 秒，且新目标必须
                -- 明显更近（至少 4 studs 且近 10%）才切换。
                if autoLockNearest and not manualTarget and nearest and nearest.entity ~= activeTarget then
                    local activeDist = activeEntry.selfDistance
                    local nearestDist = nearest.selfDistance
                    local lead = math.max(TARGET_SWITCH_MIN_LEAD, activeDist * TARGET_SWITCH_REL_LEAD)
                    if activeIndex ~= nil
                        and now - activeTargetSince >= TARGET_SWITCH_HOLD
                        and activeDist - nearestDist >= lead then
                        targetEntry = nearest
                        targetIndex = 1
                        activeTarget = nearest.entity
                        activeTargetEntry = nearest
                        activeTargetSince = now
                        activeTargetLastSeen = now
                        manualTarget = nil
                    end
                end
            elseif nearest then
                -- 没有活动目标时两种模式都会重新选敌：
                -- 开启模式候选按离自己最近排序；关闭模式候选按离准心最近排序。
                targetEntry = nearest
                targetIndex = 1
                activeTarget = nearest.entity
                activeTargetEntry = nearest
                activeTargetSince = now
                activeTargetLastSeen = now
                manualTarget = nil
            end

            if nextTargetRequested then
                if n > 0 then
                    local startIndex = targetIndex or 0
                    targetIndex = (startIndex % n) + 1
                    targetEntry = candidates[targetIndex]
                    manualTarget = targetEntry.entity
                    activeTarget = targetEntry.entity
                    activeTargetEntry = targetEntry
                    activeTargetSince = now
                    activeTargetLastSeen = now
                end
                nextTargetRequested = false
            end

            if targetEntry then
                activeTarget = targetEntry.entity
                activeTargetEntry = targetEntry
                local part = targetEntry.part
                local position = (part and part.Parent) and part.Position or targetEntry.position
                if not meleeMode and weaponInfo and weaponInfo.projectileSpeed and Config.PREDICT_AIM then
                    local okPredicted, predicted = pcall(
                        predictAimPosition, camera, targetEntry.entity, part,
                        weaponInfo.projectileSpeed, weaponInfo.projectileGravity
                    )
                    if okPredicted and typeof(predicted) == "Vector3" then
                        position = predicted
                    end
                end
                local current = camera.CFrame
                local targetDirection = position - current.Position
                if targetDirection.Magnitude > 0.001 then
                    local desiredLook = targetDirection.Unit
                    local currentLook = aimLook or gameLook
                    local smooth = meleeMode and Config.MELEE_SMOOTH or Config.AIM_SMOOTH
                    local alpha = smoothingAlpha(dt, smooth) * lockStrength
                    if alpha > 0 then
                        local newLook = currentLook:Lerp(desiredLook, alpha)
                        if newLook.Magnitude > 0.001 then
                            aimLook = newLook.Unit
                            applyAimCamera(camera, localEntity, aimLook, meleeMode)
                            setAimFacing(localEntity, aimLook)
                        end
                    elseif aimLook then
                        applyAimCamera(camera, localEntity, aimLook, meleeMode)
                        setAimFacing(localEntity, aimLook)
                    end
                end
            else
                if previewApplied then
                    camera.CFrame = baseCFrame
                end
                activeTarget = nil
                activeTargetEntry = nil
                activeTargetSince = 0
                activeTargetLastSeen = 0
                manualTarget = nil
                nextTargetRequested = false
                aimLook = nil
            end
        else
            if previewApplied then
                camera.CFrame = baseCFrame
            end
            activeTarget = nil
            activeTargetEntry = nil
            activeTargetSince = 0
            activeTargetLastSeen = 0
            manualTarget = nil
            nextTargetRequested = false
            aimLook = nil
        end
    else
        activeTarget = nil
        activeTargetEntry = nil
        activeTargetSince = 0
        activeTargetLastSeen = 0
        manualTarget = nil
        nextTargetRequested = false
        aimLook = nil
    end

    if Config.ESP then
        if os.clock() - lastESPUpdate >= 0.033 then
            lastESPUpdate = os.clock()
            updateESP()
        end
    else
        for _, d in pairs(Drawings) do
            hideDrawing(d)
        end
        for _, hl in pairs(Highlights) do
            hl.Enabled = false
        end
    end
end

--------------------------------------------------------------------------------
-- WindUI（使用 WindUI + Neumorph Dark 主题）
--------------------------------------------------------------------------------
local SOURCES = {
    "https://raw.githubusercontent.com/Footagesus/WindUI/refs/heads/main/dist/main.lua",
    "https://cdn.jsdelivr.net/gh/Footagesus/WindUI@main/dist/main.lua",
    "https://raw.gitmirror.com/Footagesus/WindUI/main/dist/main.lua",
    "https://ghproxy.net/https://raw.githubusercontent.com/Footagesus/WindUI/refs/heads/main/dist/main.lua",
}

local WindUI = nil
do
    local compile = loadstring or load
    local loadError = nil
    for _, url in ipairs(SOURCES) do
        local ok, result = pcall(function()
            assert(type(compile) == "function", "当前执行器禁用了 loadstring")
            local source = game:HttpGet(url)
            assert(type(source) == "string" and #source > 10000, "返回内容异常")
            local chunk = compile(source)
            assert(chunk, "loadstring 编译失败")
            return chunk()
        end)
        if ok and type(result) == "table" and type(result.CreateWindow) == "function" then
            WindUI = result
            break
        end
        loadError = result
    end
    if not WindUI then
        warn("[LegionesHelper] WindUI 加载失败：" .. tostring(loadError))
        return
    end
end

local NEUMORPH_DARK = {
    Name = "Neumorph Dark",
    Accent = Color3.fromHex("#323945"),
    Dialog = Color3.fromHex("#2a303a"),
    Outline = Color3.fromHex("#3a4250"),
    Text = Color3.fromHex("#eef2f9"),
    Placeholder = Color3.fromHex("#7d8799"),
    Background = Color3.fromHex("#15181d"),
    Button = Color3.fromHex("#7d88ff"),
    Icon = Color3.fromHex("#98a3b5"),
    Toggle = Color3.fromHex("#3ecf9a"),
    Slider = Color3.fromHex("#7d88ff"),
    Checkbox = Color3.fromHex("#7d88ff"),
    Primary = Color3.fromHex("#7d88ff"),
    PanelBackground = Color3.fromHex("#1c2027"),
    PanelBackgroundTransparency = 0,
    LabelBackground = Color3.fromHex("#15181d"),
    LabelBackgroundTransparency = 0,
    ElementBackground = Color3.fromHex("#242931"),
    ElementBackgroundTransparency = 0,
    TabBackground = Color3.fromHex("#242931"),
    TabBackgroundHover = Color3.fromHex("#2a303a"),
    TabBackgroundHoverTransparency = 0,
    TabBackgroundActive = Color3.fromHex("#323945"),
    TabBackgroundActiveTransparency = 0,
    ShadowDark = Color3.fromHex("#000000"),
    ShadowLight = Color3.fromHex("#3a4250"),
    ShadowTransparency = 0.65,
    Elevation = 7,
    Inset = 4,
}

pcall(function() WindUI:AddTheme(NEUMORPH_DARK) end)
local themeSet = pcall(function() WindUI:SetTheme("Neumorph Dark") end)
local THEME_NAME = themeSet and "Neumorph Dark" or "Dark"

local Window = nil
do
    local ok, result = pcall(function()
        return WindUI:CreateWindow({
            Title = "Legiones 辅助",
            Author = "qwe13079040781",
            Icon = "wind",
            Theme = THEME_NAME,
            Size = UDim2.fromOffset(640, 560),
            MinSize = Vector2.new(500, 440),
            MaxSize = Vector2.new(1100, 850),
            Radius = 26,
            ElementsRadius = 16,
            SideBarWidth = 190,
            ToggleKey = "RightShift",
            Resizable = true,
            HideSearchBar = true,
            Folder = "LegionesHelper",
            User = { Enabled = false },
        })
    end)
    if ok and result then
        Window = result
    else
        warn("[LegionesHelper] WindUI 窗口创建失败：" .. tostring(result))
        return
    end
end

local function notify(title, content, icon, duration)
    pcall(function()
        WindUI:Notify({
            Title = title,
            Content = content,
            Icon = icon or "info",
            Duration = duration or 4,
        })
    end)
end

local function safeBuild(label, fn)
    local ok, err = pcall(fn)
    if not ok then
        warn("[LegionesHelper] UI 构建失败 [" .. label .. "]：" .. tostring(err))
    end
end

local destroyed = false
local destroy

-- 透视页
local EspTab = Window:Tab({ Title = "透视", Icon = "eye" })
safeBuild("透视", function()
    local section = EspTab:Section({
        Title = "透视设置",
        Desc = "方框 / 高亮 / 名称距离可分别开关",
        Icon = "eye",
        Opened = true,
    })
    section:Toggle({
        Title = "启用透视",
        Desc = "总开关",
        Icon = "eye",
        Value = Config.ESP,
        Callback = function(v)
            Config.ESP = v == true
        end,
    })
    section:Toggle({
        Title = "显示友方",
        Desc = "关闭时只显示敌方；开启后友方也用绿色绘制",
        Icon = "shield",
        Value = Config.SHOW_ALLIES,
        Callback = function(v)
            Config.SHOW_ALLIES = v == true
        end,
    })
    section:Toggle({
        Title = "显示方框",
        Desc = "在目标周围绘制方框轮廓",
        Icon = "square",
        Value = Config.SHOW_BOX,
        Callback = function(v)
            Config.SHOW_BOX = v == true
        end,
    })
    section:Toggle({
        Title = "显示高亮",
        Desc = "开启或关闭目标全身 Highlight 高亮",
        Icon = "eye",
        Value = Config.SHOW_HIGHLIGHT,
        Callback = function(v)
            Config.SHOW_HIGHLIGHT = v == true
        end,
    })
    section:Toggle({
        Title = "显示名称和距离",
        Desc = "在目标上方显示名称、距离与队伍",
        Icon = "info",
        Value = Config.SHOW_NAME_DISTANCE,
        Callback = function(v)
            Config.SHOW_NAME_DISTANCE = v == true
        end,
    })
    section:Toggle({
        Title = "显示血条",
        Desc = "在方框右侧显示血量",
        Icon = "sliders",
        Value = Config.SHOW_HP,
        Callback = function(v)
            Config.SHOW_HP = v == true
        end,
    })
    section:Toggle({
        Title = "显示连线",
        Desc = "从屏幕底部连向目标",
        Icon = "wind",
        Value = Config.SHOW_LINE,
        Callback = function(v)
            Config.SHOW_LINE = v == true
        end,
    })
end)

-- 自瞄页
local AimTab = Window:Tab({ Title = "自瞄", Icon = "crosshair" })
safeBuild("自瞄", function()
    local section = AimTab:Section({
        Title = "自瞄设置",
        Desc = "开镜限制 / 自动锁定最近敌人 / 预测瞄准 / 平滑度 / 近战 FOV / 锁定部位 / 切换目标",
        Icon = "crosshair",
        Opened = true,
    })
    section:Toggle({
        Title = "启用自瞄",
        Desc = "只转动相机锁定目标，射击仍由你控制",
        Icon = "crosshair",
        Value = Config.AIM,
        Callback = function(v)
            Config.AIM = v == true
        end,
    })
    section:Toggle({
        Title = "自动锁定最近敌人",
        Desc = "开启：按离自己最近自动选敌，并在明显更近时切换；关闭：按屏幕准心最近选敌并保持锁定，不因其他目标更近而自动切换，目标进掩体/失效后才重选（墙后识别开启时仍可锁墙后）",
        Icon = "target",
        Value = Config.AUTO_LOCK_NEAREST,
        Callback = function(v)
            Config.AUTO_LOCK_NEAREST = v == true
        end,
    })
    section:Toggle({
        Title = "仅开镜时自瞄",
        Desc = "枪械需开镜/瞄准；近战未开镜不受此限制，近战开镜使用枪械逻辑",
        Icon = "crosshair",
        Value = Config.AIM_ADS_ONLY,
        Callback = function(v)
            Config.AIM_ADS_ONLY = v == true
        end,
    })
    section:Toggle({
        Title = "预测瞄准",
        Desc = "按子弹速度与重力计算移动目标提前量；枪械与近战开镜时生效",
        Icon = "target",
        Value = Config.PREDICT_AIM,
        Callback = function(v)
            Config.PREDICT_AIM = v == true
        end,
    })
    section:Toggle({
        Title = "墙后识别",
        Desc = "开启后无视墙体遮挡，锁定墙后的目标",
        Icon = "eye",
        Value = Config.WALL_RECOGNITION,
        Callback = function(v)
            Config.WALL_RECOGNITION = v == true
        end,
    })
    section:Slider({
        Title = "瞄准平滑（枪械 / 近战开镜）",
        Desc = "数值越大越平滑（镜头转得越慢）；0.05 最快，1 最平滑",
        IsTooltip = true,
        Value = { Min = 0.05, Max = 1, Default = Config.AIM_SMOOTH },
        Step = 0.01,
        Callback = function(v)
            Config.AIM_SMOOTH = math.clamp(tonumber(v) or 0.45, 0.05, 1)
        end,
    })
    section:Slider({
        Title = "近战平滑（未开镜）",
        Desc = "近战未开镜时使用；数值越大越平滑（镜头转得越慢）",
        IsTooltip = true,
        Value = { Min = 0.05, Max = 1, Default = Config.MELEE_SMOOTH },
        Step = 0.01,
        Callback = function(v)
            Config.MELEE_SMOOTH = math.clamp(tonumber(v) or 0.45, 0.05, 1)
        end,
    })
    section:Slider({
        Title = "锁定强度",
        Desc = "1 完全锁定；越低越容易被手动转视角带偏，停手后自动拉回；0 不自动修正",
        IsTooltip = true,
        Value = { Min = 0, Max = 1, Default = Config.LOCK_STRENGTH },
        Step = 0.05,
        Callback = function(v)
            Config.LOCK_STRENGTH = math.clamp(tonumber(v) or 0.5, 0, 1)
        end,
    })
    section:Slider({
        Title = "近战索敌距离",
        Desc = "近战未开镜时只锁定此距离（studs）内的目标，同时受近战 FOV 限制",
        IsTooltip = true,
        Value = { Min = 1, Max = 500, Default = Config.MELEE_RANGE },
        Step = 1,
        Callback = function(v)
            local n = tonumber(v) or 300
            Config.MELEE_RANGE = math.clamp(math.floor(n + 0.5), 1, 500)
        end,
    })
    section:Slider({
        Title = "枪械 FOV（含近战开镜）",
        Desc = "枪械及近战开镜时，目标需在此屏幕中心像素半径内",
        IsTooltip = true,
        Value = { Min = 40, Max = 800, Default = Config.FOV },
        Step = 10,
        Callback = function(v)
            Config.FOV = math.clamp(tonumber(v) or 220, 40, 800)
        end,
    })
    section:Slider({
        Title = "近战 FOV（未开镜）",
        Desc = "近战未开镜时的屏幕中心像素半径；同时受近战索敌距离限制",
        IsTooltip = true,
        Value = { Min = 40, Max = 1600, Default = Config.MELEE_FOV },
        Step = 10,
        Callback = function(v)
            Config.MELEE_FOV = math.clamp(tonumber(v) or 300, 40, 1600)
        end,
    })
    section:Dropdown({
        Title = "锁定部位",
        Desc = "选择锁头或锁身体",
        Icon = "crosshair",
        Values = { "头部", "身体" },
        Value = (Config.AIM_PART == "Body") and 2 or 1,
        Callback = function(v)
            local choice = v
            if type(choice) == "table" then
                choice = choice.Title or choice.Value or choice[1]
            end
            if type(choice) == "number" then
                Config.AIM_PART = (choice == 2) and "Body" or "Head"
            else
                local text = tostring(choice)
                Config.AIM_PART = text:find("身体", 1, true) and "Body" or "Head"
            end
        end,
    })
    section:Toggle({
        Title = "忽略友方",
        Desc = "自瞄不锁定队友",
        Icon = "shield",
        Value = Config.AIM_IGNORE_ALLY,
        Callback = function(v)
            Config.AIM_IGNORE_ALLY = v == true
        end,
    })
    section:Button({
        Title = "切换下一个目标",
        Desc = "在当前候选列表中循环选择（近战未开镜受索敌距离与近战 FOV 限制）",
        Icon = "target",
        Callback = function()
            if not Config.AIM then
                notify("自瞄未开启", "请先打开“启用自瞄”。", "crosshair", 3)
                return
            end
            local entity = getLocalEntity()
            local info = entity and getWeaponInfo(entity)
            if not entity or not isAlive(entity) then
                notify("未存活", "当前无法选择目标。", "crosshair", 3)
                return
            end
            if not info or not info.equipped then
                notify("未装备武器", "请先装备武器。", "crosshair", 3)
                return
            end
            if not info.isMelee and Config.AIM_ADS_ONLY and not info.aimed then
                notify("未开镜", "远程武器需要开镜/瞄准后才能切换目标。", "crosshair", 3)
                return
            end
            nextTargetRequested = true
            local meleeFree = info.isMelee and not info.aimed
            notify(
                "切换目标",
                meleeFree and "已请求切换到下一个目标（近战未开镜：受索敌距离与近战 FOV 限制）。"
                    or "已请求切换到下一个目标。",
                "target",
                2
            )
        end,
    })
end)

-- 功能页
local FeatureTab = Window:Tab({ Title = "功能", Icon = "zap" })
safeBuild("功能", function()
    local section = FeatureTab:Section({
        Title = "额外功能",
        Desc = "静默瞄准 / 无限子弹 / 高跳 / 无冷却闪避",
        Icon = "zap",
        Opened = true,
    })
    section:Toggle({
        Title = "静默瞄准",
        Desc = "只重定向 Shot 包的方向与 AimPoint，锁定当前目标或视野内最近目标；不转动相机",
        Icon = "target",
        Value = Config.SILENT_AIM,
        Callback = function(v)
            Config.SILENT_AIM = v == true
        end,
    })
    section:Toggle({
        Title = "无限子弹",
        Desc = "本地绕过武器弹药检查，持续射击不再因弹药不足中断",
        Icon = "sliders",
        Value = Config.INFINITE_AMMO,
        Callback = function(v)
            Config.INFINITE_AMMO = v == true
        end,
    })
    section:Toggle({
        Title = "高跳",
        Desc = "临时放大角色跳跃力度常量，关闭后恢复原始值",
        Icon = "wind",
        Value = Config.HIGH_JUMP,
        Callback = function(v)
            Config.HIGH_JUMP = v == true
        end,
    })
    section:Slider({
        Title = "高跳力度倍数",
        Desc = "高跳开启时生效；1 为原始，默认 2",
        IsTooltip = true,
        Value = { Min = 1, Max = 8, Default = Config.JUMP_POWER_MULT },
        Step = 0.1,
        Callback = function(v)
            Config.JUMP_POWER_MULT = math.clamp(tonumber(v) or 2, 1, 8)
        end,
    })
    section:Toggle({
        Title = "无冷却闪避",
        Desc = "让 Dash 冷却始终视为就绪，允许连续闪避",
        Icon = "refresh-cw",
        Value = Config.NO_DASH_COOLDOWN,
        Callback = function(v)
            Config.NO_DASH_COOLDOWN = v == true
        end,
    })
    section:Paragraph({
        Title = "说明",
        Desc = "功能效果可能受服务器校验影响；静默瞄准优先使用当前自瞄目标，没有目标时选择视野内准心最近目标。",
    })
end)

-- 关于/卸载页
local InfoTab = Window:Tab({ Title = "关于", Icon = "info" })
safeBuild("关于", function()
    InfoTab:Paragraph({
        Title = "Legiones 辅助",
        Desc = "透视：方框、Highlight 高亮、血条、名称/距离、连线；方框/高亮/名称距离/友方可分别开关。"
            .. "自瞄：枪械需开镜；近战未开镜按近战 FOV 与索敌距离锁定并使用独立平滑度；近战开镜改用枪械自瞄逻辑（枪械 FOV/平滑度）；"
            .. "平滑度数值越大越平滑、镜头越慢；锁定强度可调（1 完全锁定，越低越容易被手动转视角带偏，停手后自动拉回，0 不自动修正）；"
            .. "选敌可切换：“自动锁定最近敌人”开启时按离自己最近选敌并滞回切换；关闭时按屏幕准心最近选敌并保持，不因其他目标更近而自动切换，目标进掩体或失效后才重新按准心选敌（墙后识别开启时仍可锁墙后）；"
            .. "另支持头部或身体、忽略友方、墙后识别、按子弹速度与重力预测瞄准、切换下一个目标；开启自动锁定最近敌人时目标锁定带保持时间与丢锁宽限，避免多目标时来回切换或单目标瞬时丢失导致镜头弹跳；"
            .. "镜头会带动角色朝向目标并保持角色在视野内。设置自动保存到 " .. CONFIG_FILE .. "，下次启动自动沿用。"
            .. "额外功能：静默瞄准（只重定向 Shot 方向与 AimPoint，不转相机）、无限子弹（本地弹药检查绕过）、高跳（可调跳跃力度倍数）、无冷却闪避（Dash 冷却视为就绪）。"
            .. "按 RightShift 打开或关闭本窗口。",
    })
    local section = InfoTab:Section({
        Title = "脚本",
        Desc = "保存、卸载与说明",
        Icon = "sliders",
        Opened = true,
    })
    section:Button({
        Title = "立即保存设置",
        Desc = "写入 " .. CONFIG_FILE,
        Icon = "save",
        Callback = function()
            if saveConfig() then
                WindUI:Notify({ Title = "设置已保存", Content = CONFIG_FILE, Icon = "check", Duration = 3 })
            else
                WindUI:Notify({ Title = "保存失败", Content = "无法写入配置文件", Icon = "alert-triangle", Duration = 4 })
            end
        end,
    })
    section:Button({
        Title = "卸载脚本",
        Desc = "移除透视、自瞄和窗口",
        Icon = "refresh-cw",
        Callback = function()
            if destroy then destroy() end
        end,
    })
end)

--------------------------------------------------------------------------------
-- 运行与卸载
--------------------------------------------------------------------------------
destroy = function()
    if destroyed then return end
    destroyed = true
    saveConfig()
    pcall(cleanupFeatureRuntime)
    pcall(function()
        RunService:UnbindFromRenderStep("LegionesHelperRender")
    end)
    for entity, _ in pairs(Drawings) do
        destroyDrawing(entity)
    end
    for entity, _ in pairs(Highlights) do
        destroyHighlight(entity)
    end
    if fovCircle then
        pcall(function() fovCircle:Destroy() end)
        fovCircle = nil
    end
    if Window then
        pcall(function() Window:Destroy() end)
        Window = nil
    end
    pcall(function()
        for _, gui in ipairs({ WindUI.ScreenGui, WindUI.NotificationGui, WindUI.DropdownGui, WindUI.TooltipGui }) do
            if gui then gui:Destroy() end
        end
    end)
    if getgenv then
        getgenv().LegionesHelper = nil
    end
end

local guiParent = LocalPlayer:FindFirstChild("PlayerGui")
if guiParent then
    for _, child in ipairs(guiParent:GetChildren()) do
        if child.Name == "LegionesHelper" then
            pcall(function() child:Destroy() end)
        end
    end
end

RunService:BindToRenderStep("LegionesHelperRender", Enum.RenderPriority.Camera.Value + 50, function(dt)
    local ok, err = pcall(render, dt)
    if not ok then
        warn("[LegionesHelper] render error: " .. tostring(err))
    end
end)

if getgenv then
    getgenv().LegionesHelper = {
        destroy = destroy,
        config = Config,
        configFile = CONFIG_FILE,
        saveConfig = saveConfig,
        window = Window,
        windUI = WindUI,
        getAimDebug = function()
            local lockState = {
                lockStrength = Config.LOCK_STRENGTH,
                lockWeight = lastLockWeight,
                manualInfluence = manualInfluence,
                aimLook = aimLook,
                autoLockNearest = Config.AUTO_LOCK_NEAREST == true,
            }
            local featureDebug = getFeatureDebug()
            local camera = workspace.CurrentCamera
            if not camera then
                local out = { ready = false }
                for k, v in pairs(lockState) do out[k] = v end
                out.feature = featureDebug
                return out
            end
            local localEntity = getLocalEntity()
            local ready, info = getAimReady(localEntity)
            if not ready then
                local out = { ready = false }
                for k, v in pairs(lockState) do out[k] = v end
                out.feature = featureDebug
                return out
            end
            local meleeMode = getMeleeFreeAim(ready, info)
            local center = Vector2.new(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
            local candidates = buildAimCandidates(
                camera, center, localEntity, teamOf(LocalPlayer.UserId), meleeMode
            )
            local top = {}
            for i, c in ipairs(candidates) do
                if i > 5 then break end
                top[i] = {
                    userId = userIdOf(c.entity),
                    selfDistance = c.selfDistance,
                    screenDistance = c.dist,
                }
            end
            local activeId = nil
            if activeTarget then activeId = userIdOf(activeTarget) end
            return {
                ready = true,
                meleeMode = meleeMode,
                fullScreen = meleeMode,
                fovLimit = getAimFov(meleeMode),
                smooth = meleeMode and Config.MELEE_SMOOTH or Config.AIM_SMOOTH,
                isMelee = info ~= nil and info.isMelee == true,
                aimed = info ~= nil and info.aimed == true,
                candidates = top,
                count = #candidates,
                active = activeId,
                aimEnabled = Config.AIM,
                wallRecognition = Config.WALL_RECOGNITION,
                lockStrength = Config.LOCK_STRENGTH,
                lockWeight = lastLockWeight,
                manualInfluence = manualInfluence,
                aimLook = aimLook,
                autoLockNearest = Config.AUTO_LOCK_NEAREST == true,
                silentAim = Config.SILENT_AIM == true,
                infiniteAmmo = Config.INFINITE_AMMO == true,
                highJump = Config.HIGH_JUMP == true,
                noDashCooldown = Config.NO_DASH_COOLDOWN == true,
                feature = featureDebug,
            }
        end,
        getActiveTarget = function() return activeTarget end,
        requestNextTarget = function() nextTargetRequested = true end,
        getFeatureDebug = getFeatureDebug,
    }
end

task.delay(0.8, function()
    notify("Legiones 辅助已加载", "RightShift 打开/关闭窗口；透视和自瞄可在窗口内调整。", "wind", 5)
end)
