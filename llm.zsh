: ${LLM_SRC:=$HOME/LLM}
: ${LLM_HOME:=$LLM_SRC/run}
: ${LLM_MODELS:=$LLM_SRC/models}
: ${LLM_PORT:=8080}
: ${LLM_HOST:=127.0.0.1}
: ${LLM_WIRED_MB:=19456}
: ${LLM_MODELS_MAX:=2}
: ${LLM_MARGIN_MB:=2048}
: ${LLM_DEFAULT:=qwen4}
: ${LLM_CORS:=localhost,http://host.docker.internal:$LLM_PORT}

typeset -gA LLM_SETS=(
  core  "qwen4 tiel qwen27-x inkling lfm"
  small "mimo qwen9-x bolt nanbeige lfm"
  x     "qwen4-x tiel-x qwen27-x inkling-x qwen9-x"
  all   "qwen4 qwen4-x inkling inkling-x tiel tiel-x qwen27 qwen27-x bonsai minicpm mimo qwen9-x bolt nanbeige lfm"
)
typeset -ga LLM_SET_ORDER=(core small x all)

typeset -gA LLM_DESC=(
  qwen4     "flagship · agent/reasoning/vision · MoE A3B"
  qwen4-x   "flagship UNCENSORED (SC117 abliterated)"
  inkling   "agentic coding/tool use · looped MoE"
  inkling-x "inkling UNCENSORED (AtomicChat)"
  tiel      "coder · MoE A3B · terse Sharp template"
  tiel-x    "coder UNCENSORED / offensive security"
  qwen27    "dense 27B · DFlash2 draft · chat"
  qwen27-x  "dense 27B UNCENSORED (HauhauCS) · DFlash2"
  bonsai    "ternary 27B · agent/tool calling"
  minicpm   "on-device agent · MoE A2.5B · fastest mid-size"
  mimo      "9B agent distill (Xiaomi)"
  qwen9-x   "9B UNCENSORED · chat"
  bolt      "NVIDIA 4B-eff · fast assistant/FC · DFlash"
  nanbeige  "3B looped agent"
  lfm       "1.7B router / JSON / tool calls"
)

typeset -g LLM_AGENT_LABEL=com.local.llm-router
typeset -g LLM_JQ_GPU='def gpu: ((.memory.effective // .memory.max // .memory.min // {}).devices // []) | map(select(.kind == "device") | .model + .context + .compute) | add // 0;'

zmodload -F zsh/stat b:zstat 2>/dev/null
zmodload -F zsh/datetime p:EPOCHSECONDS 2>/dev/null

_llm_palette() {
  color=(bold '' dim '' red '' green '' yellow '' cyan '' reset '')
  [[ -t ${1:-1} && -z $NO_COLOR ]] || return 0
  color=(bold $'\e[1m' dim $'\e[2m' red $'\e[31m' green $'\e[32m' yellow $'\e[33m' cyan $'\e[36m' reset $'\e[0m')
}
_llm_error()   { local -A color; _llm_palette 2; printf '%sllm:%s %s\n' "$color[red]" "$color[reset]" "$*" >&2; }
_llm_warning() { local -A color; _llm_palette 2; printf '%sllm:%s %s\n' "$color[yellow]" "$color[reset]" "$*" >&2; }
_llm_info()    { local -A color; _llm_palette 1; printf '%sllm:%s %s\n' "$color[cyan]" "$color[reset]" "$*"; }

_llm_need() {
  local command
  for command in "$@"; do
    command -v "$command" >/dev/null || { _llm_error "missing '$command' (brew install ${command/llama-server/llama.cpp})"; return 1; }
  done
}

_llm_url()  { print -r -- "http://$LLM_HOST:$LLM_PORT"; }
_llm_key()  { cat "$LLM_HOME/api-key" 2>/dev/null; }
_llm_curl() { curl -sS -H "Authorization: Bearer $(_llm_key)" -H 'Content-Type: application/json' "$@"; }
_llm_post_model() { _llm_curl -X POST "$(_llm_url)/models/$1" -d "$(jq -nc --arg model "$2" '{model: $model}')"; }

_llm_pid() {
  local pid
  pid=$(cat "$LLM_HOME/router.pid" 2>/dev/null)
  if [[ -z $pid ]] || ! kill -0 "$pid" 2>/dev/null; then
    pid=$(lsof -nP -t -iTCP:"$LLM_PORT" -sTCP:LISTEN 2>/dev/null | head -1)
  fi
  [[ -n $pid && $(ps -o comm= -p "$pid" 2>/dev/null) == *llama-server ]] || return 1
  print -r -- "$pid"
}

_llm_port_owner() { lsof -nP -iTCP:"$LLM_PORT" -sTCP:LISTEN -Fc 2>/dev/null | sed -n 's/^c//p' | head -1; }

_llm_sync_ini() {
  local template=$LLM_SRC/models.ini target=$LLM_HOME/models.ini
  [[ -f $template ]] || return 0
  [[ -f $target && ! $template -nt $target ]] && return 0
  mkdir -p "$LLM_HOME" && sed "s|__M__|$LLM_MODELS|g" "$template" > "$target.tmp" && mv -f "$target.tmp" "$target"
}

_llm_models_in_ini() { _llm_sync_ini; grep -oE '^\[[a-z0-9-]+\]' "$LLM_HOME/models.ini" | tr -d '[]'; }

_llm_is_model() {
  [[ -n $1 ]] && _llm_models_in_ini | grep -qx -- "$1" && return 0
  _llm_error "unknown model '$1' — see llm ls"; return 2
}

_llm_ini_table() {
  awk -F' *= *' '
    function flush() {
      if (name != "" && name != "*")
        printf "%s|%s|%s|%d%s\n", name, ctx, (reasoning == "off" ? "off" : (effort != "" ? effort : "on")), (effort != "" ? 1 : 0), paths
    }
    /^\[/ { flush(); name = substr($0, 2, length($0) - 2); ctx = "-"; reasoning = ""; effort = ""; paths = ""; next }
    /^[ \t]*;/ || NF < 2 { next }
    $1 == "ctx-size" { ctx = $2 }
    $1 == "reasoning" { reasoning = $2 }
    $1 == "reasoning-effort" { effort = $2 }
    $1 ~ /^(model|ple|mmproj|spec-draft-model)$/ { paths = paths "|" $2 }
    END { flush() }
  ' "$LLM_HOME/models.ini"
}

_llm_ini_value() { awk -F' *= *' -v key="$1" '$1 == key { print $2; exit }' "$LLM_HOME/models.ini"; }

_llm_current() { cat "$LLM_HOME/current" 2>/dev/null || print -r -- "$LLM_DEFAULT"; }

_llm_gib() { (( ${1:-0} > 0 )) && printf '%.1fG' $(( $1 / 1073741824.0 )) || print -r -- "-"; }

_llm_duration() {
  local seconds=${1:-0}
  if (( seconds < 60 )); then print -r -- "${seconds}s"
  elif (( seconds < 3600 )); then print -r -- "$(( seconds / 60 ))m"
  elif (( seconds < 86400 )); then printf '%dh%02dm\n' $(( seconds / 3600 )) $(( seconds % 3600 / 60 ))
  else printf '%dd%dh\n' $(( seconds / 86400 )) $(( seconds % 86400 / 3600 )); fi
}

_llm_started_epoch() {
  local started
  started=$(ps -o lstart= -p "$1" 2>/dev/null) || return 1
  LC_ALL=C date -j -f '%a %b %e %T %Y' "${(j: :)${=started}}" +%s 2>/dev/null
}

_llm_fetch_state() {
  local json table id state bytes
  if _llm_pid >/dev/null && json=$(_llm_curl -f "$(_llm_url)/models" 2>/dev/null); then
    table=$(print -r -- "$json" | jq -r "$LLM_JQ_GPU"' .data[] | [.id, .status.value + (if .status.failed then "-failed" else "" end), gpu] | @tsv')
    print -r -- "$table" | awk -F'\t' '{ print $1 "\t-\t" $3 }' > "$LLM_HOME/gpu-memory.tsv"
  else
    table=$(cat "$LLM_HOME/gpu-memory.tsv" 2>/dev/null)
  fi
  while IFS=$'\t' read -r id state bytes; do
    [[ -n $id ]] || continue
    model_state[$id]=$state; model_gpu[$id]=$bytes
  done <<< "$table"
}

_llm_idle_seconds() {
  local model=$1 started offset
  started=$(_llm_started_epoch "$2") || return 1
  offset=$(awk -v model="$model" '
    function seconds(stamp,  parts) { split(stamp, parts, "."); return parts[1] * 60 + parts[2] + parts[3] / 1000 }
    index($0, "spawning server instance with name=" model " on port ") { port = $NF; spawned = seconds($1); last = 0; next }
    port != "" && $1 == "[" port "]" && /release:|model loaded|exiting sleeping/ { last = seconds($2) }
    END { if (port == "") exit 1; printf "%d\n", spawned + last }
  ' "$LLM_HOME/logs/router.log" 2>/dev/null) || return 1
  print -r -- $(( EPOCHSECONDS - started - offset ))
}

_llm_wait_unloaded() {
  local tries=$1 ids remaining i
  shift
  (( $# )) || return 0
  ids=$(print -rl -- "$@" | jq -R . | jq -sc .)
  for i in {1..$tries}; do
    remaining=$(_llm_curl "$(_llm_url)/models" | jq -r --argjson ids "$ids" '[.data[] | select((.id | IN($ids[])) and .status.value != "unloaded")] | length')
    [[ $remaining == 0 ]] && break
    sleep 0.25
  done
}

_llm_disk_usage() {
  local groups repo revision file sha dest file_path model
  local -a size
  while IFS='|' read -r groups repo revision file sha dest || [[ -n $groups ]]; do
    [[ $groups == \#* || -z $groups ]] && continue
    file_path="$LLM_MODELS/$dest/${file:t}"
    size=(0); [[ -f $file_path ]] && zstat -A size +size -- "$file_path"
    for model in ${(s:,:)groups}; do
      (( model_disk[$model] += size[1] ))
      [[ -f $file_path.sha256ok ]] || model_missing[$model]=1
    done
  done < "$LLM_SRC/manifest.txt"
}

_llm_start() {
  _llm_need llama-server curl jq || return 1
  local pid log=$LLM_HOME/logs/router.log wired owner i
  local -a size
  if pid=$(_llm_pid); then _llm_info "router already running on $(_llm_url) (pid $pid)"; return 0; fi
  owner=$(_llm_port_owner)
  [[ -n $owner ]] && { _llm_error "port $LLM_PORT is taken by '$owner' — stop it or set LLM_PORT"; return 1; }
  [[ -s $LLM_HOME/api-key ]] || { _llm_error "no API key in $LLM_HOME/api-key — run install.sh"; return 1; }
  _llm_sync_ini
  [[ -f $LLM_HOME/models.ini ]] || { _llm_error "no $LLM_HOME/models.ini — run install.sh"; return 1; }
  wired=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null)
  if [[ -z $wired || $wired -lt 18000 ]]; then
    _llm_warning "GPU limit is the macOS default (~16 GB); qwen4/tiel need more: llm gpu --persist (sudo)"
  fi
  mkdir -p "$LLM_HOME/logs"
  if [[ -f $log ]] && zstat -A size +size -- "$log" && (( size[1] > 5 * 1024 * 1024 )); then
    mv -f "$log" "$log.1" && _llm_info "router.log was $(( size[1] / 1048576 )) MB — moved to router.log.1"
  fi
  ( cd "$LLM_HOME" && nohup llama-server \
      --models-preset "$LLM_HOME/models.ini" \
      --models-max "$LLM_MODELS_MAX" \
      --models-memory-margin "$LLM_MARGIN_MB" \
      --host "$LLM_HOST" --port "$LLM_PORT" \
      --api-key-file "$LLM_HOME/api-key" \
      --cors-origins "$LLM_CORS" \
      --no-ui-mcp-proxy \
      >> "$log" 2>&1 & print $! > "$LLM_HOME/router.pid" )
  pid=$(cat "$LLM_HOME/router.pid")
  for i in {1..40}; do
    curl -sf -o /dev/null "$(_llm_url)/health" && { _llm_info "router up on $(_llm_url) (pid $pid)"; return 0; }
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.25
  done
  _llm_error "router did not come up — last lines of $log:"
  tail -n 5 "$log" >&2
  return 1
}

_llm_ensure_router() { _llm_pid >/dev/null || _llm_start; }

_llm_stop() {
  local pid i
  pid=$(_llm_pid) || { _llm_info "router not running"; rm -f "$LLM_HOME/router.pid"; return 0; }
  kill "$pid"
  for i in {1..60}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  kill -0 "$pid" 2>/dev/null && kill -9 "$pid"
  rm -f "$LLM_HOME/router.pid"
  _llm_info "router stopped"
}

_llm_reload() {
  _llm_sync_ini && _llm_curl "$(_llm_url)/models?reload=1" >/dev/null \
    && _llm_info "presets reloaded from $LLM_SRC/models.ini (loaded models with changed settings are restarted)"
}

_llm_status() {
  local -A color model_state model_gpu
  _llm_palette 1
  local pid started uptime wired sleep_after model state idle detail used=0 count=0
  if ! pid=$(_llm_pid); then _llm_info "router stopped — llm start"; return 1; fi
  started=$(_llm_started_epoch "$pid") && uptime=" · up $(_llm_duration $(( EPOCHSECONDS - started )))"
  if ! curl -sf -o /dev/null "$(_llm_url)/health"; then
    _llm_error "router (pid $pid) runs but does not answer on $(_llm_url) — llm logs"; return 1
  fi
  _llm_info "router on $(_llm_url) · pid $pid$uptime · current: $(_llm_current)"
  _llm_fetch_state
  sleep_after=$(_llm_ini_value sleep-idle-seconds)
  for model in ${(ko)model_state}; do
    state=${model_state[$model]}
    [[ $state == unloaded ]] && continue
    (( count++ == 0 )) && printf '  %s%-10s %-9s %6s  %s%s\n' "$color[dim]" MODEL STATE GPU ACTIVITY "$color[reset]"
    detail=""
    case $state in
      loaded)
        (( used += model_gpu[$model] ))
        if idle=$(_llm_idle_seconds "$model" "$pid"); then
          detail="idle $(_llm_duration $idle)"
          (( sleep_after > 0 )) && detail+=" · sleeps in $(_llm_duration $(( sleep_after > idle ? sleep_after - idle : 0 )))"
        fi
        printf '  %-10s %s%-9s%s %6s  %s\n' "$model" "$color[green]" "$state" "$color[reset]" "$(_llm_gib ${model_gpu[$model]})" "$detail" ;;
      sleeping)
        printf '  %-10s %s%-9s%s %6s  %s\n' "$model" "$color[yellow]" "$state" "$color[reset]" "-" "memory freed, wakes on the next request" ;;
      *)
        printf '  %-10s %s%-9s%s %6s\n' "$model" "$color[cyan]" "$state" "$color[reset]" "$(_llm_gib ${model_gpu[$model]})" ;;
    esac
  done
  (( count )) || print "  no models loaded — llm use <model>"
  wired=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null)
  if [[ -z $wired || $wired == 0 ]]; then wired="macOS default (~16G)"; else wired="$(_llm_gib $(( wired * 1048576 )))"; fi
  printf '  GPU: %s used of %s wired limit · router keeps %s free · up to %d models\n' \
    "$(_llm_gib $used)" "$wired" "$(_llm_gib $(( LLM_MARGIN_MB * 1048576 )))" "$LLM_MODELS_MAX"
}

_llm_logs() {
  local model= lines=100 should_follow=1 log=$LLM_HOME/logs/router.log ports
  local usage="usage: llm logs [model] [-n lines] [--no-follow]"
  while (( $# )); do
    case $1 in
      -n)            [[ $2 == <-> ]] || { _llm_error "$usage"; return 2; }; lines=$2; shift 2 ;;
      --no-follow)   should_follow=0; shift ;;
      -*)            _llm_error "unknown option '$1' — $usage"; return 2 ;;
      *)             model=$1; shift ;;
    esac
  done
  [[ -f $log ]] || { _llm_error "no log yet ($log)"; return 1; }
  if [[ -z $model ]]; then
    if (( should_follow )); then tail -n "$lines" -f "$log"; else tail -n "$lines" "$log"; fi
    return
  fi
  _llm_is_model "$model" || return 2
  local program='
    BEGIN { count = split(seed, seeded, " "); for (i = 1; i <= count; i++) owner[seeded[i]] = model }
    /spawning server instance with name=/ { name = substr($0, index($0, "name=") + 5); sub(/ .*/, "", name); owner[$NF] = name }
    mode == "ports" { next }
    $1 ~ /^\[[0-9]+\]$/ { if (owner[substr($1, 2, length($1) - 2)] == model) { print; fflush() } next }
    match($0, /name=[^ ]+/) && substr($0, RSTART + 5, RLENGTH - 5) == model { print; fflush() }
    END { if (mode == "ports") for (port in owner) if (owner[port] == model) printf "%s ", port }'
  awk -v model="$model" "$program" "$log" | tail -n "$lines"
  (( should_follow )) || return 0
  ports=$(awk -v model="$model" -v mode=ports "$program" "$log")
  tail -n 0 -f "$log" | awk -v model="$model" -v seed="$ports" "$program"
}

_llm_agent_plist() {
  local name
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LLM_AGENT_LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/zsh</string><string>-c</string><string>source "\$LLM_SRC/llm.zsh" &amp;&amp; llm start</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
EOF
  for name in LLM_SRC LLM_HOME LLM_MODELS LLM_PORT LLM_HOST LLM_MODELS_MAX LLM_MARGIN_MB LLM_CORS; do
    printf '    <key>%s</key><string>%s</string>\n' "$name" "${${${(P)name}//&/&amp;}//</&lt;}"
  done
  cat <<EOF
  </dict>
  <key>RunAtLoad</key><true/>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardOutPath</key><string>$LLM_HOME/logs/autostart.log</string>
  <key>StandardErrorPath</key><string>$LLM_HOME/logs/autostart.log</string>
</dict></plist>
EOF
}

_llm_autostart() {
  local plist=$HOME/Library/LaunchAgents/$LLM_AGENT_LABEL.plist
  case ${1:-status} in
    on)
      mkdir -p "${plist:h}" "$LLM_HOME/logs"
      _llm_agent_plist > "$plist" && plutil -lint -s "$plist" || { _llm_error "could not write $plist"; return 1; }
      launchctl bootout "gui/$UID/$LLM_AGENT_LABEL" 2>/dev/null
      launchctl bootstrap "gui/$UID" "$plist" || { _llm_error "launchctl bootstrap failed for $plist"; return 1; }
      _llm_info "autostart on: the router starts at login ($plist)" ;;
    off)
      launchctl bootout "gui/$UID/$LLM_AGENT_LABEL" 2>/dev/null
      rm -f "$plist"
      _llm_info "autostart off (a running router keeps running)" ;;
    status)
      if [[ -f $plist ]]; then _llm_info "autostart on ($plist)"; else _llm_info "autostart off — llm autostart on"; fi ;;
    *) _llm_error "usage: llm autostart [on|off|status]"; return 2 ;;
  esac
}

_llm_ls() {
  local -A color model_state model_gpu model_disk model_missing speed
  _llm_palette 1
  local current=$(_llm_current) name ctx think has_effort paths_string state state_color mark description value width
  _llm_fetch_state
  _llm_disk_usage
  [[ -f $LLM_HOME/speed ]] && while read -r name value; do [[ -n $name ]] && speed[$name]=$value; done < "$LLM_HOME/speed"
  printf '%s  %-10s %-6s %5s %6s %6s %5s  %-8s  %s%s\n' "$color[dim]" MODEL THINK CTX DISK GPU TOK/S STATE DESCRIPTION "$color[reset]"
  _llm_ini_table | while IFS='|' read -r name ctx think has_effort paths_string; do
    state=${model_state[$name]:-}; state_color=""
    [[ $state == (unloaded|-) ]] && state=""
    case $state in loaded) state_color=$color[green] ;; sleeping) state_color=$color[yellow] ;; ?*) state_color=$color[cyan] ;; esac
    (( ${+model_missing[$name]} )) && { state=missing; state_color=$color[red]; }
    [[ $ctx == <-> ]] && ctx="$(( ctx / 1024 ))K"
    [[ $name == $current ]] && mark="▸" || mark=" "
    description=${LLM_DESC[$name]}
    if [[ -t 1 ]]; then
      width=$(( ${COLUMNS:-$(tput cols 2>/dev/null || print 120)} - 66 ))
      (( width > 10 && ${#description} > width )) && description="${description[1,width-1]}…"
    fi
    printf '%s%s%s %s%-10s%s %-6s %5s %6s %6s %5s  %s%-8s%s  %s\n' \
      "$color[bold]" "$mark" "$color[reset]" "$color[bold]" "$name" "$color[reset]" "$think" "$ctx" \
      "$(_llm_gib ${model_disk[$name]})" "$(_llm_gib ${model_gpu[$name]})" "${speed[$name]:--}" \
      "$state_color" "$state" "$color[reset]" "$description"
  done
}

_llm_pick() {
  local model
  [[ -t 0 && -t 1 ]] || { _llm_error "usage: llm use <model> (the picker needs a terminal)"; return 2; }
  if command -v fzf >/dev/null; then
    model=$(_llm_ls | fzf --height 50% --reverse --header-lines 1 --prompt 'model> ' | awk '{ print ($1 == "▸") ? $2 : $1 }')
  else
    _llm_ls
    read -r "model?model: "
  fi
  [[ -n $model ]] && _llm_load "$model"
}

_llm_load() {
  local model=$1
  [[ -n $model ]] || { _llm_error "usage: llm use <model>"; return 2; }
  _llm_is_model "$model" || return 2
  local name ctx think has_effort paths_string file_path
  local -a missing
  _llm_ini_table | while IFS='|' read -r name ctx think has_effort paths_string; do
    [[ $name == $model ]] || continue
    for file_path in ${(s:|:)paths_string}; do [[ -f $file_path ]] || missing+=("$file_path"); done
  done
  (( ${#missing} )) && { _llm_error "$model is missing ${missing[*]:t} — llm pull $model"; return 1; }
  _llm_ensure_router || return 1
  local other response state gpu i started=$SECONDS
  local accepted_filter='.success or (.error.message | test("already running"))'
  local -a others
  for other in $(_llm_curl "$(_llm_url)/models" | jq -r '.data[] | select(.status.value != "unloaded") | .id'); do
    [[ $other != "$model" && $other != lfm ]] && others+=("$other")
  done
  for other in $others; do _llm_post_model unload "$other" >/dev/null; done
  (( ${#others} )) && _llm_info "unloading ${others[*]}"
  _llm_wait_unloaded 120 $others
  [[ -t 1 ]] || _llm_info "loading $model …"
  for i in {1..20}; do
    response=$(_llm_post_model load "$model")
    print -r -- "$response" | jq -e "$accepted_filter" >/dev/null 2>&1 && break
    sleep 0.5
  done
  print -r -- "$response" | jq -e "$accepted_filter" >/dev/null 2>&1 \
    || { _llm_error "load rejected: $(print -r -- "$response" | jq -r '.error.message // .' 2>/dev/null)"; return 1; }
  local -A color; _llm_palette 1
  for i in {1..480}; do
    IFS=$'\t' read -r state gpu < <(_llm_curl "$(_llm_url)/models" | jq -r --arg model "$model" "$LLM_JQ_GPU"' .data[] | select(.id == $model) | [.status.value + (if .status.failed then ":failed" else "" end), gpu] | @tsv')
    case $state in
      loaded|sleeping)
        [[ -t 1 ]] && printf '\r\e[K'
        print -r -- "$model" > "$LLM_HOME/current"
        _llm_info "$model ready · $(_llm_gib $gpu) GPU · $(( SECONDS - started ))s"; return 0 ;;
      *failed*|"")
        [[ -t 1 ]] && printf '\r\e[K'
        _llm_error "$model failed to load — llm logs $model"; return 1 ;;
    esac
    [[ -t 1 ]] && printf '\r%sllm:%s loading %s … %ds' "$color[cyan]" "$color[reset]" "$model" $(( SECONDS - started ))
    sleep 0.5
  done
  [[ -t 1 ]] && printf '\r\e[K'
  _llm_error "timeout waiting for $model"; return 1
}

_llm_unload() {
  local target=${1:-$(_llm_current)} model response exit_code=0
  local -a targets
  _llm_pid >/dev/null || { _llm_error "router is not running"; return 1; }
  if [[ $target == all ]]; then
    targets=($(_llm_curl "$(_llm_url)/models" | jq -r '.data[] | select(.status.value | IN("loaded", "loading", "sleeping")) | .id'))
    (( ${#targets} )) || { _llm_info "nothing loaded"; return 0; }
  else
    _llm_is_model "$target" || return 2
    targets=("$target")
  fi
  for model in $targets; do
    response=$(_llm_post_model unload "$model")
    if print -r -- "$response" | jq -e '.success' >/dev/null 2>&1; then _llm_info "unloaded $model"
    else _llm_error "$model: $(print -r -- "$response" | jq -r '.error.message // .' 2>/dev/null)"; exit_code=1; fi
  done
  _llm_wait_unloaded 40 $targets
  return $exit_code
}

_llm_pull() {
  _llm_need curl shasum || return 1
  local -A color; _llm_palette 1
  local -a wanted
  local argument
  for argument in "$@"; do
    if [[ -n ${LLM_SETS[$argument]} ]]; then wanted+=(${=LLM_SETS[$argument]})
    elif _llm_models_in_ini | grep -qx -- "$argument"; then wanted+=("$argument")
    else _llm_error "unknown model or set '$argument' (sets: ${LLM_SET_ORDER[*]})"; return 2; fi
  done
  (( ${#wanted} )) || { _llm_error "usage: llm pull <model…|${(j:|:)LLM_SET_ORDER}>"; return 2; }
  local groups repo revision file sha dest file_path model is_wanted checksum is_downloaded attempt
  local -a auth_header failed
  local -A seen_files
  [[ -n $HF_TOKEN ]] && auth_header=(-H "Authorization: Bearer $HF_TOKEN")
  while IFS='|' read -r groups repo revision file sha dest || [[ -n $groups ]]; do
    [[ $groups == \#* || -z $groups ]] && continue
    is_wanted=0; for model in $wanted; do [[ ",$groups," == *",$model,"* ]] && is_wanted=1; done
    (( is_wanted )) || continue
    file_path="$LLM_MODELS/$dest/${file:t}"
    [[ -n ${seen_files[$file_path]} ]] && continue
    seen_files[$file_path]=1
    if [[ -f $file_path.sha256ok && $(cat "$file_path.sha256ok") == $sha ]]; then
      printf '  %sok%s      %s\n' "$color[green]" "$color[reset]" "$dest/${file:t}"; continue
    fi
    mkdir -p "${file_path:h}"
    printf '  %sget%s     %s   (%s@%s)\n' "$color[cyan]" "$color[reset]" "$dest/${file:t}" "$repo" "${revision[1,8]}"
    is_downloaded=0
    for attempt in {1..8}; do
      curl -fL --progress-bar --retry 5 --retry-delay 5 --retry-all-errors -C - $auth_header -o "$file_path.part" \
        "https://huggingface.co/$repo/resolve/$revision/$file" && { is_downloaded=1; break; }
      (( attempt < 8 )) && { printf '  %sretry%s   %d/8, resuming in 10 s\n' "$color[yellow]" "$color[reset]" "$attempt"; sleep 10; }
    done
    if (( ! is_downloaded )); then
      _llm_error "download failed: $file — partial kept as $file_path.part (re-run llm pull to resume)"
      failed+=("$dest/${file:t}"); continue
    fi
    print -n "  sha256  "
    checksum=$(shasum -a 256 "$file_path.part" | awk '{print $1}')
    if [[ $checksum != $sha ]]; then
      _llm_error "CHECKSUM MISMATCH or incomplete: $file — kept as $file_path.part, NOT used (re-run llm pull to resume)"
      failed+=("$dest/${file:t}"); continue
    fi
    mv "$file_path.part" "$file_path" && print -r -- "$sha" > "$file_path.sha256ok" && printf '%sverified%s\n' "$color[green]" "$color[reset]"
  done < "$LLM_SRC/manifest.txt"
  _llm_pid >/dev/null && _llm_curl "$(_llm_url)/models?reload=1" >/dev/null
  if (( ${#failed} )); then _llm_error "${#failed} file(s) not verified: ${failed[*]}"; return 1; fi
  return 0
}

_llm_verify() {
  local -A color; _llm_palette 1
  local groups repo revision file sha dest file_path checksum model is_wanted exit_code=0
  for model in "$@"; do _llm_is_model "$model" || return 2; done
  while IFS='|' read -r groups repo revision file sha dest || [[ -n $groups ]]; do
    [[ $groups == \#* || -z $groups ]] && continue
    if (( $# )); then
      is_wanted=0; for model in "$@"; do [[ ",$groups," == *",$model,"* ]] && is_wanted=1; done
      (( is_wanted )) || continue
    fi
    file_path="$LLM_MODELS/$dest/${file:t}"
    [[ -f $file_path ]] || continue
    checksum=$(shasum -a 256 "$file_path" | awk '{print $1}')
    if [[ $checksum == $sha ]]; then printf '  %sok%s   %s\n' "$color[green]" "$color[reset]" "$dest/${file:t}"
    else printf '  %sBAD%s  %s\n' "$color[red]" "$color[reset]" "$dest/${file:t}"; exit_code=1; fi
  done < "$LLM_SRC/manifest.txt"
  return $exit_code
}

_llm_rm() {
  local model= is_dry_run=0 is_confirmed=0 argument
  for argument in "$@"; do
    case $argument in
      -n|--dry-run) is_dry_run=1 ;;
      -y|--yes)     is_confirmed=1 ;;
      -*)           _llm_error "unknown option '$argument' — usage: llm rm <model> [-y] [-n]"; return 2 ;;
      *)            [[ -z $model ]] || { _llm_error "llm rm takes one model"; return 2; }; model=$argument ;;
    esac
  done
  [[ -n $model ]] || { _llm_error "usage: llm rm <model> [-y|--yes] [-n|--dry-run]"; return 2; }
  _llm_is_model "$model" || return 2
  local groups repo revision file sha dest file_path other index other_index needed_by total=0
  local -a entry_groups entry_paths delete keep size
  while IFS='|' read -r groups repo revision file sha dest || [[ -n $groups ]]; do
    [[ $groups == \#* || -z $groups ]] && continue
    entry_groups+=("$groups"); entry_paths+=("$LLM_MODELS/$dest/${file:t}")
  done < "$LLM_SRC/manifest.txt"
  for index in {1..${#entry_groups}}; do
    [[ ",${entry_groups[index]}," == *",$model,"* ]] || continue
    file_path=${entry_paths[index]}
    needed_by=""
    for other in ${(s:,:)entry_groups[index]}; do
      [[ $other == $model ]] && continue
      for other_index in {1..${#entry_groups}}; do
        (( other_index == index )) && continue
        [[ ",${entry_groups[other_index]}," == *",$other,"* && -e ${entry_paths[other_index]} ]] && { needed_by=$other; break 2; }
      done
    done
    if [[ -n $needed_by ]]; then
      [[ -e $file_path ]] && keep+=("${file_path#$LLM_MODELS/}  (used by $needed_by)")
      continue
    fi
    for file_path in "$file_path" "$file_path.sha256ok" "$file_path.part"; do
      [[ -e $file_path ]] || continue
      delete+=("$file_path"); zstat -A size +size -- "$file_path" && (( total += size[1] ))
    done
  done
  (( ${#keep} )) && print -rl -- "keep:" "  "${^keep}
  if (( ! ${#delete} )); then _llm_info "nothing to delete for $model"; return 0; fi
  print -rl -- "delete ($(_llm_gib $total)):" "  "${^${delete#$LLM_MODELS/}}
  (( is_dry_run )) && return 0
  if (( ! is_confirmed )); then
    [[ -t 0 ]] || { _llm_error "not a terminal — confirm with -y"; return 1; }
    read -q "?delete ${#delete} file(s) of $model? [y/N] " || { print; _llm_info "cancelled"; return 1; }
    print
  fi
  _llm_pid >/dev/null && _llm_post_model unload "$model" >/dev/null 2>&1
  rm -f -- $delete || return 1
  for file_path in ${(u)delete:h}; do rmdir -- "$file_path" 2>/dev/null; done
  _llm_info "deleted ${#delete} file(s), freed $(_llm_gib $total) — llm pull $model to restore"
}

_llm_ask() {
  local model=$(_llm_current) system= think= is_quiet=0 prompt input has_effort body state
  local -a statuses
  local usage="usage: llm ask [-m model] [-s system] [--think[=effort]|--no-think] [-q] \"prompt\""
  while (( $# )); do
    case $1 in
      -m|--model)  (( $# >= 2 )) || { _llm_error "$usage"; return 2; }; model=$2; shift 2 ;;
      -s|--system) (( $# >= 2 )) || { _llm_error "$usage"; return 2; }; system=$2; shift 2 ;;
      --think)     think=on; shift ;;
      --think=*)   think=${1#--think=}; shift ;;
      --no-think)  think=off; shift ;;
      -q|--quiet)  is_quiet=1; shift ;;
      --)          shift; break ;;
      -?*)         _llm_error "unknown option '$1' — $usage"; return 2 ;;
      *)           break ;;
    esac
  done
  prompt="$*"
  if [[ -p /dev/stdin || -f /dev/stdin ]]; then input=$(cat); prompt=${prompt:+$prompt$'\n\n'}$input; fi
  [[ -n $prompt ]] || { _llm_error "$usage"; return 2; }
  _llm_is_model "$model" || return 2
  _llm_ensure_router >&2 || return 1
  has_effort=$(_llm_ini_table | awk -F'|' -v model="$model" '$1 == model { print $4 }')
  body=$(jq -nc --arg model "$model" --arg system "$system" --arg prompt "$prompt" --arg think "$think" --argjson has_effort "${has_effort:-0}" '
    {model: $model, stream: true,
     messages: ((if $system != "" then [{role: "system", content: $system}] else [] end) + [{role: "user", content: $prompt}])}
    + if $think == "" then {}
      elif $has_effort == 1 then (if $think == "on" then {} else {reasoning_effort: $think} end)
      elif $think == "off" then {chat_template_kwargs: {enable_thinking: false}}
      else {chat_template_kwargs: {enable_thinking: true}} end')
  if (( ! is_quiet )); then
    state=$(_llm_curl "$(_llm_url)/models" | jq -r --arg model "$model" '.data[] | select(.id == $model) | .status.value')
    [[ $state == (loaded|sleeping) ]] || _llm_info "loading $model …" >&2
  fi
  local -A color; _llm_palette 2
  _llm_curl -N "$(_llm_url)/v1/chat/completions" -d "$body" \
  | jq -nRj --unbuffered --arg dim "$color[dim]" --arg reset "$color[reset]" --argjson quiet "$( (( is_quiet )) && print true || print false)" '
    def events: inputs | (if startswith("data: ") then .[6:] elif startswith("{") then . else empty end)
                | select(. != "[DONE]") | (fromjson? // empty);
    foreach events as $event ({phase: "none", tail: "\n"};
        .reasoning = ($event.choices[0].delta.reasoning_content // "")
      | .content = ($event.choices[0].delta.content // "")
      | .previous = .phase
      | if .reasoning != "" then .phase = "reasoning" elif .content != "" then .phase = "content" else . end
      | if .content != "" then .tail = .content[-1:] else . end;
      if $event.error then "llm: \($event.error.message // $event.error)\n" | halt_error(1)
      else
        (if .reasoning != "" and ($quiet | not) then $dim + .reasoning + $reset | stderr | empty else empty end),
        (if .content != "" then
           (if .previous == "reasoning" and ($quiet | not) then "\n\n" | stderr | empty else empty end), .content
         else empty end),
        (if $event.choices[0].finish_reason then
           (if .phase == "reasoning" and ($quiet | not) then "\n" | stderr | empty else empty end),
           (if .tail != "\n" then "\n" else empty end),
           (if $quiet | not then
              ($event.timings // {}) as $timings
              | "\($dim)\($event.model) · \($timings.predicted_n // 0) tok · \(($timings.predicted_per_second // 0) * 10 | round / 10) tok/s"
                + " · prompt \($timings.prompt_n // 0) tok"
                + (if ($timings.draft_n // 0) > 0 then " · draft \($timings.draft_n_accepted)/\($timings.draft_n)" else "" end)
                + (if $event.choices[0].finish_reason == "length" then " · cut at max tokens" else "" end)
                + "\($reset)\n" | stderr | empty
            else empty end)
         else empty end)
      end)'
  statuses=($pipestatus)
  (( statuses[1] )) && { _llm_error "request failed (curl exit ${statuses[1]})"; return 1; }
  (( statuses[2] )) && return 1
  return 0
}

_llm_bench() {
  local -a models
  local argument
  for argument in "$@"; do
    case $argument in
      --all) models=($(_llm_models_in_ini)) ;;
      -*)    _llm_error "usage: llm bench [model…|--all]"; return 2 ;;
      *)     _llm_is_model "$argument" || return 2; models+=("$argument") ;;
    esac
  done
  (( ${#models} )) || models=("$(_llm_current)")
  local -A color; _llm_palette 1
  local model prompt response timings predicted_n predicted_ms prompt_n prompt_ms draft_n draft_accepted draft exit_code=0
  local clear_line=""
  [[ -t 1 ]] && clear_line=$'\e[K'
  local -F generated generation_ms prompted prompting_ms drafted accepted generation_rate prompt_rate
  printf '%s%-10s %10s %12s %7s %7s%s\n' "$color[dim]" MODEL "GEN tok/s" "PROMPT tok/s" DRAFT TOKENS "$color[reset]"
  for model in $models; do
    [[ -t 1 ]] && printf '%-10s loading …\r' "$model"
    _llm_load "$model" >/dev/null || { exit_code=1; continue; }
    [[ -t 1 ]] && printf '%-10s generating …\r' "$model"
    generated=0 generation_ms=0 prompted=0 prompting_ms=0 drafted=0 accepted=0
    for prompt in "Write a Python function that parses an ISO-8601 duration string into seconds, with tests." \
                  "Explain, in about 300 words, why the sky is blue and why sunsets are red."; do
      response=$(_llm_curl "$(_llm_url)/v1/chat/completions" -d "$(jq -nc --arg model "$model" --arg prompt "$prompt" \
          '{model: $model, max_tokens: 512, messages: [{role: "user", content: $prompt}]}')")
      timings=$(print -r -- "$response" | jq -r '.timings | select(.) | [.predicted_n, .predicted_ms, .prompt_n, .prompt_ms, (.draft_n // 0), (.draft_n_accepted // 0)] | @tsv' 2>/dev/null)
      if [[ -z $timings ]]; then
        _llm_error "$model: $(print -r -- "$response" | jq -r '.error.message // .' 2>/dev/null)"; exit_code=1; continue 2
      fi
      IFS=$'\t' read -r predicted_n predicted_ms prompt_n prompt_ms draft_n draft_accepted <<< "$timings"
      (( generated += predicted_n, generation_ms += predicted_ms, prompted += prompt_n, prompting_ms += prompt_ms ))
      (( drafted += draft_n, accepted += draft_accepted ))
    done
    (( generation_rate = generation_ms > 0 ? generated * 1000 / generation_ms : 0 ))
    (( prompt_rate = prompting_ms > 0 ? prompted * 1000 / prompting_ms : 0 ))
    draft="-"; (( drafted > 0 )) && draft="$(printf '%.0f' $(( accepted * 100 / drafted )))%"
    printf '%s%-10s%s %10.1f %12.0f %7s %7d%s\n' "$color[bold]" "$model" "$color[reset]" $generation_rate $prompt_rate "$draft" $generated "$clear_line"
    { grep -v "^$model " "$LLM_HOME/speed" 2>/dev/null; printf '%s %.0f\n' "$model" $generation_rate; } > "$LLM_HOME/speed.tmp" \
      && mv -f "$LLM_HOME/speed.tmp" "$LLM_HOME/speed"
  done
  return $exit_code
}

_llm_chat() {
  _llm_ensure_router || return 1
  open "$(_llm_url)"
  _llm_key | pbcopy
  _llm_info "API key copied — paste it in the UI settings"
}

_llm_copy_key() {
  [[ -s $LLM_HOME/api-key ]] || { _llm_error "no API key in $LLM_HOME/api-key"; return 1; }
  _llm_key | pbcopy && _llm_info "API key copied to clipboard"
}

_llm_env() {
  export OPENAI_BASE_URL="$(_llm_url)/v1" OPENAI_API_KEY="$(_llm_key)" LLM_API_KEY="$(_llm_key)"
  _llm_info "exported OPENAI_BASE_URL, OPENAI_API_KEY"
}

_llm_gpu() {
  local megabytes=$LLM_WIRED_MB is_persistent=0 argument
  for argument in "$@"; do
    case $argument in
      --persist) is_persistent=1 ;;
      <->)       megabytes=$argument ;;
      *)         _llm_error "usage: llm gpu [MiB] [--persist]"; return 2 ;;
    esac
  done
  if (( is_persistent )); then
    sudo tee /Library/LaunchDaemons/com.local.iogpu-wired.plist >/dev/null <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.local.iogpu-wired</string>
  <key>ProgramArguments</key><array><string>/usr/sbin/sysctl</string><string>iogpu.wired_limit_mb=$megabytes</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
EOF
    sudo launchctl bootstrap system /Library/LaunchDaemons/com.local.iogpu-wired.plist 2>/dev/null
  fi
  sudo sysctl iogpu.wired_limit_mb="$megabytes"
}

_llm_check() {
  local -A color; _llm_palette 1
  case $1 in
    ok)  printf '  %s✓%s %s\n' "$color[green]" "$color[reset]" "$2" ;;
    bad) printf '  %s✗%s %s\n' "$color[red]" "$color[reset]" "$2" ;;
    *)   printf '  %s·%s %s\n' "$color[dim]" "$color[reset]" "$2" ;;
  esac
}

_llm_doctor() {
  local -A color; _llm_palette 1
  local is_ok=1 command pid http_code owner wired mode name ctx think has_effort paths_string file_path count=0
  local -a missing size
  printf '%sdependencies%s\n' "$color[bold]" "$color[reset]"
  for command in llama-server curl jq shasum; do
    if command -v $command >/dev/null; then _llm_check ok "$command"; else _llm_check bad "$command missing"; is_ok=0; fi
  done
  if command -v fzf >/dev/null; then _llm_check ok "fzf (picker)"; else _llm_check note "fzf not installed (optional picker: brew install fzf)"; fi
  if command -v llama-server >/dev/null; then
    _llm_check note "$(llama-server --version 2>&1 | grep -m1 -i version)"
    if llama-server --help 2>/dev/null | grep -q 'draft-dspark'; then _llm_check ok "speculative types dspark/dflash/mtp"
    else _llm_check bad "llama.cpp too old (need ≥ b13000 for Qwen4 + DSpark): brew upgrade llama.cpp"; is_ok=0; fi
  fi

  printf '%ssetup%s\n' "$color[bold]" "$color[reset]"
  if [[ -s $LLM_HOME/api-key ]]; then
    mode=$(stat -f %Lp "$LLM_HOME/api-key")
    if [[ $mode == 600 ]]; then _llm_check ok "API key ($LLM_HOME/api-key, mode 600)"
    else _llm_check bad "API key has mode $mode — chmod 600 $LLM_HOME/api-key"; is_ok=0; fi
  else _llm_check bad "no API key — run install.sh"; is_ok=0; fi
  wired=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null)
  if (( wired >= 18000 )); then _llm_check ok "GPU wired limit $wired MiB"
  else _llm_check bad "GPU wired limit is the macOS default (~16 GB) — llm gpu --persist"; is_ok=0; fi
  if [[ -f /Library/LaunchDaemons/com.local.iogpu-wired.plist ]]; then _llm_check ok "wired limit persisted (com.local.iogpu-wired)"
  else _llm_check bad "wired limit is lost on reboot — llm gpu --persist"; is_ok=0; fi
  if [[ -f $LLM_HOME/models.ini ]]; then
    while IFS='|' read -r name ctx think has_effort paths_string; do
      for file_path in ${(s:|:)paths_string}; do (( count++ )); [[ -f $file_path ]] || missing+=("[$name] $file_path"); done
    done < <(_llm_ini_table)
    if (( ${#missing} )); then _llm_check bad "${#missing} of $count files in models.ini are missing:"; print -rl -- "      "${^missing}; is_ok=0
    else _llm_check ok "all $count files referenced by models.ini exist"; fi
  else _llm_check bad "no $LLM_HOME/models.ini — run install.sh"; is_ok=0; fi
  _llm_check note "models: $LLM_MODELS ($(du -sh "$LLM_MODELS" 2>/dev/null | cut -f1)), free on disk: $(df -h "$LLM_MODELS" 2>/dev/null | awk 'NR == 2 { print $4 }')"

  printf '%sserver%s\n' "$color[bold]" "$color[reset]"
  if pid=$(_llm_pid); then
    http_code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $(_llm_key)" "$(_llm_url)/models")
    if [[ $http_code == 200 ]]; then _llm_check ok "router answers on $(_llm_url) (pid $pid), API key accepted"
    else _llm_check bad "router (pid $pid) answered HTTP $http_code on /models — llm logs"; is_ok=0; fi
  else
    owner=$(_llm_port_owner)
    if [[ -n $owner ]]; then _llm_check bad "port $LLM_PORT is taken by '$owner'"; is_ok=0
    else _llm_check note "router stopped, port $LLM_PORT free — llm start"; fi
  fi
  if [[ -f $HOME/Library/LaunchAgents/$LLM_AGENT_LABEL.plist ]]; then _llm_check note "autostart on"; else _llm_check note "autostart off"; fi
  if [[ -f $LLM_HOME/logs/router.log ]] && zstat -A size +size -- "$LLM_HOME/logs/router.log"; then
    _llm_check note "router.log $(( size[1] / 1048576 )) MB (rotated on start above 5 MB)"
  fi
  (( is_ok ))
}

_llm_help() {
  local -A color; _llm_palette 1
  local bold=$color[bold] dim=$color[dim] reset=$color[reset]
  cat <<EOF
${bold}llm${reset} — local models via llama-server router ($(_llm_url))

${bold}Server${reset}
  llm start | stop | restart       run the router in the background
  llm reload                       apply edits of models.ini without a restart
  llm status                       loaded models, GPU memory, idle time (also: plain ${bold}llm${reset})
  llm logs [model] [-n N] [--no-follow]
                                   follow the router log, or only one model's lines
  llm autostart [on|off|status]    start the router at login (LaunchAgent)

${bold}Models${reset}
  llm ls                           models: thinking, context, disk, GPU, tok/s, state
  llm use [model]                  load a model, unload other big ones (no argument: picker)
  llm unload [model|all]           unload the current (or given) model
  llm pull <model…|set…>           download pinned files and verify SHA-256
                                   sets: core (main), small, x (uncensored), all
  llm verify [model…]              re-hash downloaded files
  llm rm <model> [-n] [-y]         delete a model's files (shared files stay); -n dry run

${bold}Use${reset}
  llm ask [-m model] [-s system] [--think[=effort]|--no-think] [-q] "prompt"
                                   stream an answer; reasoning goes dimmed to stderr, -q hides it
  llm bench [model…|--all]         measure generation and prompt speed
  llm chat                         open the web UI (API key copied)
  llm key | env                    copy the API key / export OPENAI_* in this shell

${bold}Setup${reset}
  llm gpu [MiB] [--persist]        raise the GPU wired-memory limit (sudo, default $LLM_WIRED_MB)
  llm doctor                       check installation, model files and server

${bold}Examples${reset}
  llm use tiel
  git diff | llm ask -m tiel "review this diff"
  llm ask --no-think -q "one-line summary of RFC 9110" > summary.txt
  llm logs qwen4 -n 50
  llm bench lfm bolt

${dim}API: $(_llm_url)/v1, model = name from llm ls, key: llm key. Exit codes: 0 ok, 1 failure, 2 usage.${reset}
EOF
}

llm() {
  local command=$1
  (( $# )) && shift
  case $command in
    "")         if _llm_pid >/dev/null && command -v fzf >/dev/null && [[ -t 0 && -t 1 ]]; then _llm_pick; else _llm_status; fi ;;
    start)      _llm_start ;;
    stop)       _llm_stop ;;
    restart)    _llm_stop && _llm_start ;;
    reload)     _llm_reload ;;
    status|st)  _llm_status ;;
    logs)       _llm_logs "$@" ;;
    autostart)  _llm_autostart "$@" ;;
    ls|list)    _llm_ls ;;
    use|load)   if (( $# )); then _llm_load "$1"; else _llm_pick; fi ;;
    unload)     _llm_unload "$@" ;;
    pull)       _llm_pull "$@" ;;
    verify)     _llm_verify "$@" ;;
    rm)         _llm_rm "$@" ;;
    ask)        _llm_ask "$@" ;;
    bench)      _llm_bench "$@" ;;
    chat|ui)    _llm_chat ;;
    key)        _llm_copy_key ;;
    env)        _llm_env ;;
    gpu)        _llm_gpu "$@" ;;
    doctor)     _llm_doctor ;;
    help|-h|--help) _llm_help ;;
    *)          _llm_error "unknown command '$command' — llm help"; return 2 ;;
  esac
}

_llm_describe_models() {
  local -a models=("$@")
  local name
  for name in $(_llm_models_in_ini 2>/dev/null); do models+=("$name:${LLM_DESC[$name]}"); done
  _describe -t models 'model' models
}

_llm_complete_models() { _llm_describe_models; }
_llm_complete_unload() { _llm_describe_models "all:every loaded model"; }

_llm_complete_pull() {
  local -a sets
  local name
  for name in $LLM_SET_ORDER; do sets+=("$name:${LLM_SETS[$name]}"); done
  _describe -V -t sets 'set' sets
  _llm_complete_models
}

_llm() {
  local curcontext=$curcontext state state_descr line
  typeset -A opt_args
  local -a commands=(
    'start:start the router'
    'stop:stop the router'
    'restart:restart the router'
    'reload:apply models.ini edits'
    'status:loaded models, GPU memory, idle time'
    'logs:follow the router log'
    'autostart:start the router at login'
    'ls:list models'
    'use:load a model (no argument: picker)'
    'unload:unload a model'
    'pull:download and verify models'
    'verify:re-hash downloaded files'
    'rm:delete model files'
    'ask:ask a one-shot question'
    'bench:measure speed'
    'chat:open the web UI'
    'key:copy the API key'
    'env:export OPENAI_* variables'
    'gpu:raise the GPU wired-memory limit'
    'doctor:check the installation'
    'help:show help'
  )
  _arguments -C '1: :->command' '*:: :->argument' && return 0
  case $state in
    command) _describe -t commands 'llm command' commands ;;
    argument)
      curcontext=${curcontext%:*:*}:llm-$words[1]:
      case $words[1] in
        logs)      _arguments '-n[number of lines]:lines: ' '--no-follow[print and exit]' '1:model:_llm_complete_models' ;;
        autostart) _values 'autostart' 'on[start the router at login]' 'off[remove the LaunchAgent]' 'status[show whether it is on]' ;;
        use|load)  _arguments '1:model:_llm_complete_models' ;;
        unload)    _arguments '1:model:_llm_complete_unload' ;;
        pull)      _arguments '*:model or set:_llm_complete_pull' ;;
        verify)    _arguments '*:model:_llm_complete_models' ;;
        rm)        _arguments '(-y --yes)'{-y,--yes}'[do not ask for confirmation]' '(-n --dry-run)'{-n,--dry-run}'[only show what would be deleted]' '1:model:_llm_complete_models' ;;
        ask)
          _arguments \
            '(-m --model)'{-m,--model}'[model]:model:_llm_complete_models' \
            '(-s --system)'{-s,--system}'[system prompt]:system prompt: ' \
            '(--no-think)--think=-[enable thinking, optionally with an effort]::effort:(off low medium high xhigh)' \
            '(--think)--no-think[disable thinking]' \
            '(-q --quiet)'{-q,--quiet}'[print only the answer]' \
            '*:prompt: ' ;;
        bench)     _arguments '--all[benchmark every model]' '*:model:_llm_complete_models' ;;
        gpu)       _arguments '--persist[keep the limit after reboot]' '1:limit in MiB:(19456)' ;;
      esac ;;
  esac
}
(( $+functions[compdef] )) && compdef _llm llm

[[ -s $LLM_HOME/api-key ]] && export LLM_API_KEY="$(<$LLM_HOME/api-key)"