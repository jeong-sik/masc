(** Rate-limit evidence shared between Exact-output lanes and Keeper turns.

    An Exact-output lane slot is a runtime id, and that runtime already owns a
    process-local {!Runtime_candidate_backpressure.candidate} which the Keeper
    turn walk reads and writes. Exact lanes used to do neither: a 429 advanced
    only the one flow that received it, so every later Board Attention, HITL,
    Librarian or Workspace Curator call sent its full prompt to the same
    throttled slot first, took the same refusal, and only then reached the
    next slot.

    This module lets an Exact lane read that evidence before it freezes its
    candidate order, and write what its own flow observed back to the same
    cell. A slot resting on a rest MASC chose is demoted behind its siblings,
    never removed: a demoted slot still answers when the others cannot, and
    its answer clears the evidence. A slot whose provider
    stated a time is held: the lane does not call it before that time, and
    returns it with the time so a caller can tell a resting lane from a lane
    without slots (RFC-exact-lane-waits-for-a-stated-reset). *)

type held_slot =
  { slot_id : string
  ; until : float  (** The provider-stated time, Unix epoch seconds. *)
  }

type ordered =
  { lane : Runtime_exact_output_registry.resolved_lane
      (** The lane to walk. [selected_slots] holds only the HTTP slots that
          may be called now; [cli_slots] is carried verbatim. *)
  ; held_http : held_slot list
      (** The HTTP slots not to be called before their time, in declared
          order. *)
  }

val order : Runtime_exact_output_registry.resolved_lane -> ordered
(** Split the lane's HTTP slots at the wall clock of the call. A slot whose
    provider stated a time -- its quota scope's stated reset, or the end of
    its own usable Retry-After, whichever is later -- is held until then. A
    slot resting on a rest MASC chose -- a quota observation without a reset,
    or a rate limit inside the configured floor because it carried no usable
    Retry-After -- goes behind the slots nothing rests, keeping declaration
    (or operator preference) order inside each group. A slot id that names
    no runtime carries no evidence: it stays in place and is never held. CLI
    slots are not split here: [Keeper_lane_cli_oneshot.walk] reads the same
    standing before each dispatch. *)

val order_at :
  now:float ->
  Runtime_exact_output_registry.resolved_lane ->
  ordered
(** {!order} read at [now] instead of the wall clock. *)

val held_until :
  ordered ->
  cli:string Runtime_candidate_standing.exact_order ->
  float option
(** The earliest stated time when no declared slot of either kind may be
    called: [Some t] only when [ordered] leaves no HTTP slot and [cli] no CLI
    slot to walk, and at least one slot is held. A lane with nothing to walk
    and nothing held is not resting. [cli] is the order of
    [ordered.lane.cli_slots] read at the same time as [ordered]. *)

open Agent_core.Exact_output

val execute_flow_once :
  resolved:Runtime_exact_output_registry.resolved_lane ->
  ?seat:Llm_provider.Provider_admission.seat ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  clock:_ Eio.Time.clock ->
  before_measurement_dispatch:(flow_measurement_receipt -> (unit, 'callback_error) result) ->
  on_measurement_terminal:(flow_measurement_receipt -> (unit, 'callback_error) result) ->
  before_dispatch:(flow_attempt_receipt -> (unit, 'callback_error) result) ->
  before_advance:(failed:flow_candidate_failure -> next:flow_candidate_visit ->
                  (unit, 'callback_error) result) ->
  validate:(flow_success -> ('accepted, 'rejection) semantic_verdict) ->
  flow_attempt ->
  ( ('accepted, 'rejection) validated_flow_success
  , ('callback_error, 'rejection) validated_flow_error ) result
(** Run one HTTP flow. Publish each provider result on its frozen runtime
    before the consumer can reject an answer, stop the advance or cancel
    the next dispatch. A final execution failure is recorded on return.
    Only completed receipts have an observation time. Neither a preflight
    failure nor an unfinished visit supplies one. *)

module For_testing : sig
  val note_failure :
    resolved:Runtime_exact_output_registry.resolved_lane ->
    flow_attempt_receipt -> execution_error_cause -> unit
end
