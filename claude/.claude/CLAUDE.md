# Opening new Claude Code sessions

When I ask you to open a new Claude Code session to work on a task, and you are running in
Rex (`REX_BLOCK` is set), open it the way `cmd+f1` does: the `claude` action in
`~/.config/rex/init.lua` opens a new tab running `~/.config/rex/scripts/start-agent.sh claude`
in the focused pane's directory. The action takes no prompt, so run the same script with
`rex run`, passing the task as Claude's prompt:

```sh
rex run -c "$PWD" -- ~/.config/rex/scripts/start-agent.sh claude "<task>"
```

Use the directory the task belongs in for `-c` when it isn't the current one.
