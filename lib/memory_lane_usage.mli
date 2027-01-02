(** Aggregate the existing Exact slot receipts of the memory lanes
    that keep no per-run journal. The working-context lane is separate. *)

type operation =
  | Read_range
  | Read_item_alone
  | Make_room
  | Molt
  | Plan_search
  | Classify
  | Pick_memories
  | Expand_question
  | Weigh_evidence

type status_group = Too_many_requests | Other_status

val http_refusal : Exact_lane_slot_observation.live -> status_group option
(** The HTTP refusal that this visit contributes to usage. Requires a
    failed, dispatched generation and its own non-success response.
    Pure projection. Reading it does not record or repeat the visit. *)

val observe : ?on_dispatch:(unit -> unit) -> operation -> (unit -> 'a) -> 'a
(** Scope to one producer's walk. Include earlier visits even when a later
    slot answers. A CLI dispatch invokes a local client. Only a complete
    report for that invocation supplies input and output. It supplies no
    separate cache fields. Unreported or partial counts supply no samples.
    An HTTP output stop uses the provider's reported counts, never the
    configured reserve. A held CLI did not run. Only bounded
    labels and counts leave this scope.
    [on_dispatch] hears each dispatched visit as these same receipts are
    counted at the end of the walk, including visits with no usage report.
    The observer must not block or raise.
    Results, exceptions and cancellation belong to the caller. *)

val current_labels : unit -> (string * string) list
(** Lane and operation of the enclosing {!observe} on this fiber. An
    admission wait is reported before the slot has an outcome. A caller
    outside a memory walk gets no labels, including on the same account. *)

val health_json : unit -> Yojson.Safe.t
(** Process-wide counters for the full operator health read. Only series
    with the closed label vocabulary of these producers are visible.
    Unlabelled startup cells and missing samples supply no rows.
    [http_refusals] breaks down a subset of failed HTTP visits by status
    group and usage coverage. Only a non-2xx generation response counts.
    A status assigned while decoding the body cannot supply this evidence.
    This subset never increases the number of visits.
    All families read the same store the OTLP exporter reads. *)
