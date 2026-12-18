#!/usr/bin/env bash
# Claude Code usage-monitor status line.
# Reads the session JSON Claude Code pipes on stdin and prints one line:
#   model │ dir (branch) │ ctx bar │ 5h / 7d plan limits │ $cost · duration · +/- lines
# Every field is optional; missing data is simply skipped.

input=$(cat)

# Pull everything in one jq pass, split on \x1f (empty string when absent).
# Not tabs: read collapses consecutive whitespace delimiters, shifting fields.
IFS=$'\x1f' read -r model cwd ctx_pct ctx_used ctx_size cost dur_ms added removed \
  fh_pct fh_reset sd_pct sd_reset tok_in tok_out transcript < <(
  jq -r '[
    (.model.display_name // .model.id // ""),
    (.workspace.current_dir // .cwd // ""),
    (.context_window.used_percentage // ""),
    ((.context_window.current_usage // {}) as $u
      | if ($u|length) > 0
        then (($u.input_tokens // 0) + ($u.cache_creation_input_tokens // 0) + ($u.cache_read_input_tokens // 0))
        else "" end),
    (.context_window.context_window_size // ""),
    (.cost.total_cost_usd // ""),
    (.cost.total_duration_ms // ""),
    (.cost.total_lines_added // ""),
    (.cost.total_lines_removed // ""),
    (.rate_limits.five_hour.used_percentage // ""),
    (.rate_limits.five_hour.resets_at // ""),
    (.rate_limits.seven_day.used_percentage // ""),
    (.rate_limits.seven_day.resets_at // ""),
    (.context_window.total_input_tokens // ""),
    (.context_window.total_output_tokens // ""),
    (.transcript_path // "")
  ] | map(tostring) | join("\u001f")' <<<"$input" 2>/dev/null
)

RST=$'\e[0m'; DIM=$'\e[2m'; BOLD=$'\e[1m'
# Palette: coolors.co d9ed92 b5e48c 99d98c 76c893 52b69a 34a0a4 168aad 1a759f 1e6091 184e77
# (variable names kept from the old ANSI colors; values are now palette swatches)
CYAN=$'\e[38;2;52;160;164m'; MAG=$'\e[38;2;217;237;146m'; GRN=$'\e[38;2;153;217;140m'
YEL=$'\e[38;2;181;228;140m'; RED=$'\e[38;2;22;138;173m'
SEP=" ${DIM}│${RST} "

# Palette gradient: 0% deep blue (184e77) -> 100% lime (d9ed92), interpolated between stops
PAL=(0x184e77 0x1e6091 0x1a759f 0x168aad 0x34a0a4 0x52b69a 0x76c893 0x99d98c 0xb5e48c 0xd9ed92)
grad() {
  local p=${1%.*} i f a b
  (( p < 0 )) && p=0; (( p > 100 )) && p=100
  i=$(( p * 9 / 100 )); f=$(( p * 9 % 100 ))
  (( i == 9 )) && { i=8; f=100; }
  a=${PAL[i]} b=${PAL[i+1]}
  printf '\e[38;2;%d;%d;%dm' \
    $(( (a>>16) + ((b>>16) - (a>>16)) * f / 100 )) \
    $(( (a>>8&255) + ((b>>8&255) - (a>>8&255)) * f / 100 )) \
    $(( (a&255) + ((b&255) - (a&255)) * f / 100 ))
}

# Percentage label colored to match the bar's tip
pct_color() { grad "$1"; }

# 10-cell gradient bar: each cell takes the gradient color at its position, and
# the leading cell fills in eighths so the edge moves smoothly.
bar() {
  local p=${1%.*} w=10 units u i out=""
  local -a part=('' '▏' '▎' '▍' '▌' '▋' '▊' '▉')
  (( p < 0 )) && p=0; (( p > 100 )) && p=100
  units=$(( (p * w * 8 + 50) / 100 ))
  for (( i = 0; i < w; i++ )); do
    u=$(( units - i * 8 )); (( u > 8 )) && u=8
    if   (( u == 8 )); then out+="$(grad $(( i * 100 / (w - 1) )))█"
    elif (( u > 0 ));  then out+="$(grad $(( i * 100 / (w - 1) )))${part[u]}"
    else                    out+=$'\e[38;2;70;70;70m░'; fi
  done
  printf '%s%s' "$out" "$RST"
}

# Human-friendly token count: 12345 -> 12.3k
fmt_tok() {
  local n=$1
  if   (( n >= 1000000 )); then awk -v n="$n" 'BEGIN{s=sprintf("%.1f", n/1e6); sub(/\.0$/, "", s); printf "%sM", s}'
  elif (( n >= 1000 ));    then awk -v n="$n" 'BEGIN{s=sprintf("%.1f", n/1e3); sub(/\.0$/, "", s); printf "%sk", s}'
  else printf '%d' "$n"; fi
}

# Seconds -> "2h13m" / "4d3h" / "45m"
fmt_dur() {
  local s=$1 d h m
  (( s < 0 )) && s=0
  d=$(( s / 86400 )); h=$(( s % 86400 / 3600 )); m=$(( s % 3600 / 60 ))
  if   (( d > 0 )); then printf '%dd%dh' "$d" "$h"
  elif (( h > 0 )); then printf '%dh%02dm' "$h" "$m"
  else printf '%dm' "$m"; fi
}

# resets_at may be epoch seconds/ms or an ISO-8601 string -> epoch seconds
reset_epoch() {
  local r=$1 epoch
  [[ -z $r ]] && return 1
  if [[ $r =~ ^[0-9]+(\.[0-9]+)?$ ]]; then epoch=${r%.*}
  else epoch=$(date -d "$r" +%s 2>/dev/null) || return 1; fi
  (( epoch > 100000000000 )) && epoch=$(( epoch / 1000 ))  # ms -> s
  printf '%d' "$epoch"
}

until_reset() {
  local epoch
  epoch=$(reset_epoch "$1") || return
  fmt_dur $(( epoch - $(date +%s) ))
}

# True when a resets_at timestamp is in the past
reset_passed() {
  local epoch
  epoch=$(reset_epoch "$1") || return 1
  (( epoch <= $(date +%s) ))
}

# One pass over the transcript for session token totals and the session title.
# Tokens are summed here so cache reads can be split out; falls back to the
# totals Claude Code reports (which can't be split). Transcripts repeat a message
# once per content block, so dedupe by message id.
#   in     = fresh input + cache writes
#   cached = cache reads (re-sent context, billed at ~0.1x input)
# Title: /rename title, else Claude Code's latest auto title, else first prompt.
tok_cached="" title=""
if [[ -r $transcript ]]; then
  IFS=$'\x1f' read -r t_in t_cached t_out title < <(
    jq -nr 'reduce inputs as $e ({u: {}, custom: "", ai: "", first: "", n: 0};
              if $e.type == "assistant" and $e.message.usage then .u[$e.message.id // "\(.n)"] = $e.message.usage | .n += 1
              elif $e.type == "custom-title" then .custom = ($e.customTitle // .custom)
              elif $e.type == "ai-title" then .ai = ($e.aiTitle // .ai)
              elif .first == "" and $e.type == "user" and ($e.isMeta | not)
                   and ($e.message.content | type) == "string"
                   and ($e.message.content | startswith("<") | not)
                then .first = $e.message.content
              else . end)
            | [.u[]] as $u
            | [ (if $u == [] then "" else ($u | map((.input_tokens // 0) + (.cache_creation_input_tokens // 0)) | add) end),
                ($u | map(.cache_read_input_tokens // 0) | add // ""),
                ($u | map(.output_tokens // 0) | add // ""),
                ([.custom, .ai, .first] | map(select(. != "")) | (.[0] // "")
                  | gsub("[\\s\u001f]+"; " ") | ltrimstr(" ")
                  | if length > 40 then .[:39] + "…" else . end) ]
            | map(tostring) | join("\u001f")' "$transcript" 2>/dev/null
  )
  [[ -n $t_in ]] && { tok_in=$t_in; tok_cached=$t_cached; tok_out=$t_out; }
fi

parts=()

# Model
[[ -n $model ]] && parts+=("${BOLD}${MAG}${model}${RST}")

# Directory + git branch
if [[ -n $cwd ]]; then
  loc="${CYAN}${cwd##*/}${RST}"
  branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
  [[ -n $branch ]] && loc+=" ${DIM}(${branch})${RST}"
  parts+=("$loc")
fi

# Session title
[[ -n $title ]] && parts+=("${BOLD}${title}${RST}")

# Context window (no usage reported yet at session start -> 0%)
if [[ -z $ctx_pct && -n $ctx_size && $ctx_size != 0 ]]; then
  ctx_pct=$(( ${ctx_used:-0} * 100 / ctx_size ))
fi
if [[ -n $ctx_pct ]]; then
  p=${ctx_pct%.*}
  seg="ctx $(bar "$p") $(pct_color "$p")${p}%${RST}"
  [[ -n $ctx_used && -n $ctx_size ]] && seg+=" ${DIM}$(fmt_tok "$ctx_used")/$(fmt_tok "$ctx_size")${RST}"
  parts+=("$seg")
fi

# Plan rate limits (Pro/Max subscriptions)
# rate_limits only arrives after the session's first API response, so persist the
# last-seen values per config dir (accounts differ) and fall back to them at startup.
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/claude-usage-monitor"
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
cache_file="$cache_dir/rate_limits_$(printf '%s' "${cfg%/}" | md5sum | cut -c1-12)"
if [[ -n $fh_pct || -n $sd_pct ]]; then
  mkdir -p "$cache_dir" 2>/dev/null &&
    printf '%s\x1f%s\x1f%s\x1f%s\n' "$fh_pct" "$fh_reset" "$sd_pct" "$sd_reset" \
      >"$cache_file.$$" 2>/dev/null && mv -f "$cache_file.$$" "$cache_file" 2>/dev/null
elif [[ -r $cache_file ]]; then
  IFS=$'\x1f' read -r fh_pct fh_reset sd_pct sd_reset <"$cache_file"
  # A window whose reset time has passed is back to 0%; its next reset is unknown.
  reset_passed "$fh_reset" && { fh_pct=${fh_pct:+0}; fh_reset=""; }
  reset_passed "$sd_reset" && { sd_pct=${sd_pct:+0}; sd_reset=""; }
fi
limit_seg() {
  local label=$1 pct=$2 reset=$3 show_bar=$4 p left
  [[ -z $pct ]] && return
  p=$(printf '%.0f' "$pct")
  left=$(until_reset "$reset")
  printf '%s ' "$label"
  [[ -n $show_bar ]] && printf '%s ' "$(bar "$p")"
  printf '%s%s%%%s' "$(pct_color "$p")" "$p" "$RST"
  [[ -n $left ]] && printf ' %s↻%s%s' "$DIM" "$left" "$RST"
}
lim=()
s=$(limit_seg 5h "$fh_pct" "$fh_reset" bar); [[ -n $s ]] && lim+=("$s")
s=$(limit_seg 7d "$sd_pct" "$sd_reset"); [[ -n $s ]] && lim+=("$s")
if (( ${#lim[@]} )); then
  joined="${lim[0]}"; [[ -n ${lim[1]} ]] && joined+="  ${lim[1]}"
  parts+=("$joined")
fi

if [[ -n $tok_in || -n $tok_out ]]; then
  seg="${DIM}in${RST} ${CYAN}$(fmt_tok "${tok_in:-0}")${RST}"
  [[ -n $tok_cached ]] && seg+=" ${DIM}cached $(fmt_tok "$tok_cached")${RST}"
  seg+=" ${DIM}out${RST} ${MAG}$(fmt_tok "${tok_out:-0}")${RST}"
  parts+=("$seg")
fi

# Session cost / time / lines
sess=()
[[ -n $cost ]] && sess+=("${YEL}\$$(printf '%.2f' "$cost")${RST}")
[[ -n $dur_ms ]] && sess+=("${DIM}$(fmt_dur $(( ${dur_ms%.*} / 1000 )))${RST}")
if [[ -n $added || -n $removed ]]; then
  sess+=("${GRN}+${added:-0}${RST}${DIM}/${RST}${RED}-${removed:-0}${RST}")
fi
if (( ${#sess[@]} )); then
  joined="${sess[0]}"
  for x in "${sess[@]:1}"; do joined+=" ${DIM}·${RST} $x"; done
  parts+=("$joined")
fi

out=""
for i in "${!parts[@]}"; do
  (( i > 0 )) && out+="$SEP"
  out+="${parts[$i]}"
done
printf '%s\n' "$out"
