retry() {
    local tries="${RELEASE_TRIES:-4}" pause="${RELEASE_RETRY_DELAY:-5}" n=1
    until "$@"; do
        [ "$n" -ge "$tries" ] && return 1
        echo "  … ${1##*/} ${2:-} did not go through (attempt $n of $tries); again in ${pause}s" >&2
        sleep "$pause"
        n=$((n + 1))
        pause=$((pause * 2))
    done
}
