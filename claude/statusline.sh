#!/usr/bin/env bash
# Claude Code statusline — compact 1-line style (macOS/WSL port of statusline.ps1)
# model + effort | folder | git branch/status | context bar (color-coded) | cost | duration | rate limits
# Requires jq (installed via Brewfile on both macOS and WSL). Keep visually in
# sync with claude/statusline.cjs and claude/statusline.ps1.

input="$(cat)"
command -v jq >/dev/null 2>&1 || exit 0
[[ -n "$input" ]] || exit 0

vars="$(jq -r '
  "model=" + ((.model.display_name // "") | @sh),
  "effort=" + ((.effort.level // "") | @sh),
  "cwd=" + ((.workspace.current_dir // "") | @sh),
  "pct=" + ((.context_window.used_percentage // 0 | floor | tostring) | @sh),
  "tok=" + ((.context_window.total_input_tokens // 0 | floor | tostring) | @sh),
  "size=" + ((.context_window.context_window_size // 0 | floor | tostring) | @sh),
  "cost=" + ((.cost.total_cost_usd // 0 | tostring) | @sh),
  "ms=" + ((.cost.total_duration_ms // 0 | floor | tostring) | @sh),
  "p5=" + (((.rate_limits.five_hour.used_percentage // null) | if . == null then "" else (round | tostring) end) | @sh),
  "p7=" + (((.rate_limits.seven_day.used_percentage // null) | if . == null then "" else (round | tostring) end) | @sh),
  "r5=" + ((.rate_limits.five_hour.resets_at // 0 | floor | tostring) | @sh),
  "r7=" + ((.rate_limits.seven_day.resets_at // 0 | floor | tostring) | @sh)
' <<< "$input" 2>/dev/null)" || exit 0
[[ -n "$vars" ]] || exit 0
eval "$vars"

E=$'\e'
R="${E}[0m"
SEP=" ${E}[38;5;238m│${R} "

line="${E}[1;38;5;141m󰫢 ${model}${R}"
[[ -n "$effort" ]] && line+=" ${E}[38;5;221m ${effort}${R}"

dir="${cwd##*/}"
line+="${SEP}${E}[38;5;75m ${dir}${R}"

branch=""
staged=0 modified=0 untracked=0
if [[ -n "$cwd" && "$cwd" != /mnt/[a-zA-Z] && "$cwd" != /mnt/[a-zA-Z]/* ]]; then
  {
    if IFS= read -r header && [[ "$header" == "## "* ]]; then
      b="${header#\#\# }"
      case "$b" in
        "HEAD (no branch)"*|"HEAD") branch="" ;;
        "No commits yet on "*) b="${b#No commits yet on }"; b="${b%%...*}"; branch="${b%% *}" ;;
        "Initial commit on "*) b="${b#Initial commit on }"; b="${b%%...*}"; branch="${b%% *}" ;;
        *) b="${b%%...*}"; branch="${b%% *}" ;;
      esac
      if [[ -n "$branch" ]]; then
        while IFS= read -r l; do
          [[ ${#l} -lt 2 ]] && continue
          if [[ "${l:0:1}" == "?" ]]; then untracked=$((untracked+1)); continue; fi
          [[ "${l:0:1}" != " " ]] && staged=$((staged+1))
          [[ "${l:1:1}" != " " ]] && modified=$((modified+1))
        done
      fi
    fi
  } < <(git --no-optional-locks -C "$cwd" status --porcelain=v1 -b 2>/dev/null)
fi
if [[ -n "$branch" ]]; then
  g="${E}[38;5;114m ${branch}${R}"
  (( staged ))    && g+=" ${E}[38;5;114m●${staged}${R}"
  (( modified ))  && g+=" ${E}[38;5;221m~${modified}${R}"
  (( untracked )) && g+=" ${E}[38;5;245m?${untracked}${R}"
  line+="${SEP}${g}"
fi

if   (( pct >= 85 )); then barColor='38;5;203'
elif (( pct >= 60 )); then barColor='38;5;221'
else                       barColor='38;5;114'; fi
width=10
filled=$(( pct * width / 100 )); (( filled > width )) && filled=$width
bar=""
for ((i = 0; i < filled; i++)); do bar+='━'; done
bar+="${E}[38;5;238m"
for ((i = filled; i < width; i++)); do bar+='─'; done

window=0
if (( pct > 0 && pct < 100 && tok > 0 )); then
  lo=$(( tok * 200 / (2 * pct + 1) )); hi=$(( tok * 200 / (2 * pct - 1) ))
  if (( size >= lo && size <= hi )); then window=$size
  else
    first=$(( (lo + 99999) / 100000 )); last=$(( hi / 100000 ))
    (( first == last )) && window=$(( first * 100000 ))
  fi
fi
tokens="$(( (tok + 500) / 1000 ))k"
(( window )) && tokens+="/$(( window / 1000 ))k"
line+="${SEP}${E}[${barColor}m󰧑 ${bar}${R} ${E}[1m${pct}%${R} ${E}[38;5;245m(${tokens})${R}"

printf -v cost_fmt '%.2f' "$cost"
line+="${SEP}${E}[38;5;221m\$${cost_fmt}${R}"

total_min=$(( ms / 60000 )); h=$(( total_min / 60 )); m=$(( total_min % 60 ))
if (( h > 0 )); then dur="${h}h ${m}m"; else dur="${m}m"; fi
line+="${SEP}${E}[38;5;245m󰔛 ${dur}${R}"

# AiBar reads this file. Idle sessions keep redrawing old percentages, so within one
# reset window only a higher value wins.
limits="$HOME/.cache/ai-bar/claude-limits"
if [[ -d "${limits%/*}" && -n "$p5$p7" ]]; then
  o5=- s5=- o7=- s7=-
  [[ -r "$limits" ]] && read -r o5 s5 o7 s7 < "$limits"
  newer() { # newer <percent> <reset> <old percent> <old reset>
    [[ -n "$1" ]] && (( $2 > 0 )) && { [[ "$4" == - ]] || (( $2 > $4 + 60 || ($2 >= $4 - 60 && $1 > $3) )); }
  }
  changed=0
  newer "$p5" "$r5" "$o5" "$s5" && o5=$p5 s5=$r5 changed=1
  newer "$p7" "$r7" "$o7" "$s7" && o7=$p7 s7=$r7 changed=1
  (( changed )) && printf '%s %s %s %s\n' "$o5" "$s5" "$o7" "$s7" > "$limits.$$" && mv -f "$limits.$$" "$limits"
fi

rl_color() {
  if   (( $1 >= 80 )); then rlc='38;5;203'
  elif (( $1 >= 50 )); then rlc='38;5;221'
  else                      rlc='38;5;114'; fi
}
rl=()
if [[ -n "$p5" ]]; then rl_color "$p5"; rl+=("${E}[38;5;245m5h${R}${E}[${rlc}m${p5}%${R}"); fi
if [[ -n "$p7" ]]; then rl_color "$p7"; rl+=("${E}[38;5;245m7d${R}${E}[${rlc}m${p7}%${R}"); fi
if (( ${#rl[@]} )); then
  dot="${E}[38;5;238m·${R}"
  joined="${rl[0]}"
  for ((i = 1; i < ${#rl[@]}; i++)); do joined+="${dot}${rl[i]}"; done
  line+="${SEP}${E}[38;5;245m󰊚${R} ${joined}"
fi

printf '%s\n' "$line"
