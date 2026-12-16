if [ "$#" -eq 0 ]; then
  mapfile -d "" -t argv < "$commandArgs"
  set -- "${argv[@]}"
fi

tmpdir=$(mktemp -d -t "$tmpTemplate")
trap 'rm -rf -- "$tmpdir"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# Keep a private parent even if copying the rootfs changes its mode.
rootdir="$tmpdir/rootfs"
mkdir "$rootdir"
cp -a "$rootfs"/. "$rootdir"/
chmod -R u+w -- "$rootdir"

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
while true; do
  interrupted=false
  status=0
  wait "$child" || status=$?
  if ! "$interrupted"; then
    exit "$status"
  fi
done
