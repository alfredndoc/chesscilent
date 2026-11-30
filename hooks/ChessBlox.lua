local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local PIECE_FEN = {
    [1] = "P",  [2] = "N",  [3] = "B",  [4] = "R",  [5] = "Q",  [6] = "K",
    [-1] = "p", [-2] = "n", [-3] = "b", [-4] = "r", [-5] = "q", [-6] = "k",
}

local function sqToFileRank(sq)
    return ((sq - 1) % 8) + 1, math.floor((sq - 1) / 8) + 1
end

local function uciSqToIndex(sqStr)
    if type(sqStr) ~= "string" or #sqStr < 2 then
        return nil
    end
    local file = string.byte(sqStr, 1) - 96
    local rank = tonumber(sqStr:sub(2, 2))
    if not file or not rank or file < 1 or file > 8 or rank < 1 or rank > 8 then
        return nil
    end
    return (rank - 1) * 8 + file
end

return {
    name = "ChessBlox",

    detect = function(ctx)
        local rs = (ctx and ctx.RS) or ReplicatedStorage
        return rs:FindFirstChild("ChessShared") ~= nil
            and rs:FindFirstChild("ChessRemotes") ~= nil
    end,

    install = function(ctx)
        local localPlayer = Players.LocalPlayer
        local playerGui = localPlayer:WaitForChild("PlayerGui")
        local rs = (ctx and ctx.RS) or ReplicatedStorage
        local chessRemotes = rs:WaitForChild("ChessRemotes")
        local tableStateRemote = chessRemotes:WaitForChild("TableState")

        local cachedApi = nil
        local arrowFolder = nil
        local activeArrows = {}
        local hookConns = {}
        local movedSquares = {}
        local trackedTableId = nil
        local trackedPly = -1
        local lastStateKey = nil

        local function getApi()
            if cachedApi and cachedApi.Parent == playerGui then
                return cachedApi
            end
            cachedApi = playerGui:FindFirstChild("Board2DApi")
            return cachedApi
        end

        local function getState()
            local api = getApi()
            if not api then
                return nil
            end
            local ok, state = pcall(api.Invoke, api, "state")
            if ok and type(state) == "table" then
                return state
            end
            return nil
        end

        local function updateCastleTracking(state)
            if not state or not state.id then
                return
            end
            local ply = state.ply or 0
            if trackedTableId ~= state.id or ply == 0 or ply < trackedPly then
                trackedTableId = state.id
                movedSquares = {}
            end
            trackedPly = ply
            if state.last then
                if state.last.from then
                    movedSquares[state.last.from] = true
                end
                if state.last.to then
                    movedSquares[state.last.to] = true
                end
            end
        end

        local function getTableGeometry(tableId)
            local char = localPlayer.Character
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            local seat = hum and hum.SeatPart
            local tableModel = nil

            if seat and seat:GetAttribute("ChessColor") and seat.Parent then
                local candidate = seat.Parent
                if candidate:GetAttribute("TableId") == tableId then
                    tableModel = candidate
                end
            end

            if not tableModel then
                local tablesFolder = Workspace:FindFirstChild("ChessTables")
                if tablesFolder then
                    for _, child in ipairs(tablesFolder:GetChildren()) do
                        if child:GetAttribute("TableId") == tableId then
                            if not child:GetAttribute("Private") or child:GetAttribute("OwnerId") == localPlayer.UserId then
                                tableModel = child
                                break
                            end
                        end
                    end
                end
            end

            if not tableModel then
                return nil
            end

            local board = tableModel:FindFirstChild("Board")
            local squares = tableModel:FindFirstChild("Squares")
            if not board or not board:IsA("BasePart") then
                return nil
            end

            local sqSize = tableModel:GetAttribute("SquareSize") or 0.375
            local surface = board.Size.Y / 2 + 0.02
            if squares then
                local basePart = squares:FindFirstChildWhichIsA("BasePart")
                if basePart then
                    surface = board.CFrame:PointToObjectSpace(
                        basePart.Position + basePart.CFrame.UpVector * (basePart.Size.Y / 2)
                    ).Y + 0.002
                end
            end

            return board, sqSize, surface
        end

        local function squareWorldPos(board, sqSize, surface, sqIdx)
            local file, rank = sqToFileRank(sqIdx)
            return (board.CFrame * CFrame.new((file - 4.5) * sqSize, surface, -(rank - 4.5) * sqSize)).Position
        end

        local function ensureArrowFolder()
            if not arrowFolder or not arrowFolder.Parent then
                arrowFolder = Instance.new("Folder")
                arrowFolder.Name = "ChessBloxHintArrows"
                arrowFolder.Parent = Workspace
            end
            return arrowFolder
        end

        local function clearArrow()
            for i = #activeArrows, 1, -1 do
                local item = activeArrows[i]
                if item and item.Parent then
                    item:Destroy()
                end
                activeArrows[i] = nil
            end
        end

        local function getFen()
            local state = getState()
            if not state or type(state.board) ~= "table" then
                return nil
            end

            updateCastleTracking(state)
            local board = state.board

            -- 1. Piece placement (ranks 8 -> 1, files a -> h)
            local rows = {}
            for rank = 8, 1, -1 do
                local rowStr = ""
                local empty = 0
                for file = 1, 8 do
                    local code = board[(rank - 1) * 8 + file] or 0
                    local ch = PIECE_FEN[code]
                    if ch then
                        if empty > 0 then
                            rowStr ..= tostring(empty)
                            empty = 0
                        end
                        rowStr ..= ch
                    else
                        empty += 1
                    end
                end
                if empty > 0 then
                    rowStr ..= tostring(empty)
                end
                table.insert(rows, rowStr)
            end

            -- 2. Active color
            local turnStr = (state.turn == 1) and "w" or "b"

            -- 3. Castling availability
            local wK = (board[5] == 6 and board[8] == 4) and not movedSquares[5] and not movedSquares[8]
            local wQ = (board[5] == 6 and board[1] == 4) and not movedSquares[5] and not movedSquares[1]
            local bK = (board[61] == -6 and board[64] == -4) and not movedSquares[61] and not movedSquares[64]
            local bQ = (board[61] == -6 and board[57] == -4) and not movedSquares[61] and not movedSquares[57]

            if type(state.san) == "table" then
                for i, san in ipairs(state.san) do
                    local first = san:sub(1, 1)
                    if first == "K" or san:sub(1, 3) == "O-O" then
                        if i % 2 == 1 then
                            wK, wQ = false, false
                        else
                            bK, bQ = false, false
                        end
                    end
                end
            end

            local castleStr = ""
            if wK then castleStr ..= "K" end
            if wQ then castleStr ..= "Q" end
            if bK then castleStr ..= "k" end
            if bQ then castleStr ..= "q" end
            if castleStr == "" then
                castleStr = "-"
            end

            -- 4. En passant target square
            local epStr = "-"
            if state.last and state.last.from and state.last.to then
                local fromSq, toSq = state.last.from, state.last.to
                local movedPiece = board[toSq] or 0
                local fromFile, fromRank = sqToFileRank(fromSq)
                local toFile, toRank = sqToFileRank(toSq)
                if math.abs(movedPiece) == 1 and fromFile == toFile then
                    if movedPiece == 1 and fromRank == 2 and toRank == 4 and state.turn == -1 then
                        epStr = string.char(96 + toFile) .. "3"
                    elseif movedPiece == -1 and fromRank == 7 and toRank == 5 and state.turn == 1 then
                        epStr = string.char(96 + toFile) .. "6"
                    end
                end
            end

            -- 5. Halfmove clock & Fullmove number
            local halfmove = 0
            if type(state.san) == "table" then
                for _, san in ipairs(state.san) do
                    if san:find("x", 1, true) or not san:match("^[NBRQKO]") then
                        halfmove = 0
                    else
                        halfmove += 1
                    end
                end
            end
            local fullmove = math.floor((state.ply or 0) / 2) + 1

            return string.format(
                "%s %s %s %s %d %d",
                table.concat(rows, "/"),
                turnStr,
                castleStr,
                epStr,
                halfmove,
                fullmove
            )
        end

        local function shouldHintNow()
            local state = getState()
            if not state then
                return false
            end
            return state.status == "playing"
                and state.board ~= nil
                and state.color ~= nil
                and state.turn == state.color
        end

        local function drawArrow(uci, color)
            if type(uci) ~= "string" or #uci < 4 then
                return nil
            end
            local state = getState()
            if not state or not state.id then
                return nil
            end
            local board, sqSize, surface = getTableGeometry(state.id)
            if not board then
                return nil
            end

            local fromSq = uciSqToIndex(uci:sub(1, 2))
            local toSq = uciSqToIndex(uci:sub(3, 4))
            if not fromSq or not toSq then
                return nil
            end

            local upVector = board.CFrame.UpVector
            local pFrom = squareWorldPos(board, sqSize, surface, fromSq) + upVector * 0.025
            local pTo = squareWorldPos(board, sqSize, surface, toSq) + upVector * 0.025
            local diff = pTo - pFrom
            local dist = diff.Magnitude
            if dist < 0.01 then
                return toSq
            end

            local arrowColor = color or Color3.fromRGB(110, 190, 60)
            local dir = diff.Unit
            local right = dir:Cross(upVector).Unit
            local headLen = sqSize * 0.42
            local headWidth = sqSize * 0.5
            local shaftLen = math.max(0.01, dist - headLen - sqSize * 0.12)
            local startPos = pFrom + dir * (sqSize * 0.12)

            local model = Instance.new("Model")
            model.Name = "HintArrow"

            local highlight = Instance.new("Highlight")
            highlight.FillColor = arrowColor
            highlight.FillTransparency = 0.15
            highlight.OutlineTransparency = 1
            highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            highlight.Adornee = model
            highlight.Parent = model

            local shaft = Instance.new("Part")
            shaft.Anchored = true
            shaft.CanCollide = false
            shaft.CanQuery = false
            shaft.CanTouch = false
            shaft.CastShadow = false
            shaft.Material = Enum.Material.SmoothPlastic
            shaft.Color = arrowColor
            shaft.Transparency = 0
            shaft.Size = Vector3.new(sqSize * 0.17, 0.008, shaftLen)
            shaft.CFrame = CFrame.lookAt(startPos + dir * (shaftLen / 2), startPos + dir * shaftLen, upVector)
            shaft.Parent = model

            local headCenter = startPos + dir * shaftLen + dir * (headLen / 2)

            local leftWedge = Instance.new("WedgePart")
            leftWedge.Anchored = true
            leftWedge.CanCollide = false
            leftWedge.CanQuery = false
            leftWedge.CanTouch = false
            leftWedge.CastShadow = false
            leftWedge.Material = Enum.Material.SmoothPlastic
            leftWedge.Color = arrowColor
            leftWedge.Transparency = 0
            leftWedge.Size = Vector3.new(0.008, headWidth / 2, headLen)
            leftWedge.CFrame = CFrame.fromMatrix(headCenter - right * (headWidth / 4), upVector, -right, -dir)
            leftWedge.Parent = model

            local rightWedge = Instance.new("WedgePart")
            rightWedge.Anchored = true
            rightWedge.CanCollide = false
            rightWedge.CanQuery = false
            rightWedge.CanTouch = false
            rightWedge.CastShadow = false
            rightWedge.Material = Enum.Material.SmoothPlastic
            rightWedge.Color = arrowColor
            rightWedge.Transparency = 0
            rightWedge.Size = Vector3.new(0.008, headWidth / 2, headLen)
            rightWedge.CFrame = CFrame.fromMatrix(headCenter + right * (headWidth / 4), -upVector, right, -dir)
            rightWedge.Parent = model

            model.Parent = ensureArrowFolder()
            table.insert(activeArrows, model)

            return toSq
        end

        local function squareScreenPos(destSq)
            local sqIdx = type(destSq) == "number" and destSq or uciSqToIndex(destSq)
            if not sqIdx or sqIdx < 1 or sqIdx > 64 then
                return nil
            end

            local state = getState()
            if not state or not state.id then
                return nil
            end

            local board, sqSize, surface = getTableGeometry(state.id)
            local cam = Workspace.CurrentCamera
            if not board or not cam then
                return nil
            end

            local worldPos = squareWorldPos(board, sqSize, surface, sqIdx)
            local screenPos, onScreen = cam:WorldToViewportPoint(worldPos)
            if not onScreen then
                return nil
            end
            return Vector2.new(screenPos.X, screenPos.Y)
        end

        local function uninstallHook()
            for i = #hookConns, 1, -1 do
                hookConns[i]:Disconnect()
                hookConns[i] = nil
            end
            clearArrow()
            if arrowFolder and arrowFolder.Parent then
                arrowFolder:Destroy()
                arrowFolder = nil
            end
            movedSquares = {}
            trackedTableId = nil
            trackedPly = -1
            lastStateKey = nil
        end

        local function installHook(onChange)
            uninstallHook()

            local function notifyIfChanged()
                local state = getState()
                updateCastleTracking(state)
                local key = state
                    and (tostring(state.id) .. ":" .. tostring(state.ply) .. ":" .. tostring(state.turn) .. ":" .. tostring(state.status))
                    or "none"
                if key ~= lastStateKey then
                    lastStateKey = key
                    if onChange then
                        onChange(getFen())
                    end
                end
            end

            table.insert(hookConns, tableStateRemote.OnClientEvent:Connect(function()
                task.defer(notifyIfChanged)
            end))

            local function hookCharacter(char)
                local hum = char:WaitForChild("Humanoid", 10)
                if not hum then
                    return
                end
                table.insert(hookConns, hum.Seated:Connect(function()
                    task.spawn(function()
                        RunService.Heartbeat:Wait()
                        notifyIfChanged()
                    end)
                end))
                table.insert(hookConns, hum.Died:Connect(function()
                    task.defer(notifyIfChanged)
                end))
            end

            if localPlayer.Character then
                task.spawn(hookCharacter, localPlayer.Character)
            end
            table.insert(hookConns, localPlayer.CharacterAdded:Connect(hookCharacter))

            task.defer(notifyIfChanged)
        end

        return {
            name            = "ChessBlox",
            getFen          = getFen,
            shouldHintNow   = shouldHintNow,
            drawArrow       = drawArrow,
            clearArrow      = clearArrow,
            squareScreenPos = squareScreenPos,
            uciToSan        = function(uci, fen)
                return ctx.uciToSanFen(uci, fen)
            end,
            installHook     = installHook,
            uninstallHook   = uninstallHook,
        }
    end,
}
