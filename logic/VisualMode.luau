-- lol, this is fire
-- VisualMode.luau — Demon Mode for Ninja Tycoon
-- Uploaded: https://raw.githubusercontent.com/azvno/Library/refs/heads/main/logic/VisualMode.luau
-- Returns: VisualMode { Start, Stop, IsActive, OnStateChange, GetConfig, SetConfig }

if getgenv().VisualModeLoaded then
    return getgenv().VisualModeModule
end
getgenv().VisualModeLoaded = true

local Players      = game:GetService("Players")
local RunService   = game:GetService("RunService")
local UIS          = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local lp = Players.LocalPlayer

-- ============================================================
-- CONFIG
-- ============================================================
local Config = {
    TpWalkSpeed              = 300,      -- studs/s
    TpWalkStep               = 5,        -- min studs per teleport chunk
    IdleShakeAmp             = 0.1,
    IdleShakeAirVelThreshold = 3,
    BlinkOscillations        = 8,
    BlinkAmplitude           = 8,
    BlinkDuration            = 0.4,
    BlinkKey                 = Enum.KeyCode.V,
    JumpPower                = 200,
    PropulsionSpeed          = 200,
    PropulsionUp             = 60,
    PropulsionMaxHold        = 5,
    EntranceDuration         = 1.2,
    EntranceAmplitude        = 30,
    EntranceInterval         = 0.03,
    EdgeVignette             = true,
    OverlayColor             = Color3.fromRGB(200, 30, 30),
    BlinkFovPunch            = 15,
}

-- ============================================================
-- STATE
-- ============================================================
local state = {
    active              = false,
    inEntrance          = false,
    blinkInProgress     = false,
    pendingMove         = Vector3.new(0,0,0),
    lastShakeOffset     = Vector3.new(0,0,0),
    callbacks           = {},
    connections         = {},
    originalWalkSpeed   = nil,
    originalJumpPower   = nil,
    originalUseJumpPower= nil,
    vignetteGui         = nil,
    vignetteThread      = nil,
    spaceHeldSince      = nil,
    lastJumpPress       = 0,
}

-- ============================================================
-- HELPERS
-- ============================================================
local function getChar()
    local char = lp.Character
    local hrp  = char and char:FindFirstChild("HumanoidRootPart")
    local hum  = char and char:FindFirstChildOfClass("Humanoid")
    return char, hrp, hum
end

local function getMoveDirection()
    local cam = workspace.CurrentCamera
    if not cam then return Vector3.new(0,0,0) end
    local look  = cam.CFrame.LookVector
    local right = cam.CFrame.RightVector
    local l = Vector3.new(look.X, 0, look.Z)
    local r = Vector3.new(right.X, 0, right.Z)
    if l.Magnitude > 0.001 then l = l.Unit end
    if r.Magnitude > 0.001 then r = r.Unit end

    local dir = Vector3.new(0,0,0)
    if UIS:IsKeyDown(Enum.KeyCode.W) then dir = dir + l end
    if UIS:IsKeyDown(Enum.KeyCode.S) then dir = dir - l end
    if UIS:IsKeyDown(Enum.KeyCode.D) then dir = dir + r end
    if UIS:IsKeyDown(Enum.KeyCode.A) then dir = dir - r end

    if dir.Magnitude > 0 then dir = dir.Unit end
    return dir
end

local function fireStateChange()
    for _, cb in ipairs(state.callbacks) do
        pcall(cb, state.active)
    end
end

-- ============================================================
-- TP WALK
-- ============================================================
local function tpWalkRender(dt)
    if not state.active or state.inEntrance or state.blinkInProgress then return end
    local _, hrp, hum = getChar()
    if not hrp or not hum or hum.Health <= 0 then return end

    local dir = getMoveDirection()
    if dir.Magnitude < 0.01 then
        state.pendingMove = Vector3.new(0,0,0)
        return
    end

    state.pendingMove = state.pendingMove + dir * Config.TpWalkSpeed * dt

    while state.pendingMove.Magnitude >= Config.TpWalkStep do
        local step = state.pendingMove.Unit * Config.TpWalkStep
        local vY = hrp.AssemblyLinearVelocity.Y
        hrp.CFrame = hrp.CFrame + step
        hrp.AssemblyLinearVelocity = Vector3.new(0, vY, 0)
        state.pendingMove = state.pendingMove - step
    end
end

-- ============================================================
-- IDLE SHAKE
-- ============================================================
local function idleShakeRender(dt)
    if not state.active or state.inEntrance or state.blinkInProgress then
        if state.lastShakeOffset.Magnitude > 0 then
            local _, hrp = getChar()
            if hrp then hrp.CFrame = hrp.CFrame - state.lastShakeOffset end
            state.lastShakeOffset = Vector3.new(0,0,0)
        end
        return
    end

    local _, hrp, hum = getChar()
    if not hrp or not hum or hum.Health <= 0 then return end

    -- Skip if user is pressing WASD (TP walk takes over)
    if getMoveDirection().Magnitude > 0.01 then
        if state.lastShakeOffset.Magnitude > 0 then
            hrp.CFrame = hrp.CFrame - state.lastShakeOffset
            state.lastShakeOffset = Vector3.new(0,0,0)
        end
        return
    end

    local vel       = hrp.AssemblyLinearVelocity
    local horizVel  = Vector3.new(vel.X, 0, vel.Z).Magnitude
    local totalVel  = vel.Magnitude
    local grounded  = hum.FloorMaterial ~= nil and hum.FloorMaterial ~= Enum.Material.Air

    local shouldShake
    if grounded then
        shouldShake = horizVel < 1
    else
        -- In air: shake at apex / float, not during fast fall
        shouldShake = totalVel < Config.IdleShakeAirVelThreshold
    end

    if not shouldShake then
        if state.lastShakeOffset.Magnitude > 0 then
            hrp.CFrame = hrp.CFrame - state.lastShakeOffset
            state.lastShakeOffset = Vector3.new(0,0,0)
        end
        return
    end

    local newOffset = Vector3.new(
        (math.random() - 0.5) * 2,
        (math.random() - 0.5) * 2,
        (math.random() - 0.5) * 2
    ) * Config.IdleShakeAmp

    local prevVel = hrp.AssemblyLinearVelocity
    local realCFrame = hrp.CFrame - state.lastShakeOffset
    hrp.CFrame = realCFrame + newOffset
    hrp.AssemblyLinearVelocity = prevVel
    state.lastShakeOffset = newOffset
end

-- ============================================================
-- PROPULSION (hold Space in air)
-- ============================================================
local function propulsionRender(dt)
    if not state.active or state.inEntrance or state.blinkInProgress then return end
    if not state.spaceHeldSince then return end
    if tick() - state.spaceHeldSince > Config.PropulsionMaxHold then return end

    local _, hrp, hum = getChar()
    if not hrp or not hum or hum.Health <= 0 then return end

    local humState = hum:GetState()
    local inAir = humState == Enum.HumanoidStateType.Freefall
               or humState == Enum.HumanoidStateType.Jumping
    if not inAir then return end

    local dir = getMoveDirection()
    if dir.Magnitude < 0.01 then
        local cam = workspace.CurrentCamera
        if cam then
            local look = cam.CFrame.LookVector
            dir = Vector3.new(look.X, 0, look.Z)
            if dir.Magnitude > 0.001 then dir = dir.Unit end
        end
    end

    hrp.AssemblyLinearVelocity = dir * Config.PropulsionSpeed + Vector3.new(0, Config.PropulsionUp, 0)
end

-- ============================================================
-- ENTRANCE EFFECT (short burst of chaotic TPs)
-- ============================================================
local function playEntranceEffect()
    if state.inEntrance then return end
    state.inEntrance = true
    local _, hrp = getChar()
    if not hrp then state.inEntrance = false; return end

    local baseCFrame = hrp.CFrame
    local startTime  = tick()

    while state.active and tick() - startTime < Config.EntranceDuration do
        local offset = Vector3.new(
            (math.random() - 0.5) * 2 * Config.EntranceAmplitude,
            math.random() * Config.EntranceAmplitude,
            (math.random() - 0.5) * 2 * Config.EntranceAmplitude
        )
        hrp.CFrame = baseCFrame + offset
        task.wait(Config.EntranceInterval)
    end

    if hrp.Parent then hrp.CFrame = baseCFrame end
    state.inEntrance = false
end

-- ============================================================
-- BLINK (V key)
-- ============================================================
local function doBlink()
    if not state.active or state.inEntrance then return end
    if state.blinkInProgress then return end
    state.blinkInProgress = true

    local _, hrp = getChar()
    if not hrp then state.blinkInProgress = false; return end

    local mouse = lp:GetMouse()
    if not mouse or not mouse.Hit then state.blinkInProgress = false; return end

    local targetPos = mouse.Hit.Position + Vector3.new(0, 3, 0)
    local startPos  = hrp.Position
    local startRot  = hrp.CFrame - hrp.CFrame.Position

    local cam = workspace.CurrentCamera
    if not cam then state.blinkInProgress = false; return end

    local rightVec = cam.CFrame.RightVector
    rightVec = Vector3.new(rightVec.X, 0, rightVec.Z)
    if rightVec.Magnitude > 0.001 then rightVec = rightVec.Unit end

    -- Local FOV punch
    local origFov = cam.FieldOfView
    TweenService:Create(cam, TweenInfo.new(0.1), {FieldOfView = origFov + Config.BlinkFovPunch}):Play()

    local savedVel  = hrp.AssemblyLinearVelocity
    local numSteps  = Config.BlinkOscillations
    local stepTime  = Config.BlinkDuration / numSteps

    for i = 1, numSteps do
        if not state.active then break end
        local t          = i / numSteps
        local basePos    = startPos:Lerp(targetPos, t)
        local sign       = (i % 2 == 0) and 1 or -1
        local amplitude  = Config.BlinkAmplitude * (1 - t)   -- converging
        local offset     = rightVec * amplitude * sign

        if hrp.Parent then
            hrp.CFrame = CFrame.new(basePos + offset) * startRot
        end
        task.wait(stepTime)
    end

    if hrp.Parent then
        hrp.CFrame = CFrame.new(targetPos) * startRot
        hrp.AssemblyLinearVelocity = savedVel
    end

    TweenService:Create(cam, TweenInfo.new(0.2), {FieldOfView = origFov}):Play()
    state.blinkInProgress = false
end

-- ============================================================
-- EDGE VIGNETTE
-- ============================================================
local function createVignette()
    if not Config.EdgeVignette then return end
    local parent = game:GetService("CoreGui")
    if gethui then pcall(function() parent = gethui() end) end

    local gui = Instance.new("ScreenGui")
    gui.Name            = "DemonModeFX_" .. tostring(math.random(1, 999999))
    gui.IgnoreGuiInset  = true
    gui.ResetOnSpawn    = false
    gui.ZIndexBehavior  = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder    = 999
    gui.Parent          = parent

    local function makeEdge(name, size, position, gradRot)
        local frame = Instance.new("Frame")
        frame.Name                  = name
        frame.Size                  = size
        frame.Position              = position
        frame.BackgroundColor3      = Config.OverlayColor
        frame.BackgroundTransparency= 0.5
        frame.BorderSizePixel       = 0
        frame.ZIndex                = 1
        frame.Parent                = gui

        local grad = Instance.new("UIGradient")
        grad.Color = ColorSequence.new{
            ColorSequenceKeypoint.new(0, Color3.new(1,1,1)),
            ColorSequenceKeypoint.new(1, Color3.new(0,0,0))
        }
        grad.Rotation = gradRot
        grad.Parent = frame
        return frame
    end

    makeEdge("Top",    UDim2.fromScale(1, 0.2), UDim2.fromScale(0, 0),   90)
    makeEdge("Bottom", UDim2.fromScale(1, 0.2), UDim2.fromScale(0, 0.8), -90)
    makeEdge("Left",   UDim2.fromScale(0.2, 1), UDim2.fromScale(0, 0),   0)
    makeEdge("Right",  UDim2.fromScale(0.2, 1), UDim2.fromScale(0.8, 0), 180)

    state.vignetteGui = gui

    state.vignetteThread = task.spawn(function()
        local t = 0
        while state.active and gui.Parent do
            t = t + 0.05
            local alpha = 0.35 + math.sin(t * 2.5) * 0.15
            for _, child in ipairs(gui:GetChildren()) do
                if child:IsA("Frame") then
                    child.BackgroundTransparency = 1 - alpha
                end
            end
            task.wait(0.05)
        end
    end)
end

local function destroyVignette()
    if state.vignetteThread then
        pcall(function() task.cancel(state.vignetteThread) end)
        state.vignetteThread = nil
    end
    if state.vignetteGui then
        pcall(function() state.vignetteGui:Destroy() end)
        state.vignetteGui = nil
    end
end

-- ============================================================
-- CONNECTIONS
-- ============================================================
local function connectAll()
    table.insert(state.connections, RunService.RenderStepped:Connect(function(dt)
        tpWalkRender(dt)
        idleShakeRender(dt)
        propulsionRender(dt)
    end))

    table.insert(state.connections, UIS.InputBegan:Connect(function(input, processed)
        if processed then return end
        if input.UserInputType ~= Enum.UserInputType.Keyboard then return end

        if input.KeyCode == Enum.KeyCode.Space then
            state.spaceHeldSince = tick()
            if state.active and not state.inEntrance then
                if tick() - state.lastJumpPress < 0.05 then return end
                state.lastJumpPress = tick()

                local _, hrp, hum = getChar()
                if hrp and hum then
                    local hs = hum:GetState()
                    local inAir = hs == Enum.HumanoidStateType.Freefall
                               or hs == Enum.HumanoidStateType.Jumping
                    if inAir then
                        -- Infinite jump: re-boost vertical
                        local vel = hrp.AssemblyLinearVelocity
                        hrp.AssemblyLinearVelocity = Vector3.new(vel.X, Config.JumpPower, vel.Z)
                    end
                end
            end
        elseif input.KeyCode == Config.BlinkKey then
            doBlink()
        end
    end))

    table.insert(state.connections, UIS.InputEnded:Connect(function(input, processed)
        if input.KeyCode == Enum.KeyCode.Space then
            state.spaceHeldSince = nil
        end
    end))

    table.insert(state.connections, lp.CharacterAdded:Connect(function(char)
        if not state.active then return end
        task.wait(0.5)
        local hum = char:FindFirstChildOfClass("Humanoid")
        if hum and state.active then
            state.originalWalkSpeed    = hum.WalkSpeed
            state.originalJumpPower    = hum.JumpPower
            state.originalUseJumpPower = hum.UseJumpPower
            hum.WalkSpeed       = 0
            hum.JumpPower       = Config.JumpPower
            hum.UseJumpPower    = true
        end
    end))
end

local function disconnectAll()
    for _, c in ipairs(state.connections) do
        pcall(function() c:Disconnect() end)
    end
    state.connections = {}
end

-- ============================================================
-- PUBLIC API
-- ============================================================
local VisualMode = {}

function VisualMode.Start()
    if state.active then return end
    state.active = true

    local _, _, hum = getChar()
    if hum then
        state.originalWalkSpeed    = hum.WalkSpeed
        state.originalJumpPower    = hum.JumpPower
        state.originalUseJumpPower = hum.UseJumpPower
        hum.WalkSpeed    = 0
        hum.JumpPower    = Config.JumpPower
        hum.UseJumpPower = true
    end

    state.pendingMove       = Vector3.new(0,0,0)
    state.lastShakeOffset   = Vector3.new(0,0,0)
    state.spaceHeldSince    = nil

    connectAll()
    createVignette()
    playEntranceEffect()
    fireStateChange()
end

function VisualMode.Stop()
    if not state.active then return end
    state.active         = false
    state.inEntrance     = false
    state.blinkInProgress= false

    disconnectAll()

    local _, hrp, hum = getChar()
    if hum then
        if state.originalWalkSpeed    then hum.WalkSpeed    = state.originalWalkSpeed end
        if state.originalJumpPower    then hum.JumpPower    = state.originalJumpPower end
        if state.originalUseJumpPower ~= nil then hum.UseJumpPower = state.originalUseJumpPower end
    end

    if hrp and state.lastShakeOffset.Magnitude > 0 then
        hrp.CFrame = hrp.CFrame - state.lastShakeOffset
    end

    state.pendingMove     = Vector3.new(0,0,0)
    state.lastShakeOffset = Vector3.new(0,0,0)
    state.spaceHeldSince  = nil

    destroyVignette()
    fireStateChange()
end

function VisualMode.IsActive()
    return state.active
end

function VisualMode.OnStateChange(cb)
    table.insert(state.callbacks, cb)
    return function()
        for i, c in ipairs(state.callbacks) do
            if c == cb then
                table.remove(state.callbacks, i)
                break
            end
        end
    end
end

function VisualMode.GetConfig() return Config end
function VisualMode.SetConfig(k, v)
    if Config[k] ~= nil then Config[k] = v end
end

getgenv().VisualModeModule = VisualMode
return VisualMode
