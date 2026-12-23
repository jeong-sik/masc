(* What a turn does once a request it sent passes the input limit (RFC
   turn-rolls-over-when-one-turn-overflows-the-window, D8). *)
type past_input_limit =
  | Rolls_over
  | Runs_to_size_refusal

(* What an attempt has seen for the rollover (R2, R3, R7). *)
type answer =
  | No_answer_this_invocation
  | Answered_with of int option

type opening_answer =
  | Opening_not_answered
  | Opening_answered of int option

type opening =
  | Opening_not_composed
  | Opening_composed of
      { on_ledger : bool
      ; answer : opening_answer
      }

type rollover_watch =
  { mutable last_answer : answer
  ; mutable opening : opening
  }

let rollover_watch () = { last_answer = No_answer_this_invocation; opening = Opening_not_composed }

let watch_invocation_started watch = watch.last_answer <- No_answer_this_invocation

let watch_composed watch ~opens_turn ~on_ledger =
  match watch.opening, opens_turn with
  | Opening_not_composed, true ->
    watch.opening <- Opening_composed { on_ledger; answer = Opening_not_answered }
  | Opening_not_composed, false | Opening_composed _, (true | false) -> ()
;;

let watch_answered watch ~input_tokens =
  watch.last_answer <- Answered_with input_tokens;
  match watch.opening with
  | Opening_composed { on_ledger; answer = Opening_not_answered } ->
    watch.opening <- Opening_composed { on_ledger; answer = Opening_answered input_tokens }
  | Opening_composed { answer = Opening_answered _; _ } | Opening_not_composed -> ()
;;

let input_limit_of_provider_config (provider_config : Llm_provider.Provider_config.t) =
  match Llm_provider.Input_budget.of_provider_config provider_config with
  | Ok limit -> Some limit
  | Error err ->
    Log.Keeper.debug
      "input budget unavailable for %s: %s"
      provider_config.model_id
      (Llm_provider.Input_budget.error_to_string err);
    None
;;

let input_limit_of_runtime (runtime : Runtime_instance.t option) =
  match runtime with
  | Some { Runtime_instance.execution = Runtime_execution.Agent_core sealed; _ } ->
    input_limit_of_provider_config (Runtime_account_access.api_declaration sealed)
  | Some ({ Runtime_instance.execution = Runtime_execution.Acp _; _ } as runtime) ->
    (* An ACP agent reserves its own output, so the operator's declared
       window is the whole input limit. *)
    (match Runtime_instance.resolve_max_context_of_runtime runtime with
     | None -> None
     | Some (max_context_tokens, (_ : Runtime_instance.max_context_source)) ->
       (match
          Llm_provider.Input_budget.of_agent_window
            ~model_id:runtime.Runtime_instance.id
            ~max_context_tokens
        with
        | Ok limit -> Some limit
        | Error err ->
          Log.Keeper.debug
            "input budget unavailable for %s: %s"
            runtime.Runtime_instance.id
            (Llm_provider.Input_budget.error_to_string err);
          None))
  | Some
      { Runtime_instance.execution =
          Runtime_execution.(Codex_app_server _ | Claude_code _)
      ; _
      }
  | None -> None
;;

(* The rollover (RFC turn-rolls-over-when-one-turn-overflows-the-window,
   R1-R3, R7, D1, D8; #58097). A turn whose window already opens at its own
   boundary has nowhere to move, so it grows past the input limit until the
   provider refuses it. At a tool boundary, after the tool results and the
   checkpoint were saved, a turn on a lane with a continuation (a heartbeat
   cycle or a message operation) closes instead once the provider's count of
   the request it had just answered passes the active binding's declared limit;
   the next turn's first request shrinks what it carries while the message
   operation retains its checkpoint and stays open under the same operation id.
   The probe the turn brought decides first: a deferred result, a terminal tool
   or a wait for a receipt ends the turn as it does now. No count, no declared
   limit, or a count equal to the limit closes nothing. A sessionless input has
   no Keeper history and no next turn, and a run with no lane continuation has
   no next turn, so neither rolls over.

   A turn that continues a rolled-over one on the same runtime does not roll
   over again when its opening request read a ledger and still passed the
   limit: the turn-start rules shrank it as far as they can, and the next turn
   would open the same size (R7). Without a ledger at that request (a restart,
   another candidate) or after mid-attempt provider failover onto another
   runtime, the active binding's size signal never ran, so the turn rolls over
   once more (D7). *)
let closing_at_input_limit
      ~keeper_name
      ~runtime_id
      ?(active_runtime_id = fun () -> runtime_id)
      ~(request_input : Keeper_turn_continuity.request_input)
      ~(past_input_limit : past_input_limit)
      ~(continues : Keeper_turn_log_store.continuation)
      ~(input_limit : unit -> Llm_provider.Input_budget.t option)
      ~(watch : rollover_watch)
      (probe : Runtime_agent.cooperative_yield_probe option)
  : Runtime_agent.cooperative_yield_probe option
  =
  match request_input, past_input_limit, probe with
  | Keeper_turn_continuity.Sessionless _, (Rolls_over | Runs_to_size_refusal), (Some _ | None)
  | Keeper_turn_continuity.Keeper_history _, Runs_to_size_refusal, (Some _ | None)
  | Keeper_turn_continuity.Keeper_history _, Rolls_over, None -> probe
  | Keeper_turn_continuity.Keeper_history _, Rolls_over, Some probe ->
    let stayed_reported = ref false in
    let opened_past ~current_runtime_id limit =
      if not (String.equal current_runtime_id runtime_id)
      then None
      else
        match continues, watch.opening with
        | ( Keeper_turn_log_store.Continues_a_rolled_over_turn
          , Opening_composed { on_ledger = true; answer = Opening_answered (Some first) } ) ->
          if first > limit then Some first else None
        | ( Keeper_turn_log_store.Continues_a_rolled_over_turn
          , ( Opening_not_composed
            | Opening_composed { on_ledger = false; _ }
            | Opening_composed { on_ledger = true; answer = Opening_not_answered | Opening_answered None } ) )
        | Keeper_turn_log_store.No_rolled_over_turn, (Opening_not_composed | Opening_composed _) -> None
    in
    Some
      (fun boundary ->
         match probe boundary with
         | Ok
             (Runtime_agent.Yield
                ( Runtime_agent.Durable_stimulus_waiting
                | Runtime_agent.Terminal_tool_completed
                | Runtime_agent.Input_limit_passed _ ))
         | Error _ as decided -> decided
         | Ok Runtime_agent.Continue ->
           (match input_limit (), watch.last_answer with
            | Some limit, Answered_with (Some peak_tokens)
              when peak_tokens > Llm_provider.Input_budget.to_int limit ->
              let input_limit = Llm_provider.Input_budget.to_int limit in
              let current_runtime_id = active_runtime_id () in
              (match opened_past ~current_runtime_id input_limit with
               | Some first_tokens ->
                 if not !stayed_reported
                 then (
                   stayed_reported := true;
                   Log.Keeper.info ~keeper_name
                     "turn did not roll over again at input limit runtime=%s \
                      first_tokens=%d peak_tokens=%d input_limit=%d"
                     current_runtime_id first_tokens peak_tokens input_limit);
                 Ok Runtime_agent.Continue
               | None ->
                 Log.Keeper.info ~keeper_name
                   "turn rolled over at input limit runtime=%s peak_tokens=%d input_limit=%d"
                   current_runtime_id peak_tokens input_limit;
                 Ok
                   (Runtime_agent.Yield
                      (Runtime_agent.Input_limit_passed { peak_tokens; input_limit })))
            | Some _, Answered_with (Some _)
            | Some _, (Answered_with None | No_answer_this_invocation)
            | None, (Answered_with _ | No_answer_this_invocation) -> Ok Runtime_agent.Continue))
;;
