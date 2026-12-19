(** The worker behind the four tools, the OCaml form of [server.py]'s
    [Worker]. The binding comes with each observation and is held in
    memory; a compose before the first observation fails before effect.
    Every fact is in the log under the state directory, so a restarted
    worker on the same volume carries on where the last one stopped.

    Arguments are read as Python's [json.loads] read them: an object that
    names a key twice keeps the last value. *)

type t

val create : state:string -> Operator_quiz_worker_manifest.t -> now:(unit -> float) -> t
(** A worker over [<state>/operator-quiz/]. [now] is the wall clock, in
    Unix seconds: a compose opens its session then, and an export's
    measures row is observed then. *)

val max_reply_bytes : t -> int

val listing_bytes : Yojson.Safe.t list -> int
(** The bytes of the reply line that lists these requests, as [server.py]
    measured it: Python's [json.dumps] with its default separators, the
    largest JSON-RPC id the host sends, and the newline. *)

val observe : t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [lane_observe]: the context, the binding and the sources, exactly. The
    binding names its grants, a language and an IANA time zone, and an
    empty [sources]; [sources] is an array. The output is the observation
    of the log. [Error] is the refusal's text. *)

val act : t -> Yojson.Safe.t -> Yojson.Safe.t
(** [lane_act]: compose, dispute or export. Every refusal is an answer of
    status [failed_before_effect] whose result names the reason and the
    request id, never an error: the host reads an error as a broken
    protocol. *)

val host_requests : t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [lane_host_requests]: [{"requests": [...]}], each request listed when
    it fits the reply frame together with those before it. A request that
    does not fit is left for a later listing, not a stop. *)

val host_result : t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [lane_host_result]: [{"accepted": bool}]. A result this package cannot
    consume is an [Error] and nothing is written. *)
