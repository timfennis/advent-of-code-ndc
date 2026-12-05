#!/usr/bin/env bash
# Run every puzzle with the installed `ndc` and report how long each one takes.
#
# Usage: ./run_all.sh [--timeout SECONDS] [YEAR|FILE ...]
#
#   --timeout N   Kill a puzzle after N seconds and report it as TIMEOUT (default 10)
#   YEAR|FILE     Only run these years (e.g. 2024) or files (e.g. 2026/5.ndc)
#
# Each puzzle runs once under the timeout. Puzzles that finish in under a second
# are then benchmarked with hyperfine for an accurate mean. Input is read from
# input/<year>/<day>.txt, where <day> is the leading number of the file name,
# so 2024/1-fixed.ndc uses input/2024/1.txt. Without an input file, stdin is
# /dev/null.

set -uo pipefail

cd "$(dirname "$0")"

timeout_secs=10
targets=()
while (($#)); do
    case $1 in
        --timeout) timeout_secs=${2:?--timeout needs a value}; shift 2 ;;
        --timeout=*) timeout_secs=${1#*=}; shift ;;
        -h|--help) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 0 ;;
        *) targets+=("$1"); shift ;;
    esac
done
((${#targets[@]})) || targets=(20[0-9][0-9])

for tool in ndc hyperfine jq timeout; do
    command -v "$tool" >/dev/null || { echo "missing required tool: $tool" >&2; exit 1; }
done

if [[ -t 1 ]]; then
    red=$'\e[31m' yellow=$'\e[33m' green=$'\e[32m' dim=$'\e[2m' reset=$'\e[0m'
else
    red='' yellow='' green='' dim='' reset=''
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mapfile -t files < <(
    for t in "${targets[@]}"; do
        if [[ -d $t ]]; then find "$t" -maxdepth 1 -name '*.ndc'; else echo "$t"; fi
    done | sed 's|^\./||' | sort -V
)

fmt_secs() { # seconds (float) -> human readable
    awk -v s="$1" 'BEGIN {
        if (s < 0.001) printf "%.1f µs", s * 1e6
        else if (s < 1) printf "%.1f ms", s * 1e3
        else printf "%.2f s", s
    }'
}

ok=0 slow=0 timed_out=0 failed=0

for file in "${files[@]}"; do
    if [[ ! -f $file ]]; then
        printf '%-24s %s\n' "$file" "${red}not found${reset}"
        failed=$((failed + 1))
        continue
    fi

    year=$(basename "$(dirname "$file")")
    name=$(basename "$file" .ndc)
    day=${name%%[!0-9]*}
    input=/dev/null
    note=''
    if [[ -n $day && -f input/$year/$day.txt ]]; then
        input=input/$year/$day.txt
    else
        note=" ${dim}(no input)${reset}"
    fi

    start=$EPOCHREALTIME
    timeout --kill-after=1 "$timeout_secs" ndc run "$file" <"$input" >/dev/null 2>"$tmp/err"
    status=$?
    elapsed=$(awk -v a="$start" -v b="$EPOCHREALTIME" 'BEGIN { print b - a }')

    if ((status == 124 || status == 137)); then
        printf '%-24s %s%s\n' "$file" "${yellow}TIMEOUT (>${timeout_secs}s)${reset}" "$note"
        timed_out=$((timed_out + 1))
    elif ((status != 0)); then
        err=$(sed 's/\x1b\[[0-9;]*m//g' "$tmp/err" | grep -m1 . | cut -c1-80)
        printf '%-24s %s%s\n' "$file" "${red}FAILED (exit $status)${reset} ${dim}${err}${reset}" "$note"
        failed=$((failed + 1))
    elif awk -v e="$elapsed" 'BEGIN { exit !(e < 1) }'; then
        if hyperfine -N --warmup 2 --style none --input "$input" \
            --export-json "$tmp/bench.json" "ndc run $file" >/dev/null 2>&1; then
            read -r mean stddev < <(jq -r '.results[0] | "\(.mean) \(.stddev // 0)"' "$tmp/bench.json")
            printf '%-24s %s%s\n' "$file" "${green}$(fmt_secs "$mean") ± $(fmt_secs "$stddev")${reset}" "$note"
        else
            printf '%-24s %s%s\n' "$file" "${green}$(fmt_secs "$elapsed")${reset} ${dim}(hyperfine failed, single run)${reset}" "$note"
        fi
        ok=$((ok + 1))
    else
        printf '%-24s %s%s\n' "$file" "$(fmt_secs "$elapsed") ${dim}(single run)${reset}" "$note"
        slow=$((slow + 1))
    fi
done

echo
echo "${green}${ok} fast${reset}, ${slow} slow, ${yellow}${timed_out} timed out${reset}, ${red}${failed} failed${reset}"
