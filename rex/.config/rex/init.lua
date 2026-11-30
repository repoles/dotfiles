-- Ask the app to show a tab of the session. The server makes a
-- window active when told to, but the app keeps its own selected
-- tab, so it has to be asked as well
local function show_tab(ctx, tab)
  rex.client.queue("session.select", {
    session_id = ctx.session_id,
    window_id  = tab.window_id,
  })
end

-- Open a new tab running an agent and its arguments in the focused
-- pane's directory, with mise's shims on PATH, kept open a few
-- seconds after it exits
local function open_agent(ctx, argv)
  local cwd
  if ctx.block_id ~= nil then
    local p = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
    if p ~= nil and p.foreground ~= nil then
      cwd = p.foreground.cwd
    end
  end

  -- The command runs in fish's login environment, which doesn't
  -- activate mise, so put mise's shims first, as start-agent.sh
  -- does in tmux: they pick each project's version from the
  -- directory a command runs in.
  --
  -- The program runs under tmux's wait-before-close.sh, so the
  -- window stays a few seconds after it exits, long enough to
  -- read what the agent prints at the end. This ties the rex
  -- package to the tmux one, which is always stowed with it
  local command = {
    "/bin/sh", "-c",
    'PATH="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims:$PATH" ' ..
      'exec "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/scripts/wait-before-close.sh" "$@"',
    "sh",
  }
  for _, arg in ipairs(argv) do
    table.insert(command, arg)
  end

  local win, err = rex.session.new_window{
    layout = rex.layout.block{
      flavor  = "com.superlogical.terminal.shell",
      options = { command = command, cwd = cwd },
    },
  }
  if err ~= nil then error(err, 0) end

  -- The app ignores a window it hasn't heard of yet, and no event
  -- says when it has, so give it a moment first
  rex.exec({ "sleep", "0.2" })
  show_tab(ctx, win)
end

rex.action{
  name  = "claude",
  title = "Open Claude Code",
  run   = function(ctx, args) open_agent(ctx, { "claude" }) end,
}

-- Codex's shared background server keeps the environment of the
-- terminal that started it, so its commands and hooks would see
-- that terminal's REX_BLOCK and PATH, not this window's
rex.action{
  name  = "codex",
  title = "Open Codex",
  run   = function(ctx, args) open_agent(ctx, { "codex", "--no-daemon" }) end,
}

-- Rex's clear leaves a screen of blank lines behind, and a
-- second clear removes them, but only after a short pause
rex.action{
  name  = "clear",
  title = "Clear Screen and Scrollback",
  run   = function(ctx, args)
    local terminal = "com.superlogical.terminal"
    rex.block.call(terminal, "clear", {})
    rex.exec({ "sleep", "0.2" })
    rex.block.call(terminal, "clear", {})
  end,
}

-- Tab keys like tmux's prefix+N, prefix+n, prefix+p and prefix+b.
-- Rex's own client.tab.* actions count the tabs of every session in
-- turn, so ctrl+tab on a session's last tab jumps to the next
-- session. These look the tabs up in the session the key was
-- pressed in and ask the app to show the one they pick

-- The session's tabs, in order
local function session_tabs(ctx)
  local view, err = rex.session.view{ session_id = ctx.session_id }
  if err ~= nil then error(err, 0) end
  return view.windows or {}
end

-- The position of the tab holding the pane the key was pressed in
local function current_tab(tabs, block_id)
  for i, tab in ipairs(tabs) do
    for _, layer in ipairs(tab.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.block_id == block_id then return i end
      end
    end
  end
end

rex.action{
  name  = "session_tab",
  title = "Go to Tab in This Session",
  args  = { index = "integer" },
  run   = function(ctx, args)
    local tab = session_tabs(ctx)[args.index]
    if tab ~= nil then show_tab(ctx, tab) end
  end,
}

-- Step to the next (step = 1) or previous (step = -1) tab, going
-- around from the last tab to the first as tmux does
rex.action{
  name  = "session_tab_step",
  title = "Go to Next or Previous Tab in This Session",
  args  = { step = "integer" },
  run   = function(ctx, args)
    local tabs = session_tabs(ctx)
    local i = current_tab(tabs, ctx.block_id)
    if i == nil then return end
    show_tab(ctx, tabs[(i - 1 + args.step) % #tabs + 1])
  end,
}

-- Go back to the tab focus was in before this one, in this session,
-- like tmux's last-window. The server records each tab the app
-- shows, and a second press comes back, as going back makes the
-- tab left behind the newest one in that history
rex.action{
  name  = "last_tab",
  title = "Go to Last Tab in This Session",
  run   = function(ctx, args)
    local tabs = session_tabs(ctx)
    local i = current_tab(tabs, ctx.block_id)
    if i == nil then return end
    local back, err = rex.call("focus_history.reverse", {
      session_id    = ctx.session_id,
      not_window_id = tabs[i].window_id,
    })
    if err ~= nil then error(err, 0) end
    if back.reversed then show_tab(ctx, back) end
  end,
}

for i = 1, 9 do
  rex.bind("ctrl+b>" .. i, "session_tab", { index = i })
end
rex.bind("ctrl+b>b", "last_tab")
rex.bind("ctrl+b>n", "session_tab_step", { step = 1 })
rex.bind("ctrl+b>p", "session_tab_step", { step = -1 })

rex.bind("ctrl+b>f1", "claude")
rex.bind("ctrl+b>f2", "codex")
rex.bind("cmd+l", "clear")
