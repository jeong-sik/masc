(** Preset wire codecs: the list, one preset, a save, and a restore. *)

val presets_path : string

val presets_listing_path : string

val preset_show_path : name:string -> string
(** [GET /graphql] path of [Query.preset(name: $name)]. *)

val preset_create_path : string

val preset_restore_path : string

val preset_delete_path : string

type preset_manifest = {
  name : string;
  description : string;
  created_at : string;
  override_count : int;
  override_keys : string list;
  keepers : string list;
  assignment_count : int;
  lane_count : int;
}

type preset_unreadable = {
  name : string;
  reason : string;
}

type presets_listing = {
  presets : preset_manifest list;
  unreadable : preset_unreadable list;
}

(** What a job goes without once runtime.toml says nothing of it. *)
type preset_job_lack = Preset_detail_graphql_t.preset_job_lack =
  | Lacks_output_limit  (** It runs only with an output limit of its own. *)
  | Lacks_model  (** There is no default order to follow. *)
  | Lacks_able_account  (** No account of the default order can do it. *)

type preset_job_back_to_default =
      Preset_detail_graphql_t.preset_job_back_to_default = {
  job : string;
  on_now : bool;
  on_after : bool;
  lacks : preset_job_lack option;  (** [None]: it runs in the default order. *)
}

type preset_detail = {
  name : string;
  description : string;
  created_at : string;
  directory : string;
  saved_settings_status : string;
  saved_settings_reason : string option;
  default_prompts_status : string;
  default_prompts_changes_count : int;
  override_keys : string list;
  keeper_files : string list;
  assignments : (string * string) list;
  lane_ids : string list;
  jobs_back_to_default : preset_job_back_to_default list option;
    (** The jobs whose settings a restore takes away. [None] when the server
        could not read runtime.toml, or take a job out of it. *)
}

(** What the server says of a file it did replace. *)
type preset_runtime_warning =
  | Preset_disk_unconfirmed of string
      (** Whether the file lasts a crash is not known. *)
  | Preset_lock_release_unconfirmed of string
  | Preset_jobs_kept of string
      (** The internal jobs go by the settings from before, and why. *)
  | Preset_jobs_idle of string  (** No internal job runs yet, and why. *)

type preset_runtime_outcome =
  | Preset_runtime_unchanged
  | Preset_runtime_committed of {
      comments_lost : bool;  (** Comments stood in what was rewritten. *)
      warnings : preset_runtime_warning list;
    }

type preset_restore_report = {
  restored : string;
  autosave : string;
  runtime_outcome : preset_runtime_outcome;
  overrides_applied_count : int;
  instructions_applied_count : int;
  skipped : (string * string) list;
    (** Each prompt or Keeper the restore left as it was, with the reason. *)
}

val encode_preset_save : name:string -> description:string -> Yojson.Safe.t

val encode_preset_name : name:string -> Yojson.Safe.t

val decode_presets_listing : Yojson.Safe.t -> (presets_listing, string) result

type preset_detail_read =
  | Preset_detail_found of preset_detail
  | Preset_detail_not_found of { name : string }
  | Preset_detail_unavailable of { name : string; reason : string }

val decode_preset_detail_read :
  Yojson.Safe.t -> (preset_detail_read, string) result
(** Decode [Query.preset] GraphQL union result, preserving [NotFound] vs
    [Unavailable] semantics for retry policy. *)

val decode_preset_detail : Yojson.Safe.t -> (preset_detail, string) result

val decode_preset_saved : name:string -> Yojson.Safe.t -> (unit, string) result

val decode_preset_deleted : name:string -> Yojson.Safe.t -> (unit, string) result

val decode_preset_restore_report :
  name:string -> Yojson.Safe.t -> (preset_restore_report, string) result
