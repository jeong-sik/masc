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

type skill_write_status =
  | Skill_saved_published
  | Skill_saved_unpublished
  | Skill_created_published
  | Skill_created_shadowed
  | Skill_created_unpublished
  | Skill_deleted_published
  | Skill_deleted_unpublished
  | Skill_write_other of string

val classify_skill_write_status : string -> skill_write_status

type skill_editor_outcome = {
  status : string;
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

val decode_skill_editor_outcome :
  Yojson.Safe.t -> (skill_editor_outcome, string) result

val decode_skill_refresh_receipt :
  Yojson.Safe.t -> (skill_refresh_receipt, string) result
