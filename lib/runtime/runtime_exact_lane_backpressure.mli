(** Rate-limit evidence shared between Exact-output lanes and Keeper turns.

    An Exact-output lane slot is a runtime id, and that runtime already owns a
    process-local {!Runtime_candidate_backpressure.candidate} which the Keeper
    turn walk reads and writes. Exact lanes used to do neither: a 429 advanced
    only the one flow that received it, so every later Board Attention, HITL,
    Librarian or Workspace Curator call sent its full prompt to the same
    throttled slot first, took the same refusal, and only then reached the
    next slot.

    This module writes what an HTTP slot's flow observed back to that cell,
    so the walk's next order ({!Runtime_candidate_standing.split_exact})
    reads it. A slot resting on a rest MASC chose is demoted behind its
    siblings, never removed: a demoted slot still answers when the others
    cannot, and its answer clears the evidence. A slot whose provider stated
    a time is held: the lane does not call it before that time
    (RFC-exact-lane-waits-for-a-stated-reset). *)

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
