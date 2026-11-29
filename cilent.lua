--[[═══════════════════════════════════════════════════════════════════
     LiBlox Engine Client — MODULAR v6.1
     Dynamically discovers available hook modules in a GitHub repo,
     detects the active game, and loads the matching backend.

     Paste into executor (Velocity / Synapse / Fluxus / Script-Ware).
     Execute once per session.
   ═══════════════════════════════════════════════════════════════════]]

print("[LiBlox] === MODULAR v6.1 START ===")

-- ══════════════════════════════════════════════════════════════════
-- 0. REPO CONFIG (EDIT THIS)
-- ══════════════════════════════════════════════════════════════════
local REPO_OWNER  = "YOUR_USERNAME"
local REPO_NAME   = "YOUR_REPO"
local REPO_BRANCH = "main"
local HOOKS_DIR   = "hooks"   -- folder in repo, or "" for repo root

local WEBSOCKET_URL = "ws://127.0.0.1:8765"

-- clean any previous install
local prev = getgenv and getgenv()._LiBlox_cleanup
if prev then pcall(prev); print("[LiBlox] cleaned previous install") end

local RS       = game:GetService("ReplicatedStorage")
local Players  = game:GetService("Players")
local UIS      = game:GetService("UserInputService")
local HttpSvc  = game:GetService("HttpService")
local Tween    = game:GetService("TweenService")
local RunSvc   = game:GetService("RunService")
local lp       = Players.LocalPlayer
local pg       = lp:WaitForChild("PlayerGui")

-- ══════════════════════════════════════════════════════════════════
-- 1. SAN / FEN HELPERS (SHARED VIA CONTEXT)
-- ══════════════════════════════════════════════════════════════════
local LETTER = { P="",N="N",B="B",R="R",Q="Q",K="K", p="",n="N",b="B",r="R",q="Q",k="K" }

local function algToSq64(alg)
    local f = alg:sub(1,1):byte() - 96
    local r = tonumber(alg:sub(2,2))
    return f + (r - 1) * 8
end

local function pieceAtFen(fen, sq64)
    local rank_idx = math.floor((sq64-1)/8)
    local file     = (sq64-1) % 8
    local ranks    = fen:split(" ")[1]:split("/")
    local rs       = ranks[8 - rank_idx]
    if not rs then return nil end
    local col = 0
    for i = 1, #rs do
        local ch = rs:sub(i,i)
        if ch:match("%d") then
            col = col + tonumber(ch)
        else
            if col == file then return ch end
            col = col + 1
        end
    end
    return nil
end

local function uciToSanFen(uci, fen)
    if #uci < 4 then return uci end
    local from, to, promo = uci:sub(1,2), uci:sub(3,4), uci:sub(5,5)
    local piece  = pieceAtFen(fen, algToSq64(from)) or "0"
    local victim = pieceAtFen(fen, algToSq64(to))   or "0"
    local letter = LETTER[piece] or ""
    if letter == "K" then
        if from=="e1" and to=="g1" then return "O-O"   end
        if from=="e1" and to=="c1" then return "O-O-O" end
        if from=="e8" and to=="g8" then return "O-O"   end
        if from=="e8" and to=="c8" then return "O-O-O" end
    end
    local is_pawn = (piece == "P" or piece == "p")
    local cap = (victim ~= "0") and "x" or ""
    local prefix = is_pawn and (cap ~= "" and from:sub(1,1) or "") or letter
    local suff = promo ~= "" and ("=" .. promo:upper()) or ""
    return prefix .. cap .. to .. suff
end

-- ══════════════════════════════════════════════════════════════════
-- 2. GITHUB MODULE DISCOVERY & LOADER
-- ══════════════════════════════════════════════════════════════════
local function httpGet(url, headers)
    local reqFn = (syn and syn.request)
        or (http and http.request)
        or http_request
        or request
    if reqFn then
        local ok, res = pcall(reqFn, {
            Url = url,
            Method = "GET",
            Headers = headers or { ["User-Agent"] = "LiBlox-Modular-Client" },
        })
        if ok and type(res) == "table" and (res.StatusCode == nil or (res.StatusCode >= 200 and res.StatusCode < 300)) and type(res.Body) == "string" then
            return true, res.Body
        end
    end
    local ok, body = pcall(game.HttpGet, game, url)
    if ok and type(body) == "string" and #body > 0 then
        return true, body
    end
    return false, "HTTP GET failed: " .. tostring(url)
end

local function joinPath(base, name)
    if base == "" then return name end
    return base .. "/" .. name
end

local function discoverHookFiles()
    local dirPath = HOOKS_DIR:gsub("^/+", ""):gsub("/+$", "")
    local apiUrl = string.format(
        "https://api.github.com/repos/%s/%s/contents/%s?ref=%s",
        REPO_OWNER, REPO_NAME, dirPath, REPO_BRANCH
    )
    local rawBase = string.format(
        "https://raw.githubusercontent.com/%s/%s/%s/%s",
        REPO_OWNER, REPO_NAME, REPO_BRANCH, dirPath ~= "" and (dirPath .. "/") or ""
    )

    -- Primary: query GitHub Contents API to see all files in hooks/
    local files = {}
    local okApi, apiBody = httpGet(apiUrl, {
        ["User-Agent"] = "LiBlox-Modular-Client",
        ["Accept"]     = "application/vnd.github+json",
    })
    if okApi then
        local okJson, decoded = pcall(HttpSvc.JSONDecode, HttpSvc, apiBody)
        if okJson and type(decoded) == "table" and #decoded > 0 then
            for _, entry in ipairs(decoded) do
                if type(entry) == "table" and entry.type == "file" and type(entry.name) == "string" then
                    if entry.name:match("%.luau?$") then
                        table.insert(files, {
                            name = entry.name,
                            url  = entry.download_url or (rawBase .. entry.name),
                        })
                    end
                end
            end
            if #files > 0 then
                return files, "GitHub API"
            end
        end
    end

    -- Fallback: manifest.json in raw repo if GitHub API is rate-limited
    local okMan, manBody = httpGet(rawBase .. "manifest.json")
    if okMan then
        local okJson, decoded = pcall(HttpSvc.JSONDecode, HttpSvc, manBody)
        if okJson and type(decoded) == "table" then
            for _, fname in ipairs(decoded) do
                if type(fname) == "string" and fname:match("%.luau?$") then
                    table.insert(files, {
                        name = fname,
                        url  = rawBase .. fname,
                    })
                end
            end
            if #files > 0 then
                return files, "manifest.json"
            end
        end
    end

    return nil, "Could not list hooks from GitHub API or manifest.json"
end

local function loadMatchingBackend()
    local files, source = discoverHookFiles()
    if not files then
        return nil, source
    end

    local names = {}
    for _, f in ipairs(files) do table.insert(names, f.name) end
    print(string.format("[LiBlox] found %d hook(s) via %s: %s", #files, source, table.concat(names, ", ")))

    local ctx = {
        RS          = RS,
        Players     = Players,
        UIS         = UIS,
        HttpSvc     = HttpSvc,
        Tween       = Tween,
        RunSvc      = RunSvc,
        lp          = lp,
        pg          = pg,
        algToSq64   = algToSq64,
        pieceAtFen  = pieceAtFen,
        uciToSanFen = uciToSanFen,
    }

    for _, file in ipairs(files) do
        local okGet, code = httpGet(file.url)
        if not okGet then
            warn("[LiBlox] failed to download hook", file.name, ":", code)
        else
            local chunk, compileErr = loadstring(code, "@LiBlox/" .. file.name)
            if not chunk then
                warn("[LiBlox] compile error in", file.name, ":", compileErr)
            else
                local okMod, mod = pcall(chunk)
                if not okMod or type(mod) ~= "table" or type(mod.detect) ~= "function" or type(mod.install) ~= "function" then
                    warn("[LiBlox] invalid hook module:", file.name, okMod and "missing detect/install" or mod)
                else
                    local okDet, matched = pcall(mod.detect, ctx)
                    if okDet and matched then
                        print("[LiBlox] matched game hook:", mod.name or file.name)
                        local okInst, backend, instErr = pcall(mod.install, ctx)
                        if not okInst then
                            return nil, "install threw error in " .. file.name .. ": " .. tostring(backend)
                        end
                        if not backend then
                            return nil, "install failed in " .. file.name .. ": " .. tostring(instErr)
                        end
                        backend.name = backend.name or mod.name or file.name:gsub("%.luau?$", "")
                        return backend, nil
                    end
                end
            end
        end
    end

    return nil, "No hook matched the current game"
end

local Backend, loadErr = loadMatchingBackend()
if not Backend then
    warn("[LiBlox] *** Backend load failed:", loadErr, "***")
    return
end

local GAME_KIND = Backend.name
print("[LiBlox] backend installed:", GAME_KIND)

-- ══════════════════════════════════════════════════════════════════
-- 3. DATA TABLES
-- ══════════════════════════════════════════════════════════════════
local MODES = {
    { name="QUICK",    depth=6,  time=0.5,  color=Color3.fromRGB(140,220,140), desc="Instant · shallow search" },
    { name="NORMAL",   depth=10, time=1.5,  color=Color3.fromRGB(  0,255, 65), desc="Fast & reliable · default" },
    { name="BALANCED", depth=14, time=2.5,  color=Color3.fromRGB(  0,220,220), desc="Deeper search" },
    { name="DEEP",     depth=20, time=5.0,  color=Color3.fromRGB(255,180, 40), desc="Serious analysis" },
    { name="MAX",      depth=30, time=10.0, color=Color3.fromRGB(255, 80, 70), desc="Full power · several seconds" },
}
local STYLE_META = {
    { name="ADAPTIVE",     color=Color3.fromRGB(  0,220,220), desc="Shifts with the position" },
    { name="BALANCED",     color=Color3.fromRGB(  0,255, 65), desc="Solid all-round play" },
    { name="GAMBIT",       color=Color3.fromRGB(180, 80,255), desc="Sacrifices for the attack", gambit=true },
    { name="SUPER_GAMBIT", color=Color3.fromRGB(255, 60,180), desc="Max aggression · traps · sacrifices", gambit=true },
    { name="OFFENSIVE",    color=Color3.fromRGB(255, 80, 70), desc="Attacks & activity" },
    { name="TACTICAL",     color=Color3.fromRGB(255,180, 40), desc="Sharp forcing lines" },
    { name="DEFENSIVE",    color=Color3.fromRGB( 80,150,255), desc="King safety first" },
    { name="TECHNICAL",    color=Color3.fromRGB(140,220,255), desc="Positional · endgame mastery" },
}
local OPENING_META = {
    { name="Any",                     desc="Let the engine pick" },
    { name="Italian Game",            desc="Classical 1.e4 e5" },
    { name="Ruy Lopez",               desc="Pressure on f7" },
    { name="Scotch Game",             desc="Open central play" },
    { name="King's Gambit",           desc="f-pawn sac for center", gambit=true },
    { name="Evans Gambit",            desc="b4 pawn sac", gambit=true },
    { name="Queen's Gambit Declined", desc="Solid structural d4" },
    { name="Queen's Gambit Accepted", desc="Accept gambit actively" },
    { name="London System",           desc="Dark-square setup" },
    { name="English Opening",         desc="Flank control with c4" },
    { name="Sicilian Najdorf",        desc="Sharp 1…c5 counter" },
    { name="Sicilian Dragon",         desc="Fianchetto · mutual attacks" },
    { name="French Defense",          desc="e6/d5 fortress" },
    { name="Caro-Kann",               desc="Rock-solid defense" },
    { name="Scandinavian",            desc="Early queen action" },
    { name="Pirc Defense",            desc="Hypermodern" },
    { name="Slav Defense",            desc="Sturdy c6 support" },
    { name="King's Indian",           desc="Hypermodern kingside attack" },
    { name="Nimzo-Indian",            desc="Control e4 with pieces" },
    { name="Dutch Defense",           desc="Aggressive f5" },
    { name="Benko Gambit",            desc="Queenside pressure", gambit=true },
    { name="Budapest Gambit",         desc="Surprise gambit", gambit=true },
    { name="Albin Counter-Gambit",    desc="Rare d4 counter", gambit=true },
    { name="Alien Gambit",            desc="Caro-Kann 5.Ng5 h6 6.Nxf7!?", gambit=true },
    { name="Alien Gambit (Nd2)",      desc="Alien via 3.Nd2", gambit=true },
    { name="Alien Gambit (Bf5)",      desc="Alien vs ...Bf5", gambit=true },
    { name="Scotch Gambit",           desc="4.Bc4 instead of Nxd4", gambit=true },
    { name="Danish Gambit",           desc="Double pawn sac for bishops", gambit=true },
    { name="Latvian Gambit",          desc="2...f5!? counter", gambit=true },
    { name="Elephant Gambit",         desc="2...d5 · early queen", gambit=true },
    { name="Smith-Morra Gambit",      desc="Anti-Sicilian c3/d4 sac", gambit=true },
    { name="Blackmar-Diemer Gambit",  desc="d4/e4 pawn sac", gambit=true },
}
local function findStyle(n) for _,m in next,STYLE_META do if m.name==n then return m end end return STYLE_META[2] end
local function findMode(n)  for _,m in next,MODES      do if m.name==n then return m end end return MODES[2]      end

-- ══════════════════════════════════════════════════════════════════
-- 4. SHARED GUI CONSTANTS
-- ══════════════════════════════════════════════════════════════════
local HIGHLIGHT_CLR = Color3.fromRGB(0, 255, 65)
local BG_CLR        = Color3.fromRGB(5, 15, 5)
local PANEL_BG      = Color3.fromRGB(0, 30, 10)
local BTN_BG        = Color3.fromRGB(0, 40, 15)
local ROW_BG        = Color3.fromRGB(20, 30, 20)
local DIM_TEXT      = Color3.fromRGB(100, 150, 100)
local FONT          = Enum.Font.Code
local PANEL_W, PANEL_H = 340, 480

-- ══════════════════════════════════════════════════════════════════
-- 5. WEBSOCKET
-- ══════════════════════════════════════════════════════════════════
local function make_ws(url)
    local rawConn, api
    if syn and syn.websocket and syn.websocket.connect then
        local ok, c = pcall(syn.websocket.connect, url)
        if ok and c then rawConn = c; api = "syn" end
    end
    if not rawConn and fluxus and fluxus.websocket and fluxus.websocket.connect then
        local ok, c = pcall(fluxus.websocket.connect, url)
        if ok and c then rawConn = c; api = "fluxus" end
    end
    if not rawConn and WebSocket then
        if WebSocket.connect then
            local ok, c = pcall(WebSocket.connect, url)
            if ok and c then rawConn = c; api = "std" end
        elseif WebSocket.new then
            local ok, c = pcall(WebSocket.new, url)
            if ok and c then rawConn = c; api = "new" end
        end
    end
    if not rawConn then return nil, "no WebSocket API" end

    local w = { OnMessage = nil, Send = function() end, Close = function() end }
    if api == "syn" or api == "fluxus" then
        w.OnMessage = rawConn.OnMessage
        w.Send  = function(_, msg) rawConn:Send(msg) end
        w.Close = function() pcall(rawConn.Close, rawConn) end
    else
        w.OnMessage = rawConn.OnMessage or rawConn.Message
        w.Send  = function(_, msg) rawConn:Send(msg) end
        w.Close = function() pcall(rawConn.Close, rawConn) end
    end
    return w, api
end

-- ══════════════════════════════════════════════════════════════════
-- 6. STATE
-- ══════════════════════════════════════════════════════════════════
local ws, wsConnected = nil, false
local isThinking, autoHinter, hintActive = false, false, false
local styleName, openingName, modeName = "BALANCED", "Any", "NORMAL"
local lastFen, lastResult, overlay = nil, nil, nil
local destroyed = false

-- ══════════════════════════════════════════════════════════════════
-- 7. GUI
-- ══════════════════════════════════════════════════════════════════
local function buildGui()
    local oldPanel = pg:FindFirstChild("LiBloxEnginePanel")
    if oldPanel then oldPanel:Destroy() end

    local sg = Instance.new("ScreenGui")
    sg.Name = "LiBloxEnginePanel"
    sg.ResetOnSpawn = false
    sg.IgnoreGuiInset = true
    sg.DisplayOrder = 999
    sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    sg.Parent = pg

    local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1920,1080)
    local fit = math.clamp(math.min(vp.X/(PANEL_W+40), vp.Y/(PANEL_H+80)), 0.70, 1.20)

    local panel = Instance.new("CanvasGroup", sg)
    panel.Size = UDim2.fromOffset(PANEL_W, PANEL_H)
    panel.Position = UDim2.fromOffset(20, 100)
    panel.BackgroundColor3 = BG_CLR
    panel.BackgroundTransparency = 0.02
    panel.BorderSizePixel = 0
    panel.GroupTransparency = 0

    local uis = Instance.new("UIScale", panel); uis.Scale = fit*0.85
    local ps  = Instance.new("UIStroke", panel)
    ps.Color = HIGHLIGHT_CLR; ps.Thickness = 1.2; ps.Transparency = 0.35
    ps.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    Instance.new("UICorner", panel).CornerRadius = UDim.new(0,5)

    local tb = Instance.new("Frame", panel)
    tb.Size = UDim2.new(1,0,0,30); tb.BackgroundColor3 = PANEL_BG; tb.BorderSizePixel = 0
    Instance.new("UICorner", tb).CornerRadius = UDim.new(0,5)
    local title = Instance.new("TextLabel", tb)
    title.Text = "◤ LiBlox v6.1 · "..GAME_KIND.." ◢"
    title.Font = FONT; title.TextSize = 13; title.TextColor3 = HIGHLIGHT_CLR
    title.BackgroundTransparency = 1
    title.Size = UDim2.new(1,-80,1,0); title.Position = UDim2.fromOffset(10,0)
    title.TextXAlignment = Enum.TextXAlignment.Left

    local function titleBtn(txt, xo, col)
        local b = Instance.new("TextButton", tb)
        b.Text = txt; b.Font = FONT; b.TextSize = 18; b.TextColor3 = col
        b.BackgroundTransparency = 1; b.AutoButtonColor = false
        b.Size = UDim2.fromOffset(28,30); b.Position = UDim2.new(1,xo,0,0)
        return b
    end
    local minBtn   = titleBtn("−", -58, HIGHLIGHT_CLR)
    local closeBtn = titleBtn("×", -28, Color3.fromRGB(255,70,70))

    local content = Instance.new("Frame", panel)
    content.Size = UDim2.new(1,0,1,-30); content.Position = UDim2.fromOffset(0,30)
    content.BackgroundTransparency = 1

    local led = Instance.new("Frame", content)
    led.Size = UDim2.fromOffset(8,8); led.Position = UDim2.fromOffset(14,16)
    led.BackgroundColor3 = Color3.fromRGB(180,180,180); led.BorderSizePixel = 0
    Instance.new("UICorner", led).CornerRadius = UDim.new(1,0)

    local status = Instance.new("TextLabel", content)
    status.Text = "OFFLINE"; status.Font = FONT; status.TextSize = 12
    status.TextColor3 = Color3.fromRGB(255,100,100); status.BackgroundTransparency = 1
    status.Size = UDim2.new(1,-40,0,16); status.Position = UDim2.fromOffset(28,10)
    status.TextXAlignment = Enum.TextXAlignment.Left

    local detail = Instance.new("TextLabel", content)
    detail.Text = "waiting for engine…"; detail.Font = FONT; detail.TextSize = 10
    detail.TextColor3 = DIM_TEXT; detail.BackgroundTransparency = 1
    detail.Size = UDim2.new(1,-40,0,12); detail.Position = UDim2.fromOffset(28,26)
    detail.TextXAlignment = Enum.TextXAlignment.Left

    local function divider(y)
        local d = Instance.new("Frame", content)
        d.Size = UDim2.new(1,-20,0,1); d.Position = UDim2.fromOffset(10,y)
        d.BackgroundColor3 = HIGHLIGHT_CLR; d.BackgroundTransparency = 0.75; d.BorderSizePixel = 0
    end
    divider(42)

    local function makeBtn(txt, y, col, h)
        h = h or 40
        local b = Instance.new("TextButton", content)
        b.Text = txt; b.Font = FONT; b.TextSize = 13; b.TextColor3 = col or HIGHLIGHT_CLR
        b.BackgroundColor3 = BTN_BG; b.BorderSizePixel = 0; b.AutoButtonColor = false
        b.Selectable = true
        b.Size = UDim2.new(1,-20,0,h); b.Position = UDim2.fromOffset(10,y)
        local s = Instance.new("UIStroke", b)
        s.Color = col or HIGHLIGHT_CLR; s.Thickness = 1; s.Transparency = 0.5
        Instance.new("UICorner", b).CornerRadius = UDim.new(0,4)
        return b
    end

    local autoBtn = makeBtn("> AUTO HINTER: OFF", 50, nil, 40)
    local hlBtn   = makeBtn("> HIGHLIGHT NEXT MOVE", 94, nil, 40)
    local nameBtn = makeBtn("> SHOW MOVE NAME", 138, nil, 40)

    local function sectionHeader(txt, y)
        local l = Instance.new("TextLabel", content)
        l.Text = txt; l.Font = FONT; l.TextSize = 9; l.TextColor3 = DIM_TEXT
        l.BackgroundTransparency = 1
        l.Size = UDim2.new(1,-20,0,12); l.Position = UDim2.fromOffset(12,y)
        l.TextXAlignment = Enum.TextXAlignment.Left
    end
    local function makeRow(y, initialName, initialDesc)
        local btn = makeBtn("", y, nil, 36); btn.TextXAlignment = Enum.TextXAlignment.Left
        local nl = Instance.new("TextLabel", btn)
        nl.Text = initialName; nl.Font = FONT; nl.TextSize = 12; nl.TextColor3 = HIGHLIGHT_CLR
        nl.BackgroundTransparency = 1
        nl.Size = UDim2.new(1,-50,1,0); nl.Position = UDim2.fromOffset(14,0)
        nl.TextXAlignment = Enum.TextXAlignment.Left
        local chev = Instance.new("TextLabel", btn)
        chev.Text = "▾"; chev.Font = FONT; chev.TextSize = 14; chev.TextColor3 = HIGHLIGHT_CLR
        chev.BackgroundTransparency = 1
        chev.Size = UDim2.fromOffset(20,36); chev.Position = UDim2.new(1,-24,0,0)
        local desc = Instance.new("TextLabel", content)
        desc.Text = initialDesc; desc.Font = FONT; desc.TextSize = 10; desc.TextColor3 = HIGHLIGHT_CLR
        desc.TextTransparency = 0.35; desc.BackgroundTransparency = 1
        desc.Size = UDim2.new(1,-24,0,14); desc.Position = UDim2.fromOffset(12, y+38)
        desc.TextXAlignment = Enum.TextXAlignment.Left
        desc.TextTruncate = Enum.TextTruncate.AtEnd
        return btn, nl, chev, desc
    end

    sectionHeader("STYLE", 184)
    local styleBtn, styleNameLbl, styleChev, styleDesc = makeRow(198, styleName, findStyle(styleName).desc)
    sectionHeader("OPENING", 258)
    local openingBtn, openingNameLbl, openingChev, openingDesc = makeRow(272, openingName, "Let the engine choose")
    sectionHeader("MODE", 328)
    local modeBtn, modeNameLbl, modeChev, modeDesc = makeRow(340, modeName, findMode(modeName).desc)

    divider(396)
    local clearBtn = makeBtn("> CLEAR HINT", 402, Color3.fromRGB(220,120,120), 30)

    return {
        sg=sg, panel=panel, uis=uis, ps=ps, tb=tb, title=title,
        minBtn=minBtn, closeBtn=closeBtn, content=content,
        led=led, status=status, detail=detail,
        autoBtn=autoBtn, hlBtn=hlBtn, nameBtn=nameBtn,
        styleBtn=styleBtn, styleNameLbl=styleNameLbl, styleChev=styleChev, styleDesc=styleDesc,
        openingBtn=openingBtn, openingNameLbl=openingNameLbl, openingChev=openingChev, openingDesc=openingDesc,
        modeBtn=modeBtn, modeNameLbl=modeNameLbl, modeChev=modeChev, modeDesc=modeDesc,
        clearBtn=clearBtn,
    }
end

local gui = buildGui()
print("[LiBlox] GUI built")

-- ══════════════════════════════════════════════════════════════════
-- 8. STATUS + HOVER + DRAG + DROPDOWN
-- ══════════════════════════════════════════════════════════════════
local function setStatus(main, det, col)
    col = col or HIGHLIGHT_CLR
    gui.status.Text = main; gui.status.TextColor3 = col; gui.led.BackgroundColor3 = col
    if det then gui.detail.Text = det end
end
setStatus("READY", "hooked to "..GAME_KIND)

task.spawn(function()
    local t = 0
    while not destroyed and gui.sg.Parent do
        t += 0.05
        gui.led.BackgroundTransparency = 0.15 + ((math.sin(t*2.5)+1)/2) * 0.35
        task.wait(0.05)
    end
end)

local function applyAccent(col)
    Tween:Create(gui.ps, TweenInfo.new(0.35), { Color = col }):Play()
    Tween:Create(gui.styleNameLbl, TweenInfo.new(0.35), { TextColor3 = col }):Play()
    Tween:Create(gui.styleDesc, TweenInfo.new(0.35), { TextColor3 = col }):Play()
end

local function attachHover(btn)
    btn.MouseEnter:Connect(function()
        Tween:Create(btn, TweenInfo.new(0.12), { BackgroundColor3 = Color3.fromRGB(0,60,22) }):Play()
    end)
    btn.MouseLeave:Connect(function()
        Tween:Create(btn, TweenInfo.new(0.18), { BackgroundColor3 = BTN_BG }):Play()
    end)
end
for _, b in next, {gui.autoBtn,gui.hlBtn,gui.nameBtn,gui.styleBtn,gui.openingBtn,gui.modeBtn,gui.clearBtn} do
    attachHover(b)
end

local drag = { active=false, offset=Vector2.zero, target=Vector2.new(20,100), current=Vector2.new(20,100) }
gui.tb.InputBegan:Connect(function(inp)
    if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then
        drag.active = true
        drag.offset = Vector2.new(inp.Position.X, inp.Position.Y) - gui.panel.AbsolutePosition
    end
end)
local dragConn = UIS.InputChanged:Connect(function(inp)
    if not drag.active then return end
    if inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch then
        local vp = workspace.CurrentCamera.ViewportSize
        local t = Vector2.new(inp.Position.X, inp.Position.Y) - drag.offset
        drag.target = Vector2.new(
            math.clamp(t.X, -gui.panel.AbsoluteSize.X + 60, vp.X - 60),
            math.clamp(t.Y, 30, vp.Y - 30))
    end
end)
local dragEnd = UIS.InputEnded:Connect(function(inp)
    if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then
        drag.active = false
    end
end)
local heartbeat = RunSvc.RenderStepped:Connect(function(dt)
    local d = drag.target - drag.current
    if d.Magnitude > 0.05 then
        drag.current = drag.current + d * math.min(1, dt*20)
        gui.panel.Position = UDim2.fromOffset(drag.current.X, drag.current.Y)
    elseif drag.current ~= drag.target then
        drag.current = drag.target
        gui.panel.Position = UDim2.fromOffset(drag.current.X, drag.current.Y)
    end
end)

local activeDD
local function closeDD()
    if activeDD then local d = activeDD; activeDD = nil; if d.close then d.close() end end
end
local function openDD(anchor, options, current, onSelect, accent)
    closeDD(); accent = accent or HIGHLIGHT_CLR
    local ap, as = anchor.AbsolutePosition, anchor.AbsoluteSize
    local rowH = 34
    local maxH = math.min(240, #options*(rowH+2)+8)
    local scrim = Instance.new("TextButton", gui.sg)
    scrim.Text=""; scrim.BackgroundTransparency=1; scrim.Modal=true
    scrim.Size=UDim2.fromScale(1,1); scrim.ZIndex=500
    local cg = Instance.new("CanvasGroup", gui.sg)
    cg.Size=UDim2.fromOffset(as.X,maxH); cg.Position=UDim2.fromOffset(ap.X, ap.Y+as.Y-8)
    cg.BackgroundColor3=BG_CLR; cg.BackgroundTransparency=0.02; cg.GroupTransparency=1
    cg.ClipsDescendants=true; cg.ZIndex=501
    Instance.new("UIStroke", cg).Color=accent
    Instance.new("UICorner", cg).CornerRadius=UDim.new(0,4)
    local sf = Instance.new("ScrollingFrame", cg)
    sf.Size=UDim2.fromScale(1,1); sf.BackgroundTransparency=1; sf.BorderSizePixel=0
    sf.ScrollBarThickness=4; sf.ScrollBarImageColor3=accent; sf.ScrollBarImageTransparency=0.5
    sf.CanvasSize=UDim2.new(); sf.AutomaticCanvasSize=Enum.AutomaticSize.Y
    sf.ScrollingDirection=Enum.ScrollingDirection.Y; sf.ZIndex=502
    Instance.new("UIPadding", sf).PaddingTop = UDim.new(0,4)
    local lay = Instance.new("UIListLayout", sf)
    lay.Padding=UDim.new(0,2); lay.SortOrder=Enum.SortOrder.LayoutOrder

    local function close()
        if not cg.Parent then return end
        Tween:Create(cg, TweenInfo.new(0.12), {
            GroupTransparency=1, Position=UDim2.fromOffset(ap.X, ap.Y+as.Y+4)
        }):Play()
        task.delay(0.13, function() scrim:Destroy(); cg:Destroy() end)
        if activeDD and activeDD.cg == cg then activeDD = nil end
    end

    for i, opt in next, options do
        local isSel = (opt.name == current)
        local rc = opt.color or (opt.gambit and Color3.fromRGB(180,80,255)) or accent
        local row = Instance.new("TextButton", sf)
        row.Text=""; row.AutoButtonColor=false; row.Selectable=true
        row.Size=UDim2.new(1,-8,0,rowH)
        row.BackgroundColor3 = isSel and accent or ROW_BG
        row.BackgroundTransparency = isSel and 0.70 or 0.88
        row.BorderSizePixel=0; row.LayoutOrder=i; row.ZIndex=503
        Instance.new("UICorner", row).CornerRadius=UDim.new(0,3)
        local dot = Instance.new("Frame", row)
        dot.Size=UDim2.fromOffset(6,6); dot.Position=UDim2.new(0,10,0.5,-3)
        dot.BackgroundColor3=rc; dot.BorderSizePixel=0; dot.ZIndex=504
        Instance.new("UICorner", dot).CornerRadius=UDim.new(1,0)
        local nl = Instance.new("TextLabel", row)
        nl.Text=(opt.gambit and "⚡ " or "")..opt.name
        nl.Font=FONT; nl.TextSize=12
        nl.TextColor3 = isSel and accent or Color3.fromRGB(210,235,210)
        nl.BackgroundTransparency=1
        nl.Size=UDim2.new(1,-30,0,14); nl.Position=UDim2.fromOffset(24,2)
        nl.TextXAlignment=Enum.TextXAlignment.Left; nl.ZIndex=504
        local dl = Instance.new("TextLabel", row)
        dl.Text=opt.desc or ""; dl.Font=FONT; dl.TextSize=9; dl.TextColor3=DIM_TEXT
        dl.BackgroundTransparency=1
        dl.Size=UDim2.new(1,-30,0,12); dl.Position=UDim2.fromOffset(24,17)
        dl.TextXAlignment=Enum.TextXAlignment.Left
        dl.TextTruncate=Enum.TextTruncate.AtEnd; dl.ZIndex=504
        row.Activated:Connect(function() onSelect(opt); close() end)
    end
    scrim.Activated:Connect(close)
    Tween:Create(cg, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
        GroupTransparency=0, Position=UDim2.fromOffset(ap.X, ap.Y+as.Y+2)
    }):Play()
    activeDD = { cg=cg, close=close }
end

local function setStyle(n)
    styleName = n
    local m = findStyle(n)
    gui.styleNameLbl.Text = n
    gui.styleDesc.Text = m.desc
    applyAccent(m.color)
end
local function setOpening(n)
    openingName = n
    gui.openingNameLbl.Text = n
    for _, m in next, OPENING_META do
        if m.name == n then
            gui.openingDesc.Text = m.desc
            local c = m.gambit and Color3.fromRGB(180,80,255) or HIGHLIGHT_CLR
            gui.openingNameLbl.TextColor3 = c
            gui.openingDesc.TextColor3 = c
            break
        end
    end
end
local function setMode(n)
    modeName = n
    local m = findMode(n)
    gui.modeNameLbl.Text = n
    gui.modeDesc.Text = m.desc
    gui.modeNameLbl.TextColor3 = m.color
    gui.modeChev.TextColor3 = m.color
    gui.modeDesc.TextColor3 = m.color
    Tween:Create(gui.modeBtn.UIStroke, TweenInfo.new(0.3), { Color = m.color }):Play()
end
setStyle(styleName); setOpening(openingName); setMode(modeName)

local minimized = false
gui.minBtn.Activated:Connect(function()
    minimized = not minimized
    closeDD()
    gui.content.Visible = not minimized
    Tween:Create(gui.panel, TweenInfo.new(0.28), {
        Size = UDim2.fromOffset(PANEL_W, minimized and 30 or PANEL_H)
    }):Play()
    gui.minBtn.Text = minimized and "+" or "−"
    gui.title.Text  = minimized and "◤ LiBlox [ min ] ◢" or ("◤ LiBlox v6.1 · "..GAME_KIND.." ◢")
end)

-- ══════════════════════════════════════════════════════════════════
-- 9. OVERLAY + HINT
-- ══════════════════════════════════════════════════════════════════
local function clearOverlay()
    if overlay then overlay:Destroy(); overlay = nil end
end
local function clearHint()
    clearOverlay()
    hintActive = false
    pcall(Backend.clearArrow)
    lastFen = nil
end
local function showOverlay(san, destSq, sub)
    clearOverlay()
    if not destSq then return end
    local pos = Backend.squareScreenPos(destSq)
    if not pos then return end
    local accent = findStyle(styleName).color
    local ov = Instance.new("Frame", gui.sg)
    ov.AnchorPoint = Vector2.new(0.5,1)
    ov.Position = UDim2.fromOffset(pos.X, pos.Y - 10)
    ov.Size = UDim2.fromOffset(0,0)
    ov.BackgroundColor3 = BG_CLR
    ov.BackgroundTransparency = 0.05
    ov.BorderSizePixel = 0
    ov.ZIndex = 100
    local s = Instance.new("UIStroke", ov)
    s.Color = accent; s.Thickness = 2; s.Transparency = 0.1
    Instance.new("UICorner", ov).CornerRadius = UDim.new(0,4)
    local lbl = Instance.new("TextLabel", ov)
    lbl.Text = ">> "..san; lbl.Font = FONT; lbl.TextSize = 18; lbl.TextColor3 = accent
    lbl.BackgroundTransparency = 1; lbl.Size = UDim2.fromScale(1,1); lbl.ZIndex = 101
    if sub then
        local sl = Instance.new("TextLabel", ov)
        sl.Text = sub; sl.Font = FONT; sl.TextSize = 10; sl.TextColor3 = accent
        sl.TextTransparency = 0.25; sl.BackgroundTransparency = 1
        sl.Size = UDim2.new(1,0,0,12); sl.Position = UDim2.new(0,0,1,-14); sl.ZIndex = 101
    end
    local w = math.max(140, #san*12 + 30 + (sub and #sub*6 or 0))
    local h = sub and 48 or 34
    Tween:Create(ov, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
        { Size = UDim2.fromOffset(w,h) }):Play()
    task.spawn(function()
        while overlay == ov and ov.Parent do
            local p2 = Backend.squareScreenPos(destSq)
            if p2 then
                ov.Position = UDim2.fromOffset(p2.X, p2.Y - 10)
            end
            task.wait(0.1)
        end
    end)
    task.delay(8, function() if overlay == ov then clearOverlay(); hintActive = false end end)
    overlay = ov
end

-- ══════════════════════════════════════════════════════════════════
-- 10. WS CONNECT
-- ══════════════════════════════════════════════════════════════════
local function connectWS()
    if wsConnected and ws then return true end
    local wrapper, err = make_ws(WEBSOCKET_URL)
    if not wrapper then
        warn("[LiBlox] WS connect failed:", err)
        return false
    end
    ws = wrapper; wsConnected = true
    print("[LiBlox] WS connected via", err)
    if ws.OnMessage then
        ws.OnMessage:Connect(function(msg)
            local ok, dec = pcall(HttpSvc.JSONDecode, HttpSvc, msg)
            if not ok or type(dec) ~= "table" then return end
            if dec.type == "result" then
                lastResult = dec
            elseif dec.type == "error" then
                warn("[LiBlox] Engine error:", dec.error)
            end
        end)
    end
    return true
end

-- ══════════════════════════════════════════════════════════════════
-- 11. REQUEST PIPELINE
-- ══════════════════════════════════════════════════════════════════
local function requestEngine(doHighlight, overrideFen)
    if isThinking then return end
    local fen = overrideFen or Backend.getFen()
    if not fen then
        setStatus("NO BOARD", "waiting for a game…", Color3.fromRGB(255,150,40))
        return
    end
    isThinking = true
    clearHint()
    lastFen = fen

    if not connectWS() then
        setStatus("OFFLINE", "check Python server", Color3.fromRGB(255,100,100))
        isThinking = false
        return
    end

    local mode = findMode(modeName)
    setStatus("THINKING… ["..modeName.."]",
        "depth "..mode.depth.." · "..mode.time.."s",
        Color3.fromRGB(255,200,40))
    lastResult = nil

    local req = {
        type="analyze", fen=fen, depth=mode.depth, time_limit=mode.time,
        style=styleName, mode=modeName, multipv=1, use_book=true,
    }
    if openingName ~= "Any" then req.opening = openingName end

    local ok, err = pcall(function() ws:Send(HttpSvc:JSONEncode(req)) end)
    if not ok then
        setStatus("SEND ERROR", tostring(err):sub(1,30), Color3.fromRGB(255,100,100))
        isThinking = false
        return
    end

    task.spawn(function()
        local t0 = os.clock()
        local timeout = mode.time + 8
        while lastResult == nil and os.clock()-t0 < timeout do task.wait(0.1) end
        isThinking = false
        if not lastResult then
            setStatus("TIMEOUT", "engine took too long", Color3.fromRGB(255,100,100))
            return
        end
        local res = lastResult; lastResult = nil
        if res.error then
            setStatus("ENGINE ERROR", tostring(res.error):sub(1,40), Color3.fromRGB(255,100,100))
            return
        end
        if not res.moves or #res.moves == 0 then
            setStatus("NO MOVES", "position has no legal moves", Color3.fromRGB(255,100,100))
            return
        end
        local curFen = Backend.getFen()
        if curFen ~= fen then return end

        local best = res.moves[1]
        local san  = Backend.uciToSan(best.move, fen)
        local evalStr = best.mate_in and ("MATE in "..best.mate_in)
                                      or string.format("eval %+.2f", (best.score or 0)/100)
        local bookStr = res.book and (" | "..res.book) or ""
        local det     = evalStr..bookStr..string.format(" | %dms", res.time_ms or 0)
        local accent  = findStyle(styleName).color

        local dest = Backend.drawArrow(best.move, accent)
        hintActive = true
        if doHighlight then setStatus("HINT: "..san, det, accent)
        else                 setStatus("MOVE: "..san, det, accent) end
        if dest then showOverlay(san, dest, det) end
    end)
end

-- ══════════════════════════════════════════════════════════════════
-- 12. INSTALL HOOK
-- ══════════════════════════════════════════════════════════════════
Backend.installHook(function(newFen)
    if destroyed then return end
    if newFen == lastFen then return end
    clearHint()
    if not autoHinter then return end
    if not Backend.shouldHintNow() then return end
    requestEngine(true, newFen)
end)
print("[LiBlox] hook installed")

-- ══════════════════════════════════════════════════════════════════
-- 13. BUTTON HANDLERS
-- ══════════════════════════════════════════════════════════════════
gui.autoBtn.Activated:Connect(function()
    autoHinter = not autoHinter
    gui.autoBtn.Text = autoHinter and "> AUTO HINTER: ON" or "> AUTO HINTER: OFF"
    local c = autoHinter and Color3.fromRGB(255,200,40) or HIGHLIGHT_CLR
    gui.autoBtn.TextColor3 = c
    Tween:Create(gui.autoBtn.UIStroke, TweenInfo.new(0.2), { Color=c }):Play()
    if autoHinter then requestEngine(true) else clearHint() end
end)

gui.hlBtn.Activated:Connect(function()
    if hintActive then clearHint(); setStatus("CLEARED", "hint toggled off")
    else requestEngine(true) end
end)

gui.nameBtn.Activated:Connect(function() requestEngine(false) end)

gui.styleBtn.Activated:Connect(function()
    openDD(gui.styleBtn, STYLE_META, styleName, function(o) setStyle(o.name) end, findStyle(styleName).color)
end)
gui.openingBtn.Activated:Connect(function()
    openDD(gui.openingBtn, OPENING_META, openingName, function(o) setOpening(o.name) end, findStyle(styleName).color)
end)
gui.modeBtn.Activated:Connect(function()
    openDD(gui.modeBtn, MODES, modeName, function(o) setMode(o.name) end, findMode(modeName).color)
end)
gui.clearBtn.Activated:Connect(function()
    clearHint()
    setStatus("CLEARED", "hint removed", findStyle(styleName).color)
end)

-- ══════════════════════════════════════════════════════════════════
-- 14. IDLE STATUS REFRESHER
-- ══════════════════════════════════════════════════════════════════
task.spawn(function()
    while not destroyed and gui.sg.Parent do
        local fen = Backend.getFen()
        if fen and not isThinking and not overlay then
            local mode = findMode(modeName)
            setStatus("READY · "..modeName.." · "..GAME_KIND,
                "drag title · depth "..mode.depth,
                findStyle(styleName).color)
        elseif not fen and not isThinking then
            setStatus("WAITING", "join a game to begin", Color3.fromRGB(255,150,40))
        end
        task.wait(1)
    end
end)

-- ══════════════════════════════════════════════════════════════════
-- 15. CLOSE + CLEANUP
-- ══════════════════════════════════════════════════════════════════
local function cleanup()
    destroyed = true
    if ws and wsConnected then pcall(function() ws:Close() end) end
    if heartbeat then heartbeat:Disconnect() end
    if dragConn then dragConn:Disconnect() end
    if dragEnd then dragEnd:Disconnect() end
    closeDD()
    clearOverlay()
    pcall(Backend.clearArrow)
    pcall(Backend.uninstallHook)
    if gui and gui.sg then gui.sg:Destroy() end
    if getgenv then getgenv()._LiBlox_cleanup = nil end
    print("[LiBlox] closed")
end

gui.closeBtn.Activated:Connect(cleanup)
if getgenv then getgenv()._LiBlox_cleanup = cleanup end

-- ══════════════════════════════════════════════════════════════════
-- 16. ENTRANCE
-- ══════════════════════════════════════════════════════════════════
gui.panel.Position = UDim2.fromOffset(20, 120)
drag.current = Vector2.new(20, 120)
drag.target  = Vector2.new(20, 100)
task.delay(0.05, function()
    Tween:Create(gui.panel, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
        { Position = UDim2.fromOffset(20, 100) }):Play()
end)

print("[LiBlox] === READY ("..GAME_KIND..") ===")
print("[LiBlox] panel visible top-left")
print("[LiBlox] WS:", WEBSOCKET_URL)
