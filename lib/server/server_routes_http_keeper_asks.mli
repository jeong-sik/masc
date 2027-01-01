(** The operator answers a Keeper's question. {!handle_keeper_ask_answer}
    serves [POST /api/v1/keepers/ask-answer], which
    [Server_routes_http_routes_keepers] registers. The response builders are
    exposed so other surfaces and tests build the same bodies. *)

(** The route's answer once an answer is recorded. Its pointer was committed
    with it, so the Keeper reads it on its next intake. Count and question
    identities are projected from the answers the store accepted.
    [open_remaining] is a later observation, serialized as null when unavailable. *)
val ask_answer_response :
  keeper_name:string -> ask_id:string -> actor:string ->
  workspace:Yojson.Safe.t option -> answers:Keeper_ask.answer list ->
  open_remaining:int option ->
  Http.Status.t * Yojson.Safe.t

val ask_already_answered_response :
  ask_id:string -> answers:Keeper_ask.answer list -> answered_at:float ->
  Http.Status.t * Yojson.Safe.t
(** Conflict receipt for the canonical first answer, never the requesting
    surface's losing choices. *)

val ask_answer_refusal_response :
  ask_id:string -> Keeper_ask_answer_wake.answer_failure -> Http.Status.t * Yojson.Safe.t
(** [`Service_unavailable] with [state = "keeper_shutting_down"] while a
    shutdown holds the Keeper's intake. Queue unavailability and admission
    failure return [`Internal_server_error]. These three refusals identify the
    Ask and report [recorded = false]. Other store refusals keep their status:
    [`Not_found], [`Bad_request], [`Conflict], or [`Internal_server_error]
    for a storage or confirmation failure. Conflicts
    identify the Ask and its canonical [state], either [answered] or
    [withdrawn]. A withdrawn Ask carries [recorded = false]. *)

val handle_keeper_ask_answer :
  actor:string -> Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Drives [POST /api/v1/keepers/ask-answer].

    Reads [{"name", "ask_id", "answers": [{"question_id", "response"}], ...}]
    where a response is [{"kind": "chose", "choice_ids": [...]}],
    [{"kind": "wrote", "text": ...}], or [{"kind": "skipped"}]. Optional
    ["session_id"] records which dashboard session answered. The body has no
    ["actor_id"] field: who answered is [actor], the authenticated caller
    (task-1662) — a self-reported identity would let the answering client
    write any name into the log. The response echoes [actor] so the caller
    sees what was recorded.

    Two surfaces can submit for one ask at once. Answers for one Keeper are
    recorded inside its queue owner lock, so a submission that lost returns
    [`Conflict] carrying the answer that landed rather than a bare rejection:
    the surface showing it has to be able to say what was chosen instead.

    The answer and the Keeper's queue pointer to it are committed together
    ({!Keeper_ask_answer_wake.answer}), including when the Keeper is offline
    or unregistered. A [`OK] does not claim a live Keeper acted on the answer.
    Refusals are described by {!ask_answer_refusal_response}. *)
