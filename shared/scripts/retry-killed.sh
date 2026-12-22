#!/usr/bin/env bash
# Runs a command and retries it only when it exits with 137 (SIGKILL), at most
# 3 attempts in total. Every other exit code is passed through at once.
# --restore puts FILE back after a kill, in case it was left half-written.
#
# Usage: retry-killed.sh [--restore FILE] -- COMMAND [ARG...]
set -u

max_attempts=3
delay=${RETRY_KILLED_DELAY:-2}
file=
backup=

usage() {
    echo "Usage: $0 [--restore FILE] -- COMMAND [ARG...]" >&2
    exit 2
}

log() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        echo "::warning::$1" >&2
    else
        echo "warning: $1" >&2
    fi
}

if [ "${1:-}" = --restore ]; then
    [ $# -ge 2 ] || usage
    file=$2
    shift 2
fi
[ "${1:-}" = -- ] && [ $# -ge 2 ] || usage
shift

if [ -n "$file" ]; then
    backup=$(mktemp "${TMPDIR:-/tmp}/retry-killed.XXXXXX") || exit 1
    trap 'rm -f "$backup"' EXIT
    cp -p "$file" "$backup" || exit 1
fi

attempt=1
while :; do
    status=0
    "$@" || status=$?
    [ "$status" -eq 137 ] || exit "$status"

    if [ -n "$file" ]; then
        cp -p "$backup" "$file" || exit 1
    fi
    if [ "$attempt" -ge "$max_attempts" ]; then
        log "killed (exit 137) on attempt $attempt of $max_attempts, giving up: $*"
        exit "$status"
    fi
    log "killed (exit 137) on attempt $attempt of $max_attempts, retrying in ${delay}s: $*"
    sleep "$delay"
    attempt=$((attempt + 1))
done
