# Inside tmux the toast in tmux_notify.fish takes over, and a report sent
# from there would need wrapping in tmux's passthrough to reach Rex at all.
if status is-interactive; and set -q REX_BLOCK; and not set -q TMUX
    # Sends one Program Status Protocol (OSC 7501) report for the shell's own
    # record. Each report replaces the whole record, so every field it should
    # keep has to be sent again. Rex drops a report whose msg or title is not
    # base64 without saying anything, so those two are always encoded here.
    function __rex_notify_report
        printf '\e]7501;id=shell:%s\e\\' (string join : -- $argv)
    end

    function __rex_notify_long_cmd --on-event fish_postexec
        set -l last_status $status

        # Threshold: 5 minutes = 300,000ms
        test $CMD_DURATION -le 300000; and return

        set -l state done
        set -l symbol '✓'
        if test $last_status -ne 0
            set state error
            set symbol '✗'
        end

        set -l short_cmd (string shorten --max 60 -- $argv[1])
        set -l duration (humanize_duration $CMD_DURATION)
        # The title is read first, so it says which command ended and how;
        # the message adds how long it took.
        set -l title (printf '%s' "$symbol $short_cmd" | base64 | string join '')
        set -l msg (printf '%s' "Duration $duration" | base64 | string join '')

        # Whether to notify, badge the Dock or play a sound, and whether the
        # user has already seen the tab, are all left to Rex, which knows the
        # tab the user is on and keeps a setting for each state. No app is
        # given: Rex names the tab after it until the next command, and by now
        # the program it would name has already exited.
        __rex_notify_report state=$state title=$title msg=$msg
        set -g __rex_notify_reported
    end

    # A finished record outlives the prompt that follows it, so without this
    # the tab would go on saying the command finished while the next one runs.
    # Clearing removes only the shell's record, leaving any that a program in
    # the terminal reported under the root or its own id. Reporting idle
    # instead would leave a record behind for the activity list to show.
    function __rex_notify_clear --on-event fish_preexec
        set -q __rex_notify_reported; or return
        __rex_notify_report state=clear
        set -e __rex_notify_reported
    end
end
