module Backend = Keeper_microvm_backend
open Keeper_sandbox_microvm_base

let source_guest_root = "/masc-copy-source"
let target_guest_root = "/masc-copy-target"

let helper_name ~base_path ~keeper_name =
  Keeper_sandbox_container_name.make
    (Keeper_sandbox_container_name.Micro_vm_volume_copy { keeper_name; base_path })
  |> Keeper_sandbox_container_name.to_string
;;

(* Files of other users are read, and given back their owners and modes. *)
let capabilities = [ "CAP_CHOWN"; "CAP_DAC_OVERRIDE"; "CAP_FOWNER"; "CAP_FSETID" ]

(* [cp] succeeding does not say the original held still, so both sides are
   listed: names, kinds, owners, modes, link counts, sizes, times and the SHA-256
   of every file. The original is listed again after the copy. The lists are kept
   on the volume copied into, which has room for them: the helper's root is
   read-only, so [sort] writes there too. They are files because the guest's
   [/bin/sh] may not have [pipefail].

   One [cp] gets every top-level name, so files linked across them stay linked.
   What masc itself wrote on the original is about the original and stays there. *)
let copy_script_with ~source ~target ~copy_name =
  Printf.sprintf
    {sh|set -eu
LC_ALL=C
export LC_ALL
source=%s
target=%s
name=%s
stamp=$target/.masc-volume-copy
lists=$target/.masc-volume-lists
|sh}
    (Filename.quote source) (Filename.quote target) (Filename.quote copy_name)
  ^ {sh|fail() { printf '%s\n' "$1" >&2; exit 1; }
list_tree() {
  cd "$1"
  stat --format='%a %u %g' . > "$2"
  find . -mindepth 1 \( -path ./lost+found -o -path './.masc-volume-*' \) -prune -o \
    \( -type d -printf 'd %m %U %G %T@ %P\0' \) -o \
    \( -type l -printf 'l %U %G %T@ %P -> %l\0' \) -o \
    -printf '%y %m %U %G %n %s %T@ %P\0' > "$2.new"
  sort --zero-terminated "$2.new" >> "$2"
  find . -mindepth 1 \( -path ./lost+found -o -path './.masc-volume-*' \) -prune -o \
    -type f -print0 > "$2.new"
  sort --zero-terminated --output="$2.new" "$2.new"
  xargs --null --no-run-if-empty sha256sum --zero -- < "$2.new" >> "$2"
  rm "$2.new"
}
found=$(find "$target" -mindepth 1 -maxdepth 1 ! -name lost+found)
[ -z "$found" ] || fail 'the volume to copy into is not empty'
printf 'copying %s\n' "$name" > "$stamp"
mkdir "$lists"
TMPDIR=$lists
export TMPDIR
list_tree "$source" "$lists/before"
find "$source" -mindepth 1 -maxdepth 1 ! -name lost+found ! -name '.masc-volume-*' \
  -exec cp --archive --target-directory="$target" -- {} +
chown --reference="$source" "$target"
chmod --reference="$source" "$target"
list_tree "$target" "$lists/copy"
list_tree "$source" "$lists/after"
cmp -s "$lists/before" "$lists/after" || fail 'the original changed while it was copied'
cmp -s "$lists/before" "$lists/copy" || fail 'the copy differs from the original'
cd /
rm -r "$lists"
sync --file-system "$target"
printf 'copied %s\n' "$name" > "$stamp.new"
mv "$stamp.new" "$stamp"
sync --file-system "$target"
printf 'copied %s\n' "$name"|sh}
;;

let apple_volume_copy_argv ~base_path ~keeper_name ~source ~copy ~image =
  command_argv_for Backend.Apple_container
  @ [ "run"; "--rm"; "--name"; helper_name ~base_path ~keeper_name
    ; "--user"; "0"; "--cap-drop"; "ALL" ]
  @ List.concat_map (fun capability -> [ "--cap-add"; capability ]) capabilities
  @ [ "--network"; "none"; "--read-only"
    ; "--entrypoint"; "/bin/sh"
    ; "--volume"; source ^ ":" ^ source_guest_root ^ ":ro"
    ; "--volume"; copy ^ ":" ^ target_guest_root
    ; image; "-eu"; "-c"
    ; copy_script_with ~source:source_guest_root ~target:target_guest_root ~copy_name:copy
    ]
;;

let copy_finished ~copy ~stdout = String.equal stdout (Printf.sprintf "copied %s\n" copy)
