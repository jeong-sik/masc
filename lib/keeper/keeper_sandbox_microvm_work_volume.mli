(** The keeper's work volume as the CLI sees it: its name, creation and mount
    argv, the build root markers, the script that repairs it, and the discard
    setting read back from it.

    [Keeper_sandbox_microvm] includes this module. *)

val valid_volume_segment : string -> bool

val workspace_volume_hash_length : int
(** Exact length (8) of the lowercase hexadecimal workspace volume hash prefix. *)

val base_path_volume_hash : base_path:string -> string
(** 8-character lowercase hex workspace prefix derived from
    {!Keeper_sandbox_runtime_setup.base_path_hash}, matching the workspace
    segment carried by container names. *)

val valid_workspace_volume_hash : string -> bool
(** [true] iff the segment is exactly 8 lowercase hexadecimal characters. *)

val apple_volume_create_argv : volume_name:string -> size:string -> string list

val msb_volume_create_argv : volume_name:string -> string list

val work_volume_name : keeper_name:string -> (string, string) result

val scoped_work_volume_name :
  base_path:string -> keeper_name:string -> (string, string) result
(** [masc-keeper-ws-<base_path_volume_hash>-work-<keeper_name>], binding work
    volume ownership 1:1 to [(base_path, keeper_name)]. *)

val scoped_work_volume_name_with_hash :
  workspace_hash:string -> keeper_name:string -> (string, string) result

val numbered_work_volume_name :
  base_path:string -> keeper_name:string -> number:int -> (string, string) result
(** [masc-keeper-ws-<base_path_volume_hash>-new-<number>-<keeper_name>]: a work
    volume for a Keeper whose {!scoped_work_volume_name} is taken by files that
    may be a removed Keeper's. {!Keeper_volume_gc} does not know this form, so
    it neither judges nor deletes one. *)

val is_numbered_work_volume_name : base_path:string -> keeper_name:string -> string -> bool

val copy_work_volume_name :
  base_path:string -> keeper_name:string -> number:int -> (string, string) result
(** [masc-keeper-ws-<base_path_volume_hash>-copy-<number>-<keeper_name>]: a work
    volume made by copying another one. That the volume exists does not say the
    copy finished; only the Keeper's record does. *)

val is_copy_work_volume_name : base_path:string -> keeper_name:string -> string -> bool

val is_recorded_only_work_volume_name :
  base_path:string -> keeper_name:string -> string -> bool
(** {!is_numbered_work_volume_name} or {!is_copy_work_volume_name}: only the
    record says that the Keeper uses it. *)

val volume_workspace_hash : string -> string option
(** The {!base_path_volume_hash} in a volume's name; [None] for the older
    names, which carry no workspace. *)

val work_volume_mount_args : volume_name:string -> string list

val build_root_scan_depth : int

val build_root_marker : string

val build_output_dir_name : string

val build_keep_marker : string

val work_volume_trim_name : keeper_name:string -> string

val first_handoff_build_cleanup_script : keeper_work_root:string -> string

val apple_container_list_argv : unit -> string list

val apple_listing_row_id :
  (string *
   Yojson.Safe.t)
  list -> string option

type discard_read_failure =
  | Discard_backend_unsupported of Keeper_microvm_backend.t
  | Discard_inspect_unavailable of Keeper_microvm_cli_output.error
  | Discard_inspect_failed of Unix.process_status
  | Discard_inspect_invalid_json
  | Discard_inspect_invalid of Keeper_volume_filesystem.inspect_failure
  | Discard_volume_mismatch of { expected : string; actual : string }
  | Discard_image_unreadable of Keeper_volume_filesystem.read_failure

type work_volume_discard_default =
  | Discard_default_set
  | Discard_default_absent
  | Superblock_unreadable of discard_read_failure

val apple_volume_inspect_argv : volume_name:string -> string list

val read_work_volume_discard_default :
  backend:Keeper_microvm_backend.t -> volume_name:string -> timeout_sec:float ->
  work_volume_discard_default

val discard_read_failure_message : discard_read_failure -> string

val volume_repair_guest_root : string

val volume_repair_name : keeper_name:string -> string

val volume_repair_script_with :
  findmnt:string -> umount:string -> e2fsck:string -> guest_root:string -> string

val volume_repair_script : string

val apple_volume_repair_argv :
  keeper_name:string -> volume_name:string -> image:string -> string list

val remove_apple_volume_repair :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> remove_timeout_sec:float
  -> keeper_name:string
  -> (unit, string) result

type volume_repair_run =
  { status : Unix.process_status
  ; stdout : string
  ; stderr : string
  ; cleanup : (unit, string) result
  }

val repair_apple_volume :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> run_helper:(string list -> Unix.process_status * string * string)
  -> on_start:(unit -> unit)
  -> on_cleanup_error:(string -> unit)
  -> timeout_sec:float
  -> remove_timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> (volume_repair_run, string) result
