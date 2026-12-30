(** Runtime configuration wire codecs: runtime.toml, assignments, lanes, and routes. *)

val runtime_config_raw_path : string

val runtime_config_raw_read_path : string

type runtime_edit_source = {
  path : string;
  revision : Runtime_commit_wire.config_source_revision;
  text : string;
}

val decode_runtime_config_raw_source :
  Yojson.Safe.t -> (runtime_edit_source, string) result

val encode_runtime_edit : runtime_edit_source -> text:string -> Yojson.Safe.t

type runtime_edit_commit = Durable | Durable_with_warnings | Durability_unconfirmed

val decode_runtime_edit_commit :
  path:string -> text:string -> Yojson.Safe.t -> (runtime_edit_commit, string) result
(** The exact submitted text, path and both revisions must agree before
    the editor can dispose of a draft. A visible write with unconfirmed
    durability leaves the draft available. *)
