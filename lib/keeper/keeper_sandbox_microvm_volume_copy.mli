(** Copying one Apple work volume into another, inside a one-shot helper
    container. The original is mounted read-only. *)

val helper_name : base_path:string -> keeper_name:string -> string

val copy_script_with : source:string -> target:string -> copy_name:string -> string
(** What the helper runs, over two folders. It refuses a [target] with anything
    in it, and fails when the original changed meanwhile or the copy is not the
    same. The filesystem recovery directory and the claim and copy metadata
    at the root stay behind. The last line it writes, only after the copy is on disk, is what
    {!copy_finished} looks for.

    Needs GNU find, coreutils and cmp, which masc's sandbox images have. *)

val apple_volume_copy_argv :
  base_path:string ->
  keeper_name:string ->
  source:string ->
  copy:string ->
  image:string ->
  string list

val copy_finished : copy:string -> stdout:string -> bool
(** Whether the helper that exited with 0 said that this copy is complete. *)
