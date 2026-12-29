(** Advisory applicability of an already authorized, frozen Instruction Skill.
    A verdict never changes Skill selection, authorization or activation. *)
type decision = Applicable | Not_applicable | Insufficient_context

type t

val assess :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  keeper_id:string ->
  context:(unit -> Yojson.Safe.t) option ->
  reference:Skill_reference.t ->
  body:string ->
  unit -> t
(** Explicit TOML opt-in and keeper exclusions precede any HTTP request.
    [context] gives the turn as it may leave this host. It is called once, and
    only when a request is about to be sent.
    An enabled assessment with available input but no [clock] is an
    advice-unavailable observation and sends no request. A supplied clock
    carries the client's existing request/response deadline.
    Transport and response failures become advice-unavailable observations;
    cancellation propagates to the caller. *)

val to_yojson : t -> Yojson.Safe.t
val model_advice : t -> (string option, string) result
(** [None] when policy disables review or required input/question/clock material is
    unavailable before a request. The model sees the chosen label or a
    failure category. Server addresses and response diagnostics stay in
    {!to_yojson} and operator logs. Advice never gates a read. A render
    error leaves the frozen body available without advice. *)
