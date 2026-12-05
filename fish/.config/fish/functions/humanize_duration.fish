function humanize_duration --description 'Convert duration in milliseconds to human-readable format'
    # Use argument if provided, otherwise fall back to CMD_DURATION
    set -l duration $CMD_DURATION
    test -n "$argv[1]"; and set duration $argv[1]

    if test $duration -lt 1000
        echo $duration'ms'
        return
    end

    set -l units d h m s
    set -l values \
        (math --scale=0 "$duration/86400000") \
        (math --scale=0 "$duration/3600000 % 24") \
        (math --scale=0 "$duration/60000 % 60") \
        (math --scale=0 "$duration/1000 % 60")

    # Only the largest unit and the one after it: past an hour the seconds
    # are noise. The second is dropped when zero, so 1h 0m 30s reads 1h.
    for i in 1 2 3
        test $values[$i] -gt 0; or continue
        set -l next (math $i + 1)
        set -l result $values[$i]$units[$i]
        test $values[$next] -gt 0; and set -a result $values[$next]$units[$next]
        echo $result
        return
    end
    echo $values[4]s
end
