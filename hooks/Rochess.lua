return {
    name = "RoChess",

    detect = function(ctx)
        local chess = ctx.RS:FindFirstChild("Chess")
        if chess and chess:FindFirstChild("Engine") then return true end
        return ctx.RS:FindFirstChild("ChessClient") ~= nil
    end,

    install = function(ctx)
        local function looksLikeApp(t)
            return type(t) == "table"
                and type(rawget(t, "send"))       == "function"
                and type(rawget(t, "myInfo"))     == "function"
                and type(rawget(t, "render"))     == "function"
                and type(rawget(t, "setSession")) == "function"
        end

        local App = nil
        local ok, mod = pcall(function()
            return ctx.RS:WaitForChild("ChessClient", 5):WaitForChild("App", 5)
        end)
        if ok and mod then
            local ok2, A = pcall(require, mod)
            if ok2 and looksLikeApp(A) then
                local dl = os.clock() + 2
                while not rawget(A, "board") and os.clock() < dl do task.wait(0.1) end
                if rawget(A, "board") then
                    App = A
                    print("[LiBlox] RoChess App via require (live)")
                else
                    print("[LiBlox] require returned fresh instance, using getgc")
                end
            end
        end

        if not App and type(getgc) == "function" then
            local ok3, gc = pcall(getgc, true)
            if ok3 and type(gc) == "table" then
                for _, obj in next, gc do
                    if looksLikeApp(obj) and rawget(obj, "board") then
                        App = obj
                        print("[LiBlox] RoChess App via getgc")
                        break
                    end
                end
            end
        end

        if not App then return nil, "App not found (require + getgc both failed)" end

        local dl = os.clock() + 15
        while not rawget(App, "board") and os.clock() < dl do task.wait(0.15) end
        if not rawget(App, "board") then return nil, "App.board not built yet (not in a game?)" end

        local existingOnRender = rawget(App, "onRender")
        local onChangeCallback = nil

        App.onRender = function(session)
            if existingOnRender then
                local o, e = pcall(existingOnRender, session)
                if not o then warn("[LiBlox] existing onRender error:", e) end
            end
            if not session or not onChangeCallback then return end
            if session.kind == "idle" or session.kind == "review" or session.kind == "watch" then return end
            if session.over then return end
            if session.viewPly ~= #session.ucis then return end
            local fen = session.engine:getFen()
            task.defer(function() onChangeCallback(fen) end)
        end

        return {
            name = "RoChess",
            getFen = function()
                local s = rawget(App, "session")
                return s and s.engine and s.engine:getFen() or nil
            end,
            shouldHintNow = function()
                local s = rawget(App, "session")
                if not s or s.over then return false end
                if s.kind == "idle" or s.kind == "review" or s.kind == "watch" then return false end
                if s.kind == "analysis" or s.kind == "tutorial" or s.kind == "puzzle" or s.kind == "rush" then
                    return true
                end
                return s.isMyTurn and s:isMyTurn() or false
            end,
            drawArrow = function(uci, color)
                local b = rawget(App, "board")
                if not b or not b.setArrow then return nil end
                local from64 = ctx.algToSq64(uci:sub(1,2))
                local to64   = ctx.algToSq64(uci:sub(3,4))
                pcall(function() b:setArrow("hint", from64, to64, color, 0.15) end)
                return to64
            end,
            clearArrow = function()
                local b = rawget(App, "board")
                if b and b.setArrow then
                    pcall(function() b:setArrow("hint", nil) end)
                end
            end,
            squareScreenPos = function(dest64)
                local b = rawget(App, "board")
                if not b or not b.frame then return nil end
                local okC, col, row = pcall(b.colRow, b, dest64)
                if not okC then return nil end
                local bp = b.frame.AbsolutePosition
                local sp = b.sqPx or 64
                return Vector2.new(bp.X + (col + 0.5) * sp, bp.Y + (row + 0.5) * sp)
            end,
            uciToSan = function(uci, fen)
                return ctx.uciToSanFen(uci, fen)
            end,
            installHook = function(onChange)
                onChangeCallback = onChange
            end,
            uninstallHook = function()
                App.onRender = existingOnRender
                onChangeCallback = nil
            end,
        }
    end,
}