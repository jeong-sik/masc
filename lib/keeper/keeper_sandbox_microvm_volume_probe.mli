(** Whether a keeper's volume exists, and making it exist: the listing of
    each runtime and how its answer is read, the outcome of a volume probe, the
    ensure functions that create a missing work or build volume, the build
    volume's name and mount, and the removal of a keeper's Apple volumes.

    [Keeper_sandbox_microvm] includes this module. *)

val volume_names_of_json : Yojson.Safe.t -> (string list, string) result

val apple_volume_list_argv : unit -> string list

val list_apple_volumes :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string) ->
  timeout_sec:float ->
  (string list, string) result
(** The name of every Apple volume of this machine. *)

type volume_probe_outcome =
  | Volume_present
  | Volume_absent
  | Volume_probe_failed of string

val classify_volume_probe :
  volume_name:string ->
  inspect:Unix.process_status * string * string ->
  listing:(Unix.process_status * string * string) option ->
  volume_probe_outcome

val apple_volume_probe :
  volume_name:string -> timeout_sec:float -> volume_probe_outcome

(** Which of a keeper's two Apple volumes a call is about. The probe and the
    create are the same [container volume] commands for both; only the error
    code a failure is reported under differs. *)
type apple_volume_role =
  | Work_volume
  | Build_volume

val apple_volume_error_code : apple_volume_role -> string

val ensure_apple_volume :
  apple_volume_role ->
  volume_name:string ->
  size:string ->
  timeout_sec:float -> ([> `Already_present | `Created ], string) result

val ensure_work_volume_for :
  Keeper_microvm_backend.container ->
  volume_name:string ->
  size:string ->
  timeout_sec:float ->
  ([> `Already_present | `Created | `Ensured ], string) result

val build_volume_name : keeper_name:string -> (string, string) result

val scoped_build_volume_name :
  base_path:string -> keeper_name:string -> (string, string) result

val scoped_build_volume_name_with_hash :
  workspace_hash:string -> keeper_name:string -> (string, string) result

val build_volume_mount_args : volume_name:string -> string list

val apple_volume_delete_argv : volume_name:string -> string list

val remove_apple_volumes_by_names :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> volume_names:string list
  -> (unit, string) result
(** Delete each named Apple volume and confirm every name is absent in one
    settling [container volume list --format json] inventory. *)

type apple_volume_names =
  [ `Legacy of string * string
  | `Workspace_scoped of string * string
  ]
(** The work volume, then the build volume. [`Legacy] says that the work
    volume carries no workspace in its name. *)

val resolve_apple_volume_names_with :
  probe:(volume_name:string -> volume_probe_outcome) ->
  base_path:string ->
  keeper_name:string ->
  (apple_volume_names, string) result
(** Which volumes this workspace's Keeper mounts on Apple: the
    workspace-scoped work volume when it exists, else the legacy work volume
    when that exists, else the scoped one a fresh boot creates. The build
    volume is the workspace-scoped one in every case. The legacy volume is
    passed over when {!Keeper_microvm_volume_record} says a removed Keeper of
    this name left it. A failed probe or an unreadable record is an [Error],
    never absence. This names volumes; it does not establish who else
    uses a legacy one. *)

val resolve_apple_volume_names :
  base_path:string ->
  keeper_name:string ->
  timeout_sec:float ->
  (apple_volume_names, string) result
(** {!resolve_apple_volume_names_with} over {!apple_volume_probe}. *)
