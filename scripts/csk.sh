#!/usr/bin/env bash
# csk: run any caddy-sitekit script from anywhere. `csk <command> [args]` runs scripts/<command>.sh.
# Usage: csk                           # interactive menu (in a terminal; otherwise = csk help)
#        csk help                      # list commands
#        csk add-site blog ghost:2368  # = ./scripts/add-site.sh blog ghost:2368
#        ./scripts/csk.sh install      # put `csk` on PATH + tab-completion (init.sh does this)
# Installs as a symlink: ${CSK_BIN_DIR:-~/.local/bin}/csk → this file. Bash completion goes to
# ~/.local/share/bash-completion/completions/csk (loaded by the bash-completion package).
# Deliberately does not source _lib.sh: that cds into the root, which would break relative
# file arguments (e.g. `csk sync ./pkg.tar.gz`). Each script handles its own paths.
set -euo pipefail

log() { printf '>> %s\n' "$*"; }
die() { printf '!! %s\n' "$*" >&2; exit 1; }

# Resolve symlinks by hand (no readlink -f on older macOS) to find the real scripts/ folder
src="${BASH_SOURCE[0]}"
while [[ -L "$src" ]]; do
  link="$(readlink "$src")"
  if [[ "$link" == /* ]]; then src="$link"; else src="$(dirname "$src")/$link"; fi
done
dir="$(cd "$(dirname "$src")" && pwd)"
root="$(dirname "$dir")"

# commands → one name per line: every scripts/*.sh except _lib.sh and csk.sh
commands() {
  local f n
  for f in "$dir"/*.sh; do
    n="$(basename "$f" .sh)"
    [[ "$n" == _* || "$n" == csk ]] || echo "$n"
  done
}

usage() {
  local n desc
  echo "Usage: csk <command> [args]      (caddy-sitekit in $root)"
  echo "       csk                       interactive menu (in a terminal)"
  echo
  echo "Commands:"
  while IFS= read -r n; do
    # Description = first sentence of line 2 of the script
    desc="$(sed -nE '2{s/^# *//; s/\. [A-Z].*//; s/\.$//; p;}' "$dir/$n.sh")"
    printf '  %-14s %s\n' "$n" "$desc"
  done < <(commands)
  echo
  echo "  help           Show this list"
  echo "  install        Put 'csk' on PATH and install tab-completion"
  echo "  completion     Print the bash completion script"
}

completion() {
  cat <<'BASH'
# bash completion for csk (caddy-sitekit)
_csk() {
  local cur="${COMP_WORDS[COMP_CWORD]}"
  COMPREPLY=()
  if ((COMP_CWORD == 1)); then
    COMPREPLY=($(compgen -W "$(csk commands 2>/dev/null) help install completion" -- "$cur"))
  elif ((COMP_CWORD == 2)) && [[ "${COMP_WORDS[1]}" == remove-site ]]; then
    COMPREPLY=($(compgen -W "$(csk sites 2>/dev/null)" -- "$cur"))
  elif ((COMP_CWORD == 2)) && [[ "${COMP_WORDS[1]}" == network ]]; then
    COMPREPLY=($(compgen -W "list add remove" -- "$cur"))
  elif ((COMP_CWORD == 3)) && [[ "${COMP_WORDS[1]}" == network && "${COMP_WORDS[2]}" == remove ]]; then
    COMPREPLY=($(compgen -W "$(csk network names 2>/dev/null)" -- "$cur"))
  elif [[ "${COMP_WORDS[1]}" == add-site && "${COMP_WORDS[COMP_CWORD-1]}" == --network ]]; then
    COMPREPLY=($(compgen -W "$(docker network ls --format '{{.Name}}' 2>/dev/null)" -- "$cur"))
  fi
  # Anything else (file arguments for sync/restore, ...) → default filename completion.
  # Names have no spaces, so plain word splitting is fine (and works on bash 3.2, no mapfile).
}
complete -o default -F _csk csk
BASH
}

install_cli() {
  local bin="${CSK_BIN_DIR:-$HOME/.local/bin}"
  # BASH_COMPLETION_USER_DIR may be a colon-separated list → use its first entry
  local udir="${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion}"
  local comp="${udir%%:*}/completions"
  local link="$bin/csk" target="$dir/csk.sh"

  mkdir -p "$bin"
  if [[ -e "$link" && ! -L "$link" ]]; then
    die "$link exists and is not a symlink — remove it first"
  fi
  if [[ -L "$link" && "$(readlink "$link")" != "$target" ]]; then
    log "Replacing $link (was → $(readlink "$link"))"
  fi
  ln -sfn "$target" "$link"
  log "Installed $link → $target"

  # A stub, not a copy: it loads the definition from the installed csk each time, so
  # sync.sh updates completion too (the csk symlink always points at the current package)
  mkdir -p "$comp"
  cat >"$comp/csk" <<'STUB'
# bash completion for csk (caddy-sitekit), written by `csk install`.
# Loads the current definition from csk itself, so package updates apply automatically.
command -v csk >/dev/null 2>&1 && eval "$(csk completion 2>/dev/null)"
STUB
  log "Installed tab-completion: $comp/csk"

  case ":$PATH:" in
    *":$bin:"*) ;;
    *) log "Note: $bin is not on PATH — add it, then open a new shell:"
       log "  echo 'export PATH=\"$bin:\$PATH\"' >> ~/.bashrc" ;;
  esac
  local f found=
  for f in /usr/share/bash-completion/bash_completion /etc/bash_completion \
    /opt/homebrew/etc/profile.d/bash_completion.sh /usr/local/etc/profile.d/bash_completion.sh; do
    if [[ -f "$f" ]]; then found=1; break; fi
  done
  if [[ -z "$found" ]]; then
    log "Note: bash-completion was not found, so Tab may not complete yet. Either:"
    log "  sudo dnf -y install bash-completion      (or apt install bash-completion)"
    log "  or add to ~/.bashrc:  eval \"\$(csk completion)\""
  fi
  log "Open a new shell (or: source ~/.bashrc), then try: csk help"
}

# Bare csk in a terminal → the menu; without a terminal (scripts, ssh host cmd, CI) → help as before
if [[ $# -eq 0 && -t 0 && -t 1 ]]; then
  export CSK_VIA=1
  exec "$dir/menu.sh"
fi
cmd="${1:-help}"
[[ $# -gt 0 ]] && shift
case "$cmd" in
  help | -h | --help) usage ;;
  install) install_cli ;;
  completion) completion ;;
  commands) commands ;; # used by tab-completion
  sites) # used by tab-completion: names accepted by remove-site
    for f in "$root"/caddy/sites/*.caddy; do
      if [[ -e "$f" ]]; then basename "$f" .caddy; fi
    done
    ;;
  *)
    # Only plain names (no /, no leading _ or .) of real scripts, never csk itself
    if [[ ! "$cmd" =~ ^[a-z][a-z-]*$ || "$cmd" == csk || ! -f "$dir/$cmd.sh" ]]; then
      printf '!! Unknown command: %s\n\n' "$cmd" >&2
      usage >&2
      exit 1
    fi
    export CSK_VIA=1 # scripts then show "csk <cmd>" in usage lines and hints (see _lib.sh)
    exec "$dir/$cmd.sh" "$@"
    ;;
esac
