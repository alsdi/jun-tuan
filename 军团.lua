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
    额外功能：静默瞄准（重定向 Shot 方向与 WeaponAim 上报方向，独立 FOV 选敌、头/身体概率，相机不跟随）、高跳、无冷却闪避。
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
local ProjectilePresentation = safeRequire(ReplicatedStorage:FindFirstChild("Client")
    and ReplicatedStorage.Client:FindFirstChild("Systems")
    and ReplicatedStorage.Client.Systems:FindFirstChild("Combat")
    and ReplicatedStorage.Client.Systems.Combat:FindFirstChild("ProjectilePresentation"))
local CharacterMovementConstants = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Constants")
    and ReplicatedStorage.Shared.Constants:FindFirstChild("CharacterMovementConstants"))
local ProjectileVisual = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Data")
    and ReplicatedStorage.Shared.Data:FindFirstChild("Weapons")
    and ReplicatedStorage.Shared.Data.Weapons:FindFirstChild("ProjectileVisual"))
local AimPoseConstants = safeRequire(ReplicatedStorage:FindFirstChild("Shared")
    and ReplicatedStorage.Shared:FindFirstChild("Constants")
    and ReplicatedStorage.Shared.Constants:FindFirstChild("AimPoseConstants"))
local AIM_PITCH_STEP = (AimPoseConstants and tonumber(AimPoseConstants.AimPitchStep)) or 0.000047938362584151635
local AIM_YAW_STEP = (AimPoseConstants and tonumber(AimPoseConstants.AimYawStep)) or 0.00009587672516830327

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
    AUTO_LOCK_RANGE = 600, -- 自动锁定最近敌人模式下的索敌距离上限（studs），该模式不受准心 FOV 圈限制
    TARGET_DOT = true,     -- 在锁定的敌人头顶画一个圆点标记
    AIM_PART = "Head",     -- Head / Body
    FOV = 220,             -- 枪械及近战开镜的屏幕像素半径
    AIM_SMOOTH = 0.45,     -- 枪械/近战开镜平滑度：0.05 最快 ~ 1 最平滑（越大越慢）
    WALL_RECOGNITION = true, -- 墙后识别：无视墙体遮挡锁定墙后目标
    AIM_ADS_ONLY = true,   -- 枪械仅在开镜/瞄准(ADS)时自瞄；近战未开镜不受限
    MELEE_AIM = true,      -- 独立近战自瞄：近战未开镜时单独生效，不受“启用自瞄”/开镜限制/静默瞄准影响
    MELEE_AIM_PART = "Head", -- 近战未开镜锁定部位：Head / Body
    MELEE_SMOOTH = 0.45,   -- 近战未开镜平滑度：0.05 最快 ~ 1 最平滑（越大越慢）
    MELEE_FOV = 300,       -- 近战未开镜的屏幕像素半径
    MELEE_RANGE = 300,     -- 近战未开镜索敌最大距离（studs）
    MELEE_LOCK_STRENGTH = 0.85, -- 近战未开镜锁定强度（独立于枪械锁定强度）
    MELEE_SELECT_NEAREST = false, -- 近战选敌：false=准心最近；true=离自己最近
    MELEE_AIM_ATTACK_ONLY = true, -- 近战自瞄仅在攻击（挥砍）时才锁定，平时不锁人
    PREDICT_AIM = true,    -- 预测瞄准：枪械/近战开镜时按子弹速度/重力计算提前量
    LOCK_STRENGTH = 0.5,   -- 锁定强度：1 完全锁定；越低越容易被手动转视角带偏，停手后自动拉回；0 不自动修正
    SILENT_AIM = false,    -- 静默瞄准：重定向 Shot 方向与 WeaponAim 上报方向，相机不跟随
    SILENT_FOV = 500,      -- 静默瞄准的屏幕像素半径
    HIT_HEAD_CHANCE = 70,  -- 静默瞄准命中头部概率（%），其余打身体
    HIGH_JUMP = false,     -- 高跳
    JUMP_POWER_MULT = 2.0, -- 高跳力度倍数
    NO_DASH_COOLDOWN = false, -- 无冷却闪避
    SHOW_FOV = true,       -- 在屏幕中心画出当前生效的 FOV 圈（静默开时画静默 FOV）
    VISIBLE_PART_AIM = true, -- 只打露出的部位：目标进掩体时锁露出的部位，完全被挡住则该目标不参与锁定
    TRACKING = false,      -- 子弹追踪：出膛后每帧把本地子弹方向弯向锁定目标
    TRACKING_PART = "Head",-- 子弹追踪的击中部位：Head / Body
    TRACKING_FOV = 300,    -- 子弹追踪的屏幕像素半径
    TRACKING_AUTO_LOCK = false, -- 子弹追踪选敌：true=每帧按离自己最近重选；false=一次开镜锁定当时最近的目标，只有它进掩体/死亡/出 FOV 才换人
    TRACKING_ADS_ONLY = true,   -- 子弹追踪仅在开镜时生效
    TRACKING_WALL_CHECK = true, -- 子弹追踪墙后检测：只追踪有视线的目标；关掉后墙后的敌人也会被追踪
    TRACKING_EXPOSED_ONLY = false, -- 子弹追踪只打露出部位：目标进掩体时锁露出的部位，完全被挡住就不追踪
    ENEMY_RANGE_ON = false,-- 敌人范围：在存活敌人周围生成受击盒，扩大受击面积
    ENEMY_RANGE = 10,      -- 敌人受击盒边长（studs，10~50 可调）
    ENEMY_RANGE_ASSIST = true, -- 受击盒吸附：准星落在盒内时把子弹改道到身体（盒子本身不拦子弹）
    RANGE_CIRCLE_SHOW = true,       -- 显示敌人受击盒（半透明方形体）
    RANGE_CIRCLE_TRANSPARENCY = 0.55, -- 敌人受击盒透明度（0 不透明 ~ 1 完全透明）
    HEAD_RANGE_ON = false, -- 头部范围：单独扩大敌人的头部受击面积（独立于敌人范围）
    HEAD_RANGE = 4,        -- 头部受击盒边长（studs，1.5~50 可调）
    HEAD_RANGE_ASSIST = true, -- 头部受击盒吸附：准星落在头部盒内时把子弹改道到真实头部
    HEAD_RANGE_SHOW = true,
    HEAD_RANGE_TRANSPARENCY = 0.55,
    IGNORE_ALLY_HITBOX = true, -- 无视队友碰撞箱：本地子弹不再被队友角色挡住
    BULLET_PIERCE = false,     -- 子弹穿墙：本地子弹射线只认敌人角色（忽略地形/建筑/队友），命中仍由服务端判定
    AUTO_HOME_ON = true,       -- 低血自动回家：血量低于阈值时自动传送回己方出生点
    AUTO_HOME_PERCENT = 12,     -- 触发血量百分比（1~50）
    AUTO_HOME_INCLUDE_ARMOUR = true, -- 百分比按「护甲+生命」总量算（本作伤害先打护甲，只算生命会永远不触发）
    HOME_KEY = "ButtonR3",     -- 手动回家按键（长按触发，可自定义）
    HOME_HOLD = 0.3,            -- 手动回家长按时长（秒，0.1~2）
    TP_KEY = "ButtonR3",       -- 普通传送按键（轻按传送到准心瞄准点，可自定义）
    SPEED_ON = false,          -- 角色加速：放大本地移动速度
    SPEED_MULT = 2.5,          -- 加速倍数（1~6）
    FLY_ON = false,            -- 飞天：自己接管位移，WASD 平移、空格上升、Ctrl 下降
    FLY_SPEED = 60,            -- 飞行速度（studs/s，10~300）
    NOCLIP_ON = false,         -- 角色穿墙：走路时忽略墙体阻挡（仍踩地面）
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
        "SILENT_AIM", "HIGH_JUMP", "NO_DASH_COOLDOWN", "SHOW_FOV", "TARGET_DOT",
        "MELEE_AIM", "MELEE_SELECT_NEAREST", "MELEE_AIM_ATTACK_ONLY",
        "VISIBLE_PART_AIM", "TRACKING", "TRACKING_AUTO_LOCK", "TRACKING_ADS_ONLY",
        "TRACKING_WALL_CHECK", "TRACKING_EXPOSED_ONLY",
        "ENEMY_RANGE_ON", "ENEMY_RANGE_ASSIST", "RANGE_CIRCLE_SHOW",
        "HEAD_RANGE_ON", "HEAD_RANGE_ASSIST", "HEAD_RANGE_SHOW", "IGNORE_ALLY_HITBOX",
        "BULLET_PIERCE",
        "AUTO_HOME_ON", "AUTO_HOME_INCLUDE_ARMOUR",
        "SPEED_ON", "FLY_ON", "NOCLIP_ON",
    }
    for _, key in ipairs(boolKeys) do
        if type(data[key]) == "boolean" then
            Config[key] = data[key]
        end
    end
    if type(data.HOME_KEY) == "string" and data.HOME_KEY ~= "" then Config.HOME_KEY = data.HOME_KEY end
    if type(data.TP_KEY) == "string" and data.TP_KEY ~= "" then Config.TP_KEY = data.TP_KEY end
    if data.AIM_PART == "Head" or data.AIM_PART == "Body" then
        Config.AIM_PART = data.AIM_PART
    end
    if data.MELEE_AIM_PART == "Head" or data.MELEE_AIM_PART == "Body" then
        Config.MELEE_AIM_PART = data.MELEE_AIM_PART
    end
    if data.TRACKING_PART == "Head" or data.TRACKING_PART == "Body" then
        Config.TRACKING_PART = data.TRACKING_PART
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
    applyNumber("MELEE_LOCK_STRENGTH", 0, 1, false)
    applyNumber("LOCK_STRENGTH", 0, 1, false)
    applyNumber("JUMP_POWER_MULT", 1, 8, false)
    applyNumber("SILENT_FOV", 40, 1600, true)
    applyNumber("HIT_HEAD_CHANCE", 0, 100, true)
    applyNumber("AUTO_LOCK_RANGE", 30, 3000, true)
    applyNumber("TRACKING_FOV", 40, 1600, true)
    applyNumber("ENEMY_RANGE", 10, 50, true)
    applyNumber("RANGE_CIRCLE_TRANSPARENCY", 0, 1, false)
    applyNumber("HEAD_RANGE", 1.5, 50, false)
    applyNumber("HEAD_RANGE_TRANSPARENCY", 0, 1, false)
    applyNumber("AUTO_HOME_PERCENT", 1, 50, true)
    applyNumber("HOME_HOLD", 0.1, 2, false)
    applyNumber("SPEED_MULT", 1, 6, false)
    applyNumber("FLY_SPEED", 10, 300, true)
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
        tostring(Config.AUTO_LOCK_NEAREST), tostring(Config.AUTO_LOCK_RANGE), tostring(Config.AIM_PART), tostring(Config.FOV), tostring(Config.AIM_SMOOTH),
        tostring(Config.WALL_RECOGNITION), tostring(Config.AIM_ADS_ONLY),
        tostring(Config.MELEE_AIM), tostring(Config.MELEE_AIM_PART), tostring(Config.MELEE_AIM_ATTACK_ONLY),
        tostring(Config.MELEE_SMOOTH), tostring(Config.MELEE_FOV),
        tostring(Config.MELEE_RANGE), tostring(Config.MELEE_LOCK_STRENGTH),
        tostring(Config.MELEE_SELECT_NEAREST), tostring(Config.PREDICT_AIM),
        tostring(Config.LOCK_STRENGTH),
        tostring(Config.SILENT_AIM), tostring(Config.SILENT_FOV),
        tostring(Config.HIT_HEAD_CHANCE),
        tostring(Config.HIGH_JUMP), tostring(Config.JUMP_POWER_MULT),
        tostring(Config.NO_DASH_COOLDOWN), tostring(Config.SHOW_FOV), tostring(Config.TARGET_DOT),
        tostring(Config.VISIBLE_PART_AIM), tostring(Config.TRACKING), tostring(Config.TRACKING_PART),
        tostring(Config.TRACKING_FOV), tostring(Config.TRACKING_AUTO_LOCK), tostring(Config.TRACKING_ADS_ONLY),
        tostring(Config.TRACKING_WALL_CHECK), tostring(Config.TRACKING_EXPOSED_ONLY),
        tostring(Config.ENEMY_RANGE_ON), tostring(Config.ENEMY_RANGE),
        tostring(Config.ENEMY_RANGE_ASSIST),
        tostring(Config.RANGE_CIRCLE_SHOW), tostring(Config.RANGE_CIRCLE_TRANSPARENCY),
        tostring(Config.HEAD_RANGE_ON), tostring(Config.HEAD_RANGE),
        tostring(Config.HEAD_RANGE_ASSIST), tostring(Config.HEAD_RANGE_SHOW),
        tostring(Config.HEAD_RANGE_TRANSPARENCY),
        tostring(Config.IGNORE_ALLY_HITBOX),
        tostring(Config.BULLET_PIERCE),
        tostring(Config.HOME_KEY), tostring(Config.HOME_HOLD), tostring(Config.TP_KEY),
        tostring(Config.AUTO_HOME_ON), tostring(Config.AUTO_HOME_PERCENT), tostring(Config.AUTO_HOME_INCLUDE_ARMOUR),
        tostring(Config.SPEED_ON), tostring(Config.SPEED_MULT),
        tostring(Config.FLY_ON), tostring(Config.FLY_SPEED), tostring(Config.NOCLIP_ON),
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
    -- States 集合不一定包含处决类状态，直接读 Replica 属性兜底：
    -- 被处决 / 正在处决别人 / 已被处决 / 被扛走 的目标一律不锁。
    if getProp(entity, "BeingExecuted") == true then return false end
    if getProp(entity, "Executing") == true then return false end
    if getProp(entity, "Executed") == true then return false end
    if getProp(entity, "Carried") == true then return false end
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

-- 受击盒（敌人范围）是挂在角色下的额外方块，名字与真实部位同名，查找真实部位时必须跳过它。
local function isRangeBoxPart(part)
    if not part then return false end
    local ok, value = pcall(function() return part:GetAttribute("LegionesRangeBox") end)
    return ok and value == true
end

local function findBodyPart(character, ...)
    if not character then return nil end
    local names = { ... }
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("BasePart") and not isRangeBoxPart(child) then
            for _, name in ipairs(names) do
                if child.Name == name then return child end
            end
        end
    end
    return nil
end

local function targetPartOf(entity)
    local character = entity and entity.Character
    if character then
        local head = findBodyPart(character, "Head")
        if head then return head end
        local torso = findBodyPart(character, "UpperTorso")
        if torso then return torso end
    end
    local root = entity and entity.RootPart
    if root and root:IsA("BasePart") then return root end
    return nil
end

local function aimPartOf(entity, partName)
    local character = entity and entity.Character
    if not character then return nil end
    local wanted = partName or Config.AIM_PART
    if wanted == "Body" then
        local torso = findBodyPart(character, "UpperTorso", "Torso", "LowerTorso")
        if torso then return torso end
    else
        local head = findBodyPart(character, "Head")
        if head then return head end
        local torso = findBodyPart(character, "UpperTorso")
        if torso then return torso end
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
    -- 近战未开镜由“独立近战自瞄”模块处理，这里只负责开镜状态
    if info.isMelee and not info.aimed then return false, info end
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

-- 静默 FOV 用另一个颜色，便于和普通自瞄 FOV 区分
local silentCircle = Drawing.new("Circle")
silentCircle.Thickness = 1.5
silentCircle.NumSides = 64
silentCircle.Filled = false
silentCircle.Color = Color3.fromRGB(255, 210, 0)
silentCircle.Transparency = 0.6
silentCircle.Visible = false

local centerDot = Drawing.new("Circle")
centerDot.Thickness = 0
centerDot.Filled = true
centerDot.NumSides = 12
centerDot.Radius = 2
centerDot.Color = Color3.fromRGB(255, 255, 255)
centerDot.Transparency = 0.8
centerDot.Visible = false

-- 锁定目标头顶标记：圆点 + 细环，两种瞄准共用同一份锁定目标
local targetDot = Drawing.new("Circle")
targetDot.Thickness = 0
targetDot.Filled = true
targetDot.NumSides = 16
targetDot.Radius = 4
targetDot.Color = Color3.fromRGB(255, 64, 64)
targetDot.Transparency = 0.95
targetDot.Visible = false

local targetRing = Drawing.new("Circle")
targetRing.Thickness = 1.5
targetRing.NumSides = 24
targetRing.Filled = false
targetRing.Radius = 11
targetRing.Color = Color3.fromRGB(255, 64, 64)
targetRing.Transparency = 0.7
targetRing.Visible = false

-- 子弹追踪 FOV 圈（品红）：追踪生效时显示它的选敌范围
local trackCircle = Drawing.new("Circle")
trackCircle.Thickness = 1.5
trackCircle.NumSides = 64
trackCircle.Filled = false
trackCircle.Color = Color3.fromRGB(255, 64, 255)
trackCircle.Transparency = 0.65
trackCircle.Visible = false

-- 敌人受击盒：开启「敌人范围」后，在每个存活敌人的角色下挂一个可被子弹
-- Raycast 命中的透明方块。命中该方块时客户端会把命中解析到该敌人实体
-- （HitPartName = 方块名），从而扩大受击面积；方块本身即范围显示。
local enemyRangeRuntime = { boxes = {}, count = 0 }

local function destroyEnemyRangeBoxes()
    for _, entry in pairs(enemyRangeRuntime.boxes) do
        local box = entry.box
        if box and box.Parent then pcall(function() box:Destroy() end) end
    end
    enemyRangeRuntime.boxes = {}
    enemyRangeRuntime.count = 0
end

local function enemyRangePartName(entity)
    -- 受击盒名字决定命中部位：跟随当前瞄准部位设置（Head / 躯干）
    local part = aimPartOf(entity)
    if part and part.Name == "Head" then return "Head" end
    return "UpperTorso"
end

local function updateEnemyRange(localEntity)
    local enabled = Config.ENEMY_RANGE_ON == true
    if not enabled then
        if enemyRangeRuntime.count > 0 or next(enemyRangeRuntime.boxes) ~= nil then
            destroyEnemyRangeBoxes()
        end
        return
    end
    local size = math.clamp(tonumber(Config.ENEMY_RANGE) or 10, 10, 50)
    local alpha = math.clamp(tonumber(Config.RANGE_CIRCLE_TRANSPARENCY) or 0.55, 0, 1)
    local show = Config.RANGE_CIRCLE_SHOW ~= false
    local localTeam = localEntity and teamOf(LocalPlayer.UserId) or nil
    local seen = {}
    local count = 0
    for _, entity in pairs(getAllEntities()) do
        if entity ~= localEntity then
            local character = entity.Character
            local root = entity.RootPart
            if character and character.Parent and root and root.Parent and isTargetable(entity) then
                local ally = false
                if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
                    local otherTeam = teamOf(userIdOf(entity))
                    if otherTeam ~= nil and otherTeam == localTeam then ally = true end
                end
                if not ally then
                    seen[character] = true
                    local entry = enemyRangeRuntime.boxes[character]
                    local name = enemyRangePartName(entity)
                    local box = entry and entry.box
                    if box and (box.Parent ~= character or box.Name ~= name) then
                        pcall(function() box:Destroy() end)
                        box = nil
                        entry = nil
                    end
                    if not box then
                        box = Instance.new("Part")
                        box.Anchored = true
                        box.CanCollide = false
                        box.CanTouch = false
                        -- 盒子不参与物理射线：否则子弹会打在盒面上被服务端几何校验拒掉
                        -- （客户端有击中提示但不扣血）。命中检测改由脚本自己做
                        -- 射线-盒相交（见 computeBoxAssistState），子弹本身要打到真实模型。
                        box.CanQuery = false
                        box.Massless = true
                        box.CastShadow = false
                        box.Material = Enum.Material.SmoothPlastic
                        box.Color = Color3.fromRGB(80, 220, 255)
                        box.TopSurface = Enum.SurfaceType.Smooth
                        box.BottomSurface = Enum.SurfaceType.Smooth
                        box.Name = name
                        box.Parent = character
                        entry = { box = box }
                        enemyRangeRuntime.boxes[character] = entry
                    end
                    box.Name = name
                    pcall(function() box:SetAttribute("LegionesRangeBox", true) end)
                    box.Size = Vector3.new(size, size, size)
                    box.CFrame = CFrame.new(root.Position)
                    pcall(function() box.CanQuery = false end)
                    pcall(function() box.CollisionGroup = root.CollisionGroup end)
                    box.Transparency = show and alpha or 1
                    count = count + 1
                end
            end
        end
    end
    for character, entry in pairs(enemyRangeRuntime.boxes) do
        if not seen[character] then
            local box = entry.box
            if box and box.Parent then pcall(function() box:Destroy() end) end
            enemyRangeRuntime.boxes[character] = nil
        end
    end
    enemyRangeRuntime.count = count
end

-- 头部受击盒：独立于「敌人范围」，只在敌人的头部位置挂一个透明方块，
-- 用来单独扩大头部（爆头）的受击范围。与敌人范围一样，方块本身不参与物理射线
-- （服务端只认角色模型命中），命中靠「头部受击盒吸附」把子弹改道到真实头部。
local headRangeRuntime = { boxes = {}, count = 0 }

local function destroyHeadRangeBoxes()
    for _, entry in pairs(headRangeRuntime.boxes) do
        local box = entry.box
        if box and box.Parent then pcall(function() box:Destroy() end) end
    end
    headRangeRuntime.boxes = {}
    headRangeRuntime.count = 0
end

local function updateHeadRange(localEntity)
    local enabled = Config.HEAD_RANGE_ON == true
    if not enabled then
        if headRangeRuntime.count > 0 or next(headRangeRuntime.boxes) ~= nil then
            destroyHeadRangeBoxes()
        end
        return
    end
    local size = math.clamp(tonumber(Config.HEAD_RANGE) or 4, 1.5, 50)
    local alpha = math.clamp(tonumber(Config.HEAD_RANGE_TRANSPARENCY) or 0.55, 0, 1)
    local show = Config.HEAD_RANGE_SHOW ~= false
    local localTeam = localEntity and teamOf(LocalPlayer.UserId) or nil
    local seen = {}
    local count = 0
    for _, entity in pairs(getAllEntities()) do
        if entity ~= localEntity then
            local character = entity.Character
            local head = character and findBodyPart(character, "Head")
            if character and character.Parent and head and head.Parent and isTargetable(entity) then
                local ally = false
                if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
                    local otherTeam = teamOf(userIdOf(entity))
                    if otherTeam ~= nil and otherTeam == localTeam then ally = true end
                end
                if not ally then
                    seen[character] = true
                    local entry = headRangeRuntime.boxes[character]
                    local box = entry and entry.box
                    if box and box.Parent ~= character then
                        pcall(function() box:Destroy() end)
                        box = nil
                        entry = nil
                    end
                    if not box then
                        box = Instance.new("Part")
                        box.Anchored = true
                        box.CanCollide = false
                        box.CanTouch = false
                        box.CanQuery = false
                        box.Massless = true
                        box.CastShadow = false
                        box.Material = Enum.Material.SmoothPlastic
                        box.Color = Color3.fromRGB(255, 150, 60)
                        box.TopSurface = Enum.SurfaceType.Smooth
                        box.BottomSurface = Enum.SurfaceType.Smooth
                        box.Name = "HeadRangeBox"
                        box.Parent = character
                        entry = { box = box }
                        headRangeRuntime.boxes[character] = entry
                    end
                    pcall(function()
                        box:SetAttribute("LegionesRangeBox", true)
                        box:SetAttribute("LegionesHeadRange", true)
                    end)
                    box.Size = Vector3.new(size, size, size)
                    box.CFrame = CFrame.new(head.Position)
                    pcall(function() box.CanQuery = false end)
                    pcall(function() box.CollisionGroup = head.CollisionGroup end)
                    box.Transparency = show and alpha or 1
                    count = count + 1
                end
            end
        end
    end
    for character, entry in pairs(headRangeRuntime.boxes) do
        if not seen[character] then
            local box = entry.box
            if box and box.Parent then pcall(function() box:Destroy() end) end
            headRangeRuntime.boxes[character] = nil
        end
    end
    headRangeRuntime.count = count
end

-- 低血自动回家：血量百分比低于阈值时把角色本体直接落回「己方」出生点。
-- 一次生命只生效一次：换角色（新生命）才重置。
-- 落点优先级：① 本次生命开局记录下来的出生位置（就是自己出生处，最可靠）
--              ② LocalPlayer.RespawnLocation（引擎真实重生点，且 Team 与本队一致）
--              ③ 地图里 Team 属性与本队一致的出生点 Part（Citadel 在 ...Gameplay.Spawns 下）
local homeRuntime = {
    spawn = nil,
    at = 0,
    lastTeleportAt = 0,
    count = 0,
    checks = 0,
    minPercent = nil,
    lastPercent = nil,
    lastReason = nil,
    lastError = nil,
    character = nil,
    lifeStartAt = 0,
    lifeSpawnPos = nil,
    usedThisLife = false,
    life = 0,
}

local function findHomeSpawn()
    local team = teamOf(LocalPlayer.UserId)
    local respawn = LocalPlayer.RespawnLocation
    if respawn and respawn:IsA("BasePart") then
        local okAttr, tag = pcall(function() return respawn:GetAttribute("Team") end)
        if not okAttr or tag == nil or team == nil or tag == team then
            return respawn
        end
    end
    if team == nil then return nil end
    local found = nil
    local function scan(inst, depth)
        if found or depth > 6 or not inst then return end
        for _, child in ipairs(inst:GetChildren()) do
            if child:IsA("BasePart") then
                local okAttr, tag = pcall(function() return child:GetAttribute("Team") end)
                if okAttr and tag == team then found = child return end
            end
            scan(child, depth + 1)
            if found then return end
        end
    end
    pcall(scan, workspace, 0)
    return found
end

-- 回家落点：优先用地图里查到的己方出生点 Part，其次用本次生命开局记录到的位置。
-- 换到新地图（如 TheHaul）后出生点只是一堆 Attachment，查不到 Part，就靠开局位置兜底。
local function homeAnchorPosition()
    if homeRuntime.spawn and homeRuntime.spawn.Parent then return homeRuntime.spawn.Position end
    if homeRuntime.lifeSpawnPos then return homeRuntime.lifeSpawnPos end
    return nil
end

local function updateAutoHome(localEntity)
    local character = localEntity and localEntity.Character or nil
    if homeRuntime.character ~= character then
        -- 新生命：清掉「本命已用」，重新记录出生点
        homeRuntime.character = character
        homeRuntime.usedThisLife = false
        homeRuntime.life = (homeRuntime.life or 0) + 1
        homeRuntime.lifeStartAt = os.clock()
        homeRuntime.lifeSpawnPos = nil
        homeRuntime.spawn = nil
        homeRuntime.at = 0
        homeRuntime.lastError = nil
    end
    if not localEntity or not isAlive(localEntity) then homeRuntime.lastReason = "notAlive" return end
    local root = localEntity.RootPart
    if not root or not root.Parent then homeRuntime.lastError = "noRoot" return end
    local health = tonumber(getProp(localEntity, "Health"))
    local maxHealth = tonumber(getProp(localEntity, "MaxHealth")) or 1000
    if not health or maxHealth <= 0 then homeRuntime.lastReason = "noHealth" return end
    -- 这个游戏伤害先打护甲（Armour，最大 1200 左右），生命(Health)在护甲清零后才开始掉，
    -- 所以默认按「护甲+生命」的总量算百分比，否则玩家看到自己快死了、Health 却还是满的，
    -- 阈值永远不会触发（这正是「没有效果」的原因）。
    local armour = tonumber(getProp(localEntity, "Armour")) or 0
    local maxArmour = tonumber(getProp(localEntity, "MAX_ARMOUR")) or 0
    local includeArmour = Config.AUTO_HOME_INCLUDE_ARMOUR ~= false and maxArmour > 0
    local hpPercent = (health / maxHealth) * 100
    if includeArmour then
        hpPercent = ((health + armour) / (maxHealth + maxArmour)) * 100
    end
    homeRuntime.useArmour = includeArmour
    local now = os.clock()
    homeRuntime.checks = (homeRuntime.checks or 0) + 1
    homeRuntime.lastPercent = hpPercent
    if not homeRuntime.minPercent or hpPercent < homeRuntime.minPercent then homeRuntime.minPercent = hpPercent end
    -- 新的生命刚开始的 3 秒内记下出生位置作为回家落点（不再要求满血：
    -- 这个游戏护甲先被打，满血条件在被打过之后就永远不成立）。
    if not homeRuntime.lifeSpawnPos and (now - (homeRuntime.lifeStartAt or 0)) <= 3 then
        homeRuntime.lifeSpawnPos = root.Position
    end
    if Config.AUTO_HOME_ON ~= true then homeRuntime.lastReason = "off" return end
    if homeRuntime.usedThisLife then homeRuntime.lastReason = "usedThisLife" return end
    local percent = math.clamp(tonumber(Config.AUTO_HOME_PERCENT) or 12, 1, 100)
    if hpPercent >= percent then homeRuntime.lastReason = "safe" return end
    -- 只跳过真正死亡；倒地(Downed)时也照常撤离，否则低血被击倒之后永远不会触发。
    if getProp(localEntity, "Dead") == true then homeRuntime.lastReason = "dead" return end
    if now - (homeRuntime.lastTeleportAt or 0) < 1 then homeRuntime.lastReason = "cooldown" return end
    local anchor = homeAnchorPosition()
    if not anchor then
        if not (homeRuntime.spawn and homeRuntime.spawn.Parent) or now - homeRuntime.at > 30 then
            homeRuntime.spawn = findHomeSpawn()
            homeRuntime.at = now
        end
        anchor = homeAnchorPosition()
    end
    if not anchor then
        homeRuntime.lastReason = "noSpawn"
        homeRuntime.lastError = "noSpawn"
        return
    end
    local target = anchor + Vector3.new(0, 3, 0)
    local ok, err = pcall(function()
        root.CFrame = CFrame.new(target)
        root.AssemblyLinearVelocity = Vector3.zero
    end)
    if ok then
        homeRuntime.lastTeleportAt = now
        homeRuntime.count = homeRuntime.count + 1
        homeRuntime.usedThisLife = true
        homeRuntime.lastReason = "teleported"
        homeRuntime.lastError = nil
        homeRuntime.lastPercent = hpPercent
    else
        homeRuntime.lastReason = "failed"
        homeRuntime.lastError = tostring(err)
    end
end

-- 手动传送（按键触发）：
--   长按「回家键」达到设定时长 → 立刻回到己方出生点（不受「本命已用」限制）
--   轻按「传送键」→ 把角色传送到准心瞄准点（相机射线命中的位置前方一点点）
local teleportRuntime = {
    homeCount = 0,
    tpCount = 0,
    pendingKey = nil,  -- 正在等待用户按键的配置槽位："HOME_KEY" / "TP_KEY"
    holdStart = {},
    consumed = {},
    bound = false,
    last = nil,
    lastError = nil,
    lastAt = 0,
    connections = {},
}

local function manualHome()
    if os.clock() - (teleportRuntime.lastAt or 0) < 0.35 then return false end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then
        teleportRuntime.lastError = "notAlive"
        return false
    end
    local root = localEntity.RootPart
    if not root or not root.Parent then
        teleportRuntime.lastError = "noRoot"
        return false
    end
    local anchor = homeAnchorPosition()
    if not anchor then
        homeRuntime.spawn = findHomeSpawn()
        anchor = homeAnchorPosition()
    end
    if not anchor then
        teleportRuntime.lastError = "noSpawn"
        return false
    end
    local ok, err = pcall(function()
        root.CFrame = CFrame.new(anchor + Vector3.new(0, 3, 0))
        root.AssemblyLinearVelocity = Vector3.zero
    end)
    if not ok then
        teleportRuntime.lastError = tostring(err)
        return false
    end
    teleportRuntime.lastAt = os.clock()
    teleportRuntime.homeCount = teleportRuntime.homeCount + 1
    teleportRuntime.lastError = nil
    teleportRuntime.last = { mode = "manualHome", to = tostring(anchor), at = os.clock() }
    return true
end

local function teleportToCrosshair()
    if os.clock() - (teleportRuntime.lastAt or 0) < 0.35 then return false end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then
        teleportRuntime.lastError = "notAlive"
        return false
    end
    local root = localEntity.RootPart
    local camera = workspace.CurrentCamera
    if not root or not root.Parent or not camera then
        teleportRuntime.lastError = "noCamera"
        return false
    end
    local origin = camera.CFrame.Position
    local dir = camera.CFrame.LookVector
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local filter = {}
    if localEntity.Character then table.insert(filter, localEntity.Character) end
    for _, entry in pairs(enemyRangeRuntime.boxes) do
        if entry.box then table.insert(filter, entry.box) end
    end
    for _, entry in pairs(headRangeRuntime.boxes) do
        if entry.box then table.insert(filter, entry.box) end
    end
    params.FilterDescendantsInstances = filter
    local okr, hit = pcall(function() return workspace:Raycast(origin, dir * 4000, params) end)
    local target
    local mode
    if okr and hit then
        -- 命中点沿法线外推 3 studs，避免卡进几何体里
        target = hit.Position + hit.Normal * 3
        mode = "hit:" .. tostring(hit.Instance and hit.Instance.Name or "?")
    else
        target = origin + dir * 60
        mode = "free"
    end
    local ok, err = pcall(function()
        root.CFrame = CFrame.new(target)
        root.AssemblyLinearVelocity = Vector3.zero
    end)
    if not ok then
        teleportRuntime.lastError = tostring(err)
        return false
    end
    teleportRuntime.lastAt = os.clock()
    teleportRuntime.tpCount = teleportRuntime.tpCount + 1
    teleportRuntime.lastError = nil
    teleportRuntime.last = { mode = "crosshair", detail = mode, to = tostring(target), at = os.clock() }
    return true
end



-- 近战自瞄的攻击判定：只有挥砍期间才锁定（States:Has("Attacking") 或刚发出 Attack 指令）。
local meleeCombatRuntime = { attacking = false, lastAttackAt = 0 }

local function meleeIsAttacking(entity)
    if not entity then return false end
    local attacking = false
    local ok = pcall(function() attacking = entity.States:Has("Attacking") == true end)
    if not ok then attacking = getProp(entity, "Attacking") == true end
    if attacking then meleeCombatRuntime.lastAttackAt = os.clock() end
    meleeCombatRuntime.attacking = attacking
    return attacking or (os.clock() - (meleeCombatRuntime.lastAttackAt or 0)) <= 0.2
end

-- 独立近战自瞄状态：与枪械锁定（activeTarget/aimLook）完全隔离，
-- 避免近战在打的时候被枪械锁定、静默瞄准或“启用自瞄”开关影响。
local meleeTarget = nil
local meleeEntry = nil
local meleeTargetSince = 0
local meleeTargetLastSeen = 0
local meleeAimLook = nil
local meleeNextRequested = false
local lastMeleeFreeMode = nil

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

-- 目标速度做指数平滑：消除 AssemblyLinearVelocity 的单帧抖动，
-- 高速横向移动的目标提前量才稳定（否则每发方向来回跳，命中率反而下降）。
local smoothedVelocity = {}
local SMOOTH_TAU = 0.06

local function getSmoothedVelocity(entity, part)
    local raw = getTargetVelocity(entity, part)
    if not entity then return raw end
    local now = os.clock()
    local record = smoothedVelocity[entity]
    if not record then
        smoothedVelocity[entity] = { v = raw, at = now }
        return raw
    end
    local dt = math.clamp(now - record.at, 0, 0.5)
    local alpha = 1 - math.exp(-dt / SMOOTH_TAU)
    record.v = record.v:Lerp(raw, alpha)
    record.at = now
    return record.v
end

-- 预测瞄准：解弹道方程 |P + V*t + 0.5*G*t^2 - O| = speed * t
-- 游戏内公式：pos(t) = origin + dir * speed * t + Y * (gravity * t^2 * 0.5)
-- 先扫描出一个使 f(t)<=0 的区间，再二分 12 次，精度远高于原先的 4 次不动点迭代，
-- 高速目标（>30 studs/s）的提前量误差可以压到亚像素级。
local function predictAimPosition(camera, entity, part, projectileSpeed, projectileGravity, originOverride)
    if not part or not part.Parent then return nil end
    local position = part.Position
    if not Config.PREDICT_AIM or type(projectileSpeed) ~= "number" or projectileSpeed <= 0 then
        return position
    end

    local origin = originOverride
    if typeof(origin) ~= "Vector3" then origin = camera.CFrame.Position end
    local velocity = getSmoothedVelocity(entity, part)
    local gravity = type(projectileGravity) == "number" and projectileGravity or 0
    local halfGravity = Vector3.new(0, gravity * 0.5, 0)

    -- 目标只按自身速度移动；重力只作用于子弹：
    --   子弹在 t 时刻的位置 = origin + dir*speed*t + halfGravity*t²
    -- 所以命中条件是 |target(t) - origin - halfGravity*t²| = speed*t。
    -- （之前把 halfGravity 加在目标位置上，方向反了：带弹道下坠的武器
    --   提前量会偏掉整整 g*t²，高速水平目标打不中也与此有关。）
    local function positionAt(t)
        return position + velocity * t
    end
    local function travelError(t)
        local bulletDrop = halfGravity * (t * t)
        return (positionAt(t) - origin - bulletDrop).Magnitude - projectileSpeed * t
    end

    local maxTime = 3
    if travelError(0) <= 0 then
        return position
    end

    local lo, hi = 0, nil
    local step = 0.02
    local previous = 0
    local t = step
    while t <= maxTime do
        if travelError(t) <= 0 then
            lo, hi = previous, t
            break
        end
        previous = t
        t = t + step
    end

    if not hi then
        -- 无解（目标跑得比子弹还快）：退化为按直线距离外推，至少比不预测好
        local fallback = math.clamp((position - origin).Magnitude / projectileSpeed, 0, maxTime)
        return positionAt(fallback)
    end

    for _ = 1, 12 do
        local mid = (lo + hi) * 0.5
        if travelError(mid) <= 0 then
            hi = mid
        else
            lo = mid
        end
    end

    return positionAt((lo + hi) * 0.5)
end

-- 选敌模式语义（与设置卡一致）：
--   AUTO_LOCK_NEAREST = true  -> 按离自己最近选敌，忽略准心 FOV 圈，只在 AUTO_LOCK_RANGE 内；
--   AUTO_LOCK_NEAREST = false -> 按屏幕准心最近选敌，严格限制在准心 FOV 圈内并保持锁定。
--------------------------------------------------------------------------------
-- 掩体露头检测：敌人进入掩体时，锁定真正露在视线里的部位；
-- 所有部位都被挡住时返回 nil，让该敌人完全退出锁定（不瞄准、不消耗子弹）。
--------------------------------------------------------------------------------
local EXPOSED_PART_ORDER = {
    "Head", "UpperTorso", "Torso", "LowerTorso",
    "RightUpperArm", "LeftUpperArm", "RightLowerArm", "LeftLowerArm",
    "RightUpperLeg", "LeftUpperLeg", "RightLowerLeg", "LeftLowerLeg",
    "RightHand", "LeftHand", "RightFoot", "LeftFoot",
}

local exposedCache = { at = 0, map = {} }

local function isPartExposed(camera, localEntity, targetCharacter, part)
    if not part or not part.Parent then return false end
    local origin = camera.CFrame.Position
    local delta = part.Position - origin
    if delta.Magnitude < 0.5 then return true end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    local filter = {}
    if localEntity and localEntity.Character then
        table.insert(filter, localEntity.Character)
    end
    params.FilterDescendantsInstances = filter
    local hit = workspace:Raycast(origin, delta, params)
    if not hit then return true end
    return hit.Instance:IsDescendantOf(targetCharacter)
end

local function getExposedPart(camera, localEntity, targetEntity, preferredPart)
    local character = targetEntity and targetEntity.Character
    if not camera or not character or not character.Parent then return nil end
    local now = os.clock()
    if now - exposedCache.at > 0.05 then
        exposedCache.at = now
        exposedCache.map = {}
    end
    local cached = exposedCache.map[targetEntity]
    if cached ~= nil then
        if cached == false then return nil end
        if cached.Parent and cached:IsDescendantOf(character) then return cached end
    end
    local found = nil
    if preferredPart and preferredPart.Parent and preferredPart:IsA("BasePart")
        and isPartExposed(camera, localEntity, character, preferredPart) then
        found = preferredPart
    end
    if not found then
        for _, partName in ipairs(EXPOSED_PART_ORDER) do
            local candidatePart = character:FindFirstChild(partName)
            if candidatePart and candidatePart:IsA("BasePart")
                and isPartExposed(camera, localEntity, character, candidatePart) then
                found = candidatePart
                break
            end
        end
    end
    if not found then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("BasePart") and child.Name ~= "HumanoidRootPart"
                and isPartExposed(camera, localEntity, character, child) then
                found = child
                break
            end
        end
    end
    exposedCache.map[targetEntity] = found or false
    return found
end

local function buildAimCandidates(camera, center, localEntity, localTeam, meleeMode, partName)
    local candidates = {}
    local origin = camera.CFrame.Position
    local look = camera.CFrame.LookVector
    local viewport = camera.ViewportSize
    local fovLimit = getAimFov(meleeMode)
    local sortByCrosshair = Config.AUTO_LOCK_NEAREST ~= true
    local autoLockRange = tonumber(Config.AUTO_LOCK_RANGE) or 600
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
                local part = aimPartOf(entity, partName)
                local exposed = false
                if part and Config.VISIBLE_PART_AIM then
                    part = getExposedPart(camera, localEntity, entity, part)
                    exposed = part ~= nil
                end
                if part then
                    local wallOk = true
                    if not exposed and not Config.WALL_RECOGNITION then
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
                                local inRange = false
                                if meleeMode then
                                    inRange = insideViewport and dist <= fovLimit
                                elseif sortByCrosshair then
                                    inRange = dist <= fovLimit
                                else
                                    -- 自动锁定最近敌人：不受准心 FOV 圈限制，改用距离上限
                                    inRange = insideViewport and selfDistance <= autoLockRange
                                end
                                if inRange then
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
local function makeFallbackTargetEntry(camera, localEntity, localTeam, entity, meleeMode, previous, partName)
    if not entity or not entity.Character or not entity.Character.Parent then return nil end
    if not isTargetable(entity) then return nil end
    if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
        local entityTeam = teamOf(userIdOf(entity))
        if entityTeam ~= nil and entityTeam == localTeam then return nil end
    end
    local part = aimPartOf(entity, partName) or (previous and previous.part)
    if not part or not part.Parent then return nil end
    if Config.VISIBLE_PART_AIM then
        local exposedPart = getExposedPart(camera, localEntity, entity, part)
        if not exposedPart then return nil end
        part = exposedPart
    end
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
-- 额外功能：静默瞄准 / 高跳 / 无冷却闪避
--------------------------------------------------------------------------------
local BASE_PLAYER_JUMP_POWER = 45
local BASE_GROUND_JUMP_POWER = 40
local featureRuntime = {
    silentAimHook = false,
    silentAimHookMode = nil,
    cameraAimHook = false,
    dashCooldownHook = false,
    silentRedirects = 0,
    lastShot = nil,
    aimSequence = 0,
}
local originalWeaponCommandFire = nil
local originalWeaponAimFire = nil
local originalCameraAimPoint = nil
local clonedCameraAimPoint = nil
local originalGetDashCooldown = nil
local dashCooldownTable = nil
local featureErrorWarned = false
local rangeErrorWarned = false
local silentAimCache = { at = 0, aimPosition = nil, direction = nil, origin = nil, targetUserId = nil, partName = nil }

local function isShotAction(action)
    return action == 1 or action == "Shot" or action == "1"
end

local function getSilentAimPart(entity)
    local character = entity and entity.Character
    if not character then return nil end
    local chance = tonumber(Config.HIT_HEAD_CHANCE) or 70
    local part = nil
    if math.random(1, 100) <= chance then
        part = findBodyPart(character, "Head")
    end
    if not part then
        part = findBodyPart(character, "UpperTorso", "Torso", "LowerTorso", "Head")
    end
    if part then return part end
    local root = entity.RootPart
    if root and root:IsA("BasePart") then return root end
    return nil
end

local function getSilentAimTarget()
    local camera = workspace.CurrentCamera
    if not camera then return nil end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then return nil end
    -- 静默瞄准与普通自瞄共用同一套开镜门槛：只在开镜(ADS)时生效，近战不受限。
    local weaponInfo = getWeaponInfo(localEntity)
    if not weaponInfo.equipped then return nil end
    if not weaponInfo.isMelee and Config.AIM_ADS_ONLY and not weaponInfo.aimed then return nil end
    local localTeam = teamOf(LocalPlayer.UserId)
    local entry = nil
    -- 静默瞄准有独立的 SILENT_FOV；优先当前自瞄目标（若在静默 FOV 内），否则按静默 FOV 重新选敌
    if activeTarget and isTargetable(activeTarget) then
        local part = getSilentAimPart(activeTarget)
        if part and part.Parent then
            entry = { entity = activeTarget, part = part, position = part.Position }
        end
    end
    if not entry then
        local center = Vector2.new(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
        local silentFov = tonumber(Config.SILENT_FOV) or 500
        local savedFov = Config.FOV
        Config.FOV = silentFov
        local ok, candidates = pcall(buildAimCandidates, camera, center, localEntity, localTeam, false)
        Config.FOV = savedFov
        if ok then entry = candidates[1] end
    end
    if not entry then return nil end
    if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
        local entityTeam = teamOf(userIdOf(entry.entity))
        if entityTeam ~= nil and entityTeam == localTeam then return nil end
    end
    -- 露头检测：静默瞄准同样只打露出来的部位，完全被挡住则放弃该目标。
    if Config.VISIBLE_PART_AIM and entry.part and entry.part.Parent then
        local exposedPart = getExposedPart(camera, localEntity, entry.entity, entry.part)
        if not exposedPart then return nil end
        entry.part = exposedPart
        entry.position = exposedPart.Position
    end
    -- 墙后识别关闭时，静默目标也必须在视线内（与普通自瞄共用同一个开关）。
    if not Config.WALL_RECOGNITION and entry.part and entry.part.Parent then
        local ok, visible = pcall(hasLineOfSight, camera, localEntity, entry.entity, entry.part)
        if ok and visible ~= true then return nil end
    end
    return entry
end

local function computeSilentAim()
    local camera = workspace.CurrentCamera
    if not camera then return nil end
    local localEntity = getLocalEntity()
    local target = getSilentAimTarget()
    if not target then return nil end
    local info = localEntity and getWeaponInfo(localEntity)
    local speed = info and info.projectileSpeed or nil
    local gravity = info and info.projectileGravity or 0
    local origin = camera.CFrame.Position
    local aimPosition = predictAimPosition(camera, target.entity, target.part, speed, gravity)
        or target.part.Position
    local delta = aimPosition - origin
    if delta.Magnitude < 0.001 then return nil end
    return {
        aimPosition = aimPosition,
        direction = delta.Unit,
        origin = origin,
        entity = target.entity,
        targetUserId = userIdOf(target.entity),
        targetName = nameOf(target.entity, userIdOf(target.entity)),
        partName = target.part.Name,
    }
end

local function getSilentAimState()
    local now = os.clock()
    if silentAimCache.data and (now - silentAimCache.at) < 0.06 then
        return silentAimCache.data
    end
    local data = computeSilentAim()
    silentAimCache.at = now
    silentAimCache.data = data
    return data
end

--------------------------------------------------------------------------------
-- 敌人范围「受击盒吸附」：纯手动瞄准时，准星射线打到受击盒就把这一发改道到
-- 盒内敌人的真实部位（与静默瞄准走同一条 CameraAimPoint + 出站 Shot 通道）。
-- 服务端对命中点有几何校验（横向容差 2.5 studs、capsule 容差 0.25~1.25），
-- 把上报点改到盒面会被拒（客户端有击中提示但不扣血），只有让子弹真的飞到
-- 身体上，命中上报才成立。
--------------------------------------------------------------------------------
local boxAssistCache = { at = 0, data = nil, hits = 0 }

local function findEntityByCharacter(character)
    if not character then return nil end
    local ok, all = pcall(getAllEntities)
    if not ok or type(all) ~= "table" then return nil end
    for _, entity in pairs(all) do
        if entity.Character == character then return entity end
    end
    return nil
end

local function rayIntersectBox(origin, direction, box)
    local pos = box.Position
    local half = box.Size * 0.5
    local tmin, tmax = 0, math.huge
    for _, axis in ipairs({ "X", "Y", "Z" }) do
        local o = origin[axis]
        local d = direction[axis]
        local lo = pos[axis] - half[axis]
        local hi = pos[axis] + half[axis]
        if math.abs(d) < 1e-6 then
            if o < lo or o > hi then return nil end
        else
            local t1 = (lo - o) / d
            local t2 = (hi - o) / d
            if t1 > t2 then t1, t2 = t2, t1 end
            if t1 > tmin then tmin = t1 end
            if t2 < tmax then tmax = t2 end
            if tmin > tmax then return nil end
        end
    end
    return tmin
end

local function nearestBodyPartToRay(character, origin, direction)
    if not character then return nil end
    local best, bestDist = nil, math.huge
    for _, partName in ipairs(EXPOSED_PART_ORDER) do
        local part = findBodyPart(character, partName)
        if part and part.Parent then
            local v = part.Position - origin
            if v:Dot(direction) > 0 then
                local d = (v - direction * v:Dot(direction)).Magnitude
                if d < bestDist then best, bestDist = part, d end
            end
        end
    end
    return best
end

local function computeBoxAssistState()
    local camera = workspace.CurrentCamera
    if not camera then return nil end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then return nil end
    local info = getWeaponInfo(localEntity)
    if info.equipped == false then return nil end
    if info.isMelee then return nil end
    local viewport = camera.ViewportSize
    local rayOrigin = camera.CFrame.Position
    local rayDirection = camera.CFrame.LookVector
    local okRay, ray = pcall(camera.ViewportPointToRay, camera, Vector2.new(viewport.X * 0.5, viewport.Y * 0.5))
    if okRay and typeof(ray) == "Ray" then
        rayOrigin = ray.Origin
        rayDirection = ray.Direction.Unit
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    params.RespectCanCollide = false
    local filter = {}
    if localEntity.Character then table.insert(filter, localEntity.Character) end
    params.FilterDescendantsInstances = filter
    -- 盒子 CanQuery=false，物理射线只会命中掩体；被掩体挡住就不吸附。
    local hit = workspace:Raycast(rayOrigin, rayDirection * 5000, params)
    local wallDistance = hit and (hit.Position - rayOrigin).Magnitude or math.huge
    local bestBox, bestT = nil, math.huge
    local function scanBoxes(boxes)
        for _, entry in pairs(boxes) do
            local box = entry.box
            if box and box.Parent then
                local t = rayIntersectBox(rayOrigin, rayDirection, box)
                if t and t < bestT then bestBox, bestT = box, t end
            end
        end
    end
    scanBoxes(enemyRangeRuntime.boxes)
    scanBoxes(headRangeRuntime.boxes)
    if not bestBox or bestT >= wallDistance then return nil end
    local entity = findEntityByCharacter(bestBox.Parent)
    if not entity or not isTargetable(entity) then return nil end
    local headBox = false
    pcall(function() headBox = bestBox:GetAttribute("LegionesHeadRange") == true end)
    -- 只吸附到「真的露出来」的身体部位：目标整只躲在掩体后时不做改道，
    -- 否则子弹会飞进掩体、客户端弹击中提示但服务端判无效（掉血为 0，这正是玩家反馈的毛病）。
    local part = nil
    if headBox then
        part = getExposedPart(camera, localEntity, entity, findBodyPart(entity.Character, "Head"))
    else
        part = getExposedPart(camera, localEntity, entity, nil)
    end
    if not part then
        local candidate = nearestBodyPartToRay(entity.Character, rayOrigin, rayDirection)
        if candidate then
            local okLos, visible = pcall(hasLineOfSight, camera, localEntity, entity, candidate)
            if okLos and visible == true then part = candidate end
        end
    end
    if not part or not part.Parent then
        boxAssistCache.blocked = (boxAssistCache.blocked or 0) + 1
        return nil
    end
    local origin = camera.CFrame.Position
    local aimPosition = predictAimPosition(camera, entity, part, info.projectileSpeed, info.projectileGravity)
        or part.Position
    local delta = aimPosition - origin
    if delta.Magnitude < 0.01 then return nil end
    return {
        aimPosition = aimPosition,
        direction = delta.Unit,
        origin = origin,
        entity = entity,
        targetUserId = userIdOf(entity),
        targetName = nameOf(entity, userIdOf(entity)),
        partName = part.Name,
        assist = headBox and "headrange" or "range",
    }
end

local function getBoxAssistState()
    local now = os.clock()
    if boxAssistCache.data and (now - boxAssistCache.at) < 0.05 then
        return boxAssistCache.data
    end
    local ok, result = pcall(computeBoxAssistState)
    local data = ok and result or nil
    boxAssistCache.at = now
    boxAssistCache.data = data
    if data then boxAssistCache.hits = boxAssistCache.hits + 1 end
    return data
end

--------------------------------------------------------------------------------
-- 子弹追踪 / 子弹穿墙
-- 直接 hook ProjectilePresentation 内部的 updateShot：在调用原逻辑之前，
-- 把还在飞的本地子弹方向弯向锁定点（子弹追踪）；
-- 或把该子弹的碰撞过滤改成只与角色相交，从而实现穿墙命中（子弹穿墙）。
--------------------------------------------------------------------------------
local trackingRuntime = {
    hook = false,
    originalFn = nil,
    clonedFn = nil,
    hookSet = {},
    hooks = {},
    hookCount = 0,
    steered = 0,
    active = false,
    aimPosition = nil,
    localCharacter = nil,
    characters = {},
    allies = {},
    characterAt = 0,
    lastTarget = nil,
    heldTarget = nil, -- 本次开镜会话保持的锁定目标（关掉「自动锁定最近敌人」时用）
    wasAimed = false,
    session = 0,
    lastError = nil,
    stage = nil,
    stats = { evaluated = 0, exposed = 0, candidates = 0, blocked = 0 },
}

local trackingCache = { at = 0, data = nil }

local function getTrackingTarget()
    local camera = workspace.CurrentCamera
    if not camera then trackingRuntime.stage = "noCamera" return nil end
    local localEntity = getLocalEntity()
    if not localEntity or not isAlive(localEntity) then trackingRuntime.stage = "notAlive" return nil end
    local info = getWeaponInfo(localEntity)
    if info.equipped == false then trackingRuntime.stage = "unequipped" return nil end
    if info.isMelee then trackingRuntime.stage = "melee" return nil end
    if Config.TRACKING_ADS_ONLY ~= false and info.aimed ~= true then trackingRuntime.stage = "notAimed" return nil end
    trackingRuntime.stats = { evaluated = 0, exposed = 0, candidates = 0, blocked = 0 }

    -- 开镜会话：每次从「没开镜」进入「开镜」时清空保持的目标，重新挑最近的那个。
    local aimedNow = info.aimed == true
    if aimedNow and trackingRuntime.wasAimed ~= true then
        trackingRuntime.heldTarget = nil
        trackingRuntime.lastTarget = nil
        trackingRuntime.session = (trackingRuntime.session or 0) + 1
    end
    trackingRuntime.wasAimed = aimedNow

    local localTeam = teamOf(LocalPlayer.UserId)
    local localRoot = localEntity.RootPart
    local localPos = (localRoot and localRoot.Parent and localRoot.Position) or camera.CFrame.Position
    local camPos = camera.CFrame.Position
    local viewport = camera.ViewportSize
    local center = Vector2.new(viewport.X * 0.5, viewport.Y * 0.5)
    local fovLimit = tonumber(Config.TRACKING_FOV) or 300
    local autoNearest = Config.TRACKING_AUTO_LOCK == true
    local hardLimit = nil
    if autoNearest then
        local autoRange = tonumber(Config.AUTO_LOCK_RANGE) or 600
        if not hardLimit or autoRange < hardLimit then hardLimit = autoRange end
    end

    -- 单个实体的可打性评估：存活、敌对、距离、部位露出/墙后判断。
    local function evaluate(entity)
        if not entity or entity == localEntity then return nil end
        trackingRuntime.stats.evaluated = trackingRuntime.stats.evaluated + 1
        local character = entity.Character
        if not character or not character.Parent then return nil end
        if not isTargetable(entity) then return nil end
        if Config.AIM_IGNORE_ALLY and localTeam ~= nil then
            local otherTeam = teamOf(userIdOf(entity))
            if otherTeam ~= nil and otherTeam == localTeam then return nil end
        end
        local root = entity.RootPart
        local pos = (root and root.Parent and root.Position) or (character.PrimaryPart and character.PrimaryPart.Position)
        if not pos then return nil end
        local selfDistance = (pos - localPos).Magnitude
        if hardLimit and selfDistance > hardLimit then return nil end
        local part = nil
        -- 「只打露出的部位」：追踪也支持，目标进掩体时改锁露出的部位，完全被挡住就不追踪。
        if Config.VISIBLE_PART_AIM or Config.TRACKING_EXPOSED_ONLY == true then
            part = getExposedPart(camera, localEntity, entity, nil)
            if part then trackingRuntime.stats.exposed = trackingRuntime.stats.exposed + 1 end
            if not part then return nil end
        else
            part = aimPartOf(entity, Config.TRACKING_PART)
            if not part then return nil end
        end
        -- 「墙后检测」：开着时要求从相机到目标部位有视线；关掉后墙后的敌人也参与追踪。
        if Config.TRACKING_WALL_CHECK == true then
            local okVisible, visible = pcall(hasLineOfSight, camera, localEntity, entity, part)
            if okVisible and visible ~= true then
                trackingRuntime.stats.blocked = (trackingRuntime.stats.blocked or 0) + 1
                return nil
            end
        end
        local screen = camera:WorldToViewportPoint(part.Position)
        local onScreen = screen.Z > 0 and screen.X >= 0 and screen.Y >= 0
            and screen.X <= viewport.X and screen.Y <= viewport.Y
        local screenDistance = (Vector2.new(screen.X, screen.Y) - center).Magnitude
        if not autoNearest and (not onScreen or screenDistance > fovLimit) then return nil end
        return {
            entity = entity,
            part = part,
            selfDistance = selfDistance,
            screenDistance = screenDistance,
        }
    end

    -- 保持锁定只在「自动锁定最近敌人」开启时生效：那种模式下目标是按距离自动挑的，
    -- 开火途中不因别人更近而换人。关闭时语义是「锁准心最近的那个」，不允许沿用上次目标，
    -- 否则准心移到别人身上也仍然打在旧目标上。
    local entry = nil
    local previous = trackingRuntime.lastTarget
    if autoNearest then
        if previous and previous.entity then entry = evaluate(previous.entity) end
    else
        -- 关闭「自动锁定最近敌人」时的语义：一次开镜锁定当时最近的那个，
        -- 只有该目标失效（死亡 / 进掩体被墙后检测挡住 / 走出 FOV）才换人。
        local held = trackingRuntime.heldTarget
        if held and held.entity then
            entry = evaluate(held.entity)
            if not entry then trackingRuntime.heldTarget = nil end
        end
    end

    if not entry then
        local best = nil
        local okAll, all = pcall(getAllEntities)
        if okAll and type(all) == "table" then
            for _, entity in pairs(all) do
                local candidate = evaluate(entity)
                if candidate then
                    if autoNearest then
                        if not best or candidate.selfDistance < best.selfDistance then best = candidate end
                    else
                        if not best or candidate.screenDistance < best.screenDistance then best = candidate end
                    end
                end
            end
        end
        entry = best
    end

    if not entry then
        trackingRuntime.lastTarget = nil
        trackingRuntime.heldTarget = nil
        trackingRuntime.stage = "noCandidate"
        return nil
    end
    trackingRuntime.stats.candidates = trackingRuntime.stats.candidates + 1
    trackingRuntime.stage = "ok"
    trackingRuntime.lastTarget = { entity = entry.entity, part = entry.part }
    trackingRuntime.heldTarget = { entity = entry.entity }
    local aimPosition = predictAimPosition(camera, entry.entity, entry.part, info.projectileSpeed, info.projectileGravity)
        or entry.part.Position
    local camDelta = aimPosition - camPos
    return {
        aimPosition = aimPosition,
        origin = camPos,
        direction = (camDelta.Magnitude > 0.001) and camDelta.Unit or camera.CFrame.LookVector,
        entity = entry.entity,
        partName = entry.part and entry.part.Name or nil,
        targetUserId = userIdOf(entry.entity),
        targetName = nameOf(entry.entity, userIdOf(entry.entity)),
    }
end

local function getTrackingState()
    local now = os.clock()
    if trackingCache.data and (now - trackingCache.at) < 0.06 then
        return trackingCache.data
    end
    local data = nil
    if Config.TRACKING == true then
        local ok, result = pcall(getTrackingTarget)
        if ok then
            data = result
            if not result then trackingRuntime.stage = trackingRuntime.stage or "noCandidate" end
        else
            trackingRuntime.lastError = "tracking: " .. tostring(result)
        end
    end
    trackingCache.at = now
    trackingCache.data = data
    return data
end

-- 静默瞄准与子弹追踪共用同一条「出站报文 + 相机射线重定向」通道：
-- 任一开启都让本地弹道、命中上报与 Shot 方向一致，服务端才不会拒包（InvalidShotAim）。
local function getActiveAimState()
    if Config.SILENT_AIM == true then
        local state = getSilentAimState()
        if state then return state end
    end
    if Config.TRACKING == true then
        local ok, state = pcall(getTrackingState)
        if ok and state then return state end
    end
    -- 受击盒吸附：自瞄/静默/追踪都没有目标时兜底，纯手动瞄准打盒子也会改道到身体。
    -- 由 ENEMY_RANGE_ASSIST 单独控制，关掉后弹道完全跟随准星。
    if Config.ENEMY_RANGE_ON == true and Config.ENEMY_RANGE_ASSIST ~= false then
        local ok, state = pcall(getBoxAssistState)
        if ok and state then return state end
    end
    -- 头部受击盒吸附：独立于敌人范围，只吸附头部盒 → 真实头部
    if Config.HEAD_RANGE_ON == true and Config.HEAD_RANGE_ASSIST ~= false then
        local ok, state = pcall(getBoxAssistState)
        if ok and state then return state end
    end
    return nil
end

local function refreshTrackingCharacters()
    local now = os.clock()
    if now - trackingRuntime.characterAt < 0.25 then return end
    trackingRuntime.characterAt = now
    local enemies, allies = {}, {}
    local localEntity = getLocalEntity()
    local localTeam = teamOf(LocalPlayer.UserId)
    local ok, entities = pcall(getAllEntities)
    if ok and type(entities) == "table" then
        for _, entity in pairs(entities) do
            local character = entity.Character
            if character and character.Parent then
                local ally = entity == localEntity
                if not ally and localTeam ~= nil then
                    -- 这份名单只给子弹过滤用（穿墙 / 无视队友），所以按队伍硬性分类：
                    -- 队友不进入 Include 名单，否则穿墙时子弹会穿过对手打到队友身上。
                    local otherTeam = teamOf(userIdOf(entity))
                    if otherTeam ~= nil and otherTeam == localTeam then ally = true end
                end
                if ally then
                    table.insert(allies, character)
                else
                    table.insert(enemies, character)
                end
            end
        end
    end
    trackingRuntime.characters = enemies
    trackingRuntime.allies = allies
end

-- 子弹碰撞过滤（queryParams hook 用）：只做「无视队友碰撞箱」——
-- 保持 Exclude，把队友角色也加进去（队友不再挡子弹）。
-- queryParams 返回的 RaycastParams 会被游戏缓存复用，所以第一次见到时快照原始
-- FilterType / FilterDescendantsInstances，之后每次按当前开关重新计算并写回。
local shotFilterRuntime = {
    hook = false,
    hooked = {},
    hookCount = 0,
    calls = 0,
    base = setmetatable({}, { __mode = "k" }),
    last = nil,
    lastError = nil,
    appliedAlly = false,
    appliedPierce = false,
}

local function captureShotFilterBase(params, shooter)
    local snap = shotFilterRuntime.base[params]
    if snap then return snap end
    local filterType = params.FilterType
    local list = nil
    if filterType == Enum.RaycastFilterType.Include then
        -- 缓存对象可能被旧版穿墙逻辑改成了 Include：按原逻辑重建 Exclude 基线
        filterType = Enum.RaycastFilterType.Exclude
        list = {}
        if typeof(shooter) == "Instance" then table.insert(list, shooter) end
        if typeof(shooter) == "Instance" then
            local screen = shooter:FindFirstChild("ActiveScreen")
            if screen and screen:IsA("ObjectValue") and screen.Value then
                table.insert(list, screen.Value)
            end
        end
        local world = workspace:FindFirstChild("World")
        if world then
            local effects = world:FindFirstChild("Effects")
            if effects then table.insert(list, effects) end
        end
    else
        local current = params.FilterDescendantsInstances
        list = type(current) == "table" and table.clone(current) or {}
    end
    snap = { filterType = filterType, list = list }
    shotFilterRuntime.base[params] = snap
    return snap
end

local function applyShotFilter(params, shooter)
    if typeof(params) ~= "RaycastParams" then return false end
    local snap = captureShotFilterBase(params, shooter)
    -- 子弹穿墙：把过滤改成「只认敌人角色」。queryParams 返回的同一个 RaycastParams
    -- 同时被两条路径使用 —— hitscan（SniperRifle / AntiMaterialRifle 在 Predict 里
    -- 直接 workspace:Raycast）和投射物（shot.Params 在 updateShot 每帧 Raycast）——
    -- 所以在这一层把过滤换成 Include 敌人，两条路径都穿墙；队友/地形自然被忽略。
    if Config.BULLET_PIERCE == true then
        refreshTrackingCharacters()
        local enemies = trackingRuntime.characters or {}
        if #enemies > 0 then
            params.FilterType = Enum.RaycastFilterType.Include
            params.FilterDescendantsInstances = table.clone(enemies)
            shotFilterRuntime.appliedPierce = true
            shotFilterRuntime.appliedAlly = false
            shotFilterRuntime.last = { pierce = true, ally = false, count = #enemies }
            return true
        end
    end
    shotFilterRuntime.appliedPierce = false
    local ignoreAlly = Config.IGNORE_ALLY_HITBOX == true
    if not ignoreAlly then
        params.FilterType = snap.filterType
        params.FilterDescendantsInstances = snap.list
        shotFilterRuntime.appliedAlly = false
        shotFilterRuntime.last = { ally = false, count = #snap.list }
        return false
    end
    refreshTrackingCharacters()
    params.FilterType = snap.filterType
    local list = table.clone(snap.list)
    for _, character in ipairs(trackingRuntime.allies or {}) do
        if not table.find(list, character) then table.insert(list, character) end
    end
    params.FilterDescendantsInstances = list
    shotFilterRuntime.appliedAlly = true
    shotFilterRuntime.last = { ally = true, count = #list }
    return true
end

-- 子弹追踪的拦截方向求解：以子弹的「出膛原点 + 已飞行时间」为基准。
-- 引擎的 updateShot 每帧按
--   pos(T) = Origin + Direction * Speed * T + Y * (Gravity * T * T * 0.5)
-- 重新计算子弹位置（T = GetServerTimeNow() - shot.Started），改 Direction 后
-- 整条弹道都会绕 Origin 转动。所以这里解的是「在绝对时间 T 时子弹正好落到
-- 目标提前点上」的方向：
--   |target(dt) - Origin - halfGravity*T²| = Speed*T,  T = elapsed + dt
-- 旧实现以 LastPosition 为原点解，又按 |target+0.5*g*t²-O| 把重力加在目标上，
-- 两者都和引擎公式对不上，方向每改一次子弹就被挪走一段，移动目标命中率很差。
local function solveShotAim(shot, entity, part)
    if not part or not part.Parent then return nil end
    local origin = shot.Origin
    local speed = tonumber(shot.Speed)
    if typeof(origin) ~= "Vector3" or not speed or speed <= 0 then return nil end
    local started = tonumber(shot.Started)
    if not started then return nil end
    local gravity = tonumber(shot.Gravity) or 0
    local halfGravity = Vector3.new(0, gravity * 0.5, 0)
    local elapsed = math.max(0, workspace:GetServerTimeNow() - started)
    local position = part.Position
    local velocity = getSmoothedVelocity(entity, part)
    local function targetAt(dt)
        return position + velocity * dt
    end
    local function travelError(dt)
        local total = elapsed + dt
        return (targetAt(dt) - origin - halfGravity * (total * total)).Magnitude - speed * total
    end
    local dt = nil
    if travelError(0) <= 0 then
        dt = 0
    else
        local lo, hi = 0, nil
        local step = 0.02
        local previous = 0
        local t = step
        while t <= 3 do
            if travelError(t) <= 0 then
                lo, hi = previous, t
                break
            end
            previous = t
            t = t + step
        end
        if hi then
            for _ = 1, 14 do
                local mid = (lo + hi) * 0.5
                if travelError(mid) <= 0 then hi = mid else lo = mid end
            end
            dt = (lo + hi) * 0.5
        else
            dt = math.clamp((position - origin).Magnitude / speed - elapsed, 0, 3)
        end
    end
    local total = elapsed + dt
    local delta = targetAt(dt) - origin - halfGravity * (total * total)
    if delta.Magnitude < 0.0001 then return nil end
    return delta.Unit
end

local function steerShot(shot)
    if type(shot) ~= "table" then return end
    local tracking = trackingRuntime.active == true
    if not tracking then return end
    if shot.Released or shot.Finished or shot.ConfirmedPosition or shot.StopAfterFrame then return end
    local origin = shot.Origin
    local lastPosition = shot.LastPosition
    if typeof(origin) ~= "Vector3" or typeof(lastPosition) ~= "Vector3" then return end
    -- 只处理本地打出的子弹：出膛点贴在本地角色附近
    local localCharacter = trackingRuntime.localCharacter
    if not localCharacter or not localCharacter.Parent then return end
    local root = localCharacter.PrimaryPart or localCharacter:FindFirstChild("HumanoidRootPart")
    if not root then return end
    if (origin - root.Position).Magnitude > 16 then return end

    if tracking then
        local target = trackingRuntime.lastTarget
        local direction = nil
        -- 墙后检测：射出的每一帧都复核一次视线，目标刚被掩体挡住就不再把子弹弯过去，
        -- 否则会出现「子弹追到墙里、有击中提示却不掉血」的假命中。
        local blocked = false
        if Config.TRACKING_WALL_CHECK == true and target and target.part and target.part.Parent then
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            local filter = { localCharacter }
            if target.entity and target.entity.Character then table.insert(filter, target.entity.Character) end
            params.FilterDescendantsInstances = filter
            params.RespectCanCollide = false
            local delta = target.part.Position - origin
            if delta.Magnitude > 0.01 then
                local hit = workspace:Raycast(origin, delta, params)
                blocked = hit ~= nil
            end
        end
        if blocked then
            trackingRuntime.blockedSkips = (trackingRuntime.blockedSkips or 0) + 1
        elseif target and target.part and target.part.Parent then
            direction = solveShotAim(shot, target.entity, target.part)
        end
        if typeof(direction) ~= "Vector3" and typeof(trackingRuntime.aimPosition) == "Vector3" then
            -- 拿不到目标时退回相机提前量，但同样按出膛原点换算方向（不能用 LastPosition）
            local delta = trackingRuntime.aimPosition - origin
            if delta.Magnitude > 0.05 then direction = delta.Unit end
        end
        if typeof(direction) == "Vector3" then
            local current = shot.Direction
            -- 只做前向弯曲，已经飞到目标身后的子弹不再拉回，避免轨迹反向
            if typeof(current) ~= "Vector3" or current:Dot(direction) > 0 then
                shot.Direction = direction
                trackingRuntime.steered = trackingRuntime.steered + 1
            end
        end
    end
end

local function findUpdateShotFunctions()
    local found = {}
    if type(getgc) ~= "function" then return found end
    for _, value in ipairs(getgc(true)) do
        if type(value) == "function" and not trackingRuntime.hookSet[value] then
            local ok, name = pcall(debug.info, value, "n")
            if ok and name == "updateShot" then
                -- 真正的 updateShot 捕获 10 个 upvalue；同名的 3-upvalue 副本
                -- 不会被调用（这正是之前 hookCalls 恒为 0 的原因）。
                local ups = debug.getupvalues and debug.getupvalues(value)
                if not ups or #ups >= 8 then
                    found[#found + 1] = value
                end
            end
        end
    end
    return found
end

local function installTrackingHook()
    if trackingRuntime.hook then return true end
    local list = {}
    for _ = 1, 6 do
        list = findUpdateShotFunctions()
        if #list > 0 then break end
        task.wait(0.12)
    end
    if #list == 0 then
        trackingRuntime.lastError = "updateShot not found"
        task.delay(2, function()
            if not trackingRuntime.hook then pcall(installTrackingHook) end
        end)
        return false
    end
    local hooked = 0
    for _, fn in ipairs(list) do
        if not trackingRuntime.hookSet[fn] then
            local cloned = nil
            local okInstall = pcall(function()
                cloned = clonefunction(fn)
                hookfunction(fn, function(shot, request, now)
                    trackingRuntime.hookCalls = (trackingRuntime.hookCalls or 0) + 1
                    if trackingRuntime.hookCalls <= 3 then
                        local info = {}
                        if type(shot) == "table" then
                            for k, v in pairs(shot) do info[#info + 1] = tostring(k) .. "=" .. typeof(v) end
                        else
                            info[1] = "shotType=" .. typeof(shot)
                        end
                        trackingRuntime.shotProbe = table.concat(info, ",")
                    end
                    pcall(steerShot, shot)
                    return cloned(shot, request, now)
                end)
            end)
            if okInstall and cloned then
                trackingRuntime.hookSet[fn] = { fn = fn, cloned = cloned }
                trackingRuntime.hooks[#trackingRuntime.hooks + 1] = fn
                hooked = hooked + 1
            end
        end
    end
    if hooked == 0 then
        trackingRuntime.lastError = "hookfunction failed"
        return false
    end
    trackingRuntime.hook = true
    trackingRuntime.hookCount = #trackingRuntime.hooks
    return true
end

local function cleanupTrackingHook()
    if not trackingRuntime.hook then return end
    for _, entry in pairs(trackingRuntime.hookSet) do
        pcall(function() replacefunction(entry.fn, entry.cloned) end)
    end
    trackingRuntime.hook = false
end

-- 子弹碰撞过滤 hook：ProjectilePresentation 内部的 queryParams。
-- 它返回的 RaycastParams 同时用于：
--   投射物：shot.Params（updateShot 每帧 Raycast）
--   hitscan（SniperRifle / AntiMaterialRifle）：Predict 里的直射线 Raycast
-- 所以在这一层改过滤，穿墙对 hitscan 也生效；队友角色也能在这里排除。
local function findQueryParamsFunctions()
    local found = {}
    if type(getgc) ~= "function" then return found end
    for _, value in ipairs(getgc(true)) do
        if type(value) == "function" and not shotFilterRuntime.hooked[value] then
            local ok, name = pcall(debug.info, value, "n")
            if ok and name == "queryParams" then
                local ups = debug.getupvalues and debug.getupvalues(value)
                if not ups or #ups >= 8 then
                    found[#found + 1] = value
                end
            end
        end
    end
    return found
end

local function installShotFilterHook()
    if shotFilterRuntime.hook then return true end
    local list = findQueryParamsFunctions()
    if #list == 0 then
        shotFilterRuntime.lastError = "queryParams not found"
        task.delay(2, function()
            if not shotFilterRuntime.hook then pcall(installShotFilterHook) end
        end)
        return false
    end
    local hooked = 0
    for _, fn in ipairs(list) do
        if not shotFilterRuntime.hooked[fn] then
            local cloned = nil
            local okInstall = pcall(function()
                cloned = clonefunction(fn)
                hookfunction(fn, function(shooter, variant, ...)
                    local params = cloned(shooter, variant, ...)
                    shotFilterRuntime.calls = shotFilterRuntime.calls + 1
                    if variant == nil then
                        local okApply, err = pcall(applyShotFilter, params, shooter)
                        if not okApply then shotFilterRuntime.lastError = tostring(err) end
                    end
                    return params
                end)
            end)
            if okInstall and cloned then
                shotFilterRuntime.hooked[fn] = { fn = fn, cloned = cloned }
                shotFilterRuntime.hookCount = shotFilterRuntime.hookCount + 1
                hooked = hooked + 1
            end
        end
    end
    if hooked == 0 then
        shotFilterRuntime.lastError = "hookfunction failed"
        return false
    end
    shotFilterRuntime.hook = true
    return true
end

local function cleanupShotFilterHook()
    if not shotFilterRuntime.hook then return end
    for _, entry in pairs(shotFilterRuntime.hooked) do
        pcall(function() replacefunction(entry.fn, entry.cloned) end)
    end
    -- 还原被改过的缓存 RaycastParams，避免卸载后子弹仍然穿墙
    for params, snap in pairs(shotFilterRuntime.base) do
        pcall(function()
            params.FilterType = snap.filterType
            params.FilterDescendantsInstances = snap.list
        end)
    end
    shotFilterRuntime.hook = false
    shotFilterRuntime.appliedAlly = false
end

-- 让每条 WeaponAim 上报都指向静默目标（含游戏自身 0.12s keepalive），
-- 否则服务端会用相机真实方向校验 Shot，导致 InvalidShotAim 拒绝。
local function handleAimReport(payload)
    if type(payload) ~= "table" then return end
    local state = getActiveAimState()
    if not state then return end
    -- 用这次上报自带的相机原点算方向，保证 Origin / Pitch / Yaw 三者自洽
    local origin = payload.Origin
    if typeof(origin) ~= "Vector3" then origin = state.origin end
    local delta = state.aimPosition - origin
    if delta.Magnitude < 0.0001 then return end
    local dir = delta.Unit
    payload.Pitch = math.round(math.asin(math.clamp(dir.Y, -1, 1)) / AIM_PITCH_STEP)
    payload.Yaw = math.round(math.atan2(-dir.X, -dir.Z) / AIM_YAW_STEP)
end

local function handleOutgoingWeaponCommand(payload)
    if type(payload) ~= "table" then return end
    if not isShotAction(payload.Action) then
        -- 近战攻击指令（Attack / Heavy / 数字动作码）：记下时间，供「近战仅在攻击时锁定」使用
        local action = payload.Action
        local text = typeof(action) == "EnumItem" and action.Name or tostring(action)
        if text == "Attack" or text == "AttackLeft" or text == "Heavy" or text == "2" or text == "3" then
            meleeCombatRuntime.lastAttackAt = os.clock()
        end
        return
    end

    local last = {
        at = os.clock(),
        action = payload.Action,
        sequence = payload.Sequence,
        requestSequence = payload.RequestSequence,
        shotOrdinal = payload.ShotOrdinal,
        redirected = false,
    }
    featureRuntime.lastShot = last
    if typeof(payload.Origin) == "Vector3" then
        featureRuntime.lastShotOrigin = payload.Origin
        last.origin = { x = payload.Origin.X, y = payload.Origin.Y, z = payload.Origin.Z }
    end
    if not Config.SILENT_AIM and Config.TRACKING ~= true and Config.ENEMY_RANGE_ON ~= true and Config.HEAD_RANGE_ON ~= true then return end

    local ok, err = pcall(function()
        local state = getActiveAimState()
        if not state then return end
        -- 游戏的 Shot.Direction 是「枪口 origin -> AimPoint」的收敛方向
        -- （WeaponBallistics.GetConvergingDirection），不是相机 look；
        -- 服务端也会校验方向与 AimPoint/原点的一致性，所以按枪口原点重算。
        local dir = state.direction
        local origin = payload.Origin
        if typeof(origin) == "Vector3" then
            local delta = state.aimPosition - origin
            if delta.Magnitude > 0.001 and delta:Dot(state.direction) > 0.0001 then
                dir = delta.Unit
            end
        end
        payload.Direction = dir
        -- 单枪口武器（如 Bolter）正常 Shot 的 AimPoint 恒为 nil
        -- （ProjectilePresentation.Predict 中 `if not v1403 then v1402 = nil end`），
        -- 这里只在原包本来带 AimPoint（多枪口）时才写入，不再给单枪口补 AimPoint。
        if payload.AimPoint ~= nil then
            payload.AimPoint = state.aimPosition
        end
        last.redirected = true
        last.targetUserId = state.targetUserId
        last.targetName = state.targetName
        last.hitPart = state.partName
        last.assist = state.assist
        if state.assist == "range" then
            featureRuntime.boxAssistRedirects = (featureRuntime.boxAssistRedirects or 0) + 1
        elseif state.assist == "headrange" then
            featureRuntime.headRangeRedirects = (featureRuntime.headRangeRedirects or 0) + 1
        end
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

    -- hook WeaponAim.Fire：让游戏自身的 keepalive Aim 上报也指向静默目标。
    if NetworkClient and type(NetworkClient.WeaponAim) == "table"
        and type(NetworkClient.WeaponAim.Fire) == "function" then
        local event = NetworkClient.WeaponAim
        local original = event.Fire
        originalWeaponAimFire = original
        local function hookedAimFire(payload, ...)
            local ok, err = pcall(handleAimReport, payload)
            if not ok and not featureErrorWarned then
                featureErrorWarned = true
                warn("[LegionesHelper] silent aim hook error: " .. tostring(err))
            end
            return original(payload, ...)
        end
        local ok = pcall(function() event.Fire = hookedAimFire end)
        featureRuntime.aimHook = ok and event.Fire == hookedAimFire
    end

    -- 关键 hook：ProjectilePresentation.CameraAimPoint。
    -- 本作的命中伤害不是服务端按 Shot 方向判定，而是客户端弹道真正打到目标后
    -- 由 ProjectilePresentation.reportImpact 上报 WeaponHit。只改出站 Shot 的
    -- Direction 会让本地弹道仍沿相机飞，命中上报就落不到静默目标上（实测不掉血）。
    -- CameraAimPoint 返回的 (射向, 瞄准点) 同时喂给：
    --   Predict -> GetConvergingDirection -> 本地弹道方向 v1409
    --   Predict -> 返回 v1450.Direction -> WeaponController 组包 Shot.Direction
    -- 所以在这一层重定向，本地弹道、命中上报、出站报文三者天然一致。
    if ProjectilePresentation and type(ProjectilePresentation.CameraAimPoint) == "function" then
        local original = ProjectilePresentation.CameraAimPoint
        originalCameraAimPoint = original
        -- hookfunction 会替换 original 本身的实现，hook 内部再调 original 会无限递归，
        -- 因此转发目标放在 baseCall 里：hookfunction 模式用克隆体，表赋值模式用原函数。
        local baseCall = original
        local function hookedCameraAimPoint(camera, definition, paramsArg)
            local dir, aimPoint = baseCall(camera, definition, paramsArg)
            if not Config.SILENT_AIM and Config.TRACKING ~= true and Config.ENEMY_RANGE_ON ~= true and Config.HEAD_RANGE_ON ~= true then
                return dir, aimPoint
            end
            local ok, state = pcall(getActiveAimState)
            if not ok or not state then return dir, aimPoint end
            local cam = camera or workspace.CurrentCamera
            if not cam then return dir, aimPoint end
            local delta = state.aimPosition - cam.CFrame.Position
            if delta.Magnitude < 0.01 then return dir, aimPoint end
            featureRuntime.cameraAimRedirects = (featureRuntime.cameraAimRedirects or 0) + 1
            return delta.Unit, state.aimPosition
        end
        local ok = false
        if type(hookfunction) == "function" and type(clonefunction) == "function" then
            -- 模块表可能被 table.freeze，字段赋值不生效；优先用 hookfunction。
            ok = pcall(function()
                local cloned = clonefunction(original)
                hookfunction(original, hookedCameraAimPoint)
                baseCall = cloned
                clonedCameraAimPoint = cloned
            end)
            if ok then
                featureRuntime.cameraAimHookMode = "hookfunction"
            end
        end
        if not ok then
            ok = pcall(function()
                ProjectilePresentation.CameraAimPoint = hookedCameraAimPoint
            end)
            ok = ok and ProjectilePresentation.CameraAimPoint == hookedCameraAimPoint
            if ok then
                originalCameraAimPoint = original
                featureRuntime.cameraAimHookMode = "table"
            end
        end
        featureRuntime.cameraAimHook = ok == true
    end

    -- 无限子弹已移除：本地绕过弹药 getter 会污染射击时序并触发服务端
    -- 拒绝（InvalidShotAim / 无伤害），且服务端权威校验弹药，无法本地绕过。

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
    if featureRuntime.aimHook and NetworkClient and NetworkClient.WeaponAim then
        pcall(function()
            NetworkClient.WeaponAim.Fire = originalWeaponAimFire
        end)
        featureRuntime.aimHook = false
    end
    if featureRuntime.cameraAimHook and ProjectilePresentation and originalCameraAimPoint then
        pcall(function()
            if featureRuntime.cameraAimHookMode == "hookfunction" and type(replacefunction) == "function" then
                replacefunction(originalCameraAimPoint, clonedCameraAimPoint)
            else
                ProjectilePresentation.CameraAimPoint = originalCameraAimPoint
            end
        end)
        featureRuntime.cameraAimHook = false
        featureRuntime.cameraAimHookMode = nil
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
    pcall(cleanupTrackingHook)
    pcall(cleanupShotFilterHook)
    if teleportRuntime.unbind then pcall(teleportRuntime.unbind) end
    if moveRuntime.cleanup then pcall(moveRuntime.cleanup) end
end

-- 命中部位监视：包装网络层 WeaponHit.Fire，只记录命中部位名，
-- 用来确认静默瞄准是否真的打到头（而不是只改了方向）。
local hitMonitor = { hook = false, log = {} }

local function installHitMonitor()
    if hitMonitor.hook then return end
    if type(getgc) ~= "function" then return end
    local netTable = nil
    pcall(function()
        for _, obj in ipairs(getgc(true)) do
            if type(obj) == "table" then
                local okw, wh = pcall(function() return obj.WeaponHit end)
                if okw and type(wh) == "table" and type(wh.Fire) == "function" then
                    netTable = obj
                    break
                end
            end
        end
    end)
    if not netTable then return end
    local event = netTable.WeaponHit
    local original = event.Fire
    if type(original) ~= "function" then return end
    hitMonitor.netTable = netTable
    hitMonitor.original = original
    local function hookedHit(payload, ...)
        if type(payload) == "table" then
            local part = payload.HitPartName
            local uid = payload.TargetUserId
            local pos = payload.Position
            if type(payload.Target) == "table" then
                part = part or payload.Target.PartName
                uid = uid or payload.Target.UserId
            end
            if part ~= nil then
                local log = hitMonitor.log
                table.insert(log, tostring(part) .. "@" .. tostring(uid))
                if #log > 20 then table.remove(log, 1) end
                hitMonitor.lastHitPart = tostring(part)
                hitMonitor.lastHitUserId = uid
                hitMonitor.lastHitPosition = typeof(pos) == "Vector3" and { x = pos.X, y = pos.Y, z = pos.Z } or nil
            end
        end
        return original(payload, ...)
    end
    local ok = pcall(function() event.Fire = hookedHit end)
    if ok and event.Fire == hookedHit then hitMonitor.hook = true end
end

local function cleanupHitMonitor()
    if hitMonitor.hook and hitMonitor.netTable and hitMonitor.original then
        pcall(function() hitMonitor.netTable.WeaponHit.Fire = hitMonitor.original end)
        hitMonitor.hook = false
    end
end

-- 受击盒命中校正：子弹打到受击盒（敌人范围）时，客户端上报的命中点会落在盒子表面，
-- 距敌人真实身体很远，服务端的回溯几何校验会拒收（RangedHitConstants 的容差只有
-- 0.25~1.25 studs），表现为「命中却不掉血」。这里在 PackHitReport 打包之前，把上报
-- 位置改到沿弹道最靠近目标真实部位的点，并把部位名换回真实部位名，让服务端校验通过。
local hitFixRuntime = { hook = false, mode = nil, count = 0, fallbacks = 0, dropped = 0, last = nil, error = nil }

local function pointInPart(part, pos, margin)
    local ok, rel = pcall(function() return part.CFrame:PointToObjectSpace(pos) end)
    if not ok then return false end
    local half = part.Size * 0.5
    return math.abs(rel.X) <= half.X + margin
        and math.abs(rel.Y) <= half.Y + margin
        and math.abs(rel.Z) <= half.Z + margin
end

-- 命中点是否落在我们生成的受击盒里（用来判断这条上报是不是「打盒子」产生的）
local function pointInRangeBox(pos)
    if typeof(pos) ~= "Vector3" then return false end
    for _, runtime in ipairs({ enemyRangeRuntime.boxes, headRangeRuntime.boxes }) do
        for _, entry in pairs(runtime) do
            local box = entry and entry.box
            if box and box.Parent and pointInPart(box, pos, 0.2) then return true end
        end
    end
    return false
end

local function insideRealBody(character, pos)
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("BasePart") and not isRangeBoxPart(child) and pointInPart(child, pos, 1.0) then
            return child
        end
    end
    return nil
end

local function nearestRealPart(character, pos)
    local best, bestDist = nil, math.huge
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("BasePart") and not isRangeBoxPart(child) then
            local d = (child.Position - pos).Magnitude
            if d < bestDist then best, bestDist = child, d end
        end
    end
    return best
end

local function findEntityByUserId(uid)
    if type(uid) ~= "number" or uid == 0 then return nil end
    for _, entity in pairs(getAllEntities()) do
        if userIdOf(entity) == uid then return entity end
    end
    return nil
end

local function collectRangeBoxes()
    local set = {}
    for _, entry in pairs(enemyRangeRuntime.boxes) do
        if entry.box then table.insert(set, entry.box) end
    end
    for _, entry in pairs(headRangeRuntime.boxes) do
        if entry.box then table.insert(set, entry.box) end
    end
    return set
end

local function fixBoxHitReport(report)
    if type(report) ~= "table" then return "keep" end
    if Config.ENEMY_RANGE_ON ~= true and Config.HEAD_RANGE_ON ~= true then return "keep" end
    local uid = report.TargetUserId
    if type(uid) ~= "number" or uid == 0 then return "keep" end
    local pos = report.Position
    if typeof(pos) ~= "Vector3" then return "keep" end
    local partName = report.HitPartName
    -- 只处理「打我们自己的受击盒」产生的上报；正常打在身体上的命中一律放行
    local fromBox = pointInRangeBox(pos)
        or (type(partName) == "string" and string.find(partName, "RangeBox") ~= nil)
    if not fromBox then return "keep" end
    local entity = findEntityByUserId(uid)
    if not entity then return "drop" end
    local character = entity.Character
    if not character or not character.Parent then return "drop" end
    -- 命中点本身就落在敌人真实身体上：不干预
    if insideRealBody(character, pos) then return "keep" end
    local realPart = (type(partName) == "string" and findBodyPart(character, partName)) or nearestRealPart(character, pos)
    if not realPart then return "keep" end
    local fromDist = (pos - realPart.Position).Magnitude
    local origin = featureRuntime.lastShotOrigin
    if typeof(origin) == "Vector3" then
        local ray = pos - origin
        if ray.Magnitude > 0.5 then
            local dir = ray.Unit
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            local filter = collectRangeBoxes()
            local localEntity = getLocalEntity()
            if localEntity and localEntity.Character then table.insert(filter, localEntity.Character) end
            params.FilterDescendantsInstances = filter
            local okr, res = pcall(function() return workspace:Raycast(origin, dir * (ray.Magnitude + 16), params) end)
            local blockedAt = nil
            if okr and res and res.Instance and res.Instance.Parent then
                if res.Instance:IsDescendantOf(character) and res.Instance:IsA("BasePart") and not isRangeBoxPart(res.Instance) then
                    -- 弹道本来就会打到真实身体：把上报点换成那个真实命中点
                    report.Position = res.Position
                    report.Normal = res.Normal
                    report.HitPartName = res.Instance.Name
                    hitFixRuntime.count = hitFixRuntime.count + 1
                    hitFixRuntime.last = { mode = "ray", uid = uid, to = res.Instance.Name, dist = fromDist, from = { x = pos.X, y = pos.Y, z = pos.Z } }
                    return "keep"
                end
                blockedAt = (res.Position - origin).Magnitude
            end
            -- 弹道本身打不到真实身体：取弹道上最靠近真实部位中心的点，仍在服务端容差内、
            -- 且弹道到达该点之前没有被掩体挡住，才接受
            local t = (realPart.Position - origin):Dot(dir)
            if t > 0 and (blockedAt == nil or t <= blockedAt) then
                local onRay = origin + dir * t
                local lateral = (onRay - realPart.Position).Magnitude
                if lateral <= 1.0 then
                    report.Position = onRay
                    report.HitPartName = realPart.Name
                    hitFixRuntime.count = hitFixRuntime.count + 1
                    hitFixRuntime.last = { mode = "ray-clamped", uid = uid, to = realPart.Name, dist = fromDist, lateral = lateral, from = { x = pos.X, y = pos.Y, z = pos.Z } }
                    return "keep"
                end
            end
        end
    end
    -- 兜底：这条命中无法自洽 —— 弹道到不了真实身体（或中间隔着掩体），改报只会被服务端
    -- 几何校验拒收，客户端却会弹出击中提示，表现就是「敌人躲在掩体后有击中提示但不掉血」。
    -- 这种上报直接丢弃：既不发网络、也不显示命中提示。
    hitFixRuntime.fallbacks = hitFixRuntime.fallbacks + 1
    hitFixRuntime.last = {
        mode = "drop",
        uid = uid,
        to = realPart.Name,
        dist = fromDist,
        blockedAt = blockedAt,
        from = { x = pos.X, y = pos.Y, z = pos.Z },
    }
    return "drop"
end

local function installHitReportFix()
    if hitFixRuntime.hook then return end
    if not ProjectileVisual or type(ProjectileVisual.PackHitReport) ~= "function" then return end
    local original = ProjectileVisual.PackHitReport
    hitFixRuntime.original = original
    local baseCall = original
    local function hookedPackHitReport(report, ...)
        if type(report) == "table" then
            hitFixRuntime.reportCount = (hitFixRuntime.reportCount or 0) + 1
            local p = report.Position
            hitFixRuntime.lastReport = {
                userId = report.TargetUserId,
                part = report.HitPartName,
                pos = typeof(p) == "Vector3" and { x = p.X, y = p.Y, z = p.Z } or nil,
                at = os.clock(),
            }
        end
        local ok, result = pcall(fixBoxHitReport, report)
        if not ok then
            hitFixRuntime.error = tostring(result)
        elseif result == "drop" then
            -- 丢弃：不发上报、不弹命中提示（服务端本来也会拒收）
            hitFixRuntime.dropped = hitFixRuntime.dropped + 1
            return
        end
        return baseCall(report, ...)
    end
    if type(hookfunction) == "function" and type(clonefunction) == "function" then
        local ok = pcall(function()
            local cloned = clonefunction(original)
            hookfunction(original, hookedPackHitReport)
            baseCall = cloned
            hitFixRuntime.cloned = cloned
        end)
        if ok then
            hitFixRuntime.hook = true
            hitFixRuntime.mode = "hookfunction"
            return
        end
    end
    local ok2 = pcall(function() ProjectileVisual.PackHitReport = hookedPackHitReport end)
    if ok2 and ProjectileVisual.PackHitReport == hookedPackHitReport then
        hitFixRuntime.hook = true
        hitFixRuntime.mode = "table"
    end
end

local function cleanupHitReportFix()
    if not hitFixRuntime.hook then return end
    pcall(function()
        if hitFixRuntime.mode == "hookfunction" and hitFixRuntime.original and hitFixRuntime.cloned
            and type(replacefunction) == "function" then
            replacefunction(hitFixRuntime.original, hitFixRuntime.cloned)
        elseif ProjectileVisual and hitFixRuntime.original then
            ProjectileVisual.PackHitReport = hitFixRuntime.original
        end
    end)
    hitFixRuntime.hook = false
    hitFixRuntime.mode = nil
end

installFeatureRuntime()
pcall(installHitMonitor)
pcall(installHitReportFix)
pcall(installTrackingHook)
pcall(installShotFilterHook)

local moveRuntime = {
    hooked = {},
    hook = false,
    hookCount = 0,
    retryAt = 0,
}

local function getFeatureDebug()
    return {
        silentAimEnabled = Config.SILENT_AIM == true,
        silentAimHook = featureRuntime.silentAimHook,
        aimHook = featureRuntime.aimHook,
        cameraAimHook = featureRuntime.cameraAimHook,
        cameraAimHookMode = featureRuntime.cameraAimHookMode,
        cameraAimRedirects = featureRuntime.cameraAimRedirects,
        hitMonitor = hitMonitor.hook,
        lastHitPart = hitMonitor.lastHitPart,
        lastHitUserId = hitMonitor.lastHitUserId,
        lastHitPosition = hitMonitor.lastHitPosition,
        hitParts = table.concat(hitMonitor.log, ","),
        headshotMultiplier = (function()
            local entity = getLocalEntity()
            local info = entity and getWeaponInfo(entity)
            local ranged = info and info.definition and info.definition.Ranged
            if type(ranged) == "table" then return ranged.HeadshotMultiplier end
            return nil
        end)(),
        silentFov = Config.SILENT_FOV,
        headChance = Config.HIT_HEAD_CHANCE,
        highJumpEnabled = Config.HIGH_JUMP == true,
        jumpPowerMult = Config.JUMP_POWER_MULT,
        noDashCooldownEnabled = Config.NO_DASH_COOLDOWN == true,
        dashCooldownHook = featureRuntime.dashCooldownHook,
        dashCooldownTable = dashCooldownTable ~= nil,
        silentRedirects = featureRuntime.silentRedirects,
        lastShot = featureRuntime.lastShot,
        currentDashReadyAt = dashCooldownTable and dashCooldownTable.Dash or nil,
        playerJumpPower = CharacterMovementConstants and CharacterMovementConstants.PlayerJumpPower or nil,
        visiblePartAim = Config.VISIBLE_PART_AIM == true,
        trackingEnabled = Config.TRACKING == true,
        trackingHook = trackingRuntime.hook,
        trackingActive = trackingRuntime.active == true,
        trackingSteered = trackingRuntime.steered,
        trackingPart = Config.TRACKING_PART,
        trackingTarget = trackingRuntime.aimPosition ~= nil,
        trackingTargetName = trackingCache.data and trackingCache.data.targetName or nil,
        trackingTargetUserId = trackingCache.data and trackingCache.data.targetUserId or nil,
        trackingPartName = trackingCache.data and trackingCache.data.partName or nil,
        trackingWallCheck = Config.TRACKING_WALL_CHECK == true,
        trackingExposedOnly = Config.TRACKING_EXPOSED_ONLY == true,
        trackingBlocked = trackingRuntime.stats and trackingRuntime.stats.blocked or 0,
        trackingBlockedSkips = trackingRuntime.blockedSkips or 0,
        trackingHeld = trackingRuntime.heldTarget ~= nil,
        trackingSession = trackingRuntime.session or 0,
        trackingAimed = trackingRuntime.wasAimed == true,
        hookCalls = trackingRuntime.hookCalls or 0,
        hookCount = trackingRuntime.hookCount or 0,
        shotProbe = trackingRuntime.shotProbe or "",
        ignoreAllyHitbox = Config.IGNORE_ALLY_HITBOX == true,
        bulletPierce = Config.BULLET_PIERCE == true,
        shotFilterAppliedPierce = shotFilterRuntime.appliedPierce,
        hitFixDropped = hitFixRuntime.dropped or 0,
        hitFixCount = hitFixRuntime.count or 0,
        hitFixLast = hitFixRuntime.last,
        homeKey = Config.HOME_KEY,
        homeHold = Config.HOME_HOLD,
        tpKey = Config.TP_KEY,
        homeKeyCount = teleportRuntime.homeCount or 0,
        tpKeyCount = teleportRuntime.tpCount or 0,
        teleportLast = teleportRuntime.last,
        teleportLastError = teleportRuntime.lastError,
        speedOn = Config.SPEED_ON == true,
        speedMult = Config.SPEED_MULT,
        speedApplied = moveRuntime.speedApplied or 0,
        speedCalls = moveRuntime.speedCalls or 0,
        speedLastBase = moveRuntime.lastBaseSpeed,
        noclipOn = Config.NOCLIP_ON == true,
        noclipSkips = moveRuntime.noclipSkips or 0,
        flyOn = Config.FLY_ON == true,
        flyTicks = moveRuntime.flyTicks or 0,
        flySpeed = Config.FLY_SPEED,
        moveHook = moveRuntime.hook,
        moveHookCount = moveRuntime.hookCount or 0,
        moveLastError = moveRuntime.lastError,
        shotFilterHook = shotFilterRuntime.hook,
        shotFilterHookCount = shotFilterRuntime.hookCount or 0,
        shotFilterCalls = shotFilterRuntime.calls or 0,
        shotFilterAppliedAlly = shotFilterRuntime.appliedAlly,
        shotFilterLast = shotFilterRuntime.last,
        shotFilterError = shotFilterRuntime.lastError,
        boxAssistBlocked = boxAssistCache.blocked or 0,
        meleeAttackOnly = Config.MELEE_AIM_ATTACK_ONLY ~= false,
        meleeAttacking = meleeCombatRuntime.attacking == true,
        autoHomeOn = Config.AUTO_HOME_ON == true,
        autoHomePercent = Config.AUTO_HOME_PERCENT,
        autoHomeIncludeArmour = Config.AUTO_HOME_INCLUDE_ARMOUR ~= false,
        autoHomeCount = homeRuntime.count or 0,
        autoHomeSpawn = homeRuntime.spawn and homeRuntime.spawn.Name or nil,
        autoHomeUsedThisLife = homeRuntime.usedThisLife == true,
        autoHomeLife = homeRuntime.life or 0,
        autoHomeAnchor = homeRuntime.lifeSpawnPos and tostring(homeRuntime.lifeSpawnPos) or nil,
        autoHomeError = homeRuntime.lastError,
        autoHomeChecks = homeRuntime.checks or 0,
        autoHomeMinPercent = homeRuntime.minPercent,
        autoHomeLastPercent = homeRuntime.lastPercent,
        autoHomeReason = homeRuntime.lastReason,
        headRangeOn = Config.HEAD_RANGE_ON == true,
        headRange = Config.HEAD_RANGE,
        headRangeAssist = Config.HEAD_RANGE_ASSIST ~= false,
        headRangeShow = Config.HEAD_RANGE_SHOW ~= false,
        headRangeTransparency = Config.HEAD_RANGE_TRANSPARENCY,
        headRangeBoxes = headRangeRuntime.count,
        headRangeRedirects = featureRuntime.headRangeRedirects or 0,
        enemyRangeOn = Config.ENEMY_RANGE_ON == true,
        enemyRange = Config.ENEMY_RANGE,
        enemyRangeAssist = Config.ENEMY_RANGE_ASSIST ~= false,
        enemyRangeBoxes = enemyRangeRuntime.count,
        boxAssistHits = boxAssistCache.hits,
        boxAssistRedirects = featureRuntime.boxAssistRedirects or 0,
        hitReportFix = hitFixRuntime.hook,
        hitReportFixMode = hitFixRuntime.mode,
        hitReportFixCount = hitFixRuntime.count,
        hitReportFallbacks = hitFixRuntime.fallbacks,
        hitReportFixError = hitFixRuntime.error,
        hitReportFixLast = hitFixRuntime.last,
        hitReportCount = hitFixRuntime.reportCount or 0,
        lastHitReport = hitFixRuntime.lastReport,
        rangeCircleShow = Config.RANGE_CIRCLE_SHOW == true,
        rangeCircleTransparency = Config.RANGE_CIRCLE_TRANSPARENCY,
        trackingError = trackingRuntime.lastError,
        trackingStage = trackingRuntime.stage,
        trackingStats = trackingRuntime.stats,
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
    if localAlive then
        weaponInfo = getWeaponInfo(localEntity)
        if Config.AIM then
            aimReady = getAimReady(localEntity)
        end
    end
    local meleeMode = getMeleeFreeAim(aimReady, weaponInfo)
    -- 独立近战自瞄：装备近战且未开镜时由它接管，不看“启用自瞄”/开镜限制/静默瞄准
    local meleeFreeMode = localAlive and weaponInfo ~= nil and weaponInfo.equipped ~= false
        and weaponInfo.isMelee == true and weaponInfo.aimed ~= true and Config.MELEE_AIM ~= false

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

    -- FOV 圈：静默开时画静默 FOV（黄色），否则画当前自瞄 FOV（青色）。
    -- 不再要求 aimReady，方便随时直观看到生效范围。
    local showFov = Config.SHOW_FOV ~= false
    local aimRadius = meleeFreeMode
        and (tonumber(Config.MELEE_FOV) or 300)
        or getAimFov(meleeMode)
    local silentFov = tonumber(Config.SILENT_FOV) or 500
    -- 普通自瞄圈与「仅开镜生效」绑定：AIM_ADS_ONLY 开着时没开镜就不画（近战独立自瞄不受限）。
    local aimAllowed = localAlive and (Config.AIM == true or meleeFreeMode)
    if aimAllowed and meleeFreeMode ~= true and Config.AIM_ADS_ONLY == true then
        aimAllowed = weaponInfo ~= nil and weaponInfo.equipped ~= false
            and (weaponInfo.isMelee == true or weaponInfo.aimed == true)
    end
    local aimCircleOn = showFov and aimAllowed
    -- 静默圈跟静默瞄准的生效条件完全绑定：仅开镜生效时，没开镜就不画（近战不设限）。
    local silentAllowed = Config.SILENT_AIM == true and localAlive
        and weaponInfo ~= nil and weaponInfo.equipped ~= false
        and (weaponInfo.isMelee == true or Config.AIM_ADS_ONLY ~= true or weaponInfo.aimed == true)
    local silentCircleOn = showFov and silentAllowed
    fovCircle.Visible = aimCircleOn
    if aimCircleOn then
        fovCircle.Position = center
        fovCircle.Radius = math.max(4, aimRadius)
    end
    silentCircle.Visible = silentCircleOn
    if silentCircleOn then
        silentCircle.Position = center
        silentCircle.Radius = math.max(4, silentFov)
    end
    -- 子弹追踪：刷新运行时状态（是否生效 / 锁定点 / 本地角色），并画追踪 FOV 圈
    trackingRuntime.localCharacter = localAlive and localEntity and localEntity.Character or nil
    local trackingAllowed = Config.TRACKING == true and localAlive
        and weaponInfo ~= nil and weaponInfo.equipped ~= false and weaponInfo.isMelee ~= true
        and (Config.TRACKING_ADS_ONLY == false or weaponInfo.aimed == true)
    local trackingState = trackingAllowed and getTrackingState() or nil
    trackingRuntime.active = trackingState ~= nil
    trackingRuntime.aimPosition = trackingState and trackingState.aimPosition or nil
    local trackCircleOn = showFov and trackingAllowed
    trackCircle.Visible = trackCircleOn
    if trackCircleOn then
        trackCircle.Position = center
        trackCircle.Radius = math.max(4, tonumber(Config.TRACKING_FOV) or 300)
    end
    -- 敌人受击盒：开启后在存活敌人周围生成/更新透明方块（同时扩大受击面积）
    local rangeOk, rangeErr = pcall(updateEnemyRange, localAlive and localEntity or nil)
    if not rangeOk and not rangeErrorWarned then
        rangeErrorWarned = true
        warn("[LegionesHelper] enemy range error: " .. tostring(rangeErr))
    end
    pcall(updateAutoHome, localAlive and localEntity or nil)
    local headRangeOk, headRangeErr = pcall(updateHeadRange, localAlive and localEntity or nil)
    if not headRangeOk and not rangeErrorWarned then
        rangeErrorWarned = true
        warn("[LegionesHelper] head range error: " .. tostring(headRangeErr))
    end
    centerDot.Visible = fovCircle.Visible or silentCircle.Visible or trackCircle.Visible
    if centerDot.Visible then
        centerDot.Position = center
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

    -- ===== 独立近战自瞄（近战未开镜）=====
    -- 自带锁定状态、自带平滑/锁定强度/索敌范围/部位，完全不读写枪械那套状态。
    if meleeFreeMode ~= lastMeleeFreeMode then
        lastMeleeFreeMode = meleeFreeMode
        meleeTarget = nil
        meleeEntry = nil
        meleeTargetSince = 0
        meleeTargetLastSeen = 0
        meleeAimLook = nil
        meleeNextRequested = false
    end
    if meleeFreeMode then
        -- 近战只在挥砍时锁定：没在攻击就完全不锁人（Config.MELEE_AIM_ATTACK_ONLY 关闭时保持旧行为）
        local attackOnly = Config.MELEE_AIM_ATTACK_ONLY ~= false
        local attacking = (not attackOnly) or meleeIsAttacking(localEntity)
        if not attacking then
            meleeAimLook = nil
            meleeTarget = nil
            meleeEntry = nil
            meleeTargetSince = 0
            meleeTargetLastSeen = 0
        end
        local meleeLock = math.clamp(tonumber(Config.MELEE_LOCK_STRENGTH) or 0.85, 0, 1)
        if attacking then
        if meleeLock <= 0 then
            meleeAimLook = nil
        elseif meleeAimLook then
            meleeAimLook = applyLookDelta(meleeAimLook, manualDYaw, manualDPitch, 1 - meleeLock)
        end
        local meleePreview = false
        if meleeAimLook then
            applyAimCamera(camera, localEntity, meleeAimLook, true)
            meleePreview = true
        end
        local meleeTeam = teamOf(LocalPlayer.UserId)
        local meleePartName = Config.MELEE_AIM_PART or "Head"
        local candidates = buildAimCandidates(camera, center, localEntity, meleeTeam, true, meleePartName)
        local now = os.clock()
        local entry = nil
        if meleeTarget then
            for _, candidate in ipairs(candidates) do
                if candidate.entity == meleeTarget then
                    entry = candidate
                    meleeEntry = candidate
                    meleeTargetLastSeen = now
                    break
                end
            end
            if not entry and meleeEntry and now - meleeTargetLastSeen <= TARGET_LOST_GRACE then
                entry = makeFallbackTargetEntry(
                    camera, localEntity, meleeTeam, meleeTarget, true, meleeEntry, meleePartName
                )
            end
            if not entry then
                meleeTarget = nil
                meleeEntry = nil
            end
        end
        if not entry and #candidates > 0 then
            local pick = candidates[1]
            if Config.MELEE_SELECT_NEAREST == true then
                for _, candidate in ipairs(candidates) do
                    if candidate.selfDistance < pick.selfDistance then pick = candidate end
                end
            end
            entry = pick
            meleeTarget = pick.entity
            meleeEntry = pick
            meleeTargetSince = now
            meleeTargetLastSeen = now
        end
        if meleeNextRequested then
            meleeNextRequested = false
            if #candidates > 0 then
                local index = 1
                for i, candidate in ipairs(candidates) do
                    if candidate.entity == meleeTarget then index = i break end
                end
                index = (index % #candidates) + 1
                entry = candidates[index]
                meleeTarget = entry.entity
                meleeEntry = entry
                meleeTargetSince = now
                meleeTargetLastSeen = now
            end
        end
        if entry then
            local part = entry.part
            local position = (part and part.Parent) and part.Position or entry.position
            local targetDirection = position - camera.CFrame.Position
            if targetDirection.Magnitude > 0.001 then
                local desiredLook = targetDirection.Unit
                local currentLook = meleeAimLook or gameLook
                local alpha = smoothingAlpha(dt, Config.MELEE_SMOOTH or 0.45) * meleeLock
                if alpha > 0 then
                    local newLook = currentLook:Lerp(desiredLook, alpha)
                    if newLook.Magnitude > 0.001 then
                        meleeAimLook = newLook.Unit
                        applyAimCamera(camera, localEntity, meleeAimLook, true)
                        setAimFacing(localEntity, meleeAimLook)
                    end
                elseif meleeAimLook then
                    applyAimCamera(camera, localEntity, meleeAimLook, true)
                    setAimFacing(localEntity, meleeAimLook)
                end
            end
        else
            if meleePreview then camera.CFrame = baseCFrame end
            meleeAimLook = nil
            meleeTarget = nil
            meleeEntry = nil
        end
        end
    end

    -- 锁定目标头顶圆点（普通自瞄 / 静默瞄准 / 近战自瞄共用）
    local dotVisible = false
    if Config.TARGET_DOT ~= false and localAlive then
        local dotEntity = nil
        if meleeEntry and meleeEntry.entity then
            dotEntity = meleeEntry.entity
        elseif activeTargetEntry and activeTargetEntry.entity then
            dotEntity = activeTargetEntry.entity
        elseif Config.SILENT_AIM or Config.TRACKING then
            local silentState = getActiveAimState()
            if silentState and silentState.entity then dotEntity = silentState.entity end
        end
        if dotEntity and isTargetable(dotEntity) then
            local character = dotEntity.Character
            local headPart = character and findBodyPart(character, "Head")
            local anchor = nil
            if headPart then
                anchor = headPart.Position + Vector3.new(0, headPart.Size.Y * 0.5 + 0.65, 0)
            elseif dotEntity.RootPart and dotEntity.RootPart.Parent then
                anchor = dotEntity.RootPart.Position + Vector3.new(0, 3, 0)
            end
            if anchor then
                local px = camera:WorldToViewportPoint(anchor)
                local viewport = camera.ViewportSize
                if px.Z > 0 and px.X >= -8 and px.X <= viewport.X + 8
                    and px.Y >= -8 and px.Y <= viewport.Y + 8 then
                    local screenPos = Vector2.new(px.X, px.Y)
                    targetDot.Position = screenPos
                    targetRing.Position = screenPos
                    targetDot.Visible = true
                    targetRing.Visible = true
                    dotVisible = true
                end
            end
        end
    end
    if not dotVisible then
        targetDot.Visible = false
        targetRing.Visible = false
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

-- 按键绑定：同一个键默认同时承担「长按回家」与「轻按传送准心」，
-- 长按时长和两个键都可以在窗口里改（改完写进配置文件）。
local UserInputService = game:GetService("UserInputService")

local KEY_LABELS = {
    ButtonR3 = "右摇杆按下(RS)",
    ButtonL3 = "左摇杆按下(LS)",
    ButtonR2 = "RT",
    ButtonL2 = "LT",
    ButtonR1 = "RB",
    ButtonL1 = "LB",
    ButtonA = "A",
    ButtonB = "B",
    ButtonX = "X",
    ButtonY = "Y",
    ButtonSelect = "View",
    ButtonStart = "Menu",
    LeftShift = "LeftShift",
    RightShift = "RightShift",
    LeftAlt = "LeftAlt",
    LeftControl = "LeftCtrl",
    LeftBracket = "[",
    RightBracket = "]",
    Backquote = "`",
    CapsLock = "CapsLock",
    Tab = "Tab",
    Insert = "Insert",
    Delete = "Delete",
    Home = "Home",
    End = "End",
    PageUp = "PageUp",
    PageDown = "PageDown",
}

local function keyLabel(name)
    if type(name) ~= "string" then return "未设置" end
    if KEY_LABELS[name] then return KEY_LABELS[name] end
    local ok, enum = pcall(function() return Enum.KeyCode[name] end)
    if ok and enum then return name end
    return name
end

local function setPendingKey(slot)
    teleportRuntime.pendingKey = slot
    notify(
        "按键设置",
        slot == "HOME_KEY" and "现在按下你要用作「长按回家」的按键" or "现在按下你要用作「传送准心」的按键",
        "keyboard",
        6
    )
end

local function bindTeleportKeys()
    if teleportRuntime.bound then return end
    teleportRuntime.bound = true
    local function onBegan(input)
        if not input or not input.KeyCode then return end
        local name = input.KeyCode.Name
        if name == "Unknown" then return end
        if teleportRuntime.pendingKey then
            local slot = teleportRuntime.pendingKey
            teleportRuntime.pendingKey = nil
            Config[slot] = name
            pcall(scheduleSave)
            notify("按键已设置", (slot == "HOME_KEY" and "长按回家" or "传送准心") .. " → " .. keyLabel(name), "keyboard", 4)
            return
        end
        local startAt = os.clock()
        teleportRuntime.holdStart[name] = startAt
        teleportRuntime.consumed[name] = false
        if name == Config.HOME_KEY then
            task.spawn(function()
                local hold = math.clamp(tonumber(Config.HOME_HOLD) or 0.3, 0.05, 5)
                task.wait(hold)
                if teleportRuntime.holdStart[name] ~= startAt then return end
                if teleportRuntime.consumed[name] then return end
                teleportRuntime.consumed[name] = true
                pcall(manualHome)
            end)
        end
    end
    local function onEnded(input)
        if not input or not input.KeyCode then return end
        local name = input.KeyCode.Name
        local startAt = teleportRuntime.holdStart[name]
        teleportRuntime.holdStart[name] = nil
        local consumed = teleportRuntime.consumed[name]
        teleportRuntime.consumed[name] = nil
        if startAt and not consumed and name == Config.TP_KEY then
            pcall(teleportToCrosshair)
        end
    end
    table.insert(teleportRuntime.connections, UserInputService.InputBegan:Connect(function(input)
        pcall(onBegan, input)
    end))
    table.insert(teleportRuntime.connections, UserInputService.InputEnded:Connect(function(input)
        pcall(onEnded, input)
    end))
end

local function unbindTeleportKeys()
    for _, conn in ipairs(teleportRuntime.connections) do
        pcall(function() conn:Disconnect() end)
    end
    teleportRuntime.connections = {}
    teleportRuntime.bound = false
end

teleportRuntime.unbind = unbindTeleportKeys

--------------------------------------------------------------------------------
-- 角色移动：加速 / 飞天 / 穿墙
--------------------------------------------------------------------------------
moveRuntime.lib = (function()
    moveRuntime.hooked = {}
    moveRuntime.hook = false
    moveRuntime.hookCount = 0
    moveRuntime.lastError = nil
    moveRuntime.speedCalls = 0
    moveRuntime.speedApplied = 0
    moveRuntime.lastBaseSpeed = nil
    moveRuntime.noclipSkips = 0
    moveRuntime.flyActive = false
    moveRuntime.flyPos = nil
    moveRuntime.flyTicks = 0
    moveRuntime.renderConn = nil
    moveRuntime.retryAt = 0

    local function isLocalLocomotion(loco)
        if type(loco) ~= "table" then return false end
        local localEntity = getLocalEntity()
        if not localEntity then return false end
        local mine = localEntity.Locomotion
        if mine ~= nil and loco == mine then return true end
        local ok = pcall(function()
            return localEntity.RootPart ~= nil and loco.RootPart ~= nil and loco.RootPart == localEntity.RootPart
        end)
        return ok == true
    end

    local function installHooks()
        if moveRuntime.hook then return true end
        local localEntity = getLocalEntity()
        local loco = localEntity and localEntity.Locomotion
        if not loco then
            moveRuntime.lastError = "noLocomotion"
            return false
        end
        local installed = 0
        local function hookMethod(name, factory)
            local fn = nil
            local okGet = pcall(function() fn = loco[name] end)
            if not okGet or type(fn) ~= "function" then return end
            if moveRuntime.hooked[fn] then return end
            local cloned = nil
            local ok = pcall(function()
                cloned = clonefunction(fn)
                hookfunction(fn, factory(cloned))
            end)
            if ok and cloned then
                moveRuntime.hooked[fn] = { fn = fn, cloned = cloned, name = name }
                installed = installed + 1
            else
                moveRuntime.lastError = "hookFailed:" .. tostring(name)
            end
        end

        hookMethod("SetSpeed", function(cloned)
            return function(self, speed, ...)
                moveRuntime.speedCalls = moveRuntime.speedCalls + 1
                if type(speed) == "number" and speed > 0 and isLocalLocomotion(self) then
                    moveRuntime.lastBaseSpeed = speed
                    -- 倍率统一在 _LimitDriveVelocity 处乘（驱动速度只乘一次）
                end
                return cloned(self, speed, ...)
            end
        end)

        -- 每帧兜底：SetSpeed 之外的路径把 WalkSpeed 写回原值时补回倍率
        function moveRuntime.enforceSpeed()
            local localEntity = getLocalEntity()
            local loco = localEntity and localEntity.Locomotion
            if not loco then return end
            local mult = tonumber(Config.SPEED_MULT) or 2.5
            if Config.SPEED_ON ~= true then
                local base = moveRuntime.lastBaseSpeed
                if moveRuntime.speedHeld and type(base) == "number" and base > 0 then
                    pcall(function() loco.WalkSpeed = base end)
                    moveRuntime.speedHeld = false
                end
                return
            end
            local cur = loco.WalkSpeed
            if type(cur) ~= "number" or cur <= 0 then return end
            local base = moveRuntime.lastBaseSpeed
            -- SetSpeed 已被我们透传，cur 通常就是权威基础速度；若已经是放大值则不再叠加
            local target
            if type(base) == "number" and base > 0 and math.abs(cur - base * mult) < 0.01 then
                target = cur
            elseif type(base) == "number" and base > 0 then
                target = base * mult
            else
                target = cur * mult
            end
            if math.abs(cur - target) > 0.01 then
                pcall(function() loco.WalkSpeed = target end)
                moveRuntime.speedApplied = moveRuntime.speedApplied + 1
                moveRuntime.speedHeld = true
            end
        end

        hookMethod("_FindDriveStep", function(cloned)
            return function(self, ...)
                if Config.NOCLIP_ON == true and isLocalLocomotion(self) then
                    moveRuntime.noclipSkips = moveRuntime.noclipSkips + 1
                    return nil
                end
                return cloned(self, ...)
            end
        end)

        hookMethod("_LimitDriveVelocity", function(cloned)
            return function(self, velocity, dt, grounded, ...)
                if Config.NOCLIP_ON == true and isLocalLocomotion(self)
                    and typeof(velocity) == "Vector3" then
                    local root = self.RootPart
                    if root then
                        local vy = root.AssemblyLinearVelocity.Y
                        pcall(function()
                            root.AssemblyLinearVelocity = Vector3.new(velocity.X, vy, velocity.Z)
                        end)
                    end
                    moveRuntime.noclipSkips = moveRuntime.noclipSkips + 1
                    return velocity
                end
                return cloned(self, velocity, dt, grounded, ...)
            end
        end)

        if installed == 0 then
            moveRuntime.lastError = moveRuntime.lastError or "noFunctions"
            return false
        end
        moveRuntime.hook = true
        moveRuntime.hookCount = installed
        return true
    end

    local function stopFly()
        if not moveRuntime.flyActive then return end
        moveRuntime.flyActive = false
        moveRuntime.flyPos = nil
        local localEntity = getLocalEntity()
        local loco = localEntity and localEntity.Locomotion
        if loco and type(loco.SetMoveDirection) == "function" then
            pcall(function() loco:SetMoveDirection(Vector3.zero) end)
        end
    end

    local function updateFly(dt)
        if Config.FLY_ON ~= true then
            stopFly()
            return
        end
        local localEntity = getLocalEntity()
        if not localEntity or not isAlive(localEntity) then
            stopFly()
            return
        end
        local root = localEntity.RootPart
        local camera = workspace.CurrentCamera
        if not root or not root.Parent or not camera then return end

        if (not moveRuntime.flyActive) or (not moveRuntime.flyPos)
            or (moveRuntime.flyPos - root.Position).Magnitude > 40 then
            moveRuntime.flyPos = root.Position
            moveRuntime.flyActive = true
        end

        local cf = camera.CFrame
        local fwd = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
        local right = Vector3.new(cf.RightVector.X, 0, cf.RightVector.Z)
        if fwd.Magnitude > 0.001 then fwd = fwd.Unit else fwd = Vector3.new(0, 0, -1) end
        if right.Magnitude > 0.001 then right = right.Unit else right = Vector3.new(1, 0, 0) end

        local dir = Vector3.zero
        local okKeys, keys = pcall(function()
            return {
                w = UserInputService:IsKeyDown(Enum.KeyCode.W),
                s = UserInputService:IsKeyDown(Enum.KeyCode.S),
                a = UserInputService:IsKeyDown(Enum.KeyCode.A),
                d = UserInputService:IsKeyDown(Enum.KeyCode.D),
                up = UserInputService:IsKeyDown(Enum.KeyCode.Space),
                down = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.ButtonL2),
            }
        end)
        if okKeys and type(keys) == "table" then
            -- 水平移动完全跟随移动键（相对相机水平朝向）
            if keys.w then dir = dir + fwd end
            if keys.s then dir = dir - fwd end
            if keys.a then dir = dir - right end
            if keys.d then dir = dir + right end
        end
        local okPad, pad = pcall(function()
            return UserInputService:GetGamepadState(Enum.UserInputType.Gamepad1)
        end)
        if okPad and type(pad) == "table" then
            for _, state in ipairs(pad) do
                if state.KeyCode == Enum.KeyCode.Thumbstick1 and state.Position then
                    -- 本作摇杆上报的 X/Y 与常规相反：左推为 +X、前推为 +Y，这里取反修正
                    dir = dir + right * (-state.Position.X) + fwd * state.Position.Y
                end
            end
        end
        -- 升降与视角绑定：抬头上升、低头下降（死区避免平视时漂移）；Space/Ctrl 仍可额外升降
        local pitch = math.clamp(cf.LookVector.Y, -1, 1)
        if math.abs(pitch) > 0.12 then
            dir = dir + Vector3.new(0, pitch, 0)
        end
        if okKeys and type(keys) == "table" then
            if keys.up then dir = dir + Vector3.new(0, 1, 0) end
            if keys.down then dir = dir - Vector3.new(0, 1, 0) end
        end

        local speed = tonumber(Config.FLY_SPEED) or 60
        if dir.Magnitude > 0.001 then
            moveRuntime.flyPos = moveRuntime.flyPos + dir.Unit * speed * math.clamp(dt, 0, 0.1)
        end

        local loco = localEntity.Locomotion
        if loco and type(loco.SetMoveDirection) == "function" then
            pcall(function() loco:SetMoveDirection(Vector3.zero) end)
        end

        local rotation = root.CFrame - root.CFrame.Position
        local okSet = pcall(function()
            root.CFrame = CFrame.new(moveRuntime.flyPos) * rotation
            root.AssemblyLinearVelocity = Vector3.zero
            root.AssemblyAngularVelocity = Vector3.zero
        end)
        if okSet then
            moveRuntime.flyTicks = moveRuntime.flyTicks + 1
        end
    end

    local function bind()
        if moveRuntime.renderConn then return end
        moveRuntime.renderConn = RunService.RenderStepped:Connect(function(dt)
            if not moveRuntime.hook then
                local now = os.clock()
                if now >= (moveRuntime.retryAt or 0) then
                    moveRuntime.retryAt = now + 2
                    pcall(installHooks)
                end
            end
            pcall(updateFly, dt)
            if moveRuntime.enforceSpeed then pcall(moveRuntime.enforceSpeed) end
        end)
    end

    local function unbind()
        for _, entry in pairs(moveRuntime.hooked) do
            pcall(function() replacefunction(entry.fn, entry.cloned) end)
        end
        moveRuntime.hooked = {}
        moveRuntime.hook = false
        moveRuntime.hookCount = 0
        stopFly()
        if moveRuntime.renderConn then
            pcall(function() moveRuntime.renderConn:Disconnect() end)
            moveRuntime.renderConn = nil
        end
    end

    return { install = installHooks, bind = bind, unbind = unbind, stop = stopFly }
end)()

moveRuntime.cleanup = moveRuntime.lib and moveRuntime.lib.unbind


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
    section:Paragraph({
        Title = "选敌方式",
        Desc = "“自动锁定最近敌人”与“自动锁定距离上限”已移到「静默」页；该选敌方式对自瞄与静默瞄准共用。",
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
        Desc = "用弹道方程求解命中时间并做速度平滑，高速移动目标也能提前量命中；枪械与近战开镜时生效",
        Icon = "target",
        Value = Config.PREDICT_AIM,
        Callback = function(v)
            Config.PREDICT_AIM = v == true
        end,
    })
    section:Toggle({
        Title = "墙后识别",
        Desc = "开启后无视墙体遮挡，锁定墙后的目标；自瞄与静默瞄准共用此开关，关闭时静默也只能打视线内目标",
        Icon = "eye",
        Value = Config.WALL_RECOGNITION,
        Callback = function(v)
            Config.WALL_RECOGNITION = v == true
        end,
    })
    section:Toggle({
        Title = "只打露出的部位",
        Desc = "目标进入掩体时改锁其露出来的部位（头→躯干→四肢）；完全被挡住时该目标不参与锁定。自瞄与静默瞄准共用",
        Icon = "eye",
        Value = Config.VISIBLE_PART_AIM,
        Callback = function(v)
            Config.VISIBLE_PART_AIM = v == true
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
    section:Toggle({
        Title = "独立近战自瞄",
        Desc = "近战未开镜时单独生效：不受“启用自瞄”/“仅开镜时自瞄”/静默瞄准影响，使用下面近战专属的平滑、锁定强度、FOV、索敌距离与部位",
        Icon = "sword",
        Value = Config.MELEE_AIM,
        Callback = function(v)
            Config.MELEE_AIM = v == true
        end,
    })
    section:Slider({
        Title = "近战锁定强度",
        Desc = "近战未开镜时独立生效；1 完全锁定，0 不自动修正",
        IsTooltip = true,
        Value = { Min = 0, Max = 1, Default = Config.MELEE_LOCK_STRENGTH },
        Step = 0.05,
        Callback = function(v)
            Config.MELEE_LOCK_STRENGTH = math.clamp(tonumber(v) or 0.85, 0, 1)
        end,
    })
    section:Toggle({
        Title = "近战仅攻击时锁定",
        Desc = "开启：只有挥砍（Attacking）期间才锁人，平时完全不动视角；关闭：装备近战就一直锁定目标",
        Icon = "sword",
        Value = Config.MELEE_AIM_ATTACK_ONLY ~= false,
        Callback = function(v)
            Config.MELEE_AIM_ATTACK_ONLY = v == true
        end,
    })
    section:Toggle({
        Title = "近战按距离选敌",
        Desc = "开启：近战按离自己最近选敌；关闭：按屏幕准心最近选敌并保持锁定",
        Icon = "target",
        Value = Config.MELEE_SELECT_NEAREST,
        Callback = function(v)
            Config.MELEE_SELECT_NEAREST = v == true
        end,
    })
    section:Dropdown({
        Title = "近战锁定部位",
        Desc = "近战未开镜时锁头或锁身体（独立于枪械锁定部位）",
        Icon = "crosshair",
        Values = { "头部", "身体" },
        Value = (Config.MELEE_AIM_PART == "Body") and 2 or 1,
        Callback = function(v)
            local choice = v
            if type(choice) == "table" then
                choice = choice.Title or choice.Value or choice[1]
            end
            if type(choice) == "number" then
                Config.MELEE_AIM_PART = (choice == 2) and "Body" or "Head"
            else
                local text = tostring(choice)
                Config.MELEE_AIM_PART = text:find("身体", 1, true) and "Body" or "Head"
            end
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
            -- 近战未开镜走独立模块，不看“启用自瞄”
            if info.isMelee and not info.aimed then
                if Config.MELEE_AIM == false then
                    notify("近战自瞄未开启", "请先打开“独立近战自瞄”。", "crosshair", 3)
                    return
                end
                meleeNextRequested = true
                notify("切换目标", "已请求切换到下一个近战目标（独立近战自瞄）。", "target", 2)
                return
            end
            if not Config.AIM then
                notify("自瞄未开启", "请先打开“启用自瞄”。", "crosshair", 3)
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
-- 静默页：静默瞄准及其相关设置全部集中在这里
local SilentTab = Window:Tab({ Title = "静默", Icon = "crosshair" })
safeBuild("静默", function()
    local section = SilentTab:Section({
        Title = "静默瞄准",
        Desc = "静默瞄准 / 自动锁定 / 命中部位",
        Icon = "crosshair",
        Opened = true,
    })
    section:Toggle({
        Title = "静默瞄准",
        Desc = "重定向本地弹道、Shot 方向与 Aim 上报方向，锁定目标而相机不动；与普通自瞄同一开镜门槛（“仅开镜时自瞄”开启时只在开镜后生效）",
        Icon = "target",
        Value = Config.SILENT_AIM,
        Callback = function(v)
            Config.SILENT_AIM = v == true
        end,
    })
    section:Slider({
        Title = "静默瞄准 FOV",
        Desc = "静默瞄准的屏幕中心像素半径，独立于自瞄 FOV；黄色圆圈即该范围",
        IsTooltip = true,
        Value = { Min = 40, Max = 1600, Default = Config.SILENT_FOV },
        Step = 10,
        Callback = function(v)
            Config.SILENT_FOV = math.clamp(math.floor(tonumber(v) or 500 + 0.5), 40, 1600)
        end,
    })
    section:Toggle({
        Title = "自动锁定最近敌人",
        Desc = "开启：按离自己最近自动选敌，并在明显更近时切换；关闭：按屏幕准心最近选敌并保持锁定，不因其他目标更近而自动切换，目标进掩体/失效后才重选（墙后识别开启时仍可锁墙后）。自瞄与静默瞄准共用",
        Icon = "target",
        Value = Config.AUTO_LOCK_NEAREST,
        Callback = function(v)
            Config.AUTO_LOCK_NEAREST = v == true
        end,
    })
    section:Slider({
        Title = "自动锁定距离上限",
        Desc = "仅“自动锁定最近敌人”模式生效：该模式按离自己最近选敌，不受准心 FOV 圈限制，改用这里的距离上限",
        IsTooltip = true,
        Value = { Min = 30, Max = 3000, Default = Config.AUTO_LOCK_RANGE },
        Step = 10,
        Callback = function(v)
            Config.AUTO_LOCK_RANGE = math.clamp(math.floor(tonumber(v) or 600 + 0.5), 30, 3000)
        end,
    })
    section:Slider({
        Title = "命中头部概率",
        Desc = "静默瞄准时每发锁定头部的概率（%）；拉到 100 即每发都瞄头（配合预测瞄准才是真枪枪爆头）",
        IsTooltip = true,
        Value = { Min = 0, Max = 100, Default = Config.HIT_HEAD_CHANCE },
        Step = 5,
        Callback = function(v)
            Config.HIT_HEAD_CHANCE = math.clamp(math.floor(tonumber(v) or 70 + 0.5), 0, 100)
        end,
    })
    section:Toggle({
        Title = "只打露出的部位",
        Desc = "目标进入掩体时改锁其露出来的部位（头→躯干→四肢）；完全被挡住时该目标不参与锁定。与自瞄页同一开关",
        Icon = "eye",
        Value = Config.VISIBLE_PART_AIM,
        Callback = function(v)
            Config.VISIBLE_PART_AIM = v == true
        end,
    })
    local display = SilentTab:Section({
        Title = "显示",
        Desc = "FOV 圈与锁定标记",
        Icon = "eye",
        Opened = true,
    })
    display:Toggle({
        Title = "显示 FOV 圈",
        Desc = "在屏幕中心画出生效的 FOV 范围：黄色为静默 FOV，青色为自瞄 FOV，绿色为近战 FOV（不显示数字）",
        Icon = "circle",
        Value = Config.SHOW_FOV,
        Callback = function(v)
            Config.SHOW_FOV = v == true
        end,
    })
    display:Toggle({
        Title = "锁定目标标记",
        Desc = "在锁定的敌人头顶画一个红色圆点 + 细环，自瞄与静默瞄准共用",
        Icon = "target",
        Value = Config.TARGET_DOT,
        Callback = function(v)
            Config.TARGET_DOT = v == true
        end,
    })
    display:Paragraph({
        Title = "说明",
        Desc = "命中部位可以在控制台/inspector 里查：h.getFeatureDebug().hitParts（最近命中部位）、"
            .. "lastHitPart（最近一次）、headshotMultiplier（当前武器爆头倍率）；墙后识别在「自瞄」页，两边共用。",
    })
end)

-- 追踪页：子弹追踪（出膛后把子弹弯向锁定部位）
local TrackTab = Window:Tab({ Title = "追踪", Icon = "navigation" })
safeBuild("追踪", function()
    local section = TrackTab:Section({
        Title = "子弹追踪",
        Desc = "出膛后每帧把子弹弯向锁定部位",
        Icon = "navigation",
        Opened = true,
    })
    section:Toggle({
        Title = "子弹追踪",
        Desc = "本地子弹出膛后每帧朝锁定点修正方向；命中仍由游戏自身弹道真实产生，服务端正常接受",
        Icon = "navigation",
        Value = Config.TRACKING,
        Callback = function(v)
            Config.TRACKING = v == true
        end,
    })
    section:Dropdown({
        Title = "追踪击中部位",
        Desc = "追踪瞄准头部还是身体",
        Icon = "crosshair",
        Values = { "头部", "身体" },
        Value = (Config.TRACKING_PART == "Body") and 2 or 1,
        Callback = function(v)
            local choice = v
            if type(choice) == "table" then
                choice = choice.Title or choice.Value or choice[1]
            end
            if type(choice) == "number" then
                Config.TRACKING_PART = (choice == 2) and "Body" or "Head"
            else
                local text = tostring(choice)
                Config.TRACKING_PART = text:find("身体", 1, true) and "Body" or "Head"
            end
        end,
    })
    section:Slider({
        Title = "追踪 FOV",
        Desc = "追踪选敌的屏幕中心像素半径；品红圆圈即该范围",
        IsTooltip = true,
        Value = { Min = 40, Max = 1600, Default = Config.TRACKING_FOV },
        Step = 10,
        Callback = function(v)
            Config.TRACKING_FOV = math.clamp(math.floor(tonumber(v) or 300 + 0.5), 40, 1600)
        end,
    })
    section:Toggle({
        Title = "自动锁定最近敌人",
        Desc = "开启：每帧按离自己最近重选并自动切换；关闭：一次开镜锁定当时离准心最近的目标，只有它进掩体/死亡/出 FOV 才换人",
        Icon = "target",
        Value = Config.TRACKING_AUTO_LOCK,
        Callback = function(v)
            Config.TRACKING_AUTO_LOCK = v == true
        end,
    })
    section:Toggle({
        Title = "仅开镜时生效",
        Desc = "关闭后腰射也会追踪",
        Icon = "crosshair",
        Value = Config.TRACKING_ADS_ONLY,
        Callback = function(v)
            Config.TRACKING_ADS_ONLY = v == true
        end,
    })
    section:Toggle({
        Title = "墙后检测",
        Desc = "开启：只追踪从相机到目标部位有视线的敌人（子弹不会为了追人而撞墙）；"
            .. "关闭：墙后的敌人也会被追踪（独立于自瞄页的「墙后识别」）",
        Icon = "eye-off",
        Value = Config.TRACKING_WALL_CHECK ~= false,
        Callback = function(v)
            Config.TRACKING_WALL_CHECK = v == true
        end,
    })
    section:Toggle({
        Title = "只打露出的部位",
        Desc = "开启：目标进掩体时改锁其露出来的部位（头→躯干→四肢），完全被挡住就不追踪；"
            .. "只作用于子弹追踪，独立于自瞄页的同名开关",
        Icon = "eye",
        Value = Config.TRACKING_EXPOSED_ONLY == true,
        Callback = function(v)
            Config.TRACKING_EXPOSED_ONLY = v == true
        end,
    })
    section:Paragraph({
        Title = "说明",
        Desc = "追踪只改本地子弹每帧方向，命中判定仍由游戏弹道产生；配合「只打露出的部位」可打掩体露头。"
            .. "状态查看：h.getFeatureDebug() 的 trackingHook / trackingActive / trackingSteered。",
    })
end)

local FeatureTab = Window:Tab({ Title = "功能", Icon = "zap" })
safeBuild("功能", function()
    local section = FeatureTab:Section({
        Title = "额外功能",
        Desc = "高跳 / 无冷却闪避",
        Icon = "zap",
        Opened = true,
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
    local pierceSection = FeatureTab:Section({
        Title = "子弹过滤",
        Desc = "本地子弹的碰撞过滤",
        Icon = "shield",
        Opened = true,
    })
    pierceSection:Toggle({
        Title = "子弹穿墙",
        Desc = "把本地子弹射线的过滤换成「只认敌人角色」：地形、建筑、掩体、队友一律不拦子弹，"
            .. "子弹直接打到墙后的敌人（hitscan 狙击枪和投射物武器都生效）。"
            .. "命中提示与伤害仍由服务端复核，穿墙打中但被服务端拒收时不会掉血。",
        Icon = "wall",
        Value = Config.BULLET_PIERCE == true,
        Callback = function(v)
            Config.BULLET_PIERCE = v == true
        end,
    })
    pierceSection:Toggle({
        Title = "无视队友碰撞箱",
        Desc = "把队友角色从本地子弹的碰撞过滤里排除：队友不再挡住你的子弹（只影响本地子弹射线，不改服务器和其他玩家）",
        Icon = "users",
        Value = Config.IGNORE_ALLY_HITBOX == true,
        Callback = function(v)
            Config.IGNORE_ALLY_HITBOX = v == true
        end,
    })

    local rangeSection = FeatureTab:Section({
        Title = "敌人范围",
        Desc = "在存活敌人周围生成受击盒，扩大敌人的受击面积",
        Icon = "target",
        Opened = true,
    })
    rangeSection:Toggle({
        Title = "启用敌人范围",
        Desc = "给每个存活敌人套一个可命中的透明方块：子弹打在方块上也算命中该敌人（死亡/倒地/布娃娃/被处决的目标会自动移除方块）",
        Icon = "target",
        Value = Config.ENEMY_RANGE_ON,
        Callback = function(v)
            Config.ENEMY_RANGE_ON = v == true
        end,
    })
    rangeSection:Toggle({
        Title = "受击盒吸附到身体",
        Desc = "准星落在受击盒范围内时，把这一发子弹改道到盒子里那个敌人的身体部位（这是盒子能造成伤害的唯一方式："
            .. "服务器只认打在角色模型上的命中，打在盒子上的命中会被拒绝）。所以开启时子弹会偏向敌人，"
            .. "看着像自瞄；关掉后弹道完全跟随准星，但打在盒子上不掉血。",
        Icon = "crosshair",
        Value = Config.ENEMY_RANGE_ASSIST ~= false,
        Callback = function(v)
            Config.ENEMY_RANGE_ASSIST = v == true
        end,
    })
    rangeSection:Slider({
        Title = "受击盒边长（studs）",
        Desc = "10 ~ 50 可调，方块越大越容易打中",
        IsTooltip = true,
        Value = { Min = 10, Max = 50, Default = Config.ENEMY_RANGE },
        Step = 1,
        Callback = function(v)
            Config.ENEMY_RANGE = math.clamp(math.floor(tonumber(v) or 10 + 0.5), 10, 50)
        end,
    })
    rangeSection:Toggle({
        Title = "显示受击盒",
        Desc = "在每个敌人周围显示半透明方形体（关闭后方块仍然生效，只是看不见）",
        Icon = "circle",
        Value = Config.RANGE_CIRCLE_SHOW,
        Callback = function(v)
            Config.RANGE_CIRCLE_SHOW = v == true
        end,
    })
    rangeSection:Slider({
        Title = "受击盒透明度",
        Desc = "0 不透明 ~ 1 完全透明",
        IsTooltip = true,
        Value = { Min = 0, Max = 1, Default = Config.RANGE_CIRCLE_TRANSPARENCY },
        Step = 0.05,
        Callback = function(v)
            Config.RANGE_CIRCLE_TRANSPARENCY = math.clamp(tonumber(v) or 0.55, 0, 1)
        end,
    })

    local headRangeSection = FeatureTab:Section({
        Title = "头部范围",
        Desc = "单独扩大敌人头部的受击范围（只作用于头部，独立于敌人范围）",
        Icon = "target",
        Opened = true,
    })
    headRangeSection:Toggle({
        Title = "启用头部范围",
        Desc = "在每个存活敌人的头部位置挂一个透明方块：准星落在方块内会被吸附到真实头部（同敌人范围的机制，"
            .. "服务器只认模型命中，所以靠吸附把子弹改道到头部）",
        Icon = "target",
        Value = Config.HEAD_RANGE_ON,
        Callback = function(v)
            Config.HEAD_RANGE_ON = v == true
        end,
    })
    headRangeSection:Toggle({
        Title = "头部受击盒吸附",
        Desc = "开启时准星落在头部盒内会把子弹改道到敌人真实头部；关闭后弹道跟随准星，但打在盒上不掉血",
        Icon = "crosshair",
        Value = Config.HEAD_RANGE_ASSIST ~= false,
        Callback = function(v)
            Config.HEAD_RANGE_ASSIST = v == true
        end,
    })
    headRangeSection:Slider({
        Title = "头部盒边长（studs）",
        Desc = "1.5 ~ 50 可调（越大越容易打中头）",
        IsTooltip = true,
        Value = { Min = 1.5, Max = 50, Default = Config.HEAD_RANGE },
        Step = 0.5,
        Callback = function(v)
            Config.HEAD_RANGE = math.clamp(tonumber(v) or 4, 1.5, 50)
        end,
    })
    headRangeSection:Slider({
        Title = "头部盒透明度",
        Desc = "0 不透明 ~ 1 完全透明",
        IsTooltip = true,
        Value = { Min = 0, Max = 1, Default = Config.HEAD_RANGE_TRANSPARENCY },
        Step = 0.05,
        Callback = function(v)
            Config.HEAD_RANGE_TRANSPARENCY = math.clamp(tonumber(v) or 0.55, 0, 1)
        end,
    })

    local homeSection = FeatureTab:Section({
        Title = "自动回家",
        Desc = "血量低于阈值时自动传送回己方出生点",
        Icon = "home",
        Opened = true,
    })
    homeSection:Toggle({
        Title = "低血自动回家",
        Desc = "血量百分比低于下面的阈值时，立刻把角色传送回自己的出生点；一次生命只生效一次，复活后重新计数",
        Icon = "home",
        Value = Config.AUTO_HOME_ON == true,
        Callback = function(v)
            Config.AUTO_HOME_ON = v == true
        end,
    })
    homeSection:Slider({
        Title = "触发血量百分比",
        Desc = "1 ~ 50，默认 12（血量低于 12% 就回家，每命仅一次）",
        IsTooltip = true,
        Value = { Min = 1, Max = 50, Default = Config.AUTO_HOME_PERCENT },
        Step = 1,
        Callback = function(v)
            Config.AUTO_HOME_PERCENT = math.clamp(math.floor((tonumber(v) or 12) + 0.5), 1, 50)
        end,
    })
    homeSection:Toggle({
        Title = "护甲计入血量",
        Desc = "开启：按「护甲+生命」的总量算百分比（本作伤害先打护甲，只算生命会一直显示满血而不触发）；关闭：只看生命值",
        Icon = "shield",
        Value = Config.AUTO_HOME_INCLUDE_ARMOUR ~= false,
        Callback = function(v)
            Config.AUTO_HOME_INCLUDE_ARMOUR = v == true
        end,
    })

    homeSection:Button({
        Title = "设置长按回家按键",
        Desc = "当前：" .. keyLabel(Config.HOME_KEY) .. "（点开后按下你要用的键）",
        Icon = "gamepad",
        Callback = function()
            setPendingKey("HOME_KEY")
        end,
    })
    homeSection:Slider({
        Title = "回家长按时长（秒）",
        Desc = "0.1 ~ 2.0，默认 0.3；按住回家键超过这个时长才触发回家",
        IsTooltip = true,
        Value = { Min = 0.1, Max = 2, Default = Config.HOME_HOLD },
        Step = 0.05,
        Callback = function(v)
            Config.HOME_HOLD = math.clamp(tonumber(v) or 0.3, 0.1, 2)
        end,
    })
    homeSection:Button({
        Title = "设置传送准心按键",
        Desc = "当前：" .. keyLabel(Config.TP_KEY) .. "（轻按这个键传送到准心瞄准点）",
        Icon = "crosshair",
        Callback = function()
            setPendingKey("TP_KEY")
        end,
    })
    homeSection:Button({
        Title = "立即测试：回家",
        Desc = "不管血量，立刻传送回己方出生点（默认按住 RS 0.3 秒的效果）",
        Icon = "home",
        Callback = function()
            teleportRuntime.lastAt = 0
            local ok = manualHome()
            notify(ok and "已传送回家" or "传送失败", tostring(teleportRuntime.lastError or (teleportRuntime.last and teleportRuntime.last.to) or ""), "home", 4)
        end,
    })
    homeSection:Button({
        Title = "立即测试：传送到准心",
        Desc = "传送到相机准心射线命中的位置（默认轻按 RS 的效果）",
        Icon = "crosshair",
        Callback = function()
            teleportRuntime.lastAt = 0
            local ok = teleportToCrosshair()
            notify(ok and "已传送到准心" or "传送失败", tostring(teleportRuntime.lastError or (teleportRuntime.last and teleportRuntime.last.detail) or ""), "crosshair", 4)
        end,
    })

    local moveSection = FeatureTab:Section({
        Title = "角色移动",
        Desc = "加速 / 飞天 / 穿墙（本地移动组件层）",
        Icon = "navigation",
        Opened = true,
    })
    moveSection:Toggle({
        Title = "角色加速",
        Desc = "放大本地移动速度（走/冲刺一起加速），由游戏自身的移动组件生效",
        Icon = "zap",
        Value = Config.SPEED_ON == true,
        Callback = function(v)
            Config.SPEED_ON = v == true
        end,
    })
    moveSection:Slider({
        Title = "加速倍数",
        Desc = "1 ~ 6 倍，默认 2.5",
        IsTooltip = true,
        Value = { Min = 1, Max = 6, Default = Config.SPEED_MULT },
        Step = 0.1,
        Callback = function(v)
            Config.SPEED_MULT = math.clamp(tonumber(v) or 2.5, 1, 6)
        end,
    })
    moveSection:Toggle({
        Title = "飞天",
        Desc = "接管位移：WASD / 左摇杆平移，升降与视角绑定（抬头上升、低头下降），空格/Ctrl 可额外升降；关闭后立刻恢复游戏自身移动",
        Icon = "wind",
        Value = Config.FLY_ON == true,
        Callback = function(v)
            Config.FLY_ON = v == true
            if Config.FLY_ON ~= true then if moveRuntime.lib and moveRuntime.lib.stop then moveRuntime.lib.stop() end end
        end,
    })
    moveSection:Slider({
        Title = "飞行速度",
        Desc = "10 ~ 300 studs/s，默认 60",
        IsTooltip = true,
        Value = { Min = 10, Max = 300, Default = Config.FLY_SPEED },
        Step = 5,
        Callback = function(v)
            Config.FLY_SPEED = math.clamp(math.floor((tonumber(v) or 60) + 0.5), 10, 300)
        end,
    })
    moveSection:Toggle({
        Title = "角色穿墙",
        Desc = "行走时忽略墙体阻挡（仍然踩地面、可正常上楼），关闭后立刻恢复碰撞",
        Icon = "wall",
        Value = Config.NOCLIP_ON == true,
        Callback = function(v)
            Config.NOCLIP_ON = v == true
        end,
    })
    moveSection:Button({
        Title = "移动组件状态",
        Desc = "查看本地移动组件 hook 是否装上（调试用）",
        Icon = "refresh-cw",
        Callback = function()
            local ok = moveRuntime.lib and moveRuntime.lib.install and moveRuntime.lib.install()
            notify(
                ok and "移动 hook 已就绪" or "移动 hook 未装上",
                "hook=" .. tostring(moveRuntime.hookCount) .. " err=" .. tostring(moveRuntime.lastError)
                    .. " speedCalls=" .. tostring(moveRuntime.speedCalls) .. " noclipSkips=" .. tostring(moveRuntime.noclipSkips),
                "navigation",
                4
            )
        end,
    })

    section:Paragraph({
        Title = "说明",
        Desc = "无限子弹已移除：服务端权威校验弹药，本地绕过会导致射击被拒绝（无伤害）。"
            .. "子弹穿墙依赖游戏自身的命中查询：开启后本地子弹射线只认敌人角色（地形/建筑/队友一律忽略），"
            .. "但伤害是否结算仍由服务端判定，穿墙打中的目标可能被服务端拒绝。"
            .. "长按回家 / 轻按传送准心 的按键与长按时长可自定义，设置保存在配置文件里。",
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
            .. "额外功能：静默瞄准（重定向 Shot 方向与 Aim 上报方向并用独立 FOV 选敌，按概率命中头/身体，不转相机）、高跳（可调跳跃力度倍数）、无冷却闪避（Dash 冷却视为就绪）。无限子弹已移除（服务端权威校验弹药，本地绕过会导致射击被拒绝）。"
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
    pcall(cleanupHitMonitor)
    pcall(cleanupHitReportFix)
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
    if silentCircle then
        pcall(function() silentCircle:Destroy() end)
        silentCircle = nil
    end
    if targetDot then
        pcall(function() targetDot:Destroy() end)
        targetDot = nil
    end
    if targetRing then
        pcall(function() targetRing:Destroy() end)
        targetRing = nil
    end
    if trackCircle then
        pcall(function() trackCircle:Destroy() end)
        trackCircle = nil
    end
    if centerDot then
        pcall(function() centerDot:Destroy() end)
        centerDot = nil
    end
    pcall(destroyEnemyRangeBoxes)
    pcall(destroyHeadRangeBoxes)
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
            local function meleeStatus()
                local entity = getLocalEntity()
                local info = entity and getWeaponInfo(entity)
                local free = entity ~= nil and isAlive(entity) and info ~= nil
                    and info.equipped ~= false and info.isMelee == true
                    and info.aimed ~= true and Config.MELEE_AIM ~= false
                local targetId = nil
                if meleeEntry then targetId = userIdOf(meleeEntry.entity) end
                return {
                    enabled = Config.MELEE_AIM ~= false,
                    freeMode = free,
                    part = Config.MELEE_AIM_PART,
                    fov = Config.MELEE_FOV,
                    range = Config.MELEE_RANGE,
                    smooth = Config.MELEE_SMOOTH,
                    lockStrength = Config.MELEE_LOCK_STRENGTH,
                    selectNearest = Config.MELEE_SELECT_NEAREST == true,
                    target = targetId,
                    aimLook = meleeAimLook,
                }
            end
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
                local out = { ready = false, melee = meleeStatus() }
                for k, v in pairs(lockState) do out[k] = v end
                out.feature = featureDebug
                return out
            end
            local localEntity = getLocalEntity()
            local ready, info = getAimReady(localEntity)
            if not ready then
                local out = { ready = false, melee = meleeStatus() }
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
                highJump = Config.HIGH_JUMP == true,
                noDashCooldown = Config.NO_DASH_COOLDOWN == true,
                melee = meleeStatus(),
                feature = featureDebug,
            }
        end,
        getMeleeCandidates = function()
            local camera = workspace.CurrentCamera
            local entity = getLocalEntity()
            if not camera or not entity then return nil end
            local center = Vector2.new(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
            local ok, list = pcall(
                buildAimCandidates, camera, center, entity,
                teamOf(LocalPlayer.UserId), true, Config.MELEE_AIM_PART
            )
            if not ok then return { error = tostring(list) } end
            local out = {}
            for i, candidate in ipairs(list) do
                if i > 8 then break end
                out[i] = {
                    userId = userIdOf(candidate.entity),
                    dist = candidate.dist,
                    selfDistance = candidate.selfDistance,
                }
            end
            return { count = #list, top = out }
        end,
        getActiveTarget = function() return activeTarget end,
        requestNextTarget = function() nextTargetRequested = true end,
        getFeatureDebug = getFeatureDebug,
        getHomeInfo = function()
            local entity = getLocalEntity()
            local health = entity and tonumber(getProp(entity, "Health"))
            local maxHealth = entity and tonumber(getProp(entity, "MaxHealth") or 1000)
            local armour = entity and tonumber(getProp(entity, "Armour")) or 0
            local maxArmour = entity and tonumber(getProp(entity, "MAX_ARMOUR")) or 0
            local includeArmour = Config.AUTO_HOME_INCLUDE_ARMOUR ~= false and maxArmour > 0
            local pct = nil
            if health and maxHealth and maxHealth > 0 then
                if includeArmour then
                    pct = ((health + armour) / (maxHealth + maxArmour)) * 100
                else
                    pct = (health / maxHealth) * 100
                end
            end
            return {
                on = Config.AUTO_HOME_ON == true,
                percent = Config.AUTO_HOME_PERCENT,
                includeArmour = includeArmour,
                health = health,
                armour = armour,
                maxHealth = maxHealth,
                maxArmour = maxArmour,
                healthPercent = pct,
                spawn = homeRuntime.spawn and homeRuntime.spawn.Name or nil,
                count = homeRuntime.count,
                usedThisLife = homeRuntime.usedThisLife == true,
                life = homeRuntime.life or 0,
                lifeSpawnPos = homeRuntime.lifeSpawnPos and tostring(homeRuntime.lifeSpawnPos) or nil,
                lastPercent = homeRuntime.lastPercent,
                minPercent = homeRuntime.minPercent,
                checks = homeRuntime.checks,
                reason = homeRuntime.lastReason,
                lastTeleportAt = homeRuntime.lastTeleportAt,
                error = homeRuntime.lastError,
            }
        end,
        findHomeSpawn = findHomeSpawn,
        setPendingKey = setPendingKey,
        manualHome = function()
            teleportRuntime.lastAt = 0
            return manualHome()
        end,
        teleportToCrosshair = function()
            teleportRuntime.lastAt = 0
            return teleportToCrosshair()
        end,
        getTeleportInfo = function()
            return {
                homeKey = Config.HOME_KEY,
                tpKey = Config.TP_KEY,
                hold = Config.HOME_HOLD,
                bound = teleportRuntime.bound == true,
                homeCount = teleportRuntime.homeCount,
                tpCount = teleportRuntime.tpCount,
                last = teleportRuntime.last,
                error = teleportRuntime.lastError,
            }
        end,
        forceAutoHome = function()
            local entity = getLocalEntity()
            if not entity then return "noEntity" end
            local anchor = homeAnchorPosition()
            if not anchor then
                local spawn = findHomeSpawn()
                if not spawn then return "noSpawn" end
                homeRuntime.spawn = spawn
                homeRuntime.at = os.clock()
                anchor = homeAnchorPosition()
            end
            if not anchor then return "noSpawn" end
            local root = entity.RootPart
            if not root then return "noRoot" end
            root.CFrame = CFrame.new(anchor + Vector3.new(0, 3, 0))
            root.AssemblyLinearVelocity = Vector3.zero
            homeRuntime.count = homeRuntime.count + 1
            homeRuntime.lastTeleportAt = os.clock()
            homeRuntime.usedThisLife = true
            return { spawn = homeRuntime.spawn and homeRuntime.spawn.Name or "lifeSpawn", pos = tostring(anchor) }
        end,
    }
end

pcall(bindTeleportKeys)
if moveRuntime.lib and moveRuntime.lib.bind then pcall(moveRuntime.lib.bind) end

task.delay(0.8, function()
    notify(
        "Legiones 辅助已加载",
        "RightShift 打开/关闭窗口；长按 " .. keyLabel(Config.HOME_KEY) .. " 回家，轻按 " .. keyLabel(Config.TP_KEY) .. " 传送到准心。",
        "wind",
        5
    )
end)
