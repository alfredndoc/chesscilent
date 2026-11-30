return {
    name = "LiChess",

    detect = function(ctx)
        return ctx.RS:FindFirstChild("LiBlox") ~= nil
    end,

    install = function(ctx)
        local LiBlox = ctx.RS:WaitForChild("LiBlox", 10)
        if not LiBlox then return nil, "LiBlox folder not found" end
        local ok, Chess = pcall(require, LiBlox:WaitForChild("Chess", 10))
        if not ok or not Chess then return nil, "Chess module not loadable" end

        local client = ctx.lp:WaitForChild("PlayerScripts", 15)
        if not client then return nil, "PlayerScripts missing" end
        local clientFolder = client:WaitForChild("LiBloxClient", 15)
        if not clientFolder then return nil, "LiBloxClient missing" end
        local BoardModule = clientFolder:WaitForChild("Board", 10)
        if not BoardModule then return nil, "Board module missing" end
        local ok2, Board = pcall(require, BoardModule)
        if not ok2 or not Board then return nil, "Board not loadable" end

        local playerGui = ctx.pg
        local trackedBoards = setmetatable({}, { __mode = "k" })
        local currentBoard, currentPos
        local onChangeCallback = nil
        local notifyQueued = false
        local lastStateKey = nil

        local function isGuiVisible(obj)
            local cur = obj
            while cur and cur ~= playerGui do
                if cur:IsA("GuiObject") and not cur.Visible then
                    return false
                elseif cur:IsA("LayerCollector") then
                    return cur.Enabled
                end
                cur = cur.Parent
            end
            return cur == playerGui
        end

        local function isBoardInteractive(b)
            if type(b) ~= "table" or not b.frame or not b.frame.Parent then
                return false
            end
            if b.input and not b.input.Visible then
                return false
            end
            return isGuiVisible(b.frame)
        end

        local function hasAnyKey(tbl)
            return type(tbl) == "table" and next(tbl) ~= nil
        end

        local function canPlayerMoveOnBoard(b, pos)
            if not b or not pos or not pos.board then
                return false
            end
            local m = b.movable
            if type(m) ~= "table" or m.premove then
                return false
            end
            local hasDests = hasAnyKey(m.dests)
            local hasDrops = hasAnyKey(m.dropDests)
            if not hasDests and not hasDrops then
                return false
            end
            -- Ensure movable.dests belongs to the side to move in pos (guards against setMovable running before setPosition)
            if hasDests then
                local sq = next(m.dests)
                if sq ~= nil then
                    local piece = pos.board[sq] or 0
                    local pieceColor = (piece >= 8) and 8 or 0
                    if piece == 0 or pieceColor ~= pos.turn then
                        return false
                    end
                end
            end
            return true
        end

        local function registerExistingBoards()
            if not debug or not debug.getupvalue then return end
            for i = 1, 16 do
                local okU, name, val = pcall(debug.getupvalue, Board.new, i)
                if not okU or not name then break end
                if type(val) == "table" then
                    for k in next, val do
                        if type(k) == "table" and k.frame then
                            trackedBoards[k] = true
                        end
                    end
                end
            end
        end
        registerExistingBoards()

        local function getActiveBoard()
            if currentBoard and isBoardInteractive(currentBoard) and currentBoard.pos and currentBoard.pos.board then
                currentPos = currentBoard.pos
                return currentBoard, currentPos
            end

            local fallbackBoard = nil
            for b in next, trackedBoards do
                if isBoardInteractive(b) and b.pos and b.pos.board then
                    if b.movable ~= nil then
                        currentBoard = b
                        currentPos = b.pos
                        return currentBoard, currentPos
                    elseif not fallbackBoard then
                        fallbackBoard = b
                    end
                end
            end

            if fallbackBoard then
                currentBoard = fallbackBoard
                currentPos = fallbackBoard.pos
                return currentBoard, currentPos
            end

            currentBoard = nil
            currentPos = nil
            return nil, nil
        end

        getActiveBoard()

        local function scheduleNotify()
            if notifyQueued or not onChangeCallback then return end
            notifyQueued = true
            task.defer(function()
                notifyQueued = false
                if not onChangeCallback then return end

                local b, pos = getActiveBoard()
                if not b or not pos then
                    if lastStateKey ~= "none" then
                        lastStateKey = "none"
                        onChangeCallback(nil)
                    end
                    return
                end

                local okF, fen = pcall(Chess.toFen, pos)
                if not okF or not fen then return end

                local canMove = canPlayerMoveOnBoard(b, pos)
                local key = tostring(b) .. "|" .. fen .. "|" .. tostring(canMove)
                if key ~= lastStateKey then
                    lastStateKey = key
                    onChangeCallback(fen)
                end
            end)
        end

        local originalNew = Board.new
        local originalDestroy = Board.destroy
        local originalSetPosition = Board.setPosition
        local originalSetMovable = Board.setMovable

        Board.new = function(parent, size, opts)
            local b = originalNew(parent, size, opts)
            if type(b) == "table" then
                trackedBoards[b] = true
            end
            return b
        end

        Board.destroy = function(self)
            trackedBoards[self] = nil
            if currentBoard == self then
                currentBoard = nil
                currentPos = nil
            end
            local ret = originalDestroy(self)
            scheduleNotify()
            return ret
        end

        Board.setPosition = function(self, pos, opts)
            trackedBoards[self] = true
            local ret = originalSetPosition(self, pos, opts)
            if isBoardInteractive(self) then
                if not currentBoard or not isBoardInteractive(currentBoard) or self.movable ~= nil or currentBoard.movable == nil or currentBoard == self then
                    currentBoard = self
                    currentPos = pos
                end
                scheduleNotify()
            end
            return ret
        end

        Board.setMovable = function(self, movable)
            trackedBoards[self] = true
            local ret = originalSetMovable(self, movable)
            if isBoardInteractive(self) then
                if not currentBoard or not isBoardInteractive(currentBoard) or movable ~= nil or currentBoard == self then
                    currentBoard = self
                    if self.pos then
                        currentPos = self.pos
                    end
                end
                scheduleNotify()
            end
            return ret
        end

        return {
            name = "LiChess",
            getFen = function()
                local _, pos = getActiveBoard()
                if not pos then return nil end
                local okF, fen = pcall(Chess.toFen, pos)
                return okF and fen or nil
            end,
            shouldHintNow = function()
                local b, pos = getActiveBoard()
                return canPlayerMoveOnBoard(b, pos)
            end,
            drawArrow = function(uci, color)
                local b, pos = getActiveBoard()
                if not b or not b.setEngineArrows or not pos then return nil end
                local okM, moveObj = pcall(Chess.findMove, pos, uci)
                if not okM or not moveObj then return nil end
                local arrows, dest = {}, nil
                if moveObj.castle then
                    table.insert(arrows, { from = moveObj.from, to = moveObj.kingTo, color = color, alpha = 0 })
                    table.insert(arrows, { from = moveObj.rook, to = moveObj.rookTo, color = color, alpha = 0.3 })
                    dest = moveObj.kingTo
                else
                    table.insert(arrows, { from = moveObj.from, to = moveObj.to, color = color, alpha = 0 })
                    dest = moveObj.to
                end
                pcall(function() b:setEngineArrows(arrows) end)
                return dest
            end,
            clearArrow = function()
                local b = getActiveBoard()
                if b and b.setEngineArrows then
                    pcall(function() b:setEngineArrows({}) end)
                end
                for obj in next, trackedBoards do
                    if obj ~= b and obj.setEngineArrows then
                        pcall(function() obj:setEngineArrows({}) end)
                    end
                end
            end,
            squareScreenPos = function(destSq)
                local b = getActiveBoard()
                if not b or not b.frame or not b.frame.Parent then return nil end
                local okC, cx, cy = pcall(b.cell, b, destSq)
                if not okC or not cx then return nil end
                local bp = b.frame.AbsolutePosition
                local bs = b.frame.AbsoluteSize
                return Vector2.new(bp.X + (cx + 0.5) / 8 * bs.X, bp.Y + (cy + 0.5) / 8 * bs.Y)
            end,
            uciToSan = function(uci)
                local _, pos = getActiveBoard()
                if not pos then return uci end
                local okM, moveObj = pcall(Chess.findMove, pos, uci)
                if not okM or not moveObj then return uci end
                local okS, san = pcall(Chess.san, pos, moveObj)
                return (okS and san) or uci
            end,
            installHook = function(onChange)
                onChangeCallback = onChange
                lastStateKey = nil
                scheduleNotify()
            end,
            uninstallHook = function()
                Board.new = originalNew
                Board.destroy = originalDestroy
                Board.setPosition = originalSetPosition
                Board.setMovable = originalSetMovable
                onChangeCallback = nil
                lastStateKey = nil
                for obj in next, trackedBoards do
                    if obj.setEngineArrows then
                        pcall(function() obj:setEngineArrows({}) end)
                    end
                end
            end,
        }
    end,
}
