-- The block type of Rex's terminal panes, whose methods
-- give a pane's process, title and program status
local terminal = "com.superlogical.terminal"

-- Ask the app to show a session, on the given tab or its current one.
-- The server makes a window active when told to, but the app keeps
-- its own selected tab, so it has to be asked as well
local function show(session_id, window_id)
  rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
end

local function pick(options)
  local choice, reason, detail = rex.ui.pick(options)
  if choice == nil and reason ~= "cancelled" then
    error(options.title .. ": " .. reason .. (detail and " (" .. detail .. ")" or ""), 0)
  end
  return choice
end

local function pause()
  rex.exec({ "sleep", "0.2" })
end

local function session_view(session_id)
  local view, err = rex.session.view{ session_id = session_id }
  if err ~= nil then error(err, 0) end
  return view
end

-- The session's tabs, in order, and the session's name
local function session_tabs(ctx)
  local view = session_view(ctx.session_id)
  return view.windows or {}, view.label
end

-- The position of the tab holding the pane the action targets, which
-- for a key is the focused pane, but with rex do -b can be any pane,
-- in any layer of its tab
local function current_tab(tabs, block_id)
  for i, tab in ipairs(tabs) do
    for _, layer in ipairs(tab.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.block_id == block_id then return i end
      end
    end
  end
end

-- Rex looks a block up in the session the action runs in, so these
-- take the session_id of the tab, which may be another session's

-- What the programs in a tab's panes say they are doing, through the
-- Program Status Protocol, as a short label. The most urgent status
-- of any pane wins, and idle or no status gives nil
local urgency = { done = 1, working = 2, error = 3, blocked = 4 }
local blocked_labels = {
  permission = "needs permission",
  question   = "needs answer",
  auth       = "needs login",
}

local function tab_status(blocks, session_id)
  local top
  for _, block in ipairs(blocks) do
    local s = rex.block.call(terminal, "program_status", {
      block_id = block.block_id, session_id = session_id,
    })
    for _, r in ipairs(s and s.records or {}) do
      if urgency[r.state] ~= nil and (top == nil or urgency[r.state] > urgency[top.state]) then
        top = r
      end
    end
  end

  if top == nil then return nil end
  if top.state == "blocked" then return blocked_labels[top.kind] or "blocked" end
  if top.state == "working" and top.progress ~= nil then
    return "working " .. top.progress .. "%"
  end
  return top.state
end

local function terminal_title(block_id, session_id)
  local t = rex.block.call(terminal, "title", { block_id = block_id, session_id = session_id })
  return t and t.title
end

-- A tab's title, the name it was given or else its focused pane's
-- title, as the app shows it, and the program running in that pane
local function tab_title(tab, session_id)
  local program, title = nil, tab.name
  local block_id = tab.focused_block_id
  if block_id ~= nil then
    local p = rex.block.call(terminal, "process", {
      block_id = block_id, session_id = session_id,
    })
    if p ~= nil and p.foreground ~= nil then
      local f = p.foreground
      -- The script an interpreter runs, or else the path the program
      -- was started by, as Claude's binary is named after its version.
      -- That path is missing once an update relinks it to a newer
      -- binary, so the name it was started with comes next
      local path = f.script or f.invoked_path or f.argv0 or f.path
      program = (path and path:match("[^/]+$")) or f.name
    end
    if title == nil then
      title = terminal_title(block_id, session_id)
    end
  end
  return title or tab.label, program
end

-- Agents and the screen

-- The script that starts an agent in its window, with mise's shims
-- on PATH, and keeps the window open a few seconds after it exits
local start_agent = (os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config") ..
  "/rex/scripts/start-agent.sh"

-- The directory of the program in the pane, or else of the nearest
-- process that started it, as the directory of one run as another
-- user, such as with sudo, can't be read, but its shell's can
local function pane_directory(block_id)
  local p = rex.block.call(terminal, "process", { block_id = block_id })
  if p == nil then return end
  if p.foreground ~= nil and p.foreground.cwd ~= nil then
    return p.foreground.cwd
  end
  for _, a in ipairs(p.ancestors or {}) do
    if a.cwd ~= nil then return a.cwd end
  end
end

-- Open a new tab running an agent in the focused pane's directory
local function open_agent(ctx, agent)
  local cwd
  if ctx.block_id ~= nil then cwd = pane_directory(ctx.block_id) end

  local win, err = rex.session.new_window{
    layout = rex.layout.block{
      flavor  = "com.superlogical.terminal.shell",
      options = { command = { start_agent, agent }, cwd = cwd },
    },
  }
  if err ~= nil then error(err, 0) end

  -- The app ignores a window it hasn't heard of yet, and no event
  -- says when it has, so give it a moment first
  pause()
  show(ctx.session_id, win.window_id)
end

rex.action{
  name  = "claude",
  title = "Open Claude",
  run   = function(ctx, args) open_agent(ctx, "claude") end,
}

rex.action{
  name  = "codex",
  title = "Open Codex",
  run   = function(ctx, args) open_agent(ctx, "codex") end,
}

-- Rex's clear leaves a screen of blank lines behind, and a
-- second clear removes them, but only after a short pause
rex.action{
  name  = "clear",
  title = "Clear Screen and Scrollback",
  run   = function(ctx, args)
    rex.block.call(terminal, "clear", { block_id = ctx.block_id })
    pause()
    rex.block.call(terminal, "clear", { block_id = ctx.block_id })
  end,
}

-- Tabs. Rex's own client.tab.* actions count the tabs of every
-- session in turn, so ctrl+tab on a session's last tab jumps to the
-- next session. These look the tabs up in the session the key was
-- pressed in and ask the app to show the one they pick

rex.action{
  name  = "session_tab",
  title = "Go to Tab in This Session",
  args  = { index = "integer" },
  run   = function(ctx, args)
    local tab = session_tabs(ctx)[args.index]
    if tab ~= nil then show(ctx.session_id, tab.window_id) end
  end,
}

-- Step to the next (step = 1) or previous (step = -1)
-- tab, going around from the last tab to the first
rex.action{
  name  = "session_tab_step",
  title = "Go to Next or Previous Tab in This Session",
  args  = { step = "integer" },
  run   = function(ctx, args)
    local tabs = session_tabs(ctx)
    local i = current_tab(tabs, ctx.block_id)
    if i == nil then return end
    show(ctx.session_id, tabs[(i - 1 + args.step) % #tabs + 1].window_id)
  end,
}

-- Go back to the tab focus was in before this one, in this session.
-- The server records each tab the app shows, and a second press
-- comes back, as going back makes the tab left behind the newest
-- one in that history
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
    if back.reversed then show(ctx.session_id, back.window_id) end
  end,
}

-- Pick a tab of this session in the command palette. Each item shows
-- the tab's number and the program in its focused pane, with a dot on
-- the current tab and +N for its other panes, its title below, and
-- its status on the right
rex.action{
  name  = "choose_tab",
  title = "Choose Tab in This Session…",
  run   = function(ctx, args)
    local tabs, session = session_tabs(ctx)
    local current = current_tab(tabs, ctx.block_id)

    local items = {}
    for i, tab in ipairs(tabs) do
      local title, program = tab_title(tab, ctx.session_id)
      local blocks = {}
      for _, layer in ipairs(tab.layers or {}) do
        for _, block in ipairs(layer.blocks or {}) do
          blocks[#blocks + 1] = block
        end
      end
      items[i] = {
        id       = tab.window_id,
        title    = i .. ": " .. (program or "?") .. (i == current and "•" or "") ..
          (#blocks > 1 and " +" .. (#blocks - 1) or ""),
        subtitle = title,
        detail   = tab_status(blocks, ctx.session_id),
      }
    end

    -- The id is the tab's window, not its position,
    -- as tabs can close or move while the list is open
    local id = pick{
      title       = session,
      placeholder = "Filter tabs…",
      items       = items,
    }
    if id ~= nil then show(ctx.session_id, id) end
  end,
}

-- Sessions

-- Go back to the session focus was in before
-- this one, landing on the tab it was in there
rex.action{
  name  = "last_session",
  title = "Go to Last Session",
  run   = function(ctx, args)
    local back, err = rex.call("focus_history.reverse", {
      not_session_id = ctx.session_id,
    })
    if err ~= nil then error(err, 0) end
    if back.reversed then show(back.session_id, back.window_id) end
  end,
}

-- Create a session with this name in the directory
-- zoxide ranks highest for it, and give its id
local function create_session(name)
  -- The server's PATH, from launchd, leaves out Homebrew
  local z, err = rex.exec({ "/opt/homebrew/bin/zoxide", "query", "--", name })
  if err ~= nil then error(err, 0) end
  if not z.ok then
    local detail = z.stderr:gsub("%s+$", "")
    error("zoxide query failed for " .. name .. (detail ~= "" and ": " .. detail or ""), 0)
  end

  local new
  new, err = rex.call("session.create", {
    label = name,
    initial_windows = { {
      layout = rex.layout.block{
        flavor  = "com.superlogical.terminal.shell",
        options = { cwd = z.stdout:gsub("\n$", "") },
      },
    } },
  })
  if err ~= nil then error(err, 0) end

  -- The app ignores a session it hasn't heard of yet, as
  -- with a new window in open_agent, so give it a moment
  pause()
  return new.session_id
end

-- session.view records a visit even when called just to build a preview.
-- Target lookups can find the same active tab and its panes without visiting it.
local function session_preview(session)
  local scope = { session = session.session_id }
  local result = rex.call("target.resolve", {
    scope = scope, kinds = { "block" }, queries = { "" },
  })
  local focused = result and result.results[1].target
  if not focused or not focused.window_id then return session.label end

  local list = rex.call("target.complete", {
    scope = scope, kinds = { "window", "block" }, prefix = "",
  })
  local blocks = {}
  local label
  for _, item in ipairs(list and list.completions or {}) do
    local target = item.target
    -- A target can appear under both its label and its ID.
    if item.form == "id" and target.window_id == focused.window_id then
      if target.kind == "window" then
        label = target.label
      elseif target.kind == "block" then
        blocks[#blocks + 1] = target
      end
    end
  end

  -- Target lookups expose the display label, including Rex's generated one.
  local title = label
  if not label or label == "Window " .. focused.window_id:sub(-8) then
    title = terminal_title(focused.block_id, session.session_id) or label
  end
  return title or session.label, tab_status(blocks, session.session_id)
end

local function list_sessions()
  local list, err = rex.call("session.list")
  if err then error(err, 0) end
  return list.sessions or {}
end

local function pick_session(current)
  local items = {}
  for i, s in ipairs(list_sessions()) do
    local title, status = session_preview(s)
    items[i] = {
      id       = s.session_id,
      title    = i .. ": " .. s.label .. (s.session_id == current and "•" or ""),
      subtitle = title,
      detail   = status,
    }
  end
  return pick{
    title       = "Session",
    placeholder = "Filter or create…",
    items       = items,
    allow_other = true,
    confirm     = "Switch or create",
  }
end

-- Pick a session, or type a name: a session with that name is shown,
-- or else one is created in the directory zoxide ranks highest for
-- it. The rat fish function gives the name, and skips the picker.
-- Sessions are listed like the tabs in choose_tab, by their current tab
rex.action{
  name  = "rat",
  title = "Go to Session or Create One with zoxide…",
  args  = { name = "string?" },
  run   = function(ctx, args)
    local name = args.name
    local id
    if name == nil then
      local choice = pick_session(ctx.session_id)
      if choice == nil then return end
      if type(choice) == "table" then
        name = choice.text
      else
        id = choice
      end
    end

    -- A typed name that is a session's label goes to the first such
    -- session, looked up now, as sessions can change while the
    -- picker is open
    if name ~= nil then
      if name == "" then return end
      for _, s in ipairs(list_sessions()) do
        if s.label == name then
          id = s.session_id
          break
        end
      end
    end

    if id ~= nil and id == ctx.session_id then
      -- The fish function may be run in a session the app isn't showing
      if args.name then show(id) end
      return
    end

    -- Record the two ends of a confirmed switch for last_session.
    -- There is no session to leave when the app has none open, as
    -- after closing the last one, and rat is then how to create one
    if ctx.session_id then session_view(ctx.session_id) end
    if id == nil then id = create_session(name) end
    -- Run by rex do, as the rat fish function does, the action
    -- can view only the session it was called from until it
    -- attaches to another
    local _, err = rex.call("session.attach", { session_id = id })
    if err ~= nil then error(err, 0) end
    session_view(id)
    show(id)
  end,
}

-- Keys

rex.bind("cmd+f1", "claude")
rex.bind("cmd+f2", "codex")
rex.bind("cmd+l", "clear")
rex.bind("cmd+j", "choose_tab")
rex.bind("cmd+shift+j", "last_tab")
rex.bind("cmd+o", "rat")
rex.bind("cmd+shift+o", "last_session")

-- Keys after ctrl+b, as they were in tmux
rex.bind("ctrl+b>c", "client.tab.new")
rex.bind("ctrl+b>f1", "claude")
rex.bind("ctrl+b>f2", "codex")
rex.bind("ctrl+b>shift+\\", "pane.split.right") -- prefix+|
rex.bind("ctrl+b>-", "pane.split.down")
rex.bind("ctrl+b>z", "pane.zoom")
rex.bind("ctrl+b>[", "pane.copy_mode.enter")
rex.bind("ctrl+b>,", "client.tab.rename")
rex.bind("ctrl+b>shift+4", "session.rename") -- prefix+$
for i = 1, 9 do
  rex.bind("ctrl+b>" .. i, "session_tab", { index = i })
end
rex.bind("ctrl+b>n", "session_tab_step", { step = 1 })
rex.bind("ctrl+b>p", "session_tab_step", { step = -1 })
rex.bind("ctrl+b>b", "last_tab")
rex.bind("ctrl+b>shift+w", "choose_tab")
rex.bind("ctrl+b>s", "last_session")
rex.bind("ctrl+b>shift+s", "rat")

-- Move between panes with shift and an arrow, without
-- the prefix, as tmux did. Programs no longer get these keys
rex.bind("shift+left", "pane.focus.left")
rex.bind("shift+right", "pane.focus.right")
rex.bind("shift+up", "pane.focus.up")
rex.bind("shift+down", "pane.focus.down")

-- The app's sidebar of what agents and other programs are doing
rex.bind("ctrl+b>shift+a", "client.sidebar.activity.toggle")
