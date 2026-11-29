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

        local currentBoard, currentPos

        local function findExisting()
            if not debug or not debug.getupvalue then return end
            for i = 1, 12 do
                local okU, name, val = pcall(debug.getupvalue, Board.new, i)
                if not okU or not name then break end
                if type(val) == "table" then
                    for k in next, val do
                        if type(k) == "table" and k.frame and k.pos and k.pos.board then
                            currentBoard = k; currentPos = k.pos; return
                        end
                    end
                end
            end
        end
        findExisting()

        local originalSetPosition = Board.setPosition
        local onChangeCallback = nil

        Board.setPosition = function(self, pos, opts)
            local prevFen = currentPos and Chess.toFen(currentPos) or nil
            local newFen  = pos and Chess.toFen(pos) or nil
            currentBoard = self; currentPos = pos
            local ret = originalSetPosition(self, pos, opts)
            if prevFen and newFen and prevFen ~= newFen and onChangeCallback then
                task.defer(function() onChangeCallback(newFen) end)
            end
            return ret
        end

        return {
            name = "LiChess",
            getFen = function()
                if not currentPos then return nil end
                local okF, fen = pcall(Chess.toFen, currentPos)
                return okF and fen or nil
            end,
            shouldHintNow = function()
                return currentPos ~= nil
            end,
            drawArrow = function(uci, color)
                if not currentBoard or not currentBoard.setEngineArrows or not currentPos then return nil end
                local okM, moveObj = pcall(Chess.findMove, currentPos, uci)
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
                pcall(function() currentBoard:setEngineArrows(arrows) end)
                return dest
            end,
            clearArrow = function()
                if currentBoard and currentBoard.setEngineArrows then
                    pcall(function() currentBoard:setEngineArrows({}) end)
                end
            end,
            squareScreenPos = function(destSq)
                if not currentBoard or not currentBoard.frame then return nil end
                local okC, cx, cy = pcall(currentBoard.cell, currentBoard, destSq)
                if not okC or not cx then return nil end
                local bp = currentBoard.frame.AbsolutePosition
                local bs = currentBoard.frame.AbsoluteSize
                return Vector2.new(bp.X + (cx + 0.5) / 8 * bs.X, bp.Y + (cy + 0.5) / 8 * bs.Y)
            end,
            uciToSan = function(uci)
                if not currentPos then return uci end
                local okM, moveObj = pcall(Chess.findMove, currentPos, uci)
                if not okM or not moveObj then return uci end
                local okS, san = pcall(Chess.san, currentPos, moveObj)
                return (okS and san) or uci
            end,
            installHook = function(onChange)
                onChangeCallback = onChange
            end,
            uninstallHook = function()
                Board.setPosition = originalSetPosition
                onChangeCallback = nil
            end,
        }
    end,
}