(** What every add-on worker shares.

    The host calls one tool, [lane_observe], with a binding and the
    snapshots of its sources. The worker answers with rows and one coverage
    entry per source. This module reads the sources, writes rows and
    coverage in the shape the host checks, and serves the tool over MCP
    stdio. It is the OCaml form of [addons/protocol.py]; a function comes
    here when a worker first needs it. *)

type source = private {
  source_id : string;
  incarnation : string;
  cursor : string option;
  complete : bool;
  detail : string option;
  observations : (string * Yojson.Safe.t) list list;
  snapshot_evidence : Yojson.Safe.t option;
      (** The host's own copy of a file source, as [{uri, sha256}]. *)
}

val sources_of_json : Yojson.Safe.t -> (source list, string) result
(** Every source names a nonempty [source_id] and [incarnation], a
    [complete] flag and an array of observation objects. [cursor] and
    [detail] are nonempty strings or null; [snapshot_evidence] is null or
    one evidence item. *)

val coverage : source -> Yojson.Safe.t
(** What this worker read of the source, as the host's output schema asks. *)

val stable_id : string list -> (string, string) result
(** The lowercase SHA-256 of the parts as Python's [json.dumps] writes them:
    one compact array, every non-ASCII character escaped. A row therefore
    keeps its id when its worker moves from Python to OCaml. A part that is
    not valid UTF-8 is an error. *)

val row :
  ?more_evidence:Yojson.Safe.t list ->
  source ->
  (string * Yojson.Safe.t) list ->
  lane:string ->
  subject:string ->
  title:string ->
  fields:(string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, string) result
(** One event row for one observation. The observation must carry a
    nonempty [id], a finite [observed_at], an optional [actor] and an
    [evidence] array of [{uri, sha256}]. The row's fields start with the
    source, its incarnation and the observation id, then [fields].
    [more_evidence] follows the observation's own evidence. *)

val input_schema : Yojson.Safe.t
val output_schema : Yojson.Safe.t

type observe =
  Mcp_protocol_eio.Server.context ->
  binding:(string * Yojson.Safe.t) list ->
  source list ->
  (Yojson.Safe.t, string) result
(** [Ok output] goes back as the tool's structured content and as its text.
    [Error reason] goes back as an error result whose text is the reason. *)

val server :
  name:string ->
  version:string ->
  description:string ->
  samples:bool ->
  observe ->
  Mcp_protocol_eio.Server.t
(** A server with [lane_observe] only. [samples] says whether [observe]
    asks the host's model through [context.request_sampling]; it sets the
    tool's read-only, idempotent and open-world hints. An exception raised
    inside [observe] becomes an error result that names it, so the worker
    keeps serving; cancellation still unwinds. *)
