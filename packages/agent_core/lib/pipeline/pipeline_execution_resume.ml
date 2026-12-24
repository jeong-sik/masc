open Types
open Result_syntax

let tool_use_ids blocks =
  List.filter_map
    (function
      | ToolUse { id; _ } -> Some id
      | Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolReference _ | ToolResult _
      | Image _
      | Document _
      | Audio _ -> None)
    blocks
;;

let tool_result_ids blocks =
  List.filter_map
    (function
      | ToolResult { tool_use_id; _ } -> Some tool_use_id
      | Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | ToolReference _
      | Image _
      | Document _
      | Audio _ -> None)
    blocks
;;

let last_tool_turn messages =
  let rec find messages_after_rev = function
    | [] -> None
    | message :: rest ->
      (match message.role with
       | Assistant ->
         let tool_blocks =
           List.filter
             (function
               | ToolUse _ -> true
               | Text _
               | Thinking _
               | ReasoningDetails _
               | RedactedThinking _
               | ToolReference _ | ToolResult _
               | Image _
               | Document _
               | Audio _ -> false)
             message.content
         in
         (match tool_blocks with
          | [] -> None
          | tool_blocks -> Some (tool_blocks, tool_use_ids tool_blocks, messages_after_rev))
       | System | User | Tool -> find (message :: messages_after_rev) rest)
  in
  find [] (List.rev messages)
;;

let recovered_tool_results messages_after =
  List.find_map
    (fun (message : Types.message) ->
       let results =
         List.filter
           (function
             | ToolReference _ | ToolResult _ -> true
             | Text _
             | Thinking _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | Image _
             | Document _
             | Audio _ -> false)
           message.content
       in
       match results with
       | [] -> None
       | results -> Some results)
    messages_after
;;

(* The restored blocks re-enter the tool path as provider blocks, as a fresh
   turn's response and tool outputs do. *)
let wire_blocks agent blocks =
  History.to_wire_blocks agent.Agent_types.media_store blocks
  |> Result.map_error (fun error -> Error.Media error)
;;

type settled_replay =
  | Replay_tools_settled of
      { tool_uses : Llm_provider.Types.content_block Nonempty.t
      ; tool_results : Llm_provider.Types.content_block list
      }
  | Replay_all_admission_refused of Types.message
  | Replay_terminal of Types.message

let has_refused_admission (admission : Execution_provider_response_snapshot.admission) =
  admission.unavailable_names <> [] || admission.unreadable <> []
;;

let response_has_no_tool_use (response : Types.api_response) =
  tool_use_ids response.content = []
;;

type settled_tool_authority =
  | All_pre_tool_use_blocked
  | Durable_invocations of Execution_agent_scope.invocation_authority list

let settled_tool_authority = function
  | [] -> All_pre_tool_use_blocked
  | invocations -> Durable_invocations invocations
;;

type response_kind = Tool_response | Terminal_response

let response_kind (response : Types.api_response) =
  match response.stop_reason with
  | Types.StopToolUse -> Ok Tool_response
  | Types.UnmatchedToolCalls | Types.Unknown _ ->
    Error
      (Error.Agent
         (Error.UnrecognizedStopReason
            { reason = Types.stop_reason_to_string response.stop_reason }))
  | Types.EndTurn | Types.MaxTokens | Types.StopSequence | Types.Refusal | Types.ContentFilter
  | Types.RepetitionTruncation | Types.PauseTurn | Types.Compaction
  | Types.ContextWindowExceeded -> Ok Terminal_response
;;

let last_assistant_message messages =
  List.fold_left
    (fun acc (message : Types.message) ->
       match message.role with
       | Assistant -> Some message
       | System | User | Tool -> acc)
    None
    messages
;;

(* Classify a [Closed Succeeded] turn resumed under a still-[Running] root. The
   turn's effects are durably settled (the journal rejects closing a node with
   open children), so resume surfaces the settled outcome rather than
   re-executing. A completed tool turn — its ToolResults already recovered into
   the restored After_tool_results_appended checkpoint — continues the run loop;
   a terminal turn (final assistant response, no pending tool calls) completes the
   run. A tool turn whose recovered results do not match its restored ToolUse
   checkpoint stays an error (fail-closed on inconsistent topology). *)
let classify_settled
      agent
      ~(response : Types.api_response)
      ~(admission : Execution_provider_response_snapshot.admission)
  =
  let* kind = response_kind response in
  match kind with
  | Terminal_response ->
    (match last_assistant_message agent.Agent_types.state.messages with
     | Some message -> Ok (Replay_terminal message)
     | None ->
       Error
         (Error.Internal
            "durable execution resume settled terminal turn has no restored assistant \
             message"))
  | Tool_response ->
    (match last_tool_turn agent.Agent_types.state.messages with
     | None when response_has_no_tool_use response && has_refused_admission admission ->
       (match last_assistant_message agent.Agent_types.state.messages with
        | Some message -> Ok (Replay_all_admission_refused message)
        | None ->
          Error
            (Error.Internal
               "durable execution resume settled admission-refused tool turn has no \
                restored assistant message"))
     | None ->
       Error
         (Error.Agent
            (Error.UnrecognizedStopReason
               { reason = "StopToolUse resume checkpoint restored no ToolUse message" }))
     | Some (tool_blocks, expected_ids, messages_after) ->
       let* tool_blocks = wire_blocks agent tool_blocks in
       let* tool_blocks =
         match Nonempty.of_list tool_blocks with
         | Some tool_blocks -> Ok tool_blocks
         | None ->
           Error
             (Error.Internal
                "durable execution resume settled tool turn restored no ToolUse blocks")
       in
       (match recovered_tool_results messages_after with
        | Some tool_results when tool_result_ids tool_results = expected_ids ->
          let+ tool_results = wire_blocks agent tool_results in
          Replay_tools_settled { tool_uses = tool_blocks; tool_results }
        | Some _ ->
          Error
            (Error.Internal
               "durable execution resume settled turn ToolResult identities differ from the \
                restored ToolUse checkpoint")
        | None ->
          Error
            (Error.Internal
               "durable execution resume settled tool turn is missing its recovered \
                ToolResults")))
;;

let validate_collected_counter agent ~turn =
  if agent.Agent_types.state.turn_count = turn + 1
  then Ok ()
  else
    Error
      (Error.Internal
         "restored checkpoint turn counter differs from the owning durable turn")
;;

(* Both restored frontiers bypass fresh input and provider collection.
   Report the work of this invocation without fabricating progress times
   or repeating hooks. Trace finalization still owns the terminal result. *)
let enter_collected_turn agent ~turn =
  let* () = validate_collected_counter agent ~turn in
  let current = Option.map
      (fun (s : Agent_lifecycle.lifecycle_snapshot) -> s.status)
      (Agent_types.lifecycle_snapshot agent) in
  match
    Agent_lifecycle_laws.Recovery.route ( = ) Agent_lifecycle.is_terminal
      Ready Running current
  with
  | None -> Error (Error.Internal "cannot restore a turn after lifecycle termination")
  | Some reports ->
    List.iter (fun status -> Agent_types.set_lifecycle agent status) reports;
    Ok ()
;;

let validate_terminal_checkpoint
      agent
      ~(response : Types.api_response)
      (message : Types.message)
      invocations
  =
  match invocations with
  | _ :: _ ->
    Error
      (Error.Internal
         "durable execution resume terminal turn contains persisted tool invocations")
  | [] ->
    let* restored_content = wire_blocks agent message.content in
    (* Materialization checks that restored media exist and match their
       references. Compare byte identity because valid base64 spellings can
       differ while all other block data must stay exact. *)
    let reference blocks =
      History.reference_of_wire_blocks blocks
      |> Result.map_error (fun error -> Error.Media error)
    in
    let* response_content = reference response.content in
    let* restored_content = reference restored_content in
    if response_content = restored_content
    then Ok ()
    else
      Error
        (Error.Internal
           "persisted provider response content differs from the restored terminal checkpoint")
;;

(* Idempotent completed boundary: the turn is already [Closed Succeeded] under a
   still-[Running] root (crash between the provider close, the turn close, and the
   root finish of a fully-settled turn). Complete any interrupted [close_success]
   (close the still-open turn), then surface the already-settled turn outcome so
   the run loop advances exactly as the un-crashed run would have — replaying the
   settled results without re-executing effects and without aborting the root as
   Failed. [tools_settled] is the completed-tool-turn outcome; [terminal] wraps
   the reconstructed final assistant response. *)
let run_settled agent boundary ~turn ~all_pre_tool_use_blocked ~tools_settled ~terminal =
  let* { Execution_provider_response_snapshot.response; admission } =
    Pipeline_execution_scope.settled_response boundary
  in
  let* replay = classify_settled agent ~response ~admission in
  match replay with
  | Replay_tools_settled { tool_uses; tool_results } ->
    let* () =
      Pipeline_terminal_tool.validate_response_tool_uses
        ~response
        ~tool_uses:(Nonempty.to_list tool_uses)
    in
    let* invocations = Pipeline_execution_scope.settled_invocations boundary in
    let* outcome =
      match settled_tool_authority invocations with
      | All_pre_tool_use_blocked -> Ok all_pre_tool_use_blocked
      | Durable_invocations invocations ->
        tools_settled ~response ~turn ~invocations ~tool_results tool_uses
    in
    let+ () = Pipeline_execution_scope.finalize_settled boundary in
    outcome
  | Replay_all_admission_refused message ->
    let* invocations = Pipeline_execution_scope.settled_invocations boundary in
    let* () = validate_terminal_checkpoint agent ~response message invocations in
    let+ () = Pipeline_execution_scope.finalize_settled boundary in
    all_pre_tool_use_blocked
  | Replay_terminal message ->
    let* invocations = Pipeline_execution_scope.settled_invocations boundary in
    let* () = validate_terminal_checkpoint agent ~response message invocations in
    let outcome = terminal response in
    let+ () = Pipeline_execution_scope.finalize_settled boundary in
    outcome
;;

let run
      agent
      execution
      ~turn
      ~execute
      ~settled_before_checkpoint
      ~all_pre_tool_use_blocked
      ~already_settled
      ~pending_terminal
  =
  let outcome =
    let* { Execution_provider_response_snapshot.response; admission } =
      Pipeline_execution_scope.provider_response execution
    in
    let* kind = response_kind response in
    (* The persisted reason owns dispatch, as on the fresh output path.
       ToolUse content in a terminal response does not authorize effects. *)
    let restore_terminal () =
      match last_assistant_message agent.Agent_types.state.messages with
      | None ->
        Error
          (Error.Internal
             "durable execution resume terminal turn has no restored assistant message")
       | Some message ->
         let* invocations = Pipeline_execution_scope.invocations execution in
         let* () = validate_terminal_checkpoint agent ~response message invocations in
         (match Pipeline_execution_scope.provider execution with
          | Some provider ->
            Execution_context.with_provider_attempt provider
              (fun () -> pending_terminal ~turn ~admission response)
          | None ->
            Error
              (Error.Internal "durable execution resume lost its provider authority"))
    in
    let restore_tool_turn (tool_blocks, expected_ids, messages_after) =
      let* tool_blocks = wire_blocks agent tool_blocks in
      let* () =
        Pipeline_terminal_tool.validate_response_tool_uses
          ~response
          ~tool_uses:tool_blocks
      in
      (match recovered_tool_results messages_after with
       | None ->
         (match Nonempty.of_list tool_blocks with
          | None ->
            Error
              (Error.Internal
                 "durable execution resume restored an empty ToolUse checkpoint")
          | Some tool_blocks ->
            (match Pipeline_execution_scope.provider execution with
             | None ->
               Error
                 (Error.Internal "durable execution resume lost its provider authority")
             | Some provider ->
               Execution_context.with_provider_attempt provider (fun () ->
                 let* persisted =
                   Pipeline_execution_scope.settled_invocations_with_results execution
                 in
                 let settled_places =
                   List.map
                     (fun (settled : Execution_agent_scope.settled_invocation) ->
                        Tool_contract.Invocation.planned_index settled.authority.invocation)
                     persisted
                 in
                 (* The calls of the response decide. A call that was never
                    opened has no invocation to ask about. The executor does
                    not repeat a call that has a result or was started. *)
                 match
                   Tool_batch_laws.Recovery.next_step
                     (Nonempty.to_list tool_blocks)
                     settled_places
                 with
                 | Tool_batch_laws.Recovery.Run_batch ->
                   execute
                     ~response
                     ~admission
                     ~has_recorded_result:(not (List.is_empty persisted))
                     tool_blocks
                 | Tool_batch_laws.Recovery.Replay ->
                   let invocations =
                     List.map
                       (fun (settled : Execution_agent_scope.settled_invocation) ->
                          settled.authority)
                       persisted
                   in
                   let tool_results =
                     List.map
                       (fun (settled : Execution_agent_scope.settled_invocation) ->
                          settled.result)
                       persisted
                   in
                   settled_before_checkpoint
                     ~response
                     ~admission
                     ~turn
                     ~invocations
                     ~tool_results
                     tool_blocks)))
       | Some tool_results when tool_result_ids tool_results = expected_ids ->
         let* tool_results = wire_blocks agent tool_results in
         let* settled = Pipeline_execution_scope.invocations_settled execution in
         if settled
         then (
           match Nonempty.of_list tool_blocks with
           | Some tool_blocks ->
             let* invocations = Pipeline_execution_scope.invocations execution in
             (match settled_tool_authority invocations with
              | All_pre_tool_use_blocked -> Ok all_pre_tool_use_blocked
              | Durable_invocations invocations ->
                already_settled
                  ~response
                  ~turn
                  ~invocations
                  ~tool_results
                  tool_blocks)
           | None ->
             Error
               (Error.Internal
                  "durable execution resume restored an empty ToolUse checkpoint"))
         else
           Error
             (Error.Internal
                "durable execution resume checkpoint contains ToolResults but journal \
                 settlement is incomplete")
       | Some _ ->
         Error
           (Error.Internal
              "durable execution resume ToolResult identities differ from the restored \
               ToolUse checkpoint"))
    in
    match kind with
    | Terminal_response -> restore_terminal ()
    | Tool_response ->
      (match last_tool_turn agent.Agent_types.state.messages with
       | Some restored -> restore_tool_turn restored
       | None when response_has_no_tool_use response && has_refused_admission admission ->
         (match last_assistant_message agent.Agent_types.state.messages with
          | None ->
            Error
              (Error.Internal
                 "durable execution resume admission-refused tool turn has no restored \
                  assistant message")
          | Some message ->
            let* invocations = Pipeline_execution_scope.invocations execution in
            let* () = validate_terminal_checkpoint agent ~response message invocations in
            Ok all_pre_tool_use_blocked)
       | None ->
         Error
           (Error.Agent
              (Error.UnrecognizedStopReason
                 { reason =
                     "StopToolUse resume checkpoint restored no ToolUse message" })))
  in
  match outcome with
  | Error _ as error -> error
  | Ok outcome ->
    Pipeline_execution_scope.close_success execution |> Result.map (fun () -> outcome)
;;

(* The identity of the provider turn about to run. [resumed] is what the durable
   turn frontier held; [turn] is the one zero-based ordinal every producer for
   that turn reads. *)
type frontier =
  { resumed : Pipeline_execution_scope.resumed
  ; turn : int
  }

let frontier_ordinal frontier = frontier.turn

(* The one place the provider turn ordinal is produced. [Fresh] reads the turn
   about to run from agent state; [Active] reads the durable turn the crashed
   run opened, so the resumed turn is traced under the exact ordinal that run
   used (#2709); [Settled] also reads the owning turn's canonical ordinal.
   Consumes the one-shot resume
   flag, so the caller resolves exactly once per turn, before any span or
   record names the turn. Fails closed on inconsistent restored topology. *)
let resolve agent =
  let* resumed =
    if Execution_context.take_resume_once ()
    then Pipeline_execution_scope.resume_current (Execution_context.agent_scope ())
    else Ok Pipeline_execution_scope.Fresh
  in
  let+ turn =
    match resumed with
    | Pipeline_execution_scope.Fresh ->
      Ok (Agent_turn.provider_turn_ordinal agent.Agent_types.state)
    | Pipeline_execution_scope.Active execution ->
      Ok (Pipeline_execution_scope.turn_ordinal execution)
    | Pipeline_execution_scope.Settled boundary ->
      Ok (Pipeline_execution_scope.settled_turn_ordinal boundary)
  in
  { resumed; turn }
;;

(* Dispatch one pipeline turn against the durable-execution scope, under the
   identity {!resolve} produced: [Active] resumes an in-progress turn/provider
   via {!run}; [Settled] surfaces an already-settled boundary via {!run_settled};
   [Fresh] runs a new turn via [fresh]. Every continuation receives the same
   [turn]; none re-derives it from mutable agent state. *)
let dispatch
      agent
      { resumed; turn }
      ~execute
      ~tools_settled_before_checkpoint
      ~tools_settled
      ~all_pre_tool_use_blocked
      ~pending_terminal
      ~terminal
      ~fresh
  =
  match resumed with
  | Pipeline_execution_scope.Active execution ->
    let* () = enter_collected_turn agent ~turn in
    run
      agent
      execution
      ~turn
      ~execute:(execute ~turn)
      ~settled_before_checkpoint:tools_settled_before_checkpoint
      ~all_pre_tool_use_blocked
      ~already_settled:tools_settled
      ~pending_terminal
  | Pipeline_execution_scope.Settled boundary ->
    let* () = enter_collected_turn agent ~turn in
    run_settled agent boundary ~turn ~all_pre_tool_use_blocked ~tools_settled ~terminal
  | Pipeline_execution_scope.Fresh -> fresh ~turn
;;
