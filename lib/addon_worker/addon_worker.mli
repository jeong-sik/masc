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
  snapshot : Yojson.Safe.t option;
      (** For a file source, the host's own copy of the file as an evidence
          item. *)
}

val sources_of_json : Yojson.Safe.t -> (source list, string) result
(** Every source names a nonempty [source_id] and [incarnation], a
    [complete] flag and an array of observation objects. [cursor] and
    [detail] are nonempty strings or null. *)

val coverage : ?missing:string list -> source -> Yojson.Safe.t
(** What this worker read of the source, as the host's output schema asks.
    [missing] says what the worker could not use. It joins the source's own
    detail, and a source with something missing is not complete. *)

val evidence : Yojson.Safe.t -> (Yojson.Safe.t list, string) result
(** An array of [{uri, sha256}], where [sha256] is null or a digest. *)

val stable_id : string list -> (string, string) result
(** The lowercase SHA-256 of the parts as Python's [json.dumps] writes them:
    one compact array, every non-ASCII character escaped. A row therefore
    keeps its id when its worker moves from Python to OCaml. A part that is
    not valid UTF-8 is an error. *)

type kind = Event | Value  (** Something that happened, or a state that holds. *)

val row :
  ?kind:kind ->
  source ->
  (string * Yojson.Safe.t) list ->
  lane:string ->
  subject:string ->
  title:string ->
  fields:(string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, string) result
(** One row for one observation, an event when no kind is given. The observation must carry a
    nonempty [id], a finite [observed_at], an optional [actor] and an
    [evidence] array of [{uri, sha256}]. The row's fields start with the
    source, its incarnation and the observation id, then [fields], whose
    names must be distinct and other than those three. For a file source
    the host already put its own copy first in every observation's
    evidence, so the row cites it. *)

val input_schema : Yojson.Safe.t
val output_schema : Yojson.Safe.t

type observe =
  Mcp_protocol_eio.Handler.context ->
  binding:(string * Yojson.Safe.t) list ->
  source list ->
  (Yojson.Safe.t, string) result
(** [Ok output] goes back as the tool's structured content and as its text.
    [Error reason] goes back as an error result whose text is the reason. *)

type server

val server :
  name:string ->
  version:string ->
  description:string ->
  samples:bool ->
  observe ->
  server
(** A server with [lane_observe] only. [samples] says whether [observe]
    asks the host's model through [context.request_sampling]; it sets the
    tool's read-only, idempotent and open-world hints. An exception raised
    inside [observe] becomes an error result that names it, so the worker
    keeps serving; cancellation still unwinds. *)

(** {1 Packages with an act port}

    The host sends such a package a [context] with every call: the
    installation and its incarnation. A key the host does not send is
    refused. *)

type context = private { instance_id : string; incarnation : string }

type answer = {
  transfer : Lane_action_wire.transfer;
  result : (Yojson.Safe.t, Yojson.Safe.t) result;
  rows : Yojson.Safe.t list;
  coverage : Yojson.Safe.t list;
}
(** [transfer] records the progress of the action. The wire encoder
    derives the status from this observation and whether the requested
    result was obtained. [rows] and [coverage] use the observation shape. *)

type action = {
  tool : string;
  description : string;
  input_schema : Yojson.Safe.t;
  act : context -> request_id:string -> (string * Yojson.Safe.t) list -> (answer, string) result;
}
(** The act port. [input_schema] is the schema of the [action] object alone;
    the tool's schema wraps it with [context] and [request_id], as the host
    requires. [act] gets the [action] object's fields. *)

type acting_observe =
  context -> binding:(string * Yojson.Safe.t) list -> source list -> (Yojson.Safe.t, string) result

type host_requests = {
  listing : unit -> Yojson.Safe.t list;
  deliver : request_id:string -> (string * Yojson.Safe.t) list -> (bool, string) result;
}
(** For a package that waits on the host (a storage grant, an operator
    question). [listing] is every request the worker waits for, each an
    object the host reads with [Lane_addon_host_request]; the host refuses a
    listing with a request it cannot read, whole. [deliver] takes one result
    for [request_id] and says whether the worker was waiting for it. The
    listing answers once, the host's [One_answer] mode: a package that
    declares [host_request_pages] cannot use it. *)

val acting_server :
  ?host_requests:host_requests ->
  name:string -> version:string -> description:string -> acting_observe -> action -> server
(** A server with [lane_observe] and the act port, and with
    [lane_host_requests] and [lane_host_result] when [host_requests] is
    given. None of them asks the host's model. Refusals and exceptions go
    back as error results, as in {!server}. *)

type host_port = {
  source_id : string;  (** The source its coverage names. *)
  observed_by_host : string;
      (** Why the coverage is incomplete: the host holds the evidence. *)
  no_binding : string;  (** Refuses an observation that binds a source. *)
  no_grant : string;
      (** Refuses a direct call. A Patchbay cable makes the host deliver. *)
}

val host_port_server :
  name:string -> version:string -> description:string -> port:string -> host_port -> server
(** A server for a package whose input and output the host itself carries. It
    reads no source, and its act port [send], described by [port], refuses
    every call before any effect: the answer names the request and the reason,
    never the action's contents. *)

val run : server -> stdin:_ Eio.Flow.source -> stdout:_ Eio.Flow.sink -> unit
(** Serve over stdio until the host closes it. Each line from the host is
    read whole: the host bounds what it sends (sources and model answers
    within [max_reply_bytes], plus the binding and the JSON-RPC envelope).
    A sampling call waits as long as the host takes: the host owns
    cancellation. *)
