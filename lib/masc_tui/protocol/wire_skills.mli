(** Skill wire codecs: the published Skills, and the editor's reads, previews and writes. *)

val skills_path : string

val skill_editor_sources_path : string

val skill_editor_tools_path : string

val skill_editor_read_path : string

val skill_editor_preview_new_path : string

val skill_editor_create_path : string

val skill_editor_preview_path : string

val skill_editor_save_path : string

val skill_editor_delete_path : string

val skills_refresh_path : string

type skill_surface_kind =
  | Skill_instruction
  | Skill_unavailable

val skill_surface_kind_label : skill_surface_kind -> string

type skill_surface_entry = {
  reference : string;
  reference_json : Yojson.Safe.t option;
  kind : skill_surface_kind;
  summary : string option;
  error : string option;
}

type skills_snapshot = {
  state : string;
  snapshot_revision : string option;
  surfaces : skill_surface_entry list;
  shadows : string list;
  rejections : string list;
}

val decode_skills_snapshot : Yojson.Safe.t -> (skills_snapshot, string) result

type skill_access =
  | Skill_read_only
  | Skill_read_write

val skill_access_to_string : skill_access -> string

type skill_authoring_tool = {
  name : string;
  description : string option;
  execution : string option;
}

type skill_editor_loaded = {
  reference : string;
  reference_json : Yojson.Safe.t;
  snapshot_revision : string;
  source_text : string;
  access : skill_access;
}

type skill_editor_preview = {
  reference : string option;
  kind : string option;
  activation_tool : string option;
  execution : string option;
  body_bytes : int option;
  diagnostics : string list;
}

type skill_write_request =
  | Create_skill of { source_id : string; package_id : string }
  | Save_skill of Yojson.Safe.t
  | Delete_skill of Yojson.Safe.t

type history_root = Workspace_root | Source_root

type skill_history = {
  previous : Skills_graphql_t.skill_reference;
  root : history_root;
  path : string;
}

type skill_replacement = {
  history : skill_history;
  written_revision : string;
}

type skill_write_status =
  | Skill_unchanged
  | Skill_saved_published of skill_replacement
  | Skill_saved_unpublished of skill_replacement
  | Skill_save_unconfirmed of skill_history
  | Skill_created_published
  | Skill_created_shadowed
  | Skill_created_unpublished
  | Skill_deleted_published
  | Skill_deleted_unpublished

type skill_editor_outcome = {
  status : skill_write_status;
  snapshot_revision : string option;
  reason : string option;
  recovery_id : string option;
  audit_status : string option;
  preview : skill_editor_preview option;
}

type skill_refresh_receipt = {
  ok : bool;
  snapshot_revision : string;
  publication : string;
}

val encode_skill_read_body : reference_json:Yojson.Safe.t -> Yojson.Safe.t

val encode_skill_preview_or_save_body :
  reference_json:Yojson.Safe.t -> source_text:string -> Yojson.Safe.t

val encode_skill_create_body :
  source_id:string ->
  package_id:string ->
  kind:[ `Instruction | `Composition ] ->
  source_text:string ->
  Yojson.Safe.t

val encode_skill_delete_body :
  reference_json:Yojson.Safe.t -> confirmed:bool -> Yojson.Safe.t

val decode_skill_editor_sources : Yojson.Safe.t -> (string list, string) result

val decode_skill_editor_tools :
  Yojson.Safe.t -> (skill_authoring_tool list, string) result

val decode_skill_editor_loaded :
  Yojson.Safe.t -> (skill_editor_loaded, string) result

val decode_skill_editor_preview :
  Yojson.Safe.t -> (skill_editor_preview, string) result

val history_for_reference :
  stale:bool -> skill_write_status -> Yojson.Safe.t -> skill_history option

val decode_skill_save_failure :
  requested:Yojson.Safe.t -> Yojson.Safe.t -> (skill_editor_outcome, string) result

val decode_skill_editor_outcome :
  request:skill_write_request -> Yojson.Safe.t -> (skill_editor_outcome, string) result

val decode_skill_refresh_receipt :
  Yojson.Safe.t -> (skill_refresh_receipt, string) result
