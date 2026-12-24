module Journal = Keeper_chat_event_log
module Scan = Private_jsonl_scan

type t =
  | Text of string
  | Nothing_written
  | No_journal

(* One locked read's rows. Nine of ten closing texts start within it. *)
let rows_per_read = 256

(* The journal is read back from its last row, so a block's stop comes first
   and its start last. *)
type reading =
  | Between_blocks
  | In_block of string list (* The deltas read so far, in the order written. *)

let written deltas =
  let text = String.concat "" deltas in
  if String.equal (String.trim text) "" then None else Some text
;;

let back reading row =
  match row with
  | Error detail -> Scan.Stop (Error detail)
  | Ok (event : Keeper_chat_events.keeper_chat_event) ->
    (match event with
     | Agent_core_content_block_stop _ -> Scan.Continue (In_block [])
     | Text_delta { text; _ } ->
       (match reading with
        | In_block later -> Scan.Continue (In_block (text :: later))
        | Between_blocks -> Scan.Continue Between_blocks)
     | Agent_core_content_block_start _ ->
       (match reading with
        | Between_blocks -> Scan.Continue Between_blocks
        | In_block deltas ->
          (match written deltas with
           | Some text -> Scan.Stop (Ok (Text text))
           | None -> Scan.Continue Between_blocks))
     | Tool_call_start _ | Native_tool_start _ -> Scan.Stop (Ok Nothing_written)
     | Run_started _
     | Batch_bound _
     | Text_message_start _
     | Text_message_end
     | External_effect_completed _
     | Run_finished _
     | Event_error _
     | Reply_details _
     | Continuation_checkpoint _
     | Agent_core_stream_connected
     | Provider_retry_observed _
     | Agent_core_runtime_attempt_started _
     | Agent_core_stream_message_start _
     | Agent_core_stream_message_delta _
     | Agent_core_stream_message_stop _
     | Agent_core_stream_ping
     | Model_content_activity _
     | Agent_core_thinking_delta _
     | Agent_core_thinking_snapshot _
     | Agent_core_thinking_signature_delta _
     | Agent_core_media_delta _
     | Agent_core_stream_protocol_error _
     | Tool_call_admitted _
     | Tool_call_args _
     | Tool_call_args_snapshot _
     | Tool_call_end _
     | Native_tool_end _
     | Native_tool_progress _
     | Tool_approval_requested _
     | Tool_approval_settled _
     | Tool_result_ready _
     | Tool_transcript_committed _
     | Link_block _
     | Attachment_emitted _
     | Image_block _
     | Status_block _
     | Audio_block _
     | Tool_context_block _ -> Scan.Continue reading)
;;

let decode ~at row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error _ -> Error (Printf.sprintf "the row at byte %d is not JSON" at)
  | json ->
    (match Journal.journaled_event_of_json json with
     | Ok { event; _ } -> Ok event
     | Error failure ->
       Error (Printf.sprintf "the row at byte %d: %s" at (Journal.decode_failure_to_string failure)))
;;

(* What the journals read last held, by the version of the file. The journal of
   a finished turn is written no more, and a page of the feed reads fifty. *)
let kept : t File_version_cache.Strict.t = File_version_cache.Strict.create ~max_entries:1024 ()

let read ~base_path ~keeper_name ~turn_ref =
  let path = Journal.turn_journal_path ~base_dir:base_path ~keeper_name ~turn_ref in
  File_version_cache.Strict.load_lstat_regular kept path ~decode:(fun () ->
    match
      Scan.fold_back_from_end_decoded path ~rows_per_read ~decode ~init:Between_blocks ~f:back
    with
    | Ok None -> Ok No_journal
    | Ok (Some (Scan.Reached_end (Between_blocks | In_block _))) -> Ok Nothing_written
    | Ok (Some (Scan.Stopped closing)) -> closing
    | Error error -> Error (Scan.error_to_string error))
;;
