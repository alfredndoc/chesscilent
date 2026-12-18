-- Visual Piano Chess Hook
-- Targets:
--   Workspace.Rooms.Lobby.AlwaysVisible.Games.Chess.Chessboard
--   Workspace.Rooms.Lobby.AlwaysVisible.Games.Chess.ClientScript

local Workspace = game:GetService("Workspace")

local PIECE_FEN = {
    pawn   = "p",
    rook   = "r",
    knight = "n",
    bishop = "b",
    queen  = "q",
    king   = "k",
}

local function getChessFolder()
    local rooms = Workspace:FindFirstChild("Rooms")
    local lobby = rooms and rooms:FindFirstChild("Lobby")
    local alwaysVisible = lobby and lobby:FindFirstChild("AlwaysVisible")
    local games = alwaysVisible and alwaysVisible:FindFirstChild("Games")
    return games and games:FindFirstChild("Chess")
end

local function sqToCoords(sq)
    if type(sq) ~= "string" or #sq < 2 then
        return nil, nil
    end
    local file = string.byte(sq:sub(1, 1)) - 96 -- 'a' -> 1 .. 'h' -> 8
    local rank = tonumber(sq:sub(2, 2))          -- '1' -> 1 .. '8' -> 8
    if not file or not rank or file < 1 or file > 8 or rank < 1 or rank > 8 then
        return nil, nil
    end
    return file, rank
end

local function coordsToSq(x, y)
    return string.char(96 + x) .. tostring(y)
end

return {
    name = "Visual Piano",

    detect = function(ctx)
        local chess = getChessFolder()
        return chess ~= nil
            and chess:FindFirstChild("Chessboard") ~= nil
            and chess:FindFirstChild("GameEvent") ~= nil
            and chess:FindFirstChild("Squares") ~= nil
    end,

    install = function(ctx)
        local chessFolder = getChessFolder()
        local squaresFolder = chessFolder:WaitForChild("Squares")
        local piecesFolder = chessFolder:WaitForChild("Pieces")
        local gameEvent = chessFolder:WaitForChild("GameEvent")
        local promotionGui = chessFolder:FindFirstChild("PromotionGui")
        local ChessboardModule = require(chessFolder:WaitForChild("Chessboard"))

        -- Match & turn state
        local activeBoard = nil
        local localSide = nil        -- "white" | "black" | nil
        local inMatch = false
        local isMyTurn = false
        local awaitingPromotion = false
        local activeTurn = "w"       -- "w" | "b"
        local halfmoveClock = 0
        local fullmoveNumber = 1

        local changeCallback = nil
        local hookInstalled = false
        local eventConn = nil

        -- Originals for clean uninstall
        local origNew = ChessboardModule.new
        local origMovePiece = ChessboardModule.movePiece

        -- Drawing objects
        local drawings = {}

        local function clearDrawings()
            for _, obj in ipairs(drawings) do
                pcall(function()
                    obj.Visible = false
                    obj:Remove()
                end)
            end
            table.clear(drawings)
        end

        local function notifyChange()
            if changeCallback then
                task.defer(changeCallback)
            end
        end

        -- Recover live state if injected mid-match
        local function scanMidGameState()
            if not activeBoard and type(getgc) == "function" then
                for _, obj in ipairs(getgc(true)) do
                    if type(obj) == "table" and getmetatable(obj) == ChessboardModule then
                        if type(obj.board) == "table" and type(obj.pieces) == "table" then
                            activeBoard = obj
                            inMatch = true
                            break
                        end
                    end
                end
            end

            -- ClientScript creates a Highlight directly under chessFolder during startTurn()
            if chessFolder:FindFirstChildOfClass("Highlight") then
                isMyTurn = true
            end
            if promotionGui and promotionGui.Enabled then
                awaitingPromotion = true
            end
        end

        local function squareScreenPos(destSq)
            local x, y = sqToCoords(destSq)
            if not x or not y then
                return nil
            end
            local sqPart = squaresFolder:FindFirstChild(tostring(x) .. tostring(y))
            if not sqPart or not sqPart:IsA("BasePart") then
                return nil
            end
            local cam = Workspace.CurrentCamera
            if not cam then
                return nil
            end
            local worldPos = sqPart.Position + Vector3.new(0, sqPart.Size.Y * 0.5, 0)
            local screenPos, onScreen = cam:WorldToViewportPoint(worldPos)
            if not onScreen and screenPos.Z <= 0 then
                return nil
            end
            return Vector2.new(screenPos.X, screenPos.Y)
        end

        -- Fallback FEN placement from replicated Pieces attributes (for spectating / pre-join)
        local function buildPlacementFromPieces()
            local grid = {}
            for x = 1, 8 do
                grid[x] = {}
            end
            for _, model in ipairs(piecesFolder:GetChildren()) do
                if not model:GetAttribute("taken") then
                    local sqStr = model:GetAttribute("square")
                    local pType = model:GetAttribute("type")
                    local pSide = model:GetAttribute("side")
                    if type(sqStr) == "string" and #sqStr == 2 and pType and pSide then
                        local x = tonumber(sqStr:sub(1, 1))
                        local y = tonumber(sqStr:sub(2, 2))
                        if x and y and grid[x] then
                            grid[x][y] = { type = pType, side = pSide }
                        end
                    end
                end
            end

            local rows = table.create(8)
            for y = 8, 1, -1 do
                local rowStr = ""
                local empty = 0
                for x = 1, 8 do
                    local p = grid[x][y]
                    if p then
                        if empty > 0 then
                            rowStr ..= tostring(empty)
                            empty = 0
                        end
                        local ch = PIECE_FEN[p.type] or "p"
                        if p.side == "white" then
                            ch = ch:upper()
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
            return table.concat(rows, "/")
        end

        local function getFen()
            if not activeBoard then
                scanMidGameState()
            end

            if not activeBoard or not activeBoard.board or not activeBoard.pieces then
                local placement = buildPlacementFromPieces()
                return string.format("%s %s - - 0 1", placement, activeTurn)
            end

            -- 1. Piece placement (rank 8 down to rank 1)
            local rows = table.create(8)
            for y = 8, 1, -1 do
                local rowStr = ""
                local emptyCount = 0
                for x = 1, 8 do
                    local piece = activeBoard.board[x] and activeBoard.board[x][y]
                    if piece and not piece.taken then
                        if emptyCount > 0 then
                            rowStr ..= tostring(emptyCount)
                            emptyCount = 0
                        end
                        local ch = PIECE_FEN[piece.type] or "p"
                        if piece.side == "white" then
                            ch = ch:upper()
                        end
                        rowStr ..= ch
                    else
                        emptyCount += 1
                    end
                end
                if emptyCount > 0 then
                    rowStr ..= tostring(emptyCount)
                end
                table.insert(rows, rowStr)
            end
            local placement = table.concat(rows, "/")

            -- 2. Castling availability (mirrors ChessboardModule:getValidMoves including king.checked)
            local castling = ""
            local wKing = activeBoard.pieces[13]
            local wRookQ = activeBoard.pieces[9]
            local wRookK = activeBoard.pieces[16]
            if wKing and not wKing.taken and not wKing.moved and not wKing.checked then
                if wRookK and not wRookK.taken and not wRookK.moved then
                    castling ..= "K"
                end
                if wRookQ and not wRookQ.taken and not wRookQ.moved then
                    castling ..= "Q"
                end
            end

            local bKing = activeBoard.pieces[29]
            local bRookQ = activeBoard.pieces[25]
            local bRookK = activeBoard.pieces[32]
            if bKing and not bKing.taken and not bKing.moved and not bKing.checked then
                if bRookK and not bRookK.taken and not bRookK.moved then
                    castling ..= "k"
                end
                if bRookQ and not bRookQ.taken and not bRookQ.moved then
                    castling ..= "q"
                end
            end
            if castling == "" then
                castling = "-"
            end

            -- 3. En passant target square
            local epSquare = "-"
            if activeBoard.passant and not activeBoard.passant.taken then
                local epY = activeBoard.passant.y + (activeBoard.passant.side == "white" and -1 or 1)
                if epY >= 1 and epY <= 8 then
                    epSquare = coordsToSq(activeBoard.passant.x, epY)
                end
            end

            return string.format("%s %s %s %s %d %d", placement, activeTurn, castling, epSquare, halfmoveClock, fullmoveNumber)
        end

        local function shouldHintNow()
            if not activeBoard then
                scanMidGameState()
            end
            if not inMatch or not isMyTurn or awaitingPromotion then
                return false
            end
            if promotionGui and promotionGui.Enabled then
                return false
            end
            if not activeBoard then
                return false
            end
            local side = (activeTurn == "w") and "white" or "black"
            return activeBoard:hasLegalMoves(side)
        end

        local function drawArrow(uci, color)
            clearDrawings()
            if type(uci) ~= "string" or #uci < 4 then
                return
            end

            local p1 = squareScreenPos(uci:sub(1, 2))
            local p2 = squareScreenPos(uci:sub(3, 4))
            if not p1 or not p2 then
                return
            end

            local dir = p2 - p1
            local len = dir.Magnitude
            if len < 1 then
                return
            end
            local unit = dir / len
            local perp = Vector2.new(-unit.Y, unit.X)
            local arrowColor = color or Color3.fromRGB(0, 220, 120)

            local headLen = math.clamp(len * 0.22, 10, 22)
            local headWidth = headLen * 0.55
            local shaftEnd = p2 - unit * (headLen * 0.7)

            local line = Drawing.new("Line")
            line.From = p1
            line.To = shaftEnd
            line.Color = arrowColor
            line.Thickness = 4
            line.Transparency = 0.85
            line.Visible = true
            table.insert(drawings, line)

            local tri = Drawing.new("Triangle")
            tri.PointA = p2
            tri.PointB = p2 - unit * headLen + perp * headWidth
            tri.PointC = p2 - unit * headLen - perp * headWidth
            tri.Color = arrowColor
            tri.Filled = true
            tri.Transparency = 0.85
            tri.Visible = true
            table.insert(drawings, tri)
        end

        local function installHook(onChange)
            changeCallback = onChange
            if hookInstalled then
                return
            end
            hookInstalled = true

            scanMidGameState()

            -- Hook ChessboardModule for exact board mutations
            ChessboardModule.new = function(...)
                local instance = origNew(...)
                activeBoard = instance
                activeTurn = "w"
                halfmoveClock = 0
                fullmoveNumber = 1
                awaitingPromotion = false
                clearDrawings()
                notifyChange()
                return instance
            end

            ChessboardModule.movePiece = function(self, pieceId, target)
                local piece = self:getPiece(pieceId)
                local wasPawn = piece and piece.type == "pawn"
                local side = piece and piece.side

                local result = origMovePiece(self, pieceId, target)
                if not result then
                    return result
                end

                activeBoard = self

                -- Promotion completion ("qu" / "kn") updates piece.type without flipping turn again
                if target == "qu" or target == "kn" then
                    awaitingPromotion = false
                    notifyChange()
                    return result
                end

                if type(result) == "table" then
                    if wasPawn or result.taken then
                        halfmoveClock = 0
                    else
                        halfmoveClock += 1
                    end

                    if side == "white" then
                        activeTurn = "b"
                    else
                        activeTurn = "w"
                        fullmoveNumber += 1
                    end

                    clearDrawings()
                    notifyChange()
                end

                return result
            end

            -- Hook GameEvent for authoritative turn, side, promotion, and match lifecycle
            eventConn = gameEvent.OnClientEvent:Connect(function(payload)
                local t = type(payload)
                if t == "number" then
                    if payload ~= 0 then
                        inMatch = true
                        localSide = (payload == 1) and "white" or "black"
                        isMyTurn = false
                        awaitingPromotion = false
                    else
                        inMatch = false
                        localSide = nil
                        isMyTurn = false
                        awaitingPromotion = false
                        activeBoard = nil
                        clearDrawings()
                    end
                    notifyChange()
                elseif t == "boolean" then
                    isMyTurn = payload
                    if localSide then
                        if payload then
                            activeTurn = (localSide == "white") and "w" or "b"
                        else
                            activeTurn = (localSide == "white") and "b" or "w"
                        end
                    end
                    if not payload then
                        clearDrawings()
                    end
                    notifyChange()
                elseif t == "buffer" then
                    local _, code = ChessboardModule.readBuffer(payload)
                    if code == "pr" then
                        awaitingPromotion = true
                        notifyChange()
                    end
                end
            end)
        end

        local function uninstallHook()
            if hookInstalled then
                ChessboardModule.new = origNew
                ChessboardModule.movePiece = origMovePiece
                if eventConn then
                    eventConn:Disconnect()
                    eventConn = nil
                end
                hookInstalled = false
            end
            changeCallback = nil
            clearDrawings()
        end

        return {
            name            = "Visual Piano",
            getFen          = getFen,
            shouldHintNow   = shouldHintNow,
            drawArrow       = drawArrow,
            clearArrow      = clearDrawings,
            squareScreenPos = squareScreenPos,
            uciToSan        = function(uci, fen)
                return ctx.uciToSanFen(uci, fen)
            end,
            installHook     = installHook,
            uninstallHook   = uninstallHook,
        }
    end,
}
