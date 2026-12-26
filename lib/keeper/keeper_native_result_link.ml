module Context = Agent_core.Context
module Types = Agent_core.Types

type t = { call_id : string; turn : int }

let key = "keeper_open_native_request"

let clear (checkpoint : Agent_core.Checkpoint.t) =
  match Context.get_session checkpoint.context key with
  | None -> checkpoint
  | Some _ ->
    let context = Context.copy checkpoint.context in
    Context.delete_session context key;
    { checkpoint with context }
;;

let rec requests_tool = function
  | [] -> false
  | [ (message : Types.message) ] ->
    message.role = Types.Assistant
    && List.exists
         (function
           | Types.ToolUse _ -> true
           | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
           | ToolResult _ | Image _ | Document _ | Audio _ -> false)
         message.content
  | _ :: rest -> requests_tool rest
;;

let wrap ~trace_id ~call_id sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
  let checkpoint = snapshot.checkpoint in
  let stored =
    match snapshot.stage with
    | After_assistant_collected when requests_tool checkpoint.messages ->
      (* Only the host knows this call's journal. Do not inherit this key
         from a restored context, or put it on the live agent. *)
      let context = Context.copy checkpoint.context in
      Context.set_session context key
        (`List [ `String trace_id; `String call_id; `Int checkpoint.turn_count ]);
      { checkpoint with context }
    | After_assistant_collected | After_context_injection | After_input_wait_changed
    | After_rejected_response_dropped | After_tool_results_appended -> clear checkpoint
  in
  sink { snapshot with checkpoint = stored }
;;

let read (checkpoint : Agent_core.Checkpoint.t) =
  match Context.get_session checkpoint.context key with
  | None -> Ok None
  | Some (`List [ `String trace_id; `String call_id; `Int count ])
    when String.equal checkpoint.session_id trace_id
         && checkpoint.turn_count = count && count > 0 ->
    (* Core advances the checkpoint counter after collecting the response.
       The journal numbers the invocations by the turn that asked. *)
    Ok (Some { call_id; turn = count - 1 })
  | Some _ -> Error "the native result reference does not identify this checkpoint"
;;
