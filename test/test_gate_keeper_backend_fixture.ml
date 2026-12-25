open Alcotest
open Masc

(* History in these fixtures holds media by reference; every agent, runtime
   config and projector here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

let stream_payload_exn
      ?(user_blocks = [])
      ?(attachments = [])
      ?turn_instructions
      ?surface_context
      ?(channel = "")
      ?(channel_user_id = "")
      ?(channel_user_name = "")
      ?(channel_workspace_id = "")
      ?(sender = Server_keeper_chat_request.Route_speaker)
      ~name
      ~message
      ()
  =
  let direct_message =
    match
      Keeper_invocation_contract.direct_message ~media_store:test_media_store
        ~keeper_name:name
        ~prompt:message
        ~direct_reply:true
        ?turn_instructions
        ?surface_context
        ~channel
        ~user_blocks
        ~attachments
        ()
    with
    | Ok message -> message
    | Error error ->
      fail (Keeper_invocation_contract.request_error_to_string error)
  in
  { Server_keeper_chat_request.name = name
  ; request_id =
      (match Keeper_owner.Chat_operation.Operation_id.of_string "kmsg-gate-test" with
       | Ok operation_id -> operation_id
       | Error detail -> fail detail)
  ; message
  ; user_blocks
  ; turn_instructions
  ; surface_context
  ; channel
  ; channel_user_id
  ; channel_user_name
  ; channel_workspace_id
  ; sender
  ; attachments
  ; direct_message
  ; admission_intent = Server_keeper_chat_request.Queue_only
  ; since_seq = Server_keeper_chat_replay.Whole_turn
  }

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end else
      Sys.remove path

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let string_contains haystack needle =
  let haystack_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then true
  else if needle_len > haystack_len then false
  else
    let rec loop index =
      if index + needle_len > haystack_len then false
      else if String.sub haystack index needle_len = needle then true
      else loop (index + 1)
    in
    loop 0

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let translate_agent_core_stream ?base_dir events =
  let redact_text text = text in
  (* [translate] persists model-generated media under [base_dir]; the
     unique temp dir keeps generated media from leaking across test runs. *)
  let cleanup, base_dir =
    match base_dir with
    | Some base_dir -> (Fun.id, base_dir)
    | None ->
        let base_dir = temp_base_path "gate-keeper-stream-bridge" in
        ((fun () -> try remove_tree base_dir with _ -> ()), base_dir)
  in
  Fun.protect ~finally:cleanup (fun () ->
    let occurrence_tracker = Keeper_stream_tool_accum.create () in
    let rec loop bridge_state acc = function
      | [] -> List.rev acc, bridge_state
      | event :: rest ->
          Keeper_stream_tool_accum.on_event occurrence_tracker event;
          let stream_scope =
            Keeper_stream_tool_accum.current_stream_scope occurrence_tracker
          in
          let translated =
            Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
              ~stream_scope bridge_state event
          in
          loop translated.bridge_state
            (List.rev_append translated.chat_events acc) rest
    in
    loop (Keeper_chat_agent_core_stream_bridge.empty_state ()) [] events)

let translate_agent_core_stream_events ?base_dir events =
  fst (translate_agent_core_stream ?base_dir events)

let has_stream_protocol_error events =
  List.exists
    (function
      | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
      | _ -> false)
    events

let stream_protocol_error_kinds events =
  List.filter_map
    (function
      | Keeper_chat_events.Agent_core_stream_protocol_error { kind; _ } ->
        Some (Keeper_chat_events.stream_protocol_error_kind_to_string kind)
      | _ -> None)
    events

(* The tests read a conversion failure as its sentence. *)
let to_agent_core_blocks ~media_store ~attachments blocks =
  Keeper_multimodal_input.to_agent_core_blocks ~media_store ~attachments blocks
  |> Result.map_error Keeper_multimodal_input.input_error_to_string

let stream_text_deltas events =
  List.filter_map
    (function Keeper_chat_events.Text_delta {text=text; _} -> Some text | _ -> None)
    events

let turn_stream ?(stored_attachments = fun _ -> []) ~base_dir ~keeper_name ~redaction ~publish () =
  let operation_id =
    match Keeper_owner.Chat_operation.Operation_id.of_string "kmsg-turn-stream" with
    | Ok operation_id -> operation_id
    | Error detail -> fail detail
  in
  Keeper_turn_stream.create ~base_path:base_dir ~keeper_name
    ~source:(Keeper_native_task_journal.Operation operation_id) ~redaction ~generation:0
    ~stored_attachments ~publish

let feed stream = List.iter (fun event ->
  let (_ : int) = Keeper_turn_stream.on_event stream event in ())
