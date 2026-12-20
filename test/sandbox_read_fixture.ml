(* Rotate the positional parameters through one turn, removing only
   the status wrapper. No argument is rendered into shell source. *)
let guest_payload script =
  {|#!/bin/sh
case "$1" in
  --payload) shift;;
  run|exec)
    remaining=$#
    while [ "$remaining" -gt 0 ]; do
      if [ "$remaining" -ge 4 ] && [ "$1" = sh ] && [ "$2" = -c ] && [ "$4" = masc-read ]; then
        wrapper=$3
        shift 4
        remaining=$((remaining - 4))
        while [ "$remaining" -gt 0 ]; do
          set -- "$@" "$1"
          shift
          remaining=$((remaining - 1))
        done
        exec /bin/sh -c "$wrapper" masc-read "$0" --payload "$@"
      fi
      set -- "$@" "$1"
      shift
      remaining=$((remaining - 1))
    done;;
esac
|} ^ script

let confined_file ~image ~mounts =
  let mounts = List.map (fun (root, path) ->
    Printf.sprintf "  %s) host_root=%s;;" (Filename.quote root) (Filename.quote path)) mounts
  in
  guest_payload (Printf.sprintf {|case "$1" in
  info|image) printf '[]\n'; exit 0;;
  inspect)
    [ "$2" = --format ] || exit 95
    [ "$3" = '{{json .State.Running}}' ] || exit 96
    printf 'true\n'; exit 0;;
  exec)
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --user|-w|--env|-e) shift 2;;
        -i) shift;;
        masc-keeper-docker-*) shift; break;;
        *) exit 97;;
      esac
    done;;
  run)
    while [ "$#" -gt 0 ] && [ "$1" != %s ]; do shift; done
    shift;;
  *) exit 92;;
esac
[ "$1" = sh ] && [ "$2" = -c ] && [ "$4" = sh ] && [ "$#" = 7 ] || exit 93
case "$5" in
%s
  *) exit 94;;
esac
case "$6" in
  "$5") target="$host_root";;
  "$5"/*) target="$host_root/${6#"$5"/}";;
  *) exit 6;;
esac
if [ -d /proc/self/fd ]; then
  exec /bin/sh -c "$3" sh "$host_root" "$target" "$7"
fi
exec python3 - "$host_root" "$target" "$7" <<'PYTHON'
import os, sys
root, path, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
if not os.path.exists(path):
    sys.exit(3)
if not os.path.isfile(path):
    sys.exit(4)
if os.path.realpath(root) != root:
    sys.exit(8)
real = os.path.realpath(path)
if real != root and not real.startswith(root.rstrip("/") + "/"):
    sys.exit(6)
try:
    with open(real, "rb") as f:
        sys.stdout.buffer.write(f.read(limit))
except OSError:
    sys.exit(5)
PYTHON
|} (Filename.quote image) (String.concat "\n" mounts))
