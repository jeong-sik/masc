module Hooks = Agent_core.Hooks
module Progress = Keeper_checkpoint_progress
module Wire = Llm_provider.Request_wire_observer

type t =
  { progress : Progress.t
  ; tool_result_saves_before : int
  ; mutable composed : Keeper_request_composition.composed option
  ; mutable carried_retained_results : bool
  ; mutable preparing_turn : int option
  ; mutable serialized : (int * Wire.observation) option
  ; mutable answered_turn : int option
  ; mutable saved_turn : int option
  }

let create progress =
  { progress
  ; tool_result_saves_before = Progress.tool_result_saves progress
  ; composed = None
  ; carried_retained_results = false
  ; preparing_turn = None
  ; serialized = None
  ; answered_turn = None
  ; saved_turn = None
  }
;;

let composing t = t.composed <- None
let composed t request = t.composed <- Some request
let carried_retained_results t = t.carried_retained_results <- true

let serialized t body =
  t.serialized <- Option.map (fun turn -> turn, body) t.preparing_turn
;;

let watch_run t ~on_answered (config : Runtime_agent.config) =
  let preparing = Hooks.on_before_turn (fun ~turn -> t.preparing_turn <- Some turn) in
  let answered =
    Hooks.on_after_turn (fun ~turn _ ->
      t.answered_turn <- Some turn;
      on_answered ())
  in
  let configured = Option.value config.hooks ~default:Hooks.empty in
  let hooks =
    Hooks.compose ~outer:preparing ~inner:(Hooks.compose ~outer:configured ~inner:answered)
  in
  { config with hooks = Some hooks }
;;

let watch_saves t sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
  let before = Progress.assistant_saves t.progress in
  let saved = Progress.observe_sink t.progress sink snapshot in
  (match saved, snapshot.stage with
   (* A sink that skipped a stale snapshot also returns [Ok]; the count moves
      only for a write that reached the checkpoint. The turn is the one just
      answered: the counts are not turn numbers. *)
   | Ok (), Agent_core.Agent.After_assistant_collected
     when Progress.assistant_saves t.progress > before -> t.saved_turn <- t.answered_turn
   | ( (Ok () | Error _)
     , ( Agent_core.Agent.After_assistant_collected | After_input_wait_changed
       | After_tool_results_appended | After_context_injection
       | After_rejected_response_dropped ) ) -> ());
  saved
;;

let history_behind t (body : Wire.observation) =
  Option.bind t.composed (fun (request : Keeper_request_composition.composed) ->
    match body.message_rows with
    | None -> Some request.history
    | Some _ -> if Wire.matches_input body request.wire then Some request.history else None)
;;

let answered_turn t = t.answered_turn

let tool_results_saved t =
  Progress.tool_result_saves t.progress > t.tool_result_saves_before
;;

let may_ask_again_after_tools t ~is_current ~turn =
  t.preparing_turn = Some turn && tool_results_saved t && is_current ~turn
;;

let answered_with_retained_results t result =
  match (result : (Runtime_agent.run_result, _) result) with
  | Ok { stop_reason = Completed { provider_turn_ordinal = turn }; _ } ->
    t.carried_retained_results
    && t.answered_turn = Some turn
    && t.saved_turn = Some turn
  | Ok { stop_reason = Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _; _ }
  | Error _ -> false
;;

let reply_request t ~evidence result =
  match (result : (Runtime_agent.run_result, _) result) with
  | Ok { stop_reason = Completed { provider_turn_ordinal = turn }; response; _ } ->
    (match t.serialized, evidence with
     | Some (serialized_turn, wire), Some evidence
       when serialized_turn = turn
            && response.stop_reason <> Agent_core.Types.StopToolUse ->
       Keeper_attempt_request_evidence.reply_request ~provider_turn:turn ~wire evidence
     | (Some _ | None), (Some _ | None) -> None)
  | Ok { stop_reason = Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _; _ }
  | Error _ -> None
;;
