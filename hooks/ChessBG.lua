return {
    name = "ChessBG",

    detect = function(ctx)
        return ctx.RS:FindFirstChild("ChessBG") ~= nil
    end,

    install = function(ctx)
        local ChessBG = ctx.RS:WaitForChild("ChessBG", 10)
        if not ChessBG then return nil, "ChessBG folder not found" end
        local Remotes = ChessBG:WaitForChild("Remotes", 10)
        if not Remotes then return nil, "ChessBG.Remotes not found" end
        local ChessRemote = Remotes:WaitForChild("Chess", 10)
        if not ChessRemote then return nil, "ChessBG.Remotes.Chess not found" end

        local pg = ctx.pg
        local seated, playing = false, false
        local mySide, boardCF, sqSize, currentState = nil, nil, nil, nil
        local onChangeCallback = nil
        local remoteConn, visConn, b2dWatcher = nil, nil, nil
        local activeHint = nil
        local hintFolder3D, hintFrame2D = nil, nil

        local function unpack64(p)
            if type(p) ~= "table" or type(p.b) ~= "string" then return nil end
            local b = table.create(64, false)
            for i = 1, 64 do
                local ch = string.sub(p.b, i, i)
                b[i] = (ch ~= "." and ch ~= "") and ch or false
            end
            return {
                b    = b,
                turn = p.turn or "w",
                K    = p.K, Q = p.Q, k = p.k, q = p.q,
                ep   = p.ep,
                half = p.half or 0,
                full = p.full or 1,
            }
        end

        local function stateToFen(st)
            if not st or not st.b then return nil end
            local ranks = {}
            for r = 7, 0, -1 do
                local row, empty = {}, 0
                for f = 0, 7 do
                    local p = st.b[r * 8 + f + 1]
                    if p and p ~= "." then
                        if empty > 0 then
                            table.insert(row, tostring(empty))
                            empty = 0
                        end
                        table.insert(row, p)
                    else
                        empty += 1
                    end
                end
                if empty > 0 then
                    table.insert(row, tostring(empty))
                end
                table.insert(ranks, table.concat(row))
            end
            local castling = (st.K and "K" or "") .. (st.Q and "Q" or "") .. (st.k and "k" or "") .. (st.q and "q" or "")
            if castling == "" then castling = "-" end
            local ep = "-"
            if type(st.ep) == "number" and st.ep >= 1 and st.ep <= 64 then
                local f = (st.ep - 1) % 8
                local r = math.floor((st.ep - 1) / 8)
                ep = string.char(97 + f) .. tostring(r + 1)
            end
            return string.format("%s %s %s %s %d %d",
                table.concat(ranks, "/"),
                st.turn or "w",
                castling,
                ep,
                st.half or 0,
                st.full or 1
            )
        end

        local function getBoard2D()
            local cbgGui = pg:FindFirstChild("CBG_Chess")
            if not cbgGui or not cbgGui.Enabled then return nil end
            local b2d = cbgGui:FindFirstChild("Board2D")
            if b2d and b2d:IsA("GuiObject") and b2d.Visible then
                return b2d
            end
            return nil
        end

        local function arrowPath(from64, to64)
            local f1, r1 = (from64 - 1) % 8, math.floor((from64 - 1) / 8)
            local f2, r2 = (to64   - 1) % 8, math.floor((to64   - 1) / 8)
            local df, dr = f2 - f1, r2 - r1
            if math.abs(df) == 1 and math.abs(dr) == 2 then
                return { from64, r2 * 8 + f1 + 1, to64 }
            elseif math.abs(df) == 2 and math.abs(dr) == 1 then
                return { from64, r1 * 8 + f2 + 1, to64 }
            end
            return { from64, to64 }
        end

        local function destroyArrows()
            if hintFolder3D then hintFolder3D:Destroy(); hintFolder3D = nil end
            if hintFrame2D  then hintFrame2D:Destroy();  hintFrame2D  = nil end
        end

        local function draw3DArrow(from64, to64, color)
            if not boardCF or not sqSize then return end
            local old = workspace:FindFirstChild("LiBlox_ChessBG_Hint")
            if old then old:Destroy() end

            hintFolder3D = Instance.new("Folder")
            hintFolder3D.Name = "LiBlox_ChessBG_Hint"
            hintFolder3D.Parent = workspace

            local up = boardCF.UpVector
            local function sqPos3D(sq64)
                local f = (sq64 - 1) % 8
                local r = math.floor((sq64 - 1) / 8)
                return (boardCF * CFrame.new((3.5 - f) * sqSize, 0, (r - 3.5) * sqSize)).Position + up * 0.08
            end
            local function makeSeg(p1, p2, width)
                local dist = (p2 - p1).Magnitude
                if dist < 0.02 then return end
                local part = Instance.new("Part")
                part.Anchored = true
                part.CanCollide = false
                part.CanTouch = false
                part.CanQuery = false
                part.CastShadow = false
                part.Material = Enum.Material.Neon
                part.Color = color
                part.Transparency = 0.18
                part.Size = Vector3.new(width, 0.035, dist + width * 0.5)
                part.CFrame = CFrame.lookAt((p1 + p2) / 2, p2, up)
                part.Parent = hintFolder3D
            end

            local path = arrowPath(from64, to64)
            local w = sqSize * 0.22
            local headLen = sqSize * 0.42
            for i = 1, #path - 1 do
                local p1 = sqPos3D(path[i])
                local p2 = sqPos3D(path[i + 1])
                local delta = p2 - p1
                if delta.Magnitude > 0.001 then
                    local dir = delta.Unit
                    if i == 1 then p1 += dir * (sqSize * 0.22) end
                    if i > 1  then p1 -= dir * (w * 0.5) end
                    local isLast = (i == #path - 1)
                    local tip = isLast and (p2 - dir * (sqSize * 0.08)) or p2
                    local shaftEnd = isLast and (tip - dir * (w * 0.3)) or tip
                    makeSeg(p1, shaftEnd, w)
                    if isLast then
                        for _, s in ipairs({ 1, -1 }) do
                            local wingEnd = tip + CFrame.fromAxisAngle(up, s * 0.610865238):VectorToWorldSpace(-dir) * headLen
                            makeSeg(tip, wingEnd, w)
                        end
                    end
                end
            end
        end

        local function draw2DArrow(b2d, from64, to64, color)
            local old = b2d:FindFirstChild("LiBlox_ChessBG_Hint2D")
            if old then old:Destroy() end

            hintFrame2D = Instance.new("Frame")
            hintFrame2D.Name = "LiBlox_ChessBG_Hint2D"
            hintFrame2D.BackgroundTransparency = 1
            hintFrame2D.Size = UDim2.fromScale(1, 1)
            hintFrame2D.ZIndex = 15
            hintFrame2D.Parent = b2d

            local function sqCenterNorm(sq64)
                local f = (sq64 - 1) % 8
                local r = math.floor((sq64 - 1) / 8)
                local col = (mySide == "b") and (7 - f) or f
                local row = (mySide == "b") and r or (7 - r)
                return (col + 0.5) / 8, (row + 0.5) / 8
            end
            local function makeLine(x1, y1, x2, y2, thickness, z)
                local dx, dy = x2 - x1, y2 - y1
                local len = math.sqrt(dx * dx + dy * dy)
                if len < 0.001 then return end
                local f = Instance.new("Frame")
                f.AnchorPoint = Vector2.new(0.5, 0.5)
                f.BorderSizePixel = 0
                f.BackgroundColor3 = color
                f.BackgroundTransparency = 0.18
                f.Position = UDim2.fromScale((x1 + x2) / 2, (y1 + y2) / 2)
                f.Size = UDim2.fromScale(len, thickness)
                f.Rotation = math.deg(math.atan2(dy, dx))
                f.ZIndex = z or 15
                f.Parent = hintFrame2D
            end

            local path = arrowPath(from64, to64)
            for i = 1, #path - 1 do
                local x1, y1 = sqCenterNorm(path[i])
                local x2, y2 = sqCenterNorm(path[i + 1])
                local dx, dy = x2 - x1, y2 - y1
                local len = math.sqrt(dx * dx + dy * dy)
                if len > 0.001 then
                    local ux, uy = dx / len, dy / len
                    if i == 1 then
                        x1 += ux * 0.03
                        y1 += uy * 0.03
                    end
                    local isLast = (i == #path - 1)
                    local tx = x2 - (isLast and ux * 0.025 or -ux * 0.012)
                    local ty = y2 - (isLast and uy * 0.025 or -uy * 0.012)
                    makeLine(x1, y1, tx - (isLast and ux * 0.015 or 0), ty - (isLast and uy * 0.015 or 0), 0.026, 15)
                    if isLast then
                        local baseAngle = math.atan2(uy, ux) + math.pi
                        for _, s in ipairs({ 1, -1 }) do
                            local a = baseAngle + s * 0.610865238
                            makeLine(tx, ty, tx + math.cos(a) * 0.052, ty + math.sin(a) * 0.052, 0.026, 16)
                        end
                    end
                end
            end
        end

        local function renderHint()
            destroyArrows()
            if not activeHint then return end
            local b2d = getBoard2D()
            if b2d then
                draw2DArrow(b2d, activeHint.from64, activeHint.to64, activeHint.color)
            else
                draw3DArrow(activeHint.from64, activeHint.to64, activeHint.color)
            end
        end

        local function tryRecoverMidGame()
            if type(getconnections) ~= "function" or not debug or not debug.getupvalues then return end
            local okConns, conns = pcall(getconnections, ChessRemote.OnClientEvent)
            if not okConns or type(conns) ~= "table" then return end

            local cbgGui = pg:FindFirstChild("CBG_Chess")
            local marksFolder = workspace:FindFirstChild("CBG_ChessMarks")
            local knownSqSize
            if marksFolder then
                for _, ch in ipairs(marksFolder:GetChildren()) do
                    if ch:IsA("BasePart") and math.abs(ch.Size.Y - 0.03) < 0.01 and ch.Size.X > 0.5 then
                        knownSqSize = ch.Size.X
                        break
                    end
                end
            end

            for _, conn in ipairs(conns) do
                if type(conn.Function) == "function" then
                    local okUp, ups = pcall(debug.getupvalues, conn.Function)
                    if okUp and type(ups) == "table" then
                        local st, cf, side, sq
                        for _, v in pairs(ups) do
                            if type(v) == "table" and type(v.b) == "table" and (v.turn == "w" or v.turn == "b") and type(v.half) == "number" then
                                st = v
                            elseif typeof(v) == "CFrame" then
                                cf = v
                            elseif v == "w" or v == "b" then
                                side = v
                            elseif type(v) == "number" and v > 0.5 and v < 25 and not sq then
                                sq = v
                            end
                        end
                        if st and cf then
                            currentState = st
                            boardCF = cf
                            mySide = side
                            sqSize = knownSqSize or sq
                            seated = cbgGui and cbgGui.Enabled or true
                            playing = seated
                            print("[LiBlox] ChessBG recovered active match state")
                            break
                        end
                    end
                end
            end
        end
        tryRecoverMidGame()

        local function attachBoard2DWatcher()
            local cbgGui = pg:FindFirstChild("CBG_Chess")
            local b2d = cbgGui and cbgGui:FindFirstChild("Board2D")
            if b2d and not visConn then
                visConn = b2d:GetPropertyChangedSignal("Visible"):Connect(function()
                    if activeHint then renderHint() end
                end)
            end
        end
        attachBoard2DWatcher()
        if not visConn then
            b2dWatcher = pg.ChildAdded:Connect(function(ch)
                if ch.Name == "CBG_Chess" then
                    task.defer(attachBoard2DWatcher)
                end
            end)
        end

        remoteConn = ChessRemote.OnClientEvent:Connect(function(kind, p2, p3, p4, p5, p6, p7)
            if kind == "Seat" then
                seated = true
                playing = false
                mySide = p3
                boardCF = p4
                sqSize = p5
                currentState = nil
                attachBoard2DWatcher()
            elseif kind == "Waiting" then
                playing = false
                activeHint = nil
                destroyArrows()
            elseif kind == "Start" then
                mySide = p2
                currentState = unpack64(p5)
                seated = true
                playing = true
                activeHint = nil
                destroyArrows()
                attachBoard2DWatcher()
                local fen = stateToFen(currentState)
                if fen and onChangeCallback then
                    task.defer(function() onChangeCallback(fen) end)
                end
            elseif kind == "State" then
                if not seated then seated = true end
                currentState = unpack64(p2)
                local fen = stateToFen(currentState)
                if fen and onChangeCallback then
                    task.defer(function() onChangeCallback(fen) end)
                end
            elseif kind == "End" then
                playing = false
                activeHint = nil
                destroyArrows()
            elseif kind == "Unseat" then
                seated = false
                playing = false
                currentState = nil
                boardCF = nil
                activeHint = nil
                destroyArrows()
            end
        end)

        return {
            name = "ChessBG",
            getFen = function()
                if not playing or not currentState then return nil end
                return stateToFen(currentState)
            end,
            shouldHintNow = function()
                return seated and playing and currentState ~= nil and mySide ~= nil and currentState.turn == mySide
            end,
            drawArrow = function(uci, color)
                if not uci or #uci < 4 then return nil end
                local from64 = ctx.algToSq64(uci:sub(1,2))
                local to64   = ctx.algToSq64(uci:sub(3,4))
                activeHint = { from64 = from64, to64 = to64, color = color }
                renderHint()
                return to64
            end,
            clearArrow = function()
                activeHint = nil
                destroyArrows()
            end,
            squareScreenPos = function(dest64)
                if not dest64 then return nil end
                local f = (dest64 - 1) % 8
                local r = math.floor((dest64 - 1) / 8)
                local b2d = getBoard2D()
                if b2d then
                    local col = (mySide == "b") and (7 - f) or f
                    local row = (mySide == "b") and r or (7 - r)
                    local bp = b2d.AbsolutePosition
                    local bs = b2d.AbsoluteSize
                    return Vector2.new(bp.X + (col + 0.5) / 8 * bs.X, bp.Y + (row + 0.5) / 8 * bs.Y)
                end
                if boardCF and sqSize then
                    local cam = workspace.CurrentCamera
                    if not cam then return nil end
                    local worldPos = (boardCF * CFrame.new((3.5 - f) * sqSize, 0, (r - 3.5) * sqSize)).Position + boardCF.UpVector * 0.08
                    local vpPos = cam:WorldToViewportPoint(worldPos)
                    if vpPos.Z > 0 then
                        return Vector2.new(vpPos.X, vpPos.Y)
                    end
                end
                return nil
            end,
            uciToSan = function(uci, fen)
                return ctx.uciToSanFen(uci, fen)
            end,
            installHook = function(onChange)
                onChangeCallback = onChange
            end,
            uninstallHook = function()
                onChangeCallback = nil
                activeHint = nil
                destroyArrows()
                if remoteConn then remoteConn:Disconnect(); remoteConn = nil end
                if visConn    then visConn:Disconnect();    visConn    = nil end
                if b2dWatcher then b2dWatcher:Disconnect(); b2dWatcher = nil end
            end,
        }
    end,
}