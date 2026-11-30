# Clears every Program Status Protocol (OSC 7501) record in this terminal
# before each command runs. A done, error or idle record outlives the prompt
# that follows it, so without this the tab would go on showing the last
# program's result while the next command runs.
#
# Nothing running is lost: by the time fish runs a new command, Rex has
# already dropped the working and blocked records of the programs that ran
# before. Only a background job that reports status from this terminal
# would lose its record.
#
# Rex has no event or setting for doing this itself yet. Remove this file
# once it clears finished records on its own when a new command starts.
if status is-interactive; and set -q REX_BLOCK
    function __rex_status_clear --on-event fish_preexec
        printf '\e]7501;state=clear\e\\'
    end
end
