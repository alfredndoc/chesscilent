local GuiService = game:GetService("GuiService")

local PIECE_LETTERS = { "", "N", "B", "R", "Q", "K" }

local function algToSq0(alg)
    if type(alg) ~= "string" or #alg < 2 then
        return nil
    end
    local f = string.byte(alg, 1) - 97
    local r = string.byte(alg, 2) - 49
    if f < 0 or f > 7 or r < 0 or r > 7 then
        return nil
    end
    return r * 8 + f
end

return {
    name = "BoardViewChess",

    detect = function(ctx)
        local mods = ctx.RS:FindFirstChild("Modules")
        local client = mods and mods:FindFirstChild("Client")
        local shared = mods and mods:FindFirstChild("Shared")
        return client ~= nil
            and client:FindFirstChild("BoardView") ~= nil
            and shared ~= nil
            and shared:FindFirstChild("Engine") ~= nil
    end,

    install = function(ctx)
        local Engine = require(ctx.RS.Modules.Shared.Engine)
        local BoardView = require(ctx.RS.Modules.Client.BoardView)
        local Theme = require(ctx.RS.Modules.Client.Theme)

        local tracked = setmetatable({}, { __mode = "k" })
        local lastShownBoard = nil
        local hookActive = false
        local onChangeCb = nil
        local lastArrow = nil -- { uci = string, color = Color3 }

        local origNew = BoardView.new
        local origShow = BoardView.Show
        local origSetFlipped = BoardView.SetFlipped

        local function isBoardVisible(frame)
            if not frame or not frame.Parent or not frame:IsDescendantOf(ctx.pg) then
                return false
            end
            if frame.AbsoluteSize.X <= 10 or frame.AbsoluteSize.Y <= 10 then
                return false
            end

            local cur = frame
            while cur and cur ~= ctx.pg do
                if cur:IsA("GuiObject") then
                    if not cur.Visible then
                        return false
                    end
                elseif cur:IsA("ScreenGui") then
                    if not cur.Enabled then
                        return false
                    end
                end
                cur = cur.Parent
            end
            return true
        end

        local function registerBoard(b)
            if type(b) == "table" and rawget(b, "frame") and not rawget(b, "preview") then
                tracked[b] = true
            end
        end

        local function scanExistingBoards()
            if type(getgc) ~= "function" then
                return
            end
            local ok, gc = pcall(getgc, true)
            if not ok or type(gc) ~= "table" then
                return
            end
            for _, obj in ipairs(gc) do
                if type(obj) == "table" then
                    local okMt, mt = pcall(getmetatable, obj)
                    if okMt and mt == BoardView and rawget(obj, "squares") and not rawget(obj, "preview") then
                        registerBoard(obj)
                    end
                end
            end
        end

        local function getActiveBoard()
            local best = nil
            local bestScore = -1

            for b in pairs(tracked) do
                if not b.preview and b.st ~= nil and isBoardVisible(b.frame) then
                    local score = b.frame.AbsoluteSize.X
                    if b.control ~= nil then
                        score += 100000
                    end
                    if b == lastShownBoard then
                        score += 50000
                    end
                    if score > bestScore then
                        bestScore = score
                        best = b
                    end
                end
            end

            return best
        end

        local function clearArrow()
            lastArrow = nil
            for b in pairs(tracked) do
                if b.frame and b.frame.Parent then
                    for _, child in ipairs(b.frame:GetChildren()) do
                        if child.Name == "LiBloxArrow" then
                            child:Destroy()
                        end
                    end
                end
            end
        end

        local function renderArrowOnBoard(board, uci, color)
            if not board or not board.frame or not board.frame.Parent then
                return nil
            end
            if type(uci) ~= "string" or #uci < 4 then
                return nil
            end

            local fromSq = algToSq0(string.sub(uci, 1, 2))
            local toSq = algToSq0(string.sub(uci, 3, 4))
            if not fromSq or not toSq or fromSq == toSq then
                return nil
            end

            for _, child in ipairs(board.frame:GetChildren()) do
                if child.Name == "LiBloxArrow" then
                    child:Destroy()
                end
            end

            local pFrom = board:Place(fromSq)
            local pTo = board:Place(toSq)
            local x1 = pFrom.X.Scale + 0.0625
            local y1 = pFrom.Y.Scale + 0.0625
            local dx = (pTo.X.Scale + 0.0625) - x1
            local dy = (pTo.Y.Scale + 0.0625) - y1
            local dist = math.sqrt(dx * dx + dy * dy)
            if dist < 0.05 then
                return string.sub(uci, 3, 4)
            end

            local ux = dx / dist
            local uy = dy / dist
            local rot = math.deg(math.atan2(dy, dx))
            local shaftEnd = dist - 0.08
            local shaftLen = shaftEnd + 0.03 - 0.035
            local col = color or Color3.fromRGB(118, 176, 72)

            local group = Instance.new("CanvasGroup")
            group.Name = "LiBloxArrow"
            group.BackgroundTransparency = 1
            group.Size = UDim2.fromScale(1, 1)
            group.GroupTransparency = 0.2
            group.ZIndex = 11
            group.Parent = board.frame

            local shaft = Instance.new("Frame")
            shaft.Name = "Shaft"
            shaft.BackgroundColor3 = col
            shaft.BorderSizePixel = 0
            shaft.AnchorPoint = Vector2.new(0.5, 0.5)
            shaft.Position = UDim2.fromScale(
                x1 + ux * (shaftLen / 2 + 0.035),
                y1 + uy * (shaftLen / 2 + 0.035)
            )
            shaft.Size = UDim2.fromScale(shaftLen, 0.034)
            shaft.Rotation = rot
            shaft.ZIndex = 11
            shaft.Parent = group

            local okImg, arrowImg = pcall(Theme.Image, "fx_arrowhead")
            local head
            if okImg and type(arrowImg) == "string" and arrowImg ~= "" then
                head = Instance.new("ImageLabel")
                head.BackgroundTransparency = 1
                head.Image = arrowImg
                head.ImageColor3 = col
                head.Size = UDim2.fromScale(0.08, 0.092)
                head.Rotation = rot
            else
                head = Instance.new("Frame")
                head.BackgroundColor3 = col
                head.BorderSizePixel = 0
                head.Size = UDim2.fromScale(0.0576, 0.0576)
                head.Rotation = rot + 45
            end
            head.Name = "Head"
            head.AnchorPoint = Vector2.new(0.5, 0.5)
            head.Position = UDim2.fromScale(x1 + ux * (shaftEnd + 0.04), y1 + uy * (shaftEnd + 0.04))
            head.ZIndex = 11
            head.Parent = group

            return string.sub(uci, 3, 4)
        end

        local function getFen()
            local board = getActiveBoard()
            if not board or not board.st then
                return nil
            end
            return Engine.toFen(board.st)
        end

        local function shouldHintNow()
            local board = getActiveBoard()
            if not board or not board.st or board.locked then
                return false
            end
            if board.control == nil or board.st.side ~= board.control then
                return false
            end
            return Engine.status(board.st) == "ongoing"
        end

        local function drawArrow(uci, color)
            local board = getActiveBoard()
            if not board then
                return nil
            end
            lastArrow = { uci = uci, color = color }
            return renderArrowOnBoard(board, uci, color)
        end

        local function squareScreenPos(destSq)
            local board = getActiveBoard()
            if not board or not board.frame then
                return nil
            end
            local sq0 = algToSq0(destSq)
            if not sq0 then
                return nil
            end

            local inset = Vector2.zero
            local screenGui = board.frame:FindFirstAncestorOfClass("ScreenGui")
            if screenGui and not screenGui.IgnoreGuiInset then
                inset = GuiService:GetGuiInset()
            end

            local sqBtn = board.squares and board.squares[sq0]
            if sqBtn and sqBtn.Parent then
                return sqBtn.AbsolutePosition
                    + Vector2.new(sqBtn.AbsoluteSize.X * 0.5, sqBtn.AbsoluteSize.Y * 0.25)
                    + inset
            end

            local placed = board:Place(sq0)
            local ap = board.frame.AbsolutePosition
            local as = board.frame.AbsoluteSize
            return Vector2.new(
                ap.X + (placed.X.Scale + 0.0625) * as.X,
                ap.Y + (placed.Y.Scale + 0.03125) * as.Y
            ) + inset
        end

        local function uciToSan(uci, fen)
            local ok, res = pcall(function()
                local st = Engine.fromFen(fen)
                local mv = st and Engine.uciToMove(st, uci)
                if not mv then
                    return nil
                end

                local from0, to0, promo, flag = Engine.moveInfo(mv)
                local toAlg = string.char((to0 % 8) + 97, (to0 // 8) + 49)
                local san

                if flag == 3 then
                    san = "O-O"
                elseif flag == 4 then
                    san = "O-O-O"
                else
                    local piece = Engine.pieceAt(st, from0)
                    local pType = bit32.band(piece, 7)
                    local isCap = (Engine.pieceAt(st, to0) ~= 0) or (flag == 2)

                    if pType == Engine.PAWN then
                        local prefix = isCap and (string.char((from0 % 8) + 97) .. "x") or ""
                        san = prefix .. toAlg
                        if promo ~= 0 then
                            san ..= "=" .. PIECE_LETTERS[promo]
                        end
                    else
                        local sameFile, sameRank, anyAmb = false, false, false
                        local ff, fr = from0 % 8, from0 // 8
                        for _, legal in ipairs(Engine.legalMoves(st)) do
                            if legal ~= mv then
                                local lf, lt = Engine.moveInfo(legal)
                                if lt == to0 and lf ~= from0 and Engine.pieceAt(st, lf) == piece then
                                    anyAmb = true
                                    if lf % 8 == ff then sameFile = true end
                                    if lf // 8 == fr then sameRank = true end
                                end
                            end
                        end

                        local dis = ""
                        if anyAmb then
                            if not sameFile then
                                dis = string.char(ff + 97)
                            elseif not sameRank then
                                dis = tostring(fr + 1)
                            else
                                dis = string.char(ff + 97) .. tostring(fr + 1)
                            end
                        end

                        san = PIECE_LETTERS[pType] .. dis .. (isCap and "x" or "") .. toAlg
                    end
                end

                if Engine.make(st, mv) then
                    if Engine.inCheck(st) then
                        san ..= (#Engine.legalMoves(st) == 0) and "#" or "+"
                    end
                    Engine.unmake(st)
                end

                return san
            end)

            if ok and res then
                return res
            end
            return ctx.uciToSanFen(uci, fen)
        end

        local function installHook(onChange)
            onChangeCb = onChange
            hookActive = true

            scanExistingBoards()

            BoardView.new = function(parent)
                local obj = origNew(parent)
                registerBoard(obj)
                return obj
            end

            BoardView.Show = function(self, st, moveInfo)
                origShow(self, st, moveInfo)
                registerBoard(self)

                if not rawget(self, "preview") and st ~= nil then
                    lastShownBoard = self
                    if hookActive and onChangeCb and isBoardVisible(self.frame) then
                        local fen = Engine.toFen(st)
                        task.defer(function()
                            if hookActive and onChangeCb then
                                onChangeCb(fen)
                            end
                        end)
                    end
                end
            end

            BoardView.SetFlipped = function(self, flipped)
                origSetFlipped(self, flipped)
                if lastArrow and self == getActiveBoard() then
                    renderArrowOnBoard(self, lastArrow.uci, lastArrow.color)
                end
            end
        end

        local function uninstallHook()
            hookActive = false
            onChangeCb = nil
            BoardView.new = origNew
            BoardView.Show = origShow
            BoardView.SetFlipped = origSetFlipped
            clearArrow()
        end

        return {
            name            = "BoardViewChess",
            getFen          = getFen,
            shouldHintNow   = shouldHintNow,
            drawArrow       = drawArrow,
            clearArrow      = clearArrow,
            squareScreenPos = squareScreenPos,
            uciToSan        = uciToSan,
            installHook     = installHook,
            uninstallHook   = uninstallHook,
        }
    end,
}
