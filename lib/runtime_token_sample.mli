(** Tool-free samples run by the process that owns the configured runtime and
    its provider admission scheduler. A hosted sample keeps its caller's run ID. *)

type request
type dispatch

val request : observation:Runtime_config_projection.config_observation -> scenario_source:string -> runtime_ids:string list -> (request, string) result
val check_published_source : request_id:Runtime_sample_receipt.id -> request -> (dispatch, string) result
(** The server verifies the canonical path and source revision of its published
    runtime table before dispatch. It only opens its own loaded source path. *)

val path : string
val receipt_path : string
val receipt_url : Runtime_sample_receipt.id -> string
val input_digest : request -> Agent_core_sha256.t
val to_json : request_id:Runtime_sample_receipt.id -> request -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (Runtime_sample_receipt.id * request, string) result
(** Clients that omit the ID receive a generated one in the stream manifest. *)

val standalone : request -> dispatch
(** The CLI initialized the runtime table from its observed source. *)

val run :
  sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  emit:(Yojson.Safe.t -> unit) -> dispatch -> bool
(** Run on the already-published runtime table. The server never reloads a
    workspace from input supplied by a client. [emit] receives the existing
    manifest and progress records in order. *)
