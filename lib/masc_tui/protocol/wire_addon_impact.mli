(** What one package or installation contributes. Installation reads must
    answer the requested identity, even when the list of rows is empty. *)

type target = {
  installation_id : string;
  source_revision : string;
  desired_revision : string;
}

type log_target =
  | Registered of target
  | Manual of string
  | Owned of { owner : string; instance_id : string }

type kind =
  | Input | Output | Action | Tool | Screen | Page | Endpoint | External
  | Patch_in | Patch_out | Patch | Consumer | Storage | Capability

type change = Provided | Dependent | Retained

type item = { kind : kind; name : string; detail : string option; change : change }
type t = { complete : bool; items : item list }
type logs = { unreadable_rows : int; entries : Wire_infra.system_log_entry list }
type log_origin = Worker_stderr of int option | Action_receipt | Other

(** Declaration edits can have an installation ID but no worker instance. *)
val log_instance_id : Wire_infra.system_log_entry -> string option

(** Worker output carries the number of bytes omitted from the end of this line. *)
val log_origin : Wire_infra.system_log_entry -> log_origin

val target : Wire_lane_addons.addon_declaration -> target
val equal_target : target -> target -> bool
val path : target -> string
val log_id : log_target -> string
val logs_path : log_target -> string
val decode : Yojson.Safe.t -> (t, string) result
val decode_installation : target -> Yojson.Safe.t -> (t, string) result
val decode_logs : log_target -> Yojson.Safe.t -> (logs, string) result
