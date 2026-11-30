local GuiService = game:GetService("GuiService")

local BOARD_PAGES = {
    Game      = true,
    FreeBoard = true,
    Puzzle    = true,
    Crunch    = true,
    Opening   = true,
    Lesson    = true,
    Review    = true,
}

return {
    name = "Chess",

    detect = function(ctx)
        local shared = ctx.RS:FindFirstChild("Shared")
        local modules = shared and shared:FindFirstChild("Modules")
        local chess = modules and modules:FindFirstChild("Chess")
        if not (chess and chess:FindFirstChild("Engine") and chess:FindFirstChild("Book")) then
            return false
        end

        local ps = ctx.lp:FindFirstChild("PlayerScripts")
        local ctrl = ps and ps:FindFirstChild("Controllers")
        return ctrl ~= nil
            and ctrl:FindFirstChild("BoardController") ~= nil
            and ctrl:FindFirstChild("GameController") ~= nil
    end,

    install = function(ctx)
        local Engine = require(ctx.RS.Shared.Modules.Chess.Engine)
        local ps = ctx.lp:WaitForChild("PlayerScripts")
        local controllers = ps:WaitForChild("Controllers")
        local BoardController = require(controllers:WaitForChild("BoardController"))
        local GameController = require(controllers:WaitForChild("GameController"))

        local hookActive = false
        local viewWired = false
        local onChangeCb = nil
        local conns = {}

        local function getGameUI()
            return ctx.pg:FindFirstChild("GameUI")
        end

        local function getPages()
            local gameUI = getGameUI()
            local root = gameUI and gameUI:FindFirstChild("Root")
            local body = root and root:FindFirstChild("Body")
            local right = body and body:FindFirstChild("Right")
            local face = right and right:FindFirstChild("Face")
            return face and face:FindFirstChild("Pages")
        end

        local function getActiveBoardPage()
            local pages = getPages()
            if not pages then return nil end
            for _, child in ipairs(pages:GetChildren()) do
                if BOARD_PAGES[child.Name] and child:IsA("GuiObject") and child.Visible then
                    return child.Name
                end
            end
            return nil
        end

        local function getBoardGui()
            local gameUI = getGameUI()
            local root = gameUI and gameUI:FindFirstChild("Root")
            local body = root and root:FindFirstChild("Body")
            local center = body and body:FindFirstChild("Center")
            local holder = center and center:FindFirstChild("BoardHolder")
            local face = holder and holder:FindFirstChild("Face")
            local board = face and face:FindFirstChild("Board")
            return board, gameUI
        end

        local function getFen()
            local match = GameController.current()
            if match then
                if GameController.isLive() then
                    local pos = BoardController.position()
                    return pos and Engine.toFen(pos) or nil
                elseif match.mode == "Review" then
                    local pos = BoardController.shown()
                    return pos and Engine.toFen(pos) or nil
                end
                return nil
            end

            if getActiveBoardPage() then
                local pos = BoardController.shown()
                return pos and Engine.toFen(pos) or nil
            end

            return nil
        end

        local function shouldHintNow()
            local match = GameController.current()
            if match then
                if not GameController.isLive() or match.watch then
                    return false
                end
                local pos = BoardController.position()
                return pos ~= nil and pos.side == match.you
            end

            local page = getActiveBoardPage()
            if not page then return false end
            if page == "FreeBoard" then return true end

            local pos = BoardController.shown()
            return pos ~= nil and pos.side == BoardController.orientation()
        end

        local function drawArrow(uci, color)
            if type(uci) ~= "string" or #uci < 4 then return nil end
            local fromSq = string.sub(uci, 1, 2)
            local toSq = string.sub(uci, 3, 4)

            BoardController.clearArrows()
            BoardController.arrow(fromSq, toSq, color, 0.85)
            return toSq
        end

        local function clearArrow()
            BoardController.clearArrows()
        end

        local function squareScreenPos(destSq)
            if type(destSq) ~= "string" then return nil end
            local board, gameUI = getBoardGui()
            if not board or board.AbsoluteSize.X <= 0 or board.AbsoluteSize.Y <= 0 then
                return nil
            end

            local insetOffset = Vector2.zero
            if gameUI:IsA("ScreenGui") and not gameUI.IgnoreGuiInset then
                insetOffset = GuiService:GetGuiInset()
            end

            local squares = board:FindFirstChild("Squares")
            local sqFrame = squares and squares:FindFirstChild(destSq)
            if sqFrame and sqFrame:IsA("GuiObject") then
                return sqFrame.AbsolutePosition
                    + Vector2.new(sqFrame.AbsoluteSize.X * 0.5, sqFrame.AbsoluteSize.Y * 0.25)
                    + insetOffset
            end

            local sq = Engine.parseSquare(destSq)
            if not sq then return nil end

            local file = Engine.fileOf(sq)
            local rank = Engine.rankOf(sq)
            local whiteBottom = (BoardController.orientation() == Engine.WHITE)
            local nx = (whiteBottom and file or (7 - file)) + 0.5
            local ny = (whiteBottom and (7 - rank) or rank) + 0.25

            return Vector2.new(
                board.AbsolutePosition.X + (nx / 8) * board.AbsoluteSize.X,
                board.AbsolutePosition.Y + (ny / 8) * board.AbsoluteSize.Y
            ) + insetOffset
        end

        local function uciToSan(uci, fen)
            local ok, res = pcall(function()
                local pos = Engine.fromFen(fen)
                if not pos then return nil end
                local mv = Engine.parseUci(pos, uci)
                if not mv then return nil end
                return Engine.san(pos, mv)
            end)
            if ok and res then
                return res
            end
            return ctx.uciToSanFen(uci, fen)
        end

        local function notifyChange()
            if not hookActive or not onChangeCb then return end
            local fen = getFen()
            if fen then
                onChangeCb(fen)
            end
        end

        local function installHook(onChange)
            onChangeCb = onChange
            hookActive = true

            if not viewWired then
                viewWired = true
                BoardController.onView(function()
                    task.defer(notifyChange)
                end)
            end

            local pages = getPages()
            if pages then
                for _, child in ipairs(pages:GetChildren()) do
                    if BOARD_PAGES[child.Name] and child:IsA("GuiObject") then
                        table.insert(conns, child:GetPropertyChangedSignal("Visible"):Connect(function()
                            if child.Visible then
                                task.defer(notifyChange)
                            end
                        end))
                    end
                end
            end
        end

        local function uninstallHook()
            hookActive = false
            onChangeCb = nil
            for _, c in ipairs(conns) do
                pcall(function() c:Disconnect() end)
            end
            table.clear(conns)
        end

        return {
            name            = "Chess",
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
