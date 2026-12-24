(** Structured terminal-reason surface for keeper turn ledgers.

    The [code: string] field is removed; the typed
    [disposition] field is the SSOT. [code : t -> string] is provided
    as an accessor for callers that still need the wire string
    (Otel_metric_store labels, JSON, dashboard chips). [severity / summary /
    next_action] are now exhaustive matches on [disposition]; the
    legacy [severity_of_code / summary_of_code / next_action_of_code]
    substring classifiers are deleted.

    The [severity] type is re-exported from [Keeper_turn_disposition]
    so external callers using [Keeper_turn_terminal.Ok | Warn | Bad |
    Unknown_bad] continue to compile. *)

type severity = Keeper_turn_disposition.severity =
  | Ok
  | Warn
  | Bad
  | Unknown_bad

type t =
  { disposition : Keeper_turn_disposition.t
    (** Typed operator-facing disposition SSOT.
          [severity / summary / next_action] are derived from this
          field at construction time. The wire-format string
          (previously [t.code]) is now [Keeper_turn_terminal.code t]. *)
  ; source : string
  ; severity : severity
  ; summary : string
  ; next_action : string option
  }

(** Wire-format accessor. Returns
    [Keeper_turn_disposition.to_wire t.disposition]. Use this when
    the caller needs the legacy string code (JSON serialisation,
    Otel_metric_store labels, dashboard chips). *)
val code : t -> string

val severity_to_string : severity -> string
val success : unit -> t
val of_code : ?source:string -> ?summary:string -> ?next_action:string -> string -> t

(** Typed constructor. Skips the wire→[Keeper_turn_disposition.t]
    decode step that [of_code] performs; useful for producers that
    have already committed to a typed disposition (e.g. wrapping an
    agent-core error code as [Provider_error (Agent_core_error _)] without losing
    the typed identity in an [Unknown { raw_error = _ }] fallback). *)
val of_disposition
  :  ?source:string
  -> ?summary:string
  -> ?next_action:string
  -> Keeper_turn_disposition.t
  -> t

val of_failure
  :  raw_error:string
  -> Agent_core.Error.t
  -> t

val to_json : t -> Yojson.Safe.t
val of_json :
  ?receipt_review:(Keeper_terminal_reason.effect_review_reason * string) ->
  Yojson.Safe.t -> t option
(** Effect-review rows carry an explicit reason in addition to the
    diagnostic code. Legacy codes alone do not establish a review.
    For older decisions, [receipt_review] supplies the reason and code
    from a receipt of the same trace and turn. An ambiguous action or
    mismatched diagnostic cannot establish a review. *)
