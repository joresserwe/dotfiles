_tether_proxy_sync() {
  local state_file="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/tether-proxy"
  local host socks_port http_port endpoint='' old="${_TETHER_PROXY_ACTIVE:-}"
  local key expected
  if [[ -r "$state_file" ]] && read -r host socks_port http_port < "$state_file" &&
      [[ -n "$host" && "$socks_port" == <1-65535> && "$http_port" == <1-65535> ]]; then
    endpoint="socks5h://$host:$socks_port http://$host:$http_port"
  fi

  # Older Codex snapshots exported the proxy URLs without an ownership marker.
  if [[ "$old" == 1 || ( -z "$old" && -n "${CODEX_THREAD_ID:-}" && "${ALL_PROXY:-}" == socks5h://172.20.10.1:9876 &&
      "${HTTPS_PROXY:-}" == http://172.20.10.1:9877 ) ]]; then
    old="$ALL_PROXY $HTTPS_PROXY"
  fi
  [[ "$endpoint" != "$old" ]] || return 0

  typeset -gA _tether_proxy_saved
  for key in HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy; do
    if [[ -n "$old" ]]; then
      expected=${old#* }
      [[ "$key" == (ALL_PROXY|all_proxy) ]] && expected=${old%% *}
      [[ "${(P)key:-}" == "$expected" ]] || continue
    elif (( ${+parameters[$key]} )); then
      _tether_proxy_saved[$key]=${(P)key}
    fi
    if [[ -n "$endpoint" ]]; then
      expected=${endpoint#* }
      [[ "$key" == (ALL_PROXY|all_proxy) ]] && expected=${endpoint%% *}
      export "$key=$expected"
    elif (( ${+_tether_proxy_saved[$key]} )); then
      export "$key=${_tether_proxy_saved[$key]}"
    else
      unset "$key"
    fi
  done
  if [[ -n "$endpoint" ]]; then
    export _TETHER_PROXY_ACTIVE="$endpoint"
  else
    unset _TETHER_PROXY_ACTIVE _tether_proxy_saved
  fi
}

_tether_proxy_sync
