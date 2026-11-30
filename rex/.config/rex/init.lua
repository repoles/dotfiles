-- Open a new window running a program and its arguments in the
-- focused pane's directory, like `rex window new --cwd $PWD -- argv`
local function open_in_window(ctx, argv)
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

  -- The server makes the new window active, but the app keeps
  -- its own selected tab, so ask the app to show it. The app
  -- ignores a window it hasn't heard of yet, and no event says
  -- when it has, so give it a moment first
  rex.exec({ "sleep", "0.2" })
  rex.client.queue("session.select", {
    session_id = ctx.session_id,
    window_id  = win.window_id,
  })
end

rex.action{
  name  = "claude",
  title = "Open Claude Code",
  run   = function(ctx, args) open_in_window(ctx, { "claude" }) end,
}

-- Codex's shared background server keeps the environment of the
-- terminal that started it, so its commands and hooks would see
-- that terminal's REX_BLOCK and PATH, not this window's
rex.action{
  name  = "codex",
  title = "Open Codex",
  run   = function(ctx, args) open_in_window(ctx, { "codex", "--no-daemon" }) end,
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

rex.bind("cmd+f1", "claude")
rex.bind("cmd+f2", "codex")
rex.bind("cmd+l", "clear")
