module Transcript = Server_keeper_operation_transcript

let blocks_of_reply ~reply ~turn_outcome media =
  let status kind =
    Some (Keeper_chat_blocks.Status { kind } :: Option.value media ~default:[])
  in
  let words_beside_media () =
    Option.map (fun media -> Keeper_chat_blocks.parse_text_to_blocks reply @ media) media
  in
  match (turn_outcome : Keeper_turn_outcome.t) with
  | Continuation_checkpoint -> status Keeper_chat_blocks.Continuation_checkpoint
  | Awaiting_gate_approval ->
    if String.trim reply = ""
    then status Keeper_chat_blocks.Awaiting_gate_approval
    else words_beside_media ()
  | Visible_reply -> words_beside_media ()
  | Input_restart | Terminal_effect_settled | Handed_to_next_turn | No_visible_reply -> media
;;

let shows_nothing ~reply ~turn_outcome blocks =
  match (turn_outcome : Keeper_turn_outcome.t), blocks with
  | (Visible_reply | No_visible_reply), Some _ -> false
  | Visible_reply, None -> String.trim reply = ""
  | No_visible_reply, None -> true
  | ( ( Continuation_checkpoint
      | Input_restart
      | Terminal_effect_settled
      | Awaiting_gate_approval
      | Handed_to_next_turn )
    , _ ) -> false
;;

type kept =
  | Answer of string
  | Row_without_answer of string
  | Words_before_waiting of string
  | Tool_calls_only

let kept_of_reply ~waits ~turn_outcome ~reply =
  let words = if String.trim reply = "" then None else Some reply in
  if waits
  then (
    match (turn_outcome : Keeper_turn_outcome.t), words with
    | Awaiting_gate_approval, Some words -> Words_before_waiting words
    | Awaiting_gate_approval, None
    | ( ( Continuation_checkpoint
        | Input_restart
        | Terminal_effect_settled
        | Handed_to_next_turn
        | Visible_reply
        | No_visible_reply )
      , _ ) -> Tool_calls_only)
  else (
    match (turn_outcome : Keeper_turn_outcome.t), words with
    | Visible_reply, Some words -> Answer words
    | (Continuation_checkpoint | Awaiting_gate_approval), Some words ->
      Row_without_answer words
    | (Visible_reply | Continuation_checkpoint | Awaiting_gate_approval), None
    | No_visible_reply, _ -> Row_without_answer ""
    (* A tool that delivered the reply owns it, whatever the model said beside
       the call. A restarted request runs again from its input, and a request
       that goes to the Keeper's next turn is answered there. *)
    | (Terminal_effect_settled | Input_restart | Handed_to_next_turn), _ -> Tool_calls_only)
;;

type t =
  { base_path : string
  ; keeper_name : string
  ; request_id : (Keeper_chat_delivery_identity.Request_id.t, string) result
  ; run : (Transcript.run, string) result
  ; surface : Surface_ref.t
  ; conversation_id : string option
  }

let create ~base_path ~keeper_name ~operation_id ~surface ~conversation_id =
  let run =
    let open Result.Syntax in
    let* pending =
      Keeper_direct_gate_continuation.pending ~base_path ~keeper_name ~operation_id
    in
    let+ native_call =
      Keeper_owner_registry.direct_native_call ~base_path ~keeper_name ~operation_id
      |> Result.map_error Keeper_owner_registry.command_error_to_string
    in
    Transcript.run_of_claim ~pending ~native_call
  in
  { base_path
  ; keeper_name
  ; request_id =
      Keeper_chat_delivery_identity.Request_id.of_string
        (Keeper_chat_operation.Operation_id.to_string operation_id)
  ; run
  ; surface
  ; conversation_id
  }
;;

let request_id t = t.request_id

(* What the reader of the stream saw of the run, by how it ended. *)
let stream_lifecycle : Transcript.settlement -> Keeper_chat_store.stream_lifecycle_event list option
  = function
  | Transcript.Reply _ | Transcript.Words_before_waiting _ ->
    Some [ Run_started; Text_message_start; Text_message_end; Run_finished ]
  | Transcript.Request_failed _ ->
    Some [ Run_started; Text_message_start; Text_message_end; Run_error ]
  | Transcript.Runtime_deferred -> None
;;

let write t ?blocks ?turn_ref ?reply_capture ~tool_calls settlement =
  let open Result.Syntax in
  let turn_ref =
    match turn_ref with
    | Some _ -> turn_ref
    | None -> Keeper_turn_preview_owner.current_turn_ref ()
  in
  let* run = t.run in
  let* operation_id = t.request_id in
  Transcript.persist ~base_dir:t.base_path ~keeper_name:t.keeper_name ~operation_id ~run
    ~settlement ~tool_calls ~surface:t.surface ?conversation_id:t.conversation_id ?blocks
    ?turn_ref ?reply_capture ?stream_lifecycle:(stream_lifecycle settlement) ()
;;

let committed_tool_events t tool_calls =
  let open Result.Syntax in
  let* run = t.run in
  let* operation_id = t.request_id in
  Transcript.committed_tool_events ~base_dir:t.base_path ~keeper_name:t.keeper_name
    ~operation_id ~run tool_calls
;;
