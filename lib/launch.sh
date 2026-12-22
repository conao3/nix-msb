if [ "$#" -eq 0 ]; then
  mapfile -d "" -t argv < "$commandArgs"
  set -- "${argv[@]}"
fi

tmpdir=""
cleanup() {
  local exit_status=$?
  trap - EXIT
  trap '' HUP INT QUIT TERM
  if [ -n "$tmpdir" ]; then
    chmod -R u+rwx -- "$tmpdir" 2>/dev/null || true
    rm -rf -- "$tmpdir" 2>/dev/null || true
    if [ -e "$tmpdir" ] || [ -L "$tmpdir" ]; then
      printf 'warning: failed to remove temporary sandbox directory: %s\n' "$tmpdir" >&2
    fi
  fi
  exit "$exit_status"
}

tmpdir=$(mktemp -d -t "$tmpTemplate")
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 131' QUIT
trap 'exit 143' TERM
tmpdir=$(realpath -- "$tmpdir")

# Keep a private parent even if copying the rootfs changes its mode.
rootdir="$tmpdir/rootfs"
mkdir "$rootdir"
cp -a --reflink=auto "$rootfs"/. "$rootdir"/
chmod -R u+w -- "$rootdir"
if [ ! -L "$rootdir/tmp" ]; then
  mkdir -p -- "$rootdir/tmp"
  chmod 1777 -- "$rootdir/tmp"
fi
if [ ! -L "$rootdir/var" ] && [ -d "$rootdir/var" ] && [ ! -L "$rootdir/var/tmp" ] && [ -d "$rootdir/var/tmp" ]; then
  chmod 1777 -- "$rootdir/var/tmp"
fi

child=""
pending=""
interrupted=false
forward_signal() {
  pending=$1
  interrupted=true
  if [ -n "$child" ]; then
    kill -s "$1" "$child" 2>/dev/null || true
  fi
}

trap 'forward_signal HUP' HUP
trap 'forward_signal INT' INT
trap 'forward_signal QUIT' QUIT
trap 'forward_signal TERM' TERM

# Keep stdin connected while waiting so both terminals and pipes still work.
{
  env --default-signal=INT,QUIT msb run "${runFlags[@]}" "$rootdir" -- "$@" <&9 9<&- &
  child=$!
} 9<&0
if [ -n "$pending" ]; then
  kill -s "$pending" "$child" 2>/dev/null || true
fi

# Bash wait returns early when a trap runs. Keep the rootfs until msb exits,
# then pass its status back to the caller.
last_status=0
while true; do
  interrupted=false
  status=0
  wait "$child" || status=$?
  if ! "$interrupted"; then
    exit "$status"
  fi
  last_status=$status
  if ! kill -0 "$child" 2>/dev/null; then
    trap '' HUP INT QUIT TERM
    final_status=0
    wait "$child" || final_status=$?
    if [ "$final_status" -eq 127 ]; then
      final_status=$last_status
    fi
    exit "$final_status"
  fi
done
