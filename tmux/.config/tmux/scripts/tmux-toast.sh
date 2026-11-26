#!/bin/sh
# tmux-toast.sh - show a transient notification in a tmux floating pane.
# Usage: tmux-toast.sh [-l error|warn|ok|info] [-d seconds] [-w width]
#                     [-s style] [-o window] [-t title] line [line...]
# An explicit -s overrides -l regardless of option order. Without -w the text
# is folded at a default measure and the box is then shrunk to what it holds.
# -o names the window the toast is about, which asks for it to be raised only
# while the user is somewhere else; exit status 3 says it was held back.
# -t sets a title on the top border, which says where the toast comes from
# without spending a row of the box on it. Without -w the box widens to hold
# it, up to the default measure; a title that still does not fit is cut short
# with an ellipsis.
#
# Needs tmux 3.8+ (the new-pane command, sized border included, and its -A).
# The pane is created detached so it never steals focus. It is anchored to the
# bottom right corner, and one raised while another is up stacks above it;
# floating panes do not re-anchor on resize, but a toast is short lived enough
# not to care.

die() { printf 'tmux-toast: %s\n' "$1" >&2; exit 2; }

duration=4; width=; auto=1; level=info; style=; origin=; title=
# The widths a toast takes when none is asked for: the text is folded at the
# first and the box is then shrunk to fit it, but never below the second. 42
# columns is 40 of text once the padding on either side is taken out, which
# holds a sentence that is still read at a glance; the borders stand outside
# that again, so the default asks a 48 column window. Under 20 a toast reads
# as a sliver rather than as a card, and short ones coming out at a common
# width also keep a stack of them from looking ragged.
default_width=42; minimum_width=20
while getopts d:w:s:l:o:t: option; do
  case $option in
    d) duration=$OPTARG ;; s) style=$OPTARG ;; l) level=$OPTARG ;;
    o) origin=$OPTARG ;; t) title=$OPTARG ;;
    w) width=$OPTARG; auto= ;;
    ?) exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] || exit 0

case $duration in
  ''|*[!0-9.]*|*.*.*|.) die "invalid duration '$duration' (use non-negative seconds)" ;;
esac

# 8 is a judgement call: two columns go to padding, and narrower than this
# even a short word is chopped, so the message becomes a column of fragments.
# A leading zero is rejected because $(( )) would read it as octal: 010 would
# fold the text at 6 columns inside a 10 column box, and 08 is an error.
if [ -z "$auto" ]; then
  case $width in
    ''|*[!0-9]*|[0-7]|0?*) die "invalid width '$width' (use 8 columns or more)" ;;
  esac
fi

# A toast is a pane, so it is only read if it is raised in the window the user
# is looking at, which is the one their client is on and not the one it was
# asked for from: the two part company the moment a command finishes in a
# window left behind, which is precisely when a toast is worth raising. The
# client answers across sessions, where the window's own #{window_active} does
# not: a session switched away from keeps its current window, so that flag
# still reads 1 for a window nobody is watching.
#
# Clients come newest activity first, so the one at the head is the terminal
# last used, which is where the user is among several. A control mode client
# drives tmux from a program and paints nothing, so it neither counts as
# watching a window nor is a place to raise a toast.
clients=$(tmux list-clients -F '#{client_activity} #{client_control_mode} #{window_id}') || exit 1
watching=$(printf '%s\n' "$clients" | awk '$2 == 0 { print $1, $3 }' |
  sort -rn | cut -d' ' -f2)

# Asked for only while the user is elsewhere. A pane is the wrong place to
# leave a message nobody asked to keep, so with no client attached it is held
# back rather than raised into a window no one is at: by the time anyone looks
# the timer has long since taken it down.
if [ -n "$origin" ]; then
  origin=$(tmux display-message -p -t "$origin" '#{window_id}') || exit 1
  [ -n "$watching" ] || exit 3
  for window in $watching; do
    [ "$window" = "$origin" ] && exit 3
  done
fi

# Resolved once, so every operation below stays on the one window even if the
# user switches away meanwhile. With nothing attached there is no client to
# follow and the ambient window stands in, which is what a toast raised on a
# detached server can do.
window_id=$(printf '%s\n' "$watching" | head -1)
[ -n "$window_id" ] || window_id=$(tmux display-message -p '#{window_id}') || exit 1

# Reserve two border columns and a two-column margin on each side. Only the
# right margin is laid out, by the offset below; the left one is this cap
# alone, and without it the widest toast rests against the left edge while
# still standing clear of the right. The window is measured here rather than
# inside the format that places the pane: the vertical offset is arithmetic
# over the stack now, and the two offsets are read side by side.
window_width=$(tmux display-message -p -t "$window_id" '#{window_width}') || exit 1
case $window_width in ''|*[!0-9]*) die "cannot read the window width" ;; esac
max_width=$((window_width - 6))
[ "$max_width" -ge 8 ] || die "window is too narrow (need at least 14 columns)"
# An automatic width is folded at the default and shrunk further below, so it
# only has to be brought under the cap here; an asked for one has to meet it.
if [ -n "$auto" ]; then
  width=$default_width
  [ "$width" -le "$max_width" ] || width=$max_width
# Compare digit counts first so oversized input cannot overflow shell integers.
elif [ "${#width}" -gt "${#max_width}" ] || [ "$width" -gt "$max_width" ]; then
  die "invalid width '$width' (use at most $max_width columns in this window)"
fi

# Backgrounds share the error tone's luminance so only hue signals severity:
# a brighter green would make success shout louder than failure.
case $level in
  info)  background='#11151c' ;;
  ok)    background='#0e2518' ;;
  warn)  background='#291f0f' ;;
  error) background='#3a1518' ;;
  *) die "unknown level '$level' (use error, warn, ok or info)" ;;
esac
[ -n "$style" ] || style="bg=$background,fg=colour223"

# Fold so the pane height matches the rendered line count; otherwise tmux
# wraps the text itself and the top scrolls out of view.
# Wrap within width - 2 so a column of padding stands on either side: the
# left one is written out, the right one is the column the text stops before.
# Cap the height to leave room for borders and a row of margin above and
# below, the same way the width leaves a margin on either side: past the
# window height new-pane fails outright and no toast is shown at all.
window_height=$(tmux display-message -p -t "$window_id" '#{window_height}') || exit 1
case $window_height in ''|*[!0-9]*) die "cannot read the window height" ;; esac
max_height=$((window_height - 4))
[ "$max_height" -ge 1 ] || die "window is too short (need at least 5 lines)"
text_width=$((width - 2))

# Use UTF-8 while preparing the text so fold measures display columns. C.UTF-8
# adds nothing but the encoding, so take it when it is there and settle for any
# other UTF-8 locale; with none installed the empty value leaves LC_ALL unset
# rather than naming a locale that does not exist and measuring bytes anyway.
locales=$(locale -a 2>/dev/null)
utf8_locale=$(printf '%s\n' "$locales" | grep -Eix -m1 'C\.utf-?8' ||
              printf '%s\n' "$locales" | grep -Ei -m1 '\.utf-?8$')

# Drop the control characters a message may carry: a carriage return would eat
# the padding and an escape would repaint the pane, and both spend columns that
# fold has already counted. Tab and newline are left to expand and fold. Done
# bytewise, so no multibyte character is cut apart; what survives an escape is
# printable text and nothing more. The blanks a line ends on go with them:
# fold -s keeps the space it broke on, and against a solid background that
# paints nothing, but it is a column the measurement below counts and would
# leave the box standing wider than the text inside it.
# Omit the final newline so the pane does not scroll. The row count trails the
# text rather than leading it: a toast may well end in blank lines, and command
# substitution would strip those unless something comes after them.
rendered=$(export LC_ALL="$utf8_locale"
  printf '%s\n' "$@" | LC_ALL=C tr -d '\001-\010\013-\037\177' |
  expand | fold -s -w "$text_width" |
  awk -v max_height="$max_height" '
    NR <= max_height { line[NR] = $0 }
    END {
      total = (NR > max_height ? max_height : NR)
      for (i = 1; i <= total; i++) {
        padded = " " ((NR > max_height && i == total) ? "…" : line[i])
        sub(/ +$/, "", padded)
        printf("%s%s", (i == 1 ? "" : "\n"), padded)
      }
      printf("\n%d", total)
    }')
newline='
'
height=${rendered##*"$newline"}
text=${rendered%"$newline"*}

# The title is a single line on the border, so the breaks and tabs a message
# may carry become spaces there, and the other control characters go the way
# they go from the text.
title=$(printf '%s' "$title" | LC_ALL=C tr '\t\n' '  ' |
  LC_ALL=C tr -d '\001-\037\177')

# tmux is the authority on how wide it draws a line, and #{w:} answers for a
# user option without expanding its value, so a message carrying a #{...} of
# its own is measured rather than evaluated. Each line is set and read back in
# one command, and the option is named after the pid so two toasts raised at
# once cannot read each other's lines.
probe="@toast-measure-$$"
measure() {
  columns=$(tmux set -w -t "$window_id" "$probe" "$1" \
    \; display-message -p -t "$window_id" "#{w:$probe}") || exit 1
  case $columns in ''|*[!0-9]*) die "cannot measure the text" ;; esac
}

# Shrink the box onto the text unless a width was asked for. The column added
# to the widest line is the one the text stops before on the right; the left
# one is the padding the text already carries.
if [ -n "$auto" ]; then
  natural=0
  while IFS= read -r line; do
    measure "$line"
    [ "$columns" -le "$natural" ] || natural=$columns
  done <<MEASURE
$text
MEASURE
  width=$((natural + 1))
fi

# The title is measured whatever the width, because one that does not fit has
# to be cut short. On the border it starts after the corner and a stretch of
# line two cells long and stops before the far corner, and a space stands on
# either side of it, so it holds four columns fewer than the text. It widens
# the box no further than the measure the text is folded at: a card sprawling
# across the window to hold a long title is worse than the title cut short.
title_width=0
if [ -n "$title" ]; then
  measure "$title"
  title_width=$columns
  if [ -n "$auto" ] && [ "$width" -lt "$((title_width + 4))" ]; then
    width=$((title_width + 4))
    [ "$width" -le "$default_width" ] || width=$default_width
  fi
fi
tmux set -wu -t "$window_id" "$probe" 2>/dev/null

if [ -n "$auto" ]; then
  [ "$width" -ge "$minimum_width" ] || width=$minimum_width
  [ "$width" -le "$max_width" ] || width=$max_width
fi

# #{=} puts its ellipsis after the columns it keeps, so a title cut short
# keeps one fewer than it has room for. One that fits is left alone: cut at
# the same count, it would lose its last column to the ellipsis for nothing.
label='#{pane_title}'
[ "$title_width" -le "$((width - 4))" ] ||
  label="#{=/$((width - 5))/…:pane_title}"

# The kill scheduled below runs in a shell, which needs tmux by path.
tmux_bin=$(command -v tmux) || die "cannot find tmux"

# Serialize the stack update per window, through marking and cleanup. The
# timer is asynchronous, so the lock is released while the toast is still up.
# The channel has no owner, so a script killed between the -L and the -U
# leaves it locked for good and every later toast waits there. The window is
# some tens of milliseconds, too narrow to be worth the machinery of a
# recovery; tmux wait-for -U toast-<window id> is what clears it by hand.
lock="toast-$window_id"
tmux wait-for -L "$lock" || exit 1
trap 'tmux wait-for -U "$lock" 2>/dev/null' 0
trap 'exit 1' HUP INT TERM

# Every toast up now, each with the row its text starts on. #{@toast} would
# answer for a pane that never carried the mark, because a user option falls
# back to the window, session and global scopes; show -p reads the pane and
# nothing else. Only floating panes are asked, so the sweep costs one call in
# the usual case.
live=$(tmux list-panes -t "$window_id" -F '#{pane_id} #{pane_floating_flag} #{pane_top}' |
  awk '$2 == "1" { print $1, $3 }' |
  while read -r pane top; do
    [ "$(tmux show -pv -t "$pane" @toast 2>/dev/null)" = 1 ] &&
      printf '%s %s\n' "$pane" "$top"
  done)

# The new toast goes above the highest one up, and the floor stands in for a
# toast just off the bottom edge so the first one lands by the same rule. The
# row of margin that rule leaves is also what separates two toasts: their
# borders alone, laid one against the other, read as a single thick rule
# rather than as two cards.
anchor=$(printf '%s\n' "$live" |
  awk -v floor="$((window_height + 1))" '
    NF == 2 && (top == "" || $2 < top) { top = $2 }
    END { print (top == "" ? floor : top) }')

# Above the stack there is no room left for this one; of the rows over the
# toast above, four go to this one's two borders and to the row of margin
# under and over it. A message folded down to a row or two is worth less
# than the ones already read: drop the stack and start again from the bottom,
# where the height the text was folded to is certain to fit. What is dropped
# is named here and killed at the end: nothing below is certain to work, and
# a toast on screen is worth more than the one that failed to replace it.
replaced=
if [ "$height" -gt "$((anchor - 5))" ]; then
  replaced=$(printf '%s\n' "$live" | awk 'NF == 2 { print $1 }')
  anchor=$((window_height + 1))
fi

# -x/-y/-X/-Y measure the box border included (since tmux 3.8), so the content
# is two cells wider and taller than asked and starts one cell in. The offsets
# leave a 2 column / 1 line margin, which reads as even given cell proportions.
# -I fills the pane from stdin and runs no command in it, so the toast carries
# no process and no file of its own: nothing is left to clean up after it.
# -A keeps the toast above a zoomed pane. Without it tmux unzooms the window
# to raise the toast, undoing the user's layout for a passing message, and a
# toast already up when the user zooms is hidden and stops reading as
# floating, so the sweep above would miss it and land the next one on it.
# -T expands its value as a format, which would run a #(...) in the title as a
# shell command; doubling every # leaves the title to read as it was given.
pane_id=$(printf '%s' "$text" | tmux new-pane -t "$window_id" -d -A -I -P -F '#{pane_id}' \
  -x "$((width + 2))" -y "$((height + 2))" \
  -X "$((window_width - width - 4))" \
  -Y "$((anchor - height - 4))" \
  -T "$(printf '%s' "$title" | sed 's/#/##/g')" \
  -s "$style" -R "$style") || exit 1
# A toast is a pane of the window it is raised in, so it keeps that window
# alive: when the user closes the last pane of their own there, the window
# stays up showing nothing but the toast until its timer takes it down. This
# hook closes a window as soon as all it holds are toasts. It goes on the
# layout because that is the one event raised for a pane leaving the window
# however it leaves, by its command exiting, by kill-pane or by break-pane, and
# the one whose #{hook_window} names the window it left. A target is not
# expanded as a format, so run-shell -C expands the command first and then runs
# it as a tmux command, with no shell; the doubled # keep the test for that
# expansion, to be made against the window the hook names. A floating pane of
# the user's own is not a toast, and the window stays up for it. The hook is
# global and set at a fixed index, so every toast asks for the same one and
# hooks the user sets under the same name are left alone.
cleanup='run-shell -C "if -F -t #{hook_window}'
cleanup="$cleanup '##{P:##{?##{&&:##{pane_floating_flag},##{@toast}},,x}}'"
cleanup="$cleanup '' 'kill-window -t #{hook_window}'\""

# The border status is set on the pane alone, so the user's own panes keep
# whatever borders they had. It is drawn on the border row itself, so the box
# keeps the height the text was folded to.
if [ -n "$title" ]; then
  tmux set -p -t "$pane_id" @toast 1 \
    \; set-hook -gw 'window-layout-changed[100]' "$cleanup" \
    \; set -p -t "$pane_id" pane-border-status top \
    \; set -p -t "$pane_id" pane-border-format " $label "
else
  tmux set -p -t "$pane_id" @toast 1 \
    \; set-hook -gw 'window-layout-changed[100]' "$cleanup"
fi

# Removed from outside on purpose: a pane whose own command exits fires the
# pane-exited hook, so a toast wired to that hook would retrigger itself.
# A toast replaced before its timer fires leaves this kill with no pane to find,
# and tmux reports that: with -C the error goes to the status line of every
# attached client, and from a shell the exit status drops the current pane into
# view mode. Only stderr is ignored, so the kill has to end in success instead.
# The socket is spelled out because the shell inherits the server's environment
# rather than ours.
tmux run-shell -t "$window_id" -b -d "$duration" \
  "'$tmux_bin' -S '#{socket_path}' kill-pane -t $pane_id || true" || {
  tmux kill-pane -t "$pane_id" 2>/dev/null
  exit 1
}

# The new toast is up and booked to go, so the stack it displaced can be
# dropped.
for pane in $replaced; do tmux kill-pane -t "$pane" 2>/dev/null; done
# A dropped toast may have expired meanwhile; that does not undo this success.
exit 0
