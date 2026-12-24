(** Runtime configuration wire codecs: runtime.toml, assignments, lanes, and routes. *)

val runtime_config_raw_path : string

val runtime_config_raw_read_path : string

type runtime_edit_source = {
  path : string;
  revision : string;
  text : string;
}

val decode_runtime_config_raw_source :
  Yojson.Safe.t -> (runtime_edit_source, string) result

val encode_runtime_edit : runtime_edit_source -> text:string -> Yojson.Safe.t

type runtime_edit_commit = Durable | Durability_unconfirmed

val decode_runtime_edit_commit :
  path:string -> Yojson.Safe.t -> (runtime_edit_commit, string) result
