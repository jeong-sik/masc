module Evidence = Keeper_runtime_walk_evidence

type answer =
  { agent_core_turns : int
  ; selected_model : string option
  ; stop_reason : Runtime_agent.stop_reason
  ; has_text : bool
  ; completion : Keeper_execution_receipt.completion_contract_result
  ; actionable_signal : Keeper_contract_classifier.actionable_signal option
  }

type facts =
  { answer : answer option
  ; runtime : Runtime_observation.runtime_observation option
  ; last_candidate : int option
  ; walk : Evidence.t option
  ; deferred : Keeper_error_classify.degraded_retry option
  }

let none = { answer = None; runtime = None; last_candidate = None; walk = None; deferred = None }

type t = { mutable facts : facts }

let create () = { facts = none }
let facts t = t.facts

(* A lane that ends before any candidate also comes through here. *)
let on_walk t add =
  let walk = add (Option.value t.facts.walk ~default:Evidence.empty) in
  t.facts <- { t.facts with walk = Some walk }
;;

(* A candidate that was called and then failed is reported twice. *)
let reached t index =
  let last_candidate = Turn_fsm_laws.Lane.observe t.facts.last_candidate index in
  t.facts <- { t.facts with last_candidate }
;;

let candidate_called t ~index =
  reached t index;
  on_walk t Fun.id
;;

let candidate_failed t ~runtime_id ~index ~dispatch error =
  let failure = Evidence.observe_failure ~runtime_id ~attempt:index ~dispatch error in
  reached t index;
  on_walk t (fun walk -> { walk with Evidence.failures = walk.failures @ [ failure ] })
;;

let lane_ended t (error : Keeper_lane_walk.lane_terminal_error) =
  let terminal =
    Evidence.observe_terminal ~runtime_id:error.origin_runtime_id
      ~attempt:error.origin_attempt ~held:error.held ~checked_waits:error.checked_waits
      error.lane_error
  in
  on_walk t (fun walk -> { walk with Evidence.terminal })
;;

let lane_deferred t lane =
  let deferred = Some (Keeper_error_classify.degraded_retry_of_deferred_lane lane) in
  t.facts <- { t.facts with deferred }
;;

let runtime_observed t observation = t.facts <- { t.facts with runtime = Some observation }

let answered t ~has_text ~completion ~actionable_signal
      (run : Keeper_turn_driver.named_run_result) =
  let { Runtime_agent.turns; stop_reason; runtime_observation; _ } = run.run_result in
  let selected_model =
    Option.bind runtime_observation (fun observation ->
      observation.Runtime_observation.selected_model)
  in
  t.facts <-
    { t.facts with
      answer =
        Some
          { agent_core_turns = turns
          ; selected_model
          ; stop_reason
          ; has_text
          ; completion
          ; actionable_signal
          }
    ; runtime = runtime_observation
    ; last_candidate = Some run.lane_attempt_index
    }
;;
