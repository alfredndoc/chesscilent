return {
    name = "NewGame",
    detect = function(ctx)
        return ctx.RS:FindFirstChild("SomeUniqueFolder") ~= nil
    end,
    install = function(ctx)
        -- set up game hook
        return {
            name            = "NewGame",
            getFen          = function() ... end,
            shouldHintNow   = function() ... end,
            drawArrow       = function(uci, color) ... end,
            clearArrow      = function() ... end,
            squareScreenPos = function(destSq) ... end,
            uciToSan        = function(uci, fen) return ctx.uciToSanFen(uci, fen) end,
            installHook     = function(onChange) ... end,
            uninstallHook   = function() ... end,
        }
    end,
}
