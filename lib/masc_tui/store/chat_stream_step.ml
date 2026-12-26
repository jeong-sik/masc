open Masc_tui_protocol
module B = Chat_stream_buffer

type run =
  | Queued
  | Starting
  | Under_way
  | Over

type update = B.t -> B.t

type t =
  | Nothing
  | Note of { operation_id : string option; update : update }
  | Bind of { member_id : string; execution_id : string }
  | Move of {
      operation_id : string option;
      run : run;
      control_token : string option;
      update : B.t -> B.t option;
    }

let note operation_id update = Note { operation_id; update }

let move ?control_token run operation_id update =
  Move { operation_id; run; control_token; update = (fun b -> Some (update b)) }

let from_response operation_id update =
  Move { operation_id; run = Under_way; control_token = None; update }

let run_of_state : Keeper_chat_operation.State_name.t -> run = function
  | Queued -> Queued
  | Running -> Starting
  | Succeeded | Failed | Cancelled -> Over

let nonblank text =
  match String.trim text with "" -> None | text -> Some text

let media_image ~mime_type ~url ~attachment_id =
  let path =
    match Option.bind url nonblank with
    | Some _ as url -> url
    | None ->
        Option.map Wire_attachment.attachment_path (Option.bind attachment_id nonblank)
  in
  Option.map
    (fun media_path : Wire_chat_history.retained_image ->
      {
        media_path;
        caption = None;
        mime_type = Some mime_type;
        attachment_id;
        width = None;
        height = None;
        bytes = None;
        filename = None;
        kind = Wire_attachment.kind_of_mime mime_type;
      })
    path

let of_chunk ~request_id (chunk : Wire_chat_stream.chat_stream_chunk) =
  match chunk with
  | Chunk_ignored -> Nothing
  | Chunk_batch_bound { operation_id; execution_id } ->
      Bind { member_id = operation_id; execution_id }
  (* The run *)
  | Chunk_accepted { operation_id; state; control_token; _ } ->
      move ?control_token (run_of_state state) (Some operation_id) (B.accept state)
  | Chunk_run_started { operation_id } -> move Starting operation_id B.start_run
  | Chunk_runtime_attempt_started { operation_id; runtime_id; attempt_index } ->
      move Starting operation_id (B.start_attempt ~runtime_id ~attempt_index)
  | Chunk_reply_details { operation_id; reply; turn_ref; turn_outcome } ->
      move Over operation_id (B.take_reply ~reply ~turn_ref ~turn_outcome)
  | Chunk_turn_done { operation_id; turn_ref; reply } ->
      move Over operation_id (B.end_turn ~turn_ref ~reply)
  (* Cancelled while queued: before any turn, or between the turns of a
     continuation, whose text stays. There is no error to show. *)
  | Chunk_run_cancelled { operation_id } -> move Over operation_id B.settle
  | Chunk_error { operation_id; message; _ } -> move Over operation_id (B.fail message)
  (* What the model sends *)
  | Chunk_text_delta { operation_id; delta; owner } ->
      from_response operation_id (B.append_text ~owner delta)
  | Chunk_thinking_delta { operation_id; delta; owner } ->
      from_response operation_id (B.append_thinking ~owner delta)
  | Chunk_thinking_snapshot { operation_id; snapshot; owner } ->
      from_response operation_id (B.replace_thinking ~owner snapshot)
  | Chunk_model_content { operation_id; activity } ->
      note operation_id (B.note_content activity)
  | Chunk_model_response_start { operation_id; content_generation; stream_scope } ->
      note operation_id (B.start_response ~content_generation ~stream_scope)
  | Chunk_model_response_stop { operation_id; owner } ->
      note operation_id (B.stop_response owner)
  | Chunk_attachment { operation_id; attachment; _ } ->
      note operation_id (B.attach (Wire_chat_history.retained_image_of_attachment attachment))
  | Chunk_media_delta { operation_id; mime_type; url; attachment_id; _ } ->
      media_image ~mime_type ~url ~attachment_id
      |> Option.fold ~none:Fun.id ~some:B.attach
      |> note operation_id
  (* Tools *)
  | Chunk_tool_start
      { operation_id; tool_use_id; provider_tool_call_id; stream_scope; tool_name; args_preview }
    ->
      B.start_tool ~tool_use_id ~provider_tool_call_id ~stream_scope ~tool_name ~args_preview
      |> from_response operation_id
  | Chunk_tool_args { operation_id; tool_use_id; arguments } ->
      move Under_way operation_id (B.take_arguments ~tool_use_id arguments)
  | Chunk_tool_block_end { operation_id; tool_use_id } ->
      note operation_id (B.close_tool ~tool_use_id)
  | Chunk_tool_end { operation_id; tool_use_id; tool_name; execution_id; ok; output_preview }
    ->
      B.finish_tool ~tool_use_id ~tool_name ~execution_id ~ok ~output_preview
      |> move Under_way operation_id
  | Chunk_native_tool_progress { operation_id; tool_use_id; tool_name; progress_label } ->
      note operation_id (B.label_tool ~tool_use_id ~tool_name ~label:progress_label)
  | Chunk_tool_approval_event { operation_id; tool_use_id; tool_name; status_label; _ } ->
      note operation_id (B.label_approval ~tool_use_id ~tool_name ~label:status_label)
  | Chunk_tool_quarantined { operation_id; tool_use_id; kind; reason } ->
      note operation_id (B.quarantine_tool ~tool_use_id ~kind ~reason)
  | Chunk_external_effect_completed { operation_id } ->
      note operation_id B.note_external_effect
  (* Notices *)
  | Chunk_provider_retry
      { operation_id; runtime_id; attempt; max_retries; retry_delay_ms; error_status } ->
      B.note_retry ~runtime_id ~attempt ~max_retries ~retry_delay_ms ~error_status
      |> note operation_id
  | Chunk_continuation_checkpoint { operation_id; message; request_id = named } ->
      let is_ours = Option.for_all (String.equal request_id) named in
      note operation_id (if is_ours then B.note_checkpoint message else Fun.id)
  | Chunk_stream_protocol_error { operation_id; kind; reason } ->
      note operation_id (B.warn ~kind ~reason)
