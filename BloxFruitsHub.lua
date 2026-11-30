--!nolint
--[[
	Blox Fruits Hub v1.0  -  written from scratch on the Airflow UI (AirflowUI.lua next to it).
	Run:  loadstring(readfile("BloxFruitsHub.lua"))()

	Game facts this script relies on were read from the reference hubs you supplied (GB Hub: lines noted below);
	nothing is copied as code. What is NOT confirmed is marked  UNVERIFIED  and can be changed from the Setup tab.
	No key system, no remote code, no reporting: the only network call is Roblox's own teleport / server browser.
]]

local genv = (type(getgenv) == "function" and getgenv()) or _G
if type(genv.__BFHub) == "table" and type(genv.__BFHub.Destroy) == "function" then pcall(genv.__BFHub.Destroy) end
local Hub = { alive = true, conns = {}, instances = {}, version = "1.0.0" }
genv.__BFHub = Hub

-- #PURE_BEGIN ---------------------------------------------------------------------------------------------
-- Logic with no Roblox objects in it, so it can be checked without the game.
local Logic = {}

-- GB Hub lines 69-71: place ids of the three seas (two ids each: normal and new-universe places)
Logic.SeaByPlace = { [2753915549] = 1, [85211729168715] = 1, [4442272183] = 2, [79091703265657] = 2, [7449423635] = 3, [100117331123089] = 3 }
-- GB Hub lines 2075-2080: quests that are never level quests
Logic.QuestBlacklist = { MarineQuest = true, BartiloQuest = true, CitizenQuest = true, Trainees = true }
-- GB Hub lines 2113-2127: past these levels the game's own quest list points at the next sea, so the last quest of the sea is repeated
Logic.SeaCaps = {
	[1] = { From = 700, Mob = "Galley Captain", Quest = "FountainQuest", Id = 2, Level = 700 },
	[2] = { From = 1500, Mob = "Water Fighter", Quest = "ForgottenQuest", Id = 2, Level = 1450 },
}
-- GB Hub lines 460-497: the five stat names the AddPoint remote takes
Logic.Stats = { "Melee", "Defense", "Sword", "Gun", "Demon Fruit" }
Logic.ToolTips = { "Melee", "Sword", "Gun", "Blox Fruit" }

-- the quest for a level: the highest LevelReq not above it that asks for more than one kill (single kills are bosses)
function Logic.pickQuest(quests, level, sea)
	local cap = Logic.SeaCaps[sea]
	if cap and level >= cap.From then return { Mob = cap.Mob, Quest = cap.Quest, Id = cap.Id, Level = cap.Level } end
	local best, pick = 0, nil
	for questName, list in pairs(quests) do
		if not Logic.QuestBlacklist[questName] and type(list) == "table" then
			for id, q in pairs(list) do
				local req = type(q) == "table" and q.LevelReq
				if type(req) == "number" and req <= level and req >= best and type(q.Task) == "table" then
					for mob, count in pairs(q.Task) do
						if type(count) == "number" and count > 1 then best = req; pick = { Mob = mob, Quest = questName, Id = id, Level = req } end
					end
				end
			end
		end
	end
	return pick
end
function Logic.titleMatches(title, mob)
	if type(title) ~= "string" or type(mob) ~= "string" then return false end
	return string.find(string.lower(title), string.lower(mob), 1, true) ~= nil
end
-- GB Hub lines 1203-1212: the server browser returns { [jobId] = { Count = players } }
function Logic.pickServer(servers, maxPlayers, currentJob)
	local best, bestCount
	for jobId, info in pairs(servers or {}) do
		local count = type(info) == "table" and tonumber(info.Count)
		if count and count <= maxPlayers and jobId ~= currentJob and (not bestCount or count < bestCount) then best, bestCount = jobId, count end
	end
	return best, bestCount
end
function Logic.statPoints(available, perTick)
	if type(available) ~= "number" or available <= 0 then return 0 end
	return math.min(available, perTick)
end
function Logic.nearest(items, origin)
	local best, bestDistance
	for _, item in ipairs(items) do
		local d = (item.Position - origin).Magnitude
		if not bestDistance or d < bestDistance then best, bestDistance = item, d end
	end
	return best, bestDistance
end
-- #PURE_END -----------------------------------------------------------------------------------------------
Hub.Logic = Logic

-- ===============================================================================================================
-- services and helpers
-- ===============================================================================================================
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local CollectionService = game:GetService("CollectionService")
local TeleportService = game:GetService("TeleportService")
local VirtualUser = game:GetService("VirtualUser")
local LP = Players.LocalPlayer

local function say(...) print("[BFHub]", ...) end
local function bad(scope, err) warn("[BFHub] " .. scope .. ": " .. tostring(err)) end
local function track(conn) table.insert(Hub.conns, conn); return conn end
local function own(inst) table.insert(Hub.instances, inst); return inst end
local function char() return LP.Character end
local function hrp() local c = char(); return c and c:FindFirstChild("HumanoidRootPart") end
local function humanoid() local c = char(); return c and c:FindFirstChildOfClass("Humanoid") end
local function alive(model)
	if not model or not model.Parent then return false end
	local h = model:FindFirstChildOfClass("Humanoid")
	return h ~= nil and h.Health > 0 and model:FindFirstChild("HumanoidRootPart") ~= nil
end
local Sea = Logic.SeaByPlace[game.PlaceId] or 1
local function remote()
	local folder = RS:FindFirstChild("Remotes")
	return folder and folder:FindFirstChild("CommF_")
end
local function call(...)
	local r = remote()
	if not r then return false end
	local args = table.pack(...)
	local ok, result = pcall(function() return r:InvokeServer(table.unpack(args, 1, args.n)) end)
	return ok, result
end
local function waitFor(seconds) task.wait(seconds) return Hub.alive end

-- settings (every control writes here; loops read here)
local S = {
	Farm = false, FarmNearest = false, FastAttack = true, Bring = true, Haki = true, Weapon = "Melee",
	TweenSpeed = 150, Height = 20, AttackRadius = 60, AttackDelay = 0.1, BringRadius = 250,
	Chests = false, Fruits = false, StoreFruit = false, FruitPattern = "Fruit",
	AutoStats = false, Stat = "Melee", StatPoints = 3,
	EspPlayers = false, EspChests = false, EspFruits = false,
	NoClip = false, WalkSpeed = 16, SpeedOn = false, AntiAFK = true,
	HopMax = 8, Island = nil,
}
local status = function(text) Hub.status = text end

-- ===============================================================================================================
-- moving: a linear tween of the root, a body that holds it still, and noclip while a feature is moving
-- ===============================================================================================================
local Move = {}
function Move.hold(on)
	local root = hrp()
	if not root then return end
	local old = root:FindFirstChild("BFHold")
	if on and not old then
		local bv = Instance.new("BodyVelocity")
		bv.Name = "BFHold"
		bv.MaxForce = Vector3.new(1e5, 1e5, 1e5)
		bv.Velocity = Vector3.zero
		bv.Parent = root
	elseif not on and old then
		old:Destroy()
	end
end
function Move.stop() if Move.tween then pcall(function() Move.tween:Cancel() end); Move.tween = nil end end
-- keepGoing() is asked every tenth of a second; false cancels the move
function Move.go(target, keepGoing)
	local root = hrp()
	if not root then return false end
	local distance = (target.Position - root.Position).Magnitude
	if distance < 4 then root.CFrame = target; return true end
	Move.hold(true)
	local tween = TweenService:Create(root, TweenInfo.new(distance / math.max(S.TweenSpeed, 20), Enum.EasingStyle.Linear), { CFrame = target })
	Move.tween = tween
	tween:Play()
	while tween.PlaybackState == Enum.PlaybackState.Playing and Hub.alive do
		if keepGoing and not keepGoing() then tween:Cancel(); break end
		task.wait(0.1)
	end
	Move.tween = nil
	return (root.Position - target.Position).Magnitude < 8
end
local function moving() return S.Farm or S.FarmNearest or S.Chests or S.Fruits or Hub.travelling end

-- ===============================================================================================================
-- combat: weapon, haki, one hit message to the server for everything in range, bring mobs
-- ===============================================================================================================
local Combat = {}
function Combat.tool(kind)
	local function scan(container)
		if not container then return nil end
		for _, t in ipairs(container:GetChildren()) do
			if t:IsA("Tool") and t.ToolTip == kind then return t end
		end
	end
	return scan(char()) or scan(LP:FindFirstChild("Backpack"))
end
function Combat.equip()
	local hum = humanoid()
	local tool = Combat.tool(S.Weapon)
	if hum and tool and tool.Parent ~= char() then pcall(function() hum:EquipTool(tool) end) end
end
function Combat.haki()
	local c = char()
	if S.Haki and c and not c:FindFirstChild("HasBuso") then call("Buso") end    -- GB Hub 6555-6570
end
function Combat.setup()
	local modules = RS:FindFirstChild("Modules")
	local net = modules and modules:FindFirstChild("Net")
	Combat.attackRemote = net and net:FindFirstChild("RE/RegisterAttack")
	Combat.hitRemote = net and net:FindFirstChild("RE/RegisterHit")
	Combat.flags = modules and modules:FindFirstChild("Flags")
end
function Combat.sendHits()
	if Combat.send then return Combat.send end
	local scripts = LP:FindFirstChild("PlayerScripts")
	local ls = scripts and scripts:FindFirstChildOfClass("LocalScript")
	if not ls or type(getsenv) ~= "function" then return nil end
	local ok, env = pcall(getsenv, ls)
	if ok and type(env) == "table" and type(env._G) == "table" then Combat.send = env._G.SendHitsToServer end
	return Combat.send
end
local HIT_PARTS = { "RightLowerArm", "RightUpperArm", "LeftLowerArm", "LeftUpperArm", "RightHand", "LeftHand" }
-- GB Hub 17645-17725: register the swing, then send { model, part } pairs by whichever path the game currently uses
function Combat.hit(enemies)
	if not Combat.attackRemote or not Combat.hitRemote then return end
	local targets, last = {}, nil
	for _, e in ipairs(enemies) do
		if not e:GetAttribute("IsBoat") then
			local part = e:FindFirstChild(HIT_PARTS[math.random(#HIT_PARTS)]) or e.PrimaryPart
			if part then table.insert(targets, { e, part }); last = part end
		end
	end
	if not last then return end
	Combat.attackRemote:FireServer(0)
	local okFlag, remoteThread = pcall(function() return require(Combat.flags).COMBAT_REMOTE_THREAD or false end)
	if okFlag and remoteThread then
		local send = Combat.sendHits()
		if send then send(last, targets) end
	elseif okFlag then
		Combat.hitRemote:FireServer(last, targets)
	end
end
function Combat.enemiesNear(position, radius, name)
	local out = {}
	local folder = workspace:FindFirstChild("Enemies")
	if not folder then return out end
	for _, e in ipairs(folder:GetChildren()) do
		if alive(e) and (not name or string.find(e.Name, name, 1, true)) and (e.HumanoidRootPart.Position - position).Magnitude <= radius then table.insert(out, e) end
	end
	return out
end
-- pull same-name mobs onto one spot (GB Hub 555: the physics radius is raised so the server accepts it)
function Combat.bring(target)
	local root = hrp()
	if not root or not alive(target) then return end
	pcall(function() sethiddenproperty(LP, "SimulationRadius", math.huge) end)
	for _, e in ipairs(Combat.enemiesNear(root.Position, S.BringRadius, target.Name)) do
		if e ~= target then
			pcall(function()
				e.HumanoidRootPart.CFrame = target.HumanoidRootPart.CFrame
				e.HumanoidRootPart.CanCollide = false
				e.Humanoid.WalkSpeed = 0
			end)
		end
	end
end
-- stand above a mob until it dies (or the feature is switched off)
function Combat.kill(mob, stillOn)
	while Hub.alive and stillOn() and alive(mob) do
		local root = hrp()
		if not root then return end
		Combat.equip()
		Combat.haki()
		local target = mob.HumanoidRootPart.CFrame * CFrame.new(0, S.Height, 0)
		if (root.Position - target.Position).Magnitude > 40 then Move.go(target, stillOn) else root.CFrame = target end
		if S.Bring then Combat.bring(mob) end
		task.wait()
	end
end

-- ===============================================================================================================
-- quests: the game's own Quests module decides by level; the NPC is found through GuideModule like the reference hub
-- ===============================================================================================================
local Quest = {}
function Quest.load()
	local ok, data = pcall(function() return require(RS:WaitForChild("Quests", 10)) end)
	Quest.data = ok and data or nil
	local okg, guide = pcall(function() return require(RS:WaitForChild("GuideModule", 10)) end)
	Quest.guide = okg and guide or nil
	return Quest.data ~= nil
end
-- GB Hub 2810-2820 and 2605-2630: the quest frame and the tracked-quest frame both carry the title
function Quest.state()
	local gui = LP:FindFirstChild("PlayerGui")
	local main = gui and gui:FindFirstChild("Main")
	local frame = main and main:FindFirstChild("Quest")
	if frame and frame.Visible then
		local ok, text = pcall(function() return frame.Container.QuestTitle.Title.Text end)
		return true, ok and text or ""
	end
	local tracked = gui and gui:FindFirstChild("TrackedQuestFrame")
	if tracked and tracked.Enabled then
		local ok, text = pcall(function() return tracked.Frame.header.textLabel.Text end)
		return true, ok and text or ""
	end
	return false, ""
end
local function npcCFrame(name)
	for _, folder in ipairs({ workspace:FindFirstChild("NPCs"), RS:FindFirstChild("NPCs") }) do
		if folder then
			for _, npc in ipairs(folder:GetChildren()) do
				if npc.Name == name and npc:FindFirstChild("HumanoidRootPart") then return npc.HumanoidRootPart.CFrame end
			end
		end
	end
end
function Quest.point(mob)
	local guide = Quest.guide
	local name = guide and guide.Data and guide.Data.LastClosestNPC
	local cf = name and npcCFrame(name)
	if cf then return cf end
	-- UNVERIFIED fallback: the quest giver standing nearest to where that mob spawns
	local spawns = workspace:FindFirstChild("_WorldOrigin") and workspace._WorldOrigin:FindFirstChild("EnemySpawns")
	local npcs = workspace:FindFirstChild("NPCs")
	if spawns and npcs then
		local anchor
		for _, s in ipairs(spawns:GetChildren()) do if string.find(s.Name, mob, 1, true) then anchor = s.Position break end end
		if anchor then
			local list = {}
			for _, npc in ipairs(npcs:GetChildren()) do
				local r = npc:FindFirstChild("HumanoidRootPart")
				if r then table.insert(list, { Position = r.Position, CFrame = r.CFrame }) end
			end
			local best = Logic.nearest(list, anchor)
			return best and best.CFrame
		end
	end
end
function Quest.spawnPoint(mob)
	local spawns = workspace:FindFirstChild("_WorldOrigin") and workspace._WorldOrigin:FindFirstChild("EnemySpawns")
	if not spawns then return nil end
	local root = hrp()
	local list = {}
	for _, s in ipairs(spawns:GetChildren()) do
		if string.find(s.Name, mob, 1, true) then table.insert(list, s) end
	end
	local best = root and Logic.nearest(list, root.Position) or list[1]
	return best and best.CFrame
end

-- ===============================================================================================================
-- the loops
-- ===============================================================================================================
local function loop(name, interval, fn)
	task.spawn(function()
		while Hub.alive do
			local ok, err = pcall(fn)
			if not ok then bad(name, err); task.wait(1) end
			task.wait(interval)
		end
	end)
end

-- farm by level
loop("farm", 0.1, function()
	if not S.Farm or not Quest.data then return end
	local level = LP.Data.Level.Value
	local q = Logic.pickQuest(Quest.data, level, Sea)
	if not q then status("no quest for level " .. level); return end
	local active, title = Quest.state()
	if active and not Logic.titleMatches(title, q.Mob) then call("AbandonQuest"); task.wait(0.3); return end
	if not active then
		status("taking " .. q.Quest)
		local cf = Quest.point(q.Mob)
		if cf then Move.go(cf, function() return S.Farm end); task.wait(0.3) end
		call("StartQuest", q.Quest, q.Id)
		task.wait(0.5)
		return
	end
	local folder = workspace:FindFirstChild("Enemies")
	local mob
	if folder then
		local list = {}
		for _, e in ipairs(folder:GetChildren()) do
			if alive(e) and string.find(e.Name, q.Mob, 1, true) then table.insert(list, { Position = e.HumanoidRootPart.Position, Model = e }) end
		end
		local root = hrp()
		local best = root and Logic.nearest(list, root.Position)
		mob = best and best.Model
	end
	if mob then
		status("killing " .. mob.Name)
		Combat.kill(mob, function() return S.Farm end)
	else
		local cf = Quest.spawnPoint(q.Mob)
		status(cf and ("heading to " .. q.Mob .. " spawn") or ("waiting for " .. q.Mob))
		if cf then
			Move.go(cf * CFrame.new(0, S.Height, 0), function()
				local root = hrp()
				return S.Farm and root ~= nil and #Combat.enemiesNear(root.Position, 400, q.Mob) == 0
			end)
		end
		task.wait(0.5)
	end
end)

-- farm whatever is nearest
loop("nearest", 0.1, function()
	if not S.FarmNearest then return end
	local root = hrp()
	if not root then return end
	local list = {}
	for _, e in ipairs(Combat.enemiesNear(root.Position, 2000)) do table.insert(list, { Position = e.HumanoidRootPart.Position, Model = e }) end
	local best = Logic.nearest(list, root.Position)
	if best then status("nearest: " .. best.Model.Name); Combat.kill(best.Model, function() return S.FarmNearest end) else status("no enemies near"); task.wait(0.5) end
end)

-- one hit message for everything in range, as often as the delay says
loop("attack", 0.05, function()
	if not S.FastAttack or not (S.Farm or S.FarmNearest) then return end
	local root = hrp()
	if not root then return end
	Combat.hit(Combat.enemiesNear(root.Position, S.AttackRadius))
	task.wait(S.AttackDelay)
end)

-- chests: GB Hub 3178 reads the "_ChestTagged" tag
loop("chests", 0.2, function()
	if not S.Chests then return end
	local root = hrp()
	if not root then return end
	local list = {}
	for _, c in ipairs(CollectionService:GetTagged("_ChestTagged")) do
		local part = c:IsA("BasePart") and c or c.PrimaryPart
		if part and part.Parent then table.insert(list, { Position = part.Position, CFrame = part.CFrame }) end
	end
	local best = Logic.nearest(list, root.Position)
	if not best then status("no chests"); task.wait(1); return end
	status("chest")
	Move.go(best.CFrame, function() return S.Chests end)
	task.wait(0.4)
end)

-- dropped fruits. UNVERIFIED: how a dropped fruit is named; the pattern is the "Fruit name pattern" box in Setup
local function droppedFruits()
	local out = {}
	for _, child in ipairs(workspace:GetChildren()) do
		if (child:IsA("Tool") or child:IsA("Model")) and string.find(child.Name, S.FruitPattern, 1, true) then
			local handle = child:FindFirstChild("Handle") or child.PrimaryPart
			if handle then table.insert(out, { Position = handle.Position, CFrame = handle.CFrame, Model = child }) end
		end
	end
	return out
end
loop("fruits", 0.5, function()
	if not S.Fruits then return end
	local root = hrp()
	if not root then return end
	local best = Logic.nearest(droppedFruits(), root.Position)
	if not best then status("no dropped fruit"); return end
	status("fruit: " .. best.Model.Name)
	Move.go(best.CFrame, function() return S.Fruits end)
end)
-- GB Hub 1034: StoreFruit takes the fruit's original name and the tool
loop("store", 2, function()
	if not S.StoreFruit then return end
	local backpack = LP:FindFirstChild("Backpack")
	if not backpack then return end
	for _, tool in ipairs(backpack:GetChildren()) do
		if tool:IsA("Tool") and tool.ToolTip == "Blox Fruit" then
			call("StoreFruit", tool:GetAttribute("OriginalName"), tool)
			task.wait(0.4)
		end
	end
end)

-- stats: GB Hub 460-497
loop("stats", 1, function()
	if not S.AutoStats then return end
	local points = LP.Data.Points.Value
	local amount = Logic.statPoints(points, S.StatPoints)
	if amount > 0 then call("AddPoint", S.Stat, amount) end
end)

-- haki also runs on its own while nothing is moving
loop("haki", 1, function() if S.Haki and (S.Farm or S.FarmNearest) then Combat.haki() end end)

-- keep the character from falling or snagging while a feature is moving it
track(RunService.Stepped:Connect(function()
	local c = char()
	if not c then return end
	if S.NoClip or moving() then
		for _, p in ipairs(c:GetDescendants()) do if p:IsA("BasePart") and p.CanCollide then p.CanCollide = false end end
	end
end))
loop("hold", 0.3, function()
	if not moving() then Move.hold(false); Move.stop() end
end)
track(RunService.Heartbeat:Connect(function()
	local hum = humanoid()
	if hum and S.SpeedOn then hum.WalkSpeed = S.WalkSpeed end
end))
track(LP.Idled:Connect(function()
	if S.AntiAFK then VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end
end))

-- ===============================================================================================================
-- ESP: Roblox Highlights (no executor drawing needed)
-- ===============================================================================================================
local Esp = { marks = {} }
local function highlight(adornee, color)
	local mark = Esp.marks[adornee]
	if mark and mark.Parent then return end
	mark = Instance.new("Highlight")
	mark.Adornee = adornee
	mark.FillColor, mark.OutlineColor, mark.FillTransparency = color, color, 0.75
	mark.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	local parent = (type(gethui) == "function" and gethui()) or game:GetService("CoreGui")
	mark.Parent = parent
	Esp.marks[adornee] = mark
end
local function clearMarks(keep)
	for adornee, mark in pairs(Esp.marks) do
		if not keep[adornee] or not adornee.Parent then mark:Destroy(); Esp.marks[adornee] = nil end
	end
end
loop("esp", 1, function()
	local keep = {}
	if S.EspPlayers then
		for _, p in ipairs(Players:GetPlayers()) do
			if p ~= LP and p.Character then keep[p.Character] = true; highlight(p.Character, Color3.fromRGB(255, 90, 90)) end
		end
	end
	if S.EspChests then
		for _, c in ipairs(CollectionService:GetTagged("_ChestTagged")) do keep[c] = true; highlight(c, Color3.fromRGB(255, 210, 80)) end
	end
	if S.EspFruits then
		for _, f in ipairs(droppedFruits()) do keep[f.Model] = true; highlight(f.Model, Color3.fromRGB(120, 255, 160)) end
	end
	clearMarks(keep)
end)

-- ===============================================================================================================
-- travel
-- ===============================================================================================================
local Travel = {}
function Travel.islands()
	local names = {}
	local origin = workspace:FindFirstChild("_WorldOrigin")
	local locations = origin and origin:FindFirstChild("Locations")
	if locations then for _, l in ipairs(locations:GetChildren()) do table.insert(names, l.Name) end end
	table.sort(names)
	return names
end
function Travel.to(name)
	local origin = workspace:FindFirstChild("_WorldOrigin")
	local place = origin and origin:FindFirstChild("Locations") and origin.Locations:FindFirstChild(name)
	if not place then return false end
	Hub.travelling = true
	-- UNVERIFIED: how high above the marker is a safe place to arrive
	Move.go(place.CFrame * CFrame.new(0, 80, 0), function() return Hub.travelling end)
	Hub.travelling = false
	return true
end
function Travel.hop(maxPlayers)
	local browser = RS:FindFirstChild("__ServerBrowser")
	if not browser then return false end
	for page = math.random(1, 40), 100 do
		local ok, servers = pcall(function() return browser:InvokeServer(page) end)
		if ok then
			local job = Logic.pickServer(servers, maxPlayers, game.JobId)
			if job then TeleportService:TeleportToPlaceInstance(game.PlaceId, job); return true end
		end
		task.wait(0.2)
	end
	return false
end

-- ===============================================================================================================
-- the window (Airflow UI)
-- ===============================================================================================================
local function loadUI()
	local ok, source = pcall(function() return readfile("AirflowUI.lua") end)
	if not ok then error("AirflowUI.lua was not found next to BloxFruitsHub.lua (workspace folder).") end
	return loadstring(source)()
end
local Airflow = loadUI()

local Window = Airflow:Window({ Title = "Blox Fruits", Subtitle = "Sea " .. Sea, Keybind = Enum.KeyCode.RightControl, Loading = false })
local function try(scope, fn) local ok, result = pcall(fn); if not ok then bad("ui " .. scope, result) end return ok and result or nil end
local function notify(title, content) try("notify", function() Airflow:Notify({ Title = title, Content = content, Duration = 4 }) end) end
local function tab(name) return try("tab " .. name, function() return Window:Tab({ Title = name }) end) end
local function section(t, name) return t and try("section " .. name, function() return t:Section(name) end) end
local function toggle(sec, name, key, default, desc, after)
	return sec and try("toggle " .. name, function()
		return sec:Toggle({ Title = name, Description = desc, Default = default, Flag = "BF_" .. key, Callback = function(v) S[key] = v; if after then after(v) end end })
	end)
end
local function slider(sec, name, key, lo, hi, default, step, suffix)
	return sec and try("slider " .. name, function()
		return sec:Slider({ Title = name, Min = lo, Max = hi, Step = step or 1, Increment = step or 1, Default = default, Suffix = suffix, Flag = "BF_" .. key, Callback = function(v) S[key] = v end })
	end)
end
local function dropdown(sec, name, key, options, default)
	return sec and try("dropdown " .. name, function()
		return sec:Dropdown({ Title = name, Options = options, Default = default, Flag = "BF_" .. key, Callback = function(v) S[key] = v end })
	end)
end
local function button(sec, name, desc, run)
	return sec and try("button " .. name, function() return sec:Button({ Title = name, Description = desc, Callback = function() local ok, err = pcall(run); if not ok then bad(name, err) end end }) end)
end
local function input(sec, name, key, default)
	return sec and try("input " .. name, function()
		return sec:Input({ Title = name, Default = default, Placeholder = default, Flag = "BF_" .. key, Callback = function(v) if v and v ~= "" then S[key] = v end end })
	end)
end

-- Farm
local tFarm = tab("Farm")
local sMain = section(tFarm, "Auto farm")
toggle(sMain, "Farm by level", "Farm", false, "Takes the quest for your level, kills its mobs, repeats.")
toggle(sMain, "Farm nearest enemy", "FarmNearest", false, "Kills whatever is closest, no quest.")
dropdown(sMain, "Weapon", "Weapon", Logic.ToolTips, "Melee")
toggle(sMain, "Fast attack", "FastAttack", true, "One hit message for every enemy in range.")
toggle(sMain, "Bring mobs", "Bring", true, "Pulls same-name mobs onto the one you are fighting.")
toggle(sMain, "Auto Buso haki", "Haki", true)
local sTune = section(tFarm, "Tuning")
slider(sTune, "Travel speed", "TweenSpeed", 50, 350, 150, 5, " studs/s")
slider(sTune, "Height above mob", "Height", 5, 40, 20, 1)
slider(sTune, "Attack range", "AttackRadius", 20, 120, 60, 5)
slider(sTune, "Attack delay", "AttackDelay", 0.05, 0.5, 0.1, 0.01, " s")
slider(sTune, "Bring range", "BringRadius", 50, 500, 250, 10)
local sStatus = section(tFarm, "Status")
local statusBox = sStatus and try("status", function() return sStatus:Paragraph({ Title = "Now", Content = "Idle" }) end)
task.spawn(function()
	while Hub.alive do
		if statusBox then
			local text = Hub.status or "Idle"
			try("status text", function() if statusBox.SetDesc then statusBox:SetDesc(text) elseif statusBox.SetText then statusBox:SetText(text) end end)
		end
		task.wait(0.5)
	end
end)

-- Items
local tItems = tab("Items")
local sChest = section(tItems, "Chests")
toggle(sChest, "Collect chests", "Chests", false, "Flies to the nearest chest, one after another.")
local sFruit = section(tItems, "Fruits")
toggle(sFruit, "Collect dropped fruit", "Fruits", false, "Flies to fruit lying on the map.")
toggle(sFruit, "Store fruit automatically", "StoreFruit", false, "Puts fruit you hold into storage.")
input(sFruit, "Fruit name pattern", "FruitPattern", "Fruit")

-- Stats
local tStats = tab("Stats")
local sStat = section(tStats, "Auto stats")
toggle(sStat, "Spend points", "AutoStats", false)
dropdown(sStat, "Put them in", "Stat", Logic.Stats, "Melee")
slider(sStat, "Points per step", "StatPoints", 1, 50, 3, 1)

-- Travel
local tTravel = tab("Travel")
local sIsland = section(tTravel, "Islands")
local islands = Travel.islands()
if #islands > 0 then
	dropdown(sIsland, "Island", "Island", islands, islands[1])
	button(sIsland, "Go", "Flies there. Press again to go elsewhere.", function()
		if not S.Island then return end
		task.spawn(function() Travel.to(S.Island) end)
	end)
	button(sIsland, "Stop", nil, function() Hub.travelling = false; Move.stop() end)
else
	try("islands note", function() return sIsland:Paragraph({ Title = "Islands", Content = "No island markers found in this place." }) end)
end

-- Visuals
local tVis = tab("Visuals")
local sEsp = section(tVis, "ESP")
toggle(sEsp, "Players", "EspPlayers", false)
toggle(sEsp, "Chests", "EspChests", false)
toggle(sEsp, "Dropped fruit", "EspFruits", false)

-- Player
local tPlayer = tab("Player")
local sPlayer = section(tPlayer, "Character")
toggle(sPlayer, "Walk speed", "SpeedOn", false)
slider(sPlayer, "Speed", "WalkSpeed", 16, 120, 16, 1)
toggle(sPlayer, "Noclip", "NoClip", false)
toggle(sPlayer, "Anti-AFK", "AntiAFK", true)
local sTeam = section(tPlayer, "Team")
button(sTeam, "Join Pirates", nil, function() call("SetTeam", "Pirates") end)
button(sTeam, "Join Marines", nil, function() call("SetTeam", "Marines") end)

-- Server
local tServer = tab("Server")
local sServer = section(tServer, "Servers")
slider(sServer, "Max players", "HopMax", 1, 11, 8, 1)
button(sServer, "Hop to a quieter server", "Uses the game's server browser.", function() if not Travel.hop(S.HopMax) then notify("Server hop", "No suitable server found.") end end)
button(sServer, "Rejoin this server", nil, function() TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LP) end)
button(sServer, "Copy job id", nil, function() if setclipboard then setclipboard(game.JobId) end end)

-- ===============================================================================================================
-- start and teardown
-- ===============================================================================================================
function Hub.Destroy()
	Hub.alive = false
	S.Farm, S.FarmNearest, S.Chests, S.Fruits, S.NoClip = false, false, false, false, false
	Move.stop()
	Move.hold(false)
	for _, c in ipairs(Hub.conns) do pcall(function() c:Disconnect() end) end
	for adornee, mark in pairs(Esp.marks) do pcall(function() mark:Destroy() end) end
	for _, i in ipairs(Hub.instances) do pcall(function() i:Destroy() end) end
	pcall(function() Window:Destroy() end)
	if genv.__BFHub == Hub then genv.__BFHub = nil end
end

Combat.setup()
local questsOk = Quest.load()
if not questsOk then notify("Quests", "The game's quest list could not be read: Farm by level is off.") end
if not Combat.attackRemote then notify("Fast attack", "The attack remotes were not found: fast attack is off.") end
notify("Blox Fruits Hub", "Loaded for Sea " .. Sea .. ".  RightControl hides the window.")
say("loaded; sea", Sea, "quests", questsOk)
return Hub
