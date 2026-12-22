(** The worker behind the four tools. The binding comes with each
    observation and is held in
    memory; a compose before the first observation fails before effect.
    Every fact is in the log under the state directory, so a restarted
    worker on the same state folder carries on where the last one stopped.

    Arguments are read as Python's [json.loads] read them: an object that
    names a key twice keeps the last value. *)

type t

val create : ?fsync:(Unix.file_descr -> unit) -> state:string -> Operator_quiz_worker_manifest.t -> now:(unit -> float) -> t
(** A worker over [<state>/operator-quiz/]. [now] is the wall clock, in
    Unix seconds: a compose opens its session then, and an export's
    measures row is observed then. [fsync] defaults to [Unix.fsync] for
    every action. *)

val max_reply_bytes : t -> int

val observe : t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [lane_observe]: the context, the binding and the sources, exactly. The
    binding names its grants, a language and an IANA time zone, and an
    empty [sources]; [sources] is an array. The output is the observation
    of the log. [Error] is the refusal's text. *)

val act : t -> Yojson.Safe.t -> Yojson.Safe.t
(** [lane_act] returns a receipt, including on refusal. The result names
    the reason and request id on failure. A failed action that started
    writing a body or the log has an unknown outcome, even if that write
    is already visible to readers.

    The observation that comes with the answer is read after the action.
    A compose or a dispute is written by then, so when that observation
    cannot be read the answer is still [confirmed], with no rows. For a
    dispute this differs from the 0.6.x Python worker, which answered
    [failed_before_effect] for a dispute it had already written. An
    export writes nothing and its artifact rides on the observation, so
    an export whose observation cannot be read is [failed_before_effect],
    as it was in the Python worker. *)

val host_requests : t -> Yojson.Safe.t -> (Yojson.Safe.t list, string) result
(** [lane_host_requests]: the requests to list, each one kept when the
    reply line that lists it with those before it
    ([Operator_quiz_worker_reply.bytes]) fits the frame. A request that
    does not fit is left for a later listing, not a stop. The flow's own
    frame check, which ends a request that cannot fit even alone, measures
    the same line. A nonempty backlog in which no request fits alone
    is reported as an error so it cannot pass for an empty listing. *)

val host_result : t -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [lane_host_result]: [{"accepted": bool}]. A result this package cannot
    consume is an [Error] and nothing is written. *)
