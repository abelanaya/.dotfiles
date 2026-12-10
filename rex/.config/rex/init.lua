-- Rex configuration aligned with tmux (~/.tmux.conf)
-- Validate: rex config check
-- Reload:   rex config reload (or prefix + Shift + R)

local PREFIX = "ctrl+a"
local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

local function prefix(key)
	return PREFIX .. ">" .. key
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function is_vim_process(name)
	if not name or name == "" then
		return false
	end
	local lower = name:lower():match("([^/]+)$") or name:lower()
	return lower == "vi"
		or lower == "vim"
		or lower == "nvim"
		or lower == "gvim"
		or lower == "view"
		or lower == "gview"
		or lower == "lvim"
		or lower == "vimx"
		or lower == "vimdiff"
		or lower == "nvimdiff"
		or lower == "fzf"
end

local function is_vim_pane(ctx)
	if not ctx or not ctx.block_id then
		return false
	end
	local proc = rex.block.call(TERMINAL, "process", {})
	if not proc or not proc.foreground then
		return false
	end
	return is_vim_process(proc.foreground.name) or is_vim_process(proc.foreground.argv0)
end

local function read_lines(path)
	local f = io.open(path, "r")
	if not f then
		return {}
	end
	local lines = {}
	for line in f:lines() do
		local trimmed = line:match("^%s*(.-)%s*$")
		if trimmed ~= "" then
			table.insert(lines, trimmed)
		end
	end
	f:close()
	return lines
end

--------------------------------------------------------------------------------
-- Custom Actions (matching tmux scripts & workflows)
--------------------------------------------------------------------------------

-- Dump the active pane's scrollback and open it in a zoomed Neovim split (prefix + e)
rex.action({
	name = "edit_scrollback",
	title = "Edit Scrollback in Neovim",
	description = "Capture the focused pane's scrollback and open it in a zoomed Neovim split",
	run = function(ctx, args)
		local res, err = rex.block.call(TERMINAL, "format", {
			format = "text",
			trim = true,
			unwrap = true,
			max_bytes = 983040,
		})
		if not res then
			error("failed to capture terminal scrollback: " .. tostring(err), 0)
		end

		local chunks = { res.content or "" }
		local offset = #(res.content or "")
		while res.id and not res.eof do
			local more = rex.block.call(TERMINAL, "blob_read", {
				id = res.id,
				offset = offset,
				max_bytes = 983040,
			})
			if not more or not more.data or #more.data == 0 then
				break
			end
			table.insert(chunks, more.data)
			offset = offset + #more.data
			if more.eof then
				break
			end
		end

		local tmp = string.format("/tmp/rex-scrollback-%d.txt", os.time())
		local f, ferr = io.open(tmp, "w")
		if not f then
			error("failed to write temp scrollback file: " .. tostring(ferr), 0)
		end
		f:write(table.concat(chunks))
		f:close()

		local split, serr = rex.session.new_split({
			anchor_id = ctx.block_id,
			direction = "vertical",
			side = "after",
			focus = true,
			layout = rex.layout.block({
				flavor = SHELL,
				options = {
					command = { "nvim", tmp },
				},
			}),
		})
		if not split then
			error("failed to open nvim split: " .. tostring(serr), 0)
		end
		if split.block_ids and split.block_ids[1] then
			rex.session.zoom_block({ block_id = split.block_ids[1], zoom = true })
		end
	end,
})

-- Project sessionizer (prefix + f), mirroring tmux-sessionizer.sh
rex.action({
	name = "sessionizer",
	title = "Open Project Session",
	description = "Pick a project directory and switch to or create a Rex session for it",
	run = function(ctx, args)
		local home = os.getenv("HOME") or ""
		local roots = {}
		for _, dir in ipairs({ home .. "/projects", home .. "/workspace", home }) do
			local check = rex.exec({ "test", "-d", dir })
			if check and check.ok then
				table.insert(roots, dir)
			end
		end
		if #roots == 0 then
			error("no project root directories found", 0)
		end

		local seen = {}
		local dirs = {}
		local function add_dir(path)
			local clean = path:gsub("/+$", "")
			if clean ~= "" and not seen[clean] then
				seen[clean] = true
				table.insert(dirs, clean)
			end
		end

		-- Collect immediate directories (depth 1) under each root
		local argv_dirs = { "fd", ".", "--hidden", "-d", "1", "--type", "d" }
		for _, r in ipairs(roots) do
			table.insert(argv_dirs, r)
		end
		local r1 = rex.exec(argv_dirs)
		if r1 and r1.ok and r1.stdout then
			for line in r1.stdout:gmatch("[^\r\n]+") do
				add_dir(line)
			end
		end

		-- Collect git repos up to depth 3
		local argv_git = { "fd", "^\\.git$", "--hidden", "-d", "3" }
		for _, r in ipairs(roots) do
			table.insert(argv_git, r)
		end
		local r2 = rex.exec(argv_git)
		if r2 and r2.ok and r2.stdout then
			for line in r2.stdout:gmatch("[^\r\n]+") do
				local parent = line:gsub("/?%.git/?$", "")
				add_dir(parent)
			end
		end

		table.sort(dirs)
		local items = {}
		for _, d in ipairs(dirs) do
			local label = d
			if home ~= "" and label:sub(1, #home + 1) == home .. "/" then
				label = label:sub(#home + 2)
			end
			table.insert(items, {
				id = d,
				title = label,
				subtitle = d,
			})
		end

		if #items == 0 then
			error("no directories found", 0)
		end

		local selected = rex.ui.pick({
			title = "Open Project Session",
			placeholder = "Filter project directories...",
			items = items,
		})
		if not selected then
			return
		end

		local session_name = selected
		if home ~= "" and session_name:sub(1, #home + 1) == home .. "/" then
			session_name = session_name:sub(#home + 2)
		end
		session_name = session_name:gsub("/+$", ""):gsub("%.", "_")

		local listed = rex.call("session.list", {})
		if listed and listed.sessions then
			for _, s in ipairs(listed.sessions) do
				if s.label == session_name then
					rex.client.queue("session.select", { session_id = s.session_id })
					return
				end
			end
		end

		local created, cerr = rex.call("session.create", {
			label = session_name,
			initial_windows = {
				{
					layout = rex.layout.block({
						flavor = SHELL,
						options = { cwd = selected },
					}),
				},
			},
		})
		if not created then
			error("failed to create session: " .. tostring(cerr), 0)
		end
		rex.client.queue("session.select", { session_id = created.session_id })
	end,
})

-- Cheat sheet lookup (prefix + i), mirroring tmux-cht.sh
rex.action({
	name = "cht_sh",
	title = "Open cht.sh Cheat Sheet",
	description = "Query cht.sh for a language or command in a new tab",
	run = function(ctx, args)
		local home = os.getenv("HOME") or ""
		local langs = read_lines(home .. "/.tmux-cht-languages")
		local cmds = read_lines(home .. "/.tmux-cht-command")

		local lang_set = {}
		local items = {}
		for _, l in ipairs(langs) do
			lang_set[l] = true
			table.insert(items, { id = l, title = l, detail = "language" })
		end
		for _, c in ipairs(cmds) do
			if not lang_set[c] then
				table.insert(items, { id = c, title = c, detail = "command" })
			end
		end

		local selected = rex.ui.pick({
			title = "cht.sh Topic",
			placeholder = "Select a language or command...",
			allow_other = true,
			items = items,
		})
		if not selected then
			return
		end
		if type(selected) == "table" then
			selected = selected.text
		end
		if not selected or selected == "" then
			return
		end

		local query = rex.ui.input({
			title = "cht.sh Query (" .. selected .. ")",
			placeholder = "Enter query (optional)",
		})
		if query == nil then
			return
		end

		local url
		if lang_set[selected] then
			local q = query:gsub("%s+", "+")
			url = q ~= "" and ("https://cht.sh/" .. selected .. "/" .. q) or ("https://cht.sh/" .. selected)
		else
			local q = query:gsub("%s+", "+")
			url = q ~= "" and ("https://cht.sh/" .. selected .. "~" .. q) or ("https://cht.sh/" .. selected)
		end

		local _, err = rex.session.new_window({
			window_label = "cht:" .. selected,
			layout = rex.layout.block({
				flavor = SHELL,
				options = {
					command = { "sh", "-c", "curl -s " .. string.format("%q", url) .. " | less -R" },
				},
			}),
		})
		if err then
			error("failed to open cht.sh tab: " .. tostring(err), 0)
		end
	end,
})

--------------------------------------------------------------------------------
-- Prefix Key Sequences
--------------------------------------------------------------------------------

-- Send literal prefix to the focused terminal
rex.bind(prefix(PREFIX), "pane.send_key", { key = PREFIX })

-- Reload config (prefix + Shift + R)
rex.bind(prefix("shift+r"), "client.config.reload")

-- Splits: v (side-by-side) and - (stacked)
rex.bind(prefix("v"), "pane.split", { direction = "right" })
rex.bind(prefix("-"), "pane.split", { direction = "down" })

-- Focus panes with prefix + h/j/k/l
rex.bind(prefix("h"), "pane.focus.left")
rex.bind(prefix("j"), "pane.focus.down")
rex.bind(prefix("k"), "pane.focus.up")
rex.bind(prefix("l"), "pane.focus.right")

-- Zoom / maximize pane
rex.bind(prefix("m"), "pane.zoom")

-- Close pane (prefix + q) and close entire tab (prefix + Shift + q)
rex.bind(prefix("q"), "pane.close")
rex.bind(prefix("shift+q"), "client.tab.close")

-- Tabs (tmux windows)
rex.bind(prefix("t"), "client.tab.new")
rex.bind(prefix("shift+t"), "client.tab.rename")
rex.bind(prefix(","), "client.tab.rename")
rex.bind(prefix("n"), "client.tab.next")
rex.bind(prefix("p"), "client.tab.previous")
for i = 1, 9 do
	rex.bind(prefix(i), "client.tab.goto", { index = i })
end

-- Last tab / pane (global navigation history back)
rex.bind(prefix("ctrl+6"), "client.navigate.back")
rex.bind(prefix(";"), "client.navigate.back")

-- Copy mode (prefix + c, prefix + Ctrl + c, and tmux default prefix + [)
rex.bind(prefix("c"), "pane.copy_mode.enter")
rex.bind(prefix("ctrl+c"), "pane.copy_mode.enter")
rex.bind(prefix("["), "pane.copy_mode.enter")

-- Edit scrollback in Neovim (prefix + e)
rex.bind(prefix("e"), "edit_scrollback")

-- Sessions & navigation
rex.bind(prefix("d"), "client.window.close")
rex.bind(prefix("s"), "session.switch")
rex.bind(prefix("w"), "pane.go_to")
rex.bind(prefix("shift+9"), "session.previous")
rex.bind(prefix("shift+0"), "session.next")
rex.bind(prefix("shift+4"), "session.rename")
rex.bind(prefix("shift+/"), "client.palette.toggle")

-- Utilities
rex.bind(prefix("f"), "sessionizer")
rex.bind(prefix("i"), "cht_sh")
rex.bind(prefix("y"), "pane.new_floating")
rex.bind(prefix("shift+l"), "com.superlogical.terminal.reset")

--------------------------------------------------------------------------------
-- Resize Mode (prefix + r)
--------------------------------------------------------------------------------

rex.mode("resize", { exclusive = true })
rex.bind(prefix("r"), "client.mode.enter", { name = "resize" })

rex.bind("resize/h", "pane.resize", { direction = "left", amount = 5 })
rex.bind("resize/j", "pane.resize", { direction = "down", amount = 5 })
rex.bind("resize/k", "pane.resize", { direction = "up", amount = 5 })
rex.bind("resize/l", "pane.resize", { direction = "right", amount = 5 })
rex.bind("resize/left", "pane.resize", { direction = "left", amount = 5 })
rex.bind("resize/down", "pane.resize", { direction = "down", amount = 5 })
rex.bind("resize/up", "pane.resize", { direction = "up", amount = 5 })
rex.bind("resize/right", "pane.resize", { direction = "right", amount = 5 })
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")
rex.bind("resize/q", "client.mode.exit")

--------------------------------------------------------------------------------
-- Direct Vim-Aware Navigation (Ctrl+h/j/k/l, Ctrl+\) & Resizing (Alt+h/j/k/l)
--------------------------------------------------------------------------------

local nav_dirs = {
	{ key = "ctrl+h", dir = "left" },
	{ key = "ctrl+j", dir = "down" },
	{ key = "ctrl+k", dir = "up" },
	{ key = "ctrl+l", dir = "right" },
}

for _, item in ipairs(nav_dirs) do
	rex.bind(item.key, function(ctx, ev)
		if is_vim_pane(ctx) then
			return false
		end
		rex.session.focus_direction({ direction = item.dir, wrap = true })
		return true
	end)
end

-- Vim-aware last pane (Ctrl+\): forward Ctrl+\ to Vim/Neovim, else navigate back in Rex
rex.action({
	name = "vim_last_pane",
	title = "Last Pane (Vim-Aware)",
	description = "Forward Ctrl+\\ to Vim/Neovim, otherwise jump to the previous Rex pane",
	run = function(ctx, args)
		if is_vim_pane(ctx) then
			rex.block.call(TERMINAL, "write", { data = "\28" })
			return
		end
		rex.client.queue("client.navigate.back")
	end,
})

-- Vim-aware pane resize (Alt+h/j/k/l): forward ESC+h/j/k/l to Vim/Neovim, else resize Rex pane
local alt_seqs = {
	left = "\27h",
	down = "\27j",
	up = "\27k",
	right = "\27l",
}

rex.action({
	name = "vim_resize",
	title = "Resize Pane (Vim-Aware)",
	description = "Forward Alt+h/j/k/l to Vim/Neovim, otherwise resize the focused Rex pane",
	args = { direction = "string" },
	repeats = true,
	run = function(ctx, args)
		if is_vim_pane(ctx) then
			local seq = alt_seqs[args.direction]
			if seq then
				rex.block.call(TERMINAL, "write", { data = seq })
			end
			return
		end
		rex.client.queue("pane.resize", { direction = args.direction, amount = 5 })
	end,
})

rex.bind("ctrl+\\", "vim_last_pane")

-- Clipboard bindings (matching Ghostty)
rex.bind("shift+insert", "pane.paste")
rex.bind("ctrl+insert", "pane.copy")

-- Delete forward one word with Alt+d (ESC d, matching Ghostty)
rex.bind("alt+d", function(ctx, ev)
	rex.block.call(TERMINAL, "write", { data = "\27d" })
	return true
end)

rex.bind("alt+h", "vim_resize", { direction = "left" })
rex.bind("alt+j", "vim_resize", { direction = "down" })
rex.bind("alt+k", "vim_resize", { direction = "up" })
rex.bind("alt+l", "vim_resize", { direction = "right" })
