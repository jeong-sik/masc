(** Tool-free samples run by the process that owns the configured runtime and
    its provider admission scheduler. Each invocation has a distinct run id. *)

type request

val request : observation:Runtime.config_observation -> scenario_source:string -> runtime_ids:string list -> (request, string) result
val check_published_source : request -> (int, string) result
(** The server verifies the canonical path and source revision of its published
    runtime table before dispatch. It only opens its own loaded source path. *)

val path : string
val to_json : request -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (request, string) result

type owner =
  | Standalone of Runtime.config_source_revision
  | Workspace_server of int

val run :
  sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  emit:(Yojson.Safe.t -> unit) -> owner:owner -> request -> bool
(** Run on the already-published runtime table. The server never reloads a
    workspace from input supplied by a client. [emit] receives the existing
    manifest and progress records in order. *)
