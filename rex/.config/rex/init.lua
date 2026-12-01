-- The block type of Rex's terminal panes, whose methods
-- give a pane's process, title and program status
local terminal = "com.superlogical.terminal"

-- Ask the app to show a tab of the session. The server makes a
-- window active when told to, but the app keeps its own selected
-- tab, so it has to be asked as well
local function show_tab(ctx, tab)
  rex.client.queue("session.select", {
    session_id = ctx.session_id,
    window_id  = tab.window_id,
  })
end

-- The script that starts an agent in its window, with mise's shims
-- on PATH, and keeps the window open a few seconds after it exits
local start_agent = (os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config") ..
  "/rex/scripts/start-agent.sh"

-- Open a new tab running an agent in the focused pane's directory
local function open_agent(ctx, agent)
  local cwd
  if ctx.block_id ~= nil then
    local p = rex.block.call(terminal, "process", { block_id = ctx.block_id })
    if p ~= nil and p.foreground ~= nil then
      cwd = p.foreground.cwd
    end
  end

  local win, err = rex.session.new_window{
    layout = rex.layout.block{
      flavor  = "com.superlogical.terminal.shell",
      options = { command = { start_agent, agent }, cwd = cwd },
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
    rex.block.call(terminal, "clear", {})
    rex.exec({ "sleep", "0.2" })
    rex.block.call(terminal, "clear", {})
  end,
}

-- Keys that move between the tabs of one session. Rex's own
-- client.tab.* actions count the tabs of every session in turn, so
-- ctrl+tab on a session's last tab jumps to the next session. These
-- look the tabs up in the session the key was pressed in and ask the
-- app to show the one they pick

-- The session's tabs, in order, and the session's name
local function session_tabs(ctx)
  local view, err = rex.session.view{ session_id = ctx.session_id }
  if err ~= nil then error(err, 0) end
  return view.windows or {}, view.label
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
    show_tab(ctx, tabs[(i - 1 + args.step) % #tabs + 1])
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
    if back.reversed then show_tab(ctx, back) end
  end,
}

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
    if back.reversed then
      rex.client.queue("session.select", {
        session_id = back.session_id,
        window_id  = back.window_id,
      })
    end
  end,
}

-- What the programs in a tab's panes say they are doing, through the
-- Program Status Protocol, as a short label. The most urgent status
-- of any pane wins, and idle or no status gives nil. Its session is
-- needed for a tab of another session, as blocks are looked up in the
-- session the action runs in
local urgency = { working = 1, done = 2, error = 3, blocked = 4 }
local blocked_labels = {
  permission = "needs permission",
  question   = "needs answer",
  auth       = "needs login",
}

local function tab_status(tab, session_id)
  local top
  for _, layer in ipairs(tab.layers or {}) do
    for _, block in ipairs(layer.blocks or {}) do
      local s = rex.block.call(terminal, "program_status", {
        block_id = block.block_id, session_id = session_id,
      })
      for _, r in ipairs(s and s.records or {}) do
        if urgency[r.state] ~= nil and (top == nil or urgency[r.state] > urgency[top.state]) then
          top = r
        end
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

-- A tab's title, the name it was given or else its focused pane's
-- title, as the app shows it, and the program running in that pane.
-- Its session is needed as in tab_status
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
      -- was started by, as Claude's binary is named after its version
      local path = f.script or f.invoked_path or f.path
      program = (path and path:match("[^/]+$")) or f.name
    end
    if title == nil then
      local t = rex.block.call(terminal, "title", {
        block_id = block_id, session_id = session_id,
      })
      if t ~= nil then title = t.title end
    end
  end
  return title or tab.label, program
end

-- Pick a tab of this session from a list in the command palette.
-- Each tab is shown by its number and the program running in its
-- focused pane over its title, as rat shows a session by its number
-- and name over its tab's title, with its status at the end
rex.action{
  name  = "choose_tab",
  title = "Choose Tab in This Session…",
  run   = function(ctx, args)
    local tabs, session = session_tabs(ctx)
    local current = current_tab(tabs, ctx.block_id)

    local items = {}
    for i, tab in ipairs(tabs) do
      local title, program = tab_title(tab, ctx.session_id)
      -- The tab's number and program, with a dot on the current tab and
      -- the count of its other panes, which the title doesn't show
      local panes = 0
      for _, layer in ipairs(tab.layers or {}) do
        panes = panes + #(layer.blocks or {})
      end
      items[i] = {
        id       = tab.window_id,
        title    = i .. ": " .. (program or "?") .. (i == current and "•" or "") ..
          (panes > 1 and " +" .. (panes - 1) or ""),
        subtitle = title,
        detail   = tab_status(tab, ctx.session_id),
      }
    end

    -- The id is the tab's window, not its position,
    -- as tabs can close or move while the list is open
    local id = rex.ui.pick{
      title       = session,
      placeholder = "Filter tabs",
      items       = items,
    }
    if id ~= nil then show_tab(ctx, { window_id = id }) end
  end,
}

-- Pick a session from a list, or type a name to go to the session
-- with that name or create one in the directory zoxide ranks highest
-- for it, as the rat fish function does, for tabs running a program
-- instead of a shell. Each session is shown by its number and name,
-- with a dot on this session, over the title of its current tab, as
-- choose_tab shows it, and the status of that tab at the end
rex.action{
  name  = "rat",
  title = "Go to Session or Create One with zoxide…",
  run   = function(ctx, args)
    local list, err = rex.call("session.list")
    if err ~= nil then error(err, 0) end

    local items = {}
    for i, s in ipairs(list.sessions or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      local tab
      for _, w in ipairs(view and view.windows or {}) do
        if w.window_id == view.active_window_id then tab = w end
      end
      items[i] = {
        id       = s.session_id,
        title    = i .. ": " .. s.label .. (s.session_id == ctx.session_id and "•" or ""),
        subtitle = tab and tab_title(tab, s.session_id) or s.label,
        detail   = tab and tab_status(tab, s.session_id),
      }
    end

    local id = rex.ui.pick{
      title       = "Session",
      placeholder = "Filter or create...",
      items       = items,
      allow_other = true,
      confirm     = "Switch or create",
    }
    if id == nil then return end

    -- A typed name that is a session's label goes to that session
    local name
    if type(id) == "table" then
      name, id = id.text, nil
      if name == "" then return end
      for _, s in ipairs(list.sessions or {}) do
        if s.label == name then id = s.session_id end
      end
    end

    if id == nil then
      -- The server's PATH, from launchd, leaves out Homebrew
      local z, err = rex.exec({ "/opt/homebrew/bin/zoxide", "query", name })
      if err ~= nil then error(err, 0) end
      if not z.ok then error("zoxide found no directory for " .. name, 0) end

      local new, err = rex.call("session.create", {
        label = name,
        initial_windows = { {
          layout = rex.layout.block{
            flavor  = "com.superlogical.terminal.shell",
            options = { cwd = z.stdout:gsub("\n$", "") },
          },
        } },
      })
      if err ~= nil then error(err, 0) end
      id = new.session_id

      -- The app ignores a session it hasn't heard of yet, as
      -- with a new window in open_agent, so give it a moment
      rex.exec({ "sleep", "0.2" })
    end

    rex.client.queue("session.select", { session_id = id })
  end,
}

for i = 1, 9 do
  rex.bind("ctrl+b>" .. i, "session_tab", { index = i })
end
rex.bind("ctrl+b>shift+w", "choose_tab")
rex.bind("cmd+j", "choose_tab")
rex.bind("ctrl+b>w", "last_tab")
rex.bind("ctrl+b>b", "last_tab")
rex.bind("cmd+shift+j", "last_tab")
rex.bind("ctrl+b>n", "session_tab_step", { step = 1 })
rex.bind("ctrl+b>p", "session_tab_step", { step = -1 })

-- The app's session picker and its sidebar of
-- what agents and other programs are doing
rex.bind("ctrl+b>shift+s", "session.switch")
rex.bind("ctrl+b>s", "last_session")
rex.bind("cmd+shift+k", "last_session")
rex.bind("ctrl+b>shift+a", "client.sidebar.activity.toggle")
rex.bind("cmd+o", "rat")

rex.bind("ctrl+b>f1", "claude")
rex.bind("ctrl+b>f2", "codex")
rex.bind("cmd+f1", "claude")
rex.bind("cmd+f2", "codex")
rex.bind("cmd+l", "clear")
