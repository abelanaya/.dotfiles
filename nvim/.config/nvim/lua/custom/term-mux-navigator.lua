return {
    "christoomey/vim-tmux-navigator",
    lazy = false,
    init = function()
        vim.g.tmux_navigator_no_mappings = 1
    end,
    config = function()
        local function nav(wincmd, dir)
            local prev = vim.api.nvim_get_current_win()
            pcall(vim.cmd, "wincmd " .. wincmd)
            if vim.api.nvim_get_current_win() ~= prev then
                return -- moved within Neovim
            end
            -- At a split edge: cross into the surrounding multiplexer.
            if vim.env.HERDR_PANE_ID and vim.env.HERDR_PANE_ID ~= "" then
                local herdr = vim.env.HERDR_BIN_PATH
                if herdr == nil or herdr == "" then
                    herdr = "herdr"
                end
                -- Target this pane explicitly: `--current` resolves to the server's
                -- globally focused pane, which is not necessarily the one we are in.
                vim.fn.system({ herdr, "pane", "focus", "--direction", dir, "--pane", vim.env.HERDR_PANE_ID })
            elseif vim.env.REX_BLOCK and vim.env.REX_BLOCK ~= "" then
                vim.fn.system({ "rex", "focus", dir, "--wrap" })
            elseif vim.env.TMUX and vim.env.TMUX ~= "" then
                local tmux = { left = "Left", down = "Down", up = "Up", right = "Right" }
                pcall(vim.cmd, "TmuxNavigate" .. tmux[dir])
            end
        end

        local function map(lhs, wincmd, dir, desc)
            vim.keymap.set("n", lhs, function()
                nav(wincmd, dir)
            end, { silent = true, noremap = true, desc = desc })

            vim.keymap.set("t", lhs, function()
                if vim.bo.filetype == "fzf" then
                    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(lhs, true, false, true), "n", false)
                    return
                end
                vim.cmd("stopinsert")
                nav(wincmd, dir)
            end, { silent = true, noremap = true, desc = desc })
        end

        map("<C-h>", "h", "left", "Navigate left (vim/herdr)")
        map("<C-j>", "j", "down", "Navigate down (vim/herdr)")
        map("<C-k>", "k", "up", "Navigate up (vim/herdr)")
        map("<C-l>", "l", "right", "Navigate right (vim/herdr)")
    end,
}
