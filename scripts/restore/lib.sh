# Shared by homelab-restore and homelab-verify. Sourced, not run.
set -Eeuo pipefail
umask 077
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
HERE=$REPO/scripts/restore
GATEWAY_IP=172.31.255.1                       # the internal Gateway (homelab-k3s.md 5.3)
LIB_DIR=/home/ejs/services/immich/library
SSH=(ssh -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=8)

say()  { printf '%s  %s\n' "$(date +%T)" "$*"; }
stop() { printf '\nSTOP: %s\n' "$*" >&2; exit 1; }
on()   { "${SSH[@]}" "$TARGET" "$@"; }

retry() {   # up to 5 tries: one slow answer from the internet must not end a restore
  local n
  for n in 1 2 3 4 5; do
    if "$@"; then return 0; fi
    [ "$n" = 5 ] || { say "try $n of 5 failed, again in $((n * 5)) s" >&2; sleep $((n * 5)); }
  done
  return 1
}

set_mode() {
  MODE=$1
  case $MODE in
    drill) TARGET=drill;  export KUBECONFIG=$HOME/.kube/drill.yaml ;;
    real)  TARGET=sirius; export KUBECONFIG=$HOME/.kube/homelab.yaml ;;
    *) stop "--mode drill or --mode real" ;;
  esac
  STATE=${XDG_STATE_HOME:-$HOME/.local/state}/homelab-restore/$MODE
  mkdir -p "$STATE"
}

# The two clusters both call their node "sirius": only the address tells them apart.
check_api() {
  local server want
  server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  if [ "$MODE" = drill ]; then want=https://$(on tailscale ip -4):6443; else want=https://k3s.lab.ejsadiarin.com:6443; fi
  [ "$server" = "$want" ] || stop "$KUBECONFIG points at $server, not at $want"
}

# Rows per table: in a dump, and in the live database. Counted on the cluster, so only totals cross the
# network, and "COMPLETE" is printed only after the dump's own last line: a dump cut short never counts.
COUNT='/^COPY /{t=$2; n=0; on=1; next} on&&/^\\\.$/{print t, n; on=0; next} on{n++; next} /^-- PostgreSQL database (cluster )?dump complete/{c=1} END{if (c) print "COMPLETE"}'
whole() {   # keeps counts (stdin) in a file only if they are complete
  local x; x=$(cat); [ "$(tail -1 <<<"$x")" = COMPLETE ] || return 1
  sed '$d' <<<"$x" | LC_ALL=C sort > "$1"
}
live_counts() {   # namespace pod database
  kubectl -n "$1" exec "$2" -c postgres -- psql -d "$3" -At -c "select format('%I.%I',n.nspname,c.relname)||' '||(xpath('/row/c/text()',query_to_xml(format('select count(*) c from %I.%I',n.nspname,c.relname),false,true,'')))[1]::text from pg_class c join pg_namespace n on n.oid=c.relnamespace where c.relkind='r' and n.nspname not in ('pg_catalog','information_schema') union all select 'COMPLETE'"
}
