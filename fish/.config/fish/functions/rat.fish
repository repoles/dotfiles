function rat --description "Switch to a rex session or create one using zoxide"
    if test (count $argv) -ne 1; or test -z "$argv[1]"
        echo 'Usage: rat SESSION' >&2
        return 2
    end
    rex do rat "name=$argv[1]"
end
