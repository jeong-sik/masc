open Json_decode_fields
open Wire_common
open Result.Syntax

type model_content_channel = Content_text | Content_thinking

type model_content_state = Content_observed | Content_ended

type model_content_activity = {
  owner : Wire_chat_journal.response_owner;
  block_index : int;
  channel : model_content_channel;
  content_state : model_content_state;
}

(* How a tool call's arguments text changes: TOOL_CALL_ARGS appends;
   masc.KEEPER_TOOL_CALL_ARGS_REPLACED replaces the whole text
   (RFC-agui-1-0-conformance Q5). *)
type tool_arguments =
  | Args_appended of string
  | Args_replaced of string

type chat_stream_chunk =
  | Chunk_accepted of {
      operation_id : string;
      queued_count : int;
      state : Keeper_chat_operation.State_name.t;
      interactive_outcome : Wire_turn_interrupt.interactive_outcome option;
      control_token : string option;
    }
  | Chunk_run_started of { operation_id : string option }
  | Chunk_runtime_attempt_started of {
      operation_id : string option;
      runtime_id : string option;
      attempt_index : int option;
    }
  | Chunk_provider_retry of {
      operation_id : string option;
      runtime_id : string option;
      attempt : int;
      max_retries : int;
      retry_delay_ms : int;
      error_status : int option;
    }
  | Chunk_continuation_checkpoint of {
      operation_id : string option;
      message : string;
      request_id : string option;
    }
  | Chunk_native_tool_progress of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      progress_label : string;
    }
  | Chunk_tool_approval_event of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      status_label : string;
      refresh_approvals : bool;
    }
  | Chunk_stream_protocol_error of {
      operation_id : string option;
      kind : string;
      reason : string option;
    }
  | Chunk_text_delta of {
      operation_id : string option;
      delta : string;
      owner : Wire_chat_journal.text_owner;
    }
  | Chunk_thinking_delta of {
      operation_id : string option;
      delta : string;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_thinking_snapshot of {
      operation_id : string option;
      snapshot : string;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_model_content of {
      operation_id : string option;
      activity : model_content_activity;
    }
  | Chunk_model_response_start of {
      operation_id : string option;
      content_generation : int;
      stream_scope : int;
    }
  | Chunk_model_response_stop of {
      operation_id : string option;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_tool_start of {
      operation_id : string option;
      tool_use_id : string;
      provider_tool_call_id : string option;
      stream_scope : int option;
      tool_name : string;
      args_preview : string option;
    }
  | Chunk_tool_args of {
      operation_id : string option;
      tool_use_id : string;
      arguments : tool_arguments;
    }
  | Chunk_tool_block_end of { operation_id : string option; tool_use_id : string }
  | Chunk_tool_end of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      execution_id : string option;
      ok : bool option;
      output_preview : string option;
    }
  | Chunk_tool_quarantined of {
      operation_id : string option; tool_use_id : string; kind : string; reason : string option;
    }
  | Chunk_batch_bound of {
      operation_id : string;
      execution_id : string;
    }
  | Chunk_external_effect_completed of { operation_id : string option }
  | Chunk_attachment of {
      operation_id : string option;
      attachment : Wire_attachment.t;
      block_index : int option;
      tool_call_id : string option;
      role : string option;
    }
  | Chunk_media_delta of {
      operation_id : string option;
      mime_type : string;
      url : string option;
      attachment_id : string option;
      block_index : int option;
    }
  | Chunk_reply_details of {
      operation_id : string option;
      reply : string;
      turn_outcome : string option;
      turn_ref : string option;
    }
  | Chunk_turn_done of {
      operation_id : string option;
      turn_ref : string option;
      reply : string option;
    }
  | Chunk_run_cancelled of { operation_id : string option }
  | Chunk_error of {
      operation_id : string option;
      code : string option;
      message : string;
    }
  | Chunk_ignored

let chunk_operation_id json =
  let* direct = optional_nonblank_string json "operation_id" in
  match direct with
  | Some _ as x -> Ok x
  | None ->
      let* run_id = optional_nonblank_string json "runId" in
      Ok (Option.bind run_id Wire_chat_operations.operation_id_of_run_id)

(* AG-UI 1.0 frames other than RUN_STARTED and RUN_FINISHED carry masc's
   fields, runId and the stream occurrence among them, in metadata.masc
   (RFC-agui-1-0-conformance D2). *)
let masc_metadata json =
  let* metadata = required_object_field json "metadata" in
  required_object_field metadata "masc"

(* A Keeper chat response's RUN_STARTED carries the acceptance in
   metadata.masc; the /ag-ui/events prime has no metadata and no
   acceptance, and its frames are not chat chunks. *)
let decode_run_started_acceptance json =
  let* masc = masc_metadata json in
  let* operation_id = required_nonblank_string masc "operationId" in
  let* queued_count = required_nonnegative_int_field masc "queuedCount" in
  let* state = Wire_chat_operations.operation_state masc in
  let* interactive_opt = optional_object_field masc "interactive" in
  let* interactive_outcome, control_token =
    match interactive_opt with
    | None -> Ok (None, None)
    | Some inter ->
        let* outcome = Wire_turn_interrupt.decode_interactive_outcome inter in
        let* token = optional_nonblank_string inter "chatControlToken" in
        Ok (Some outcome, token)
  in
  Ok (Chunk_accepted { operation_id; queued_count; state; interactive_outcome; control_token })

let awaiting_approval_label = "awaiting approval"

let scoped_tool_use_id scope block = Printf.sprintf "scope-%d-block-%d" scope block

(* [provider_id] is the provider's tool call id and [direct_id] a chunk's
   tool_use_id; [occurrence] holds toolStreamScope and toolCallBlockIndex. *)
let resolve_tool_reference_with ~provider_id ~direct_id ~occurrence =
  let provider_tool_call_id =
    match provider_id with Some _ as x -> x | None -> direct_id
  in
  let* scope = optional_int_field occurrence "toolStreamScope" in
  let* block = optional_int_field occurrence "toolCallBlockIndex" in
  match scope, block with
  | Some s, Some b -> Ok (scoped_tool_use_id s b, Some s, provider_tool_call_id)
  | (None, _ | _, None) -> (
      match provider_id, direct_id, scope, block with
      | Some id, _, _, _ | None, Some id, _, _ -> Ok (id, None, Some id)
      | None, None, Some s, _ -> Ok (Printf.sprintf "scope-%d" s, None, None)
      | None, None, None, Some b -> Ok (Printf.sprintf "block-%d" b, None, None)
      | None, None, None, None ->
          Error
            "missing tool call identifier (toolCallId, tool_use_id, or toolStreamScope/toolCallBlockIndex)")

(* A CUSTOM value and the snake_case chunks keep the ids and the occurrence
   in one object. *)
let resolve_tool_reference json =
  let* provider_id = optional_nonblank_string json "toolCallId" in
  let* direct_id = optional_nonblank_string json "tool_use_id" in
  resolve_tool_reference_with ~provider_id ~direct_id ~occurrence:json

let resolve_tool_use_id json = Result.map (fun (id, _, _) -> id) (resolve_tool_reference json)

(* A TOOL_CALL_* frame keeps the occurrence and the provider's id in
   metadata.masc. Its own toolCallId is the server's id for the occurrence,
   which the TUI does not need: the row is named by the occurrence
   (RFC-agui-1-0-conformance D2). *)
let resolve_agui_tool_reference masc =
  let* provider_id = optional_nonblank_string masc "providerToolCallId" in
  resolve_tool_reference_with ~provider_id ~direct_id:None ~occurrence:masc

let resolve_agui_tool_use_id masc =
  Result.map (fun (id, _, _) -> id) (resolve_agui_tool_reference masc)

let native_tool_id_prefix = "native:"

let namespace_native_tool_id id =
  if String.starts_with ~prefix:native_tool_id_prefix id then id
  else native_tool_id_prefix ^ id

let decode_native_completion_ok completion =
  let* kind = optional_nonblank_string completion "kind" in
  let* exit_code = optional_int_field completion "exit_code" in
  match exit_code with
  | Some code when code <> 0 -> Ok (Some false)
  | Some _ | None -> (
      match kind with
      | Some ("error_reported" | "decline_reported") -> Ok (Some false)
      | Some "completion_reported" -> Ok (Some true)
      | Some "result_received" -> (
          let* is_err = optional_bool_field completion "is_error" in
          match is_err with
          | Some true -> Ok (Some false)
          | Some false -> Ok (Some true)
          | None -> Ok None)
      | Some ("end_observed" | "completion_unrecorded" | "unrecognized_status")
      | None ->
          Ok None
      | Some _ -> Ok None)

let thinking_owner value =
  let* response = required_object_field value "response" in
  Wire_chat_journal.decode_response_owner ~owner_field:"response" response

let decode_model_content_activity value =
  let fields = [ "generation"; "stream_scope"; "block_index"; "channel"; "state" ] in
  (* The producer owns the response/block coordinates. The optional provider
     ID is correlation metadata and does not address a block. *)
  let* fields =
    match required_member value "provider_message_id" with
    | Error _ -> Ok fields
    | Ok _ ->
        let* _ = required_nonblank_string value "provider_message_id" in
        Ok ("provider_message_id" :: fields)
  in
  let* _ = object_fields ~context:"model content activity" ~required:fields value in
  let* content_generation = required_nonnegative_int_field value "generation" in
  let* stream_scope = required_nonnegative_int_field value "stream_scope" in
  let* block_index = required_nonnegative_int_field value "block_index" in
  let* channel =
    decode_enum ~field:"channel"
      (function "text" -> Some Content_text | "thinking" -> Some Content_thinking | _ -> None)
      value
  in
  let* content_state =
    decode_enum ~field:"state"
      (function "observed" -> Some Content_observed | "ended" -> Some Content_ended | _ -> None)
      value
  in
  Ok { owner = { content_generation; stream_scope }; block_index; channel; content_state }

let decode_keeper_attachment_payload ~outer_op_id value =
  let* attachment = Wire_attachment.decode_attachment_ref value in
  let* block_index = optional_int_field value "block_index" in
  let* tool_call_id =
    match optional_nonblank_string value "tool_call_id" with
    | Ok (Some _ as v) -> Ok v
    | Ok None -> optional_nonblank_string value "toolCallId"
    | Error _ as err -> err
  in
  let* role = optional_nonblank_string value "role" in
  Ok
    (Chunk_attachment
       {
         operation_id = outer_op_id;
         attachment;
         block_index;
         tool_call_id;
         role;
       })

let decode_keeper_media_delta_payload ~outer_op_id value =
  let* mime_opt =
    match optional_nonblank_string value "mime_type" with
    | Ok (Some _ as m) -> Ok m
    | Ok None -> optional_nonblank_string value "mimeType"
    | Error _ as err -> err
  in
  let mime_type = Option.value mime_opt ~default:"application/octet-stream" in
  let* url = optional_nonblank_string value "url" in
  let* attachment_id =
    match optional_nonblank_string value "attachment_id" with
    | Ok (Some _ as id) -> Ok id
    | Ok None -> optional_nonblank_string value "id"
    | Error _ as err -> err
  in
  let* block_index = optional_int_field value "block_index" in
  Ok
    (Chunk_media_delta
       {
         operation_id = outer_op_id;
         mime_type;
         url;
         attachment_id;
         block_index;
       })

let decode_custom_chat_chunk json =
  let* name = required_nonblank_string json "name" in
  let* masc = masc_metadata json in
  let* outer_op_id = chunk_operation_id masc in
  match name with
  (* A turn of the run. Its start resets what the previous turn streamed;
     its end is not the run's: the run ends with RUN_FINISHED or RUN_ERROR,
     which the operation record builds (RFC-agui-1-0-conformance D2). *)
  | "masc.KEEPER_TURN_STARTED" -> Ok (Chunk_run_started { operation_id = outer_op_id })
  | "masc.KEEPER_TURN_FINISHED" | "masc.KEEPER_TURN_FAILED" -> Ok Chunk_ignored
  | "masc.KEEPER_THINKING_SNAPSHOT" ->
      let* value = required_object_field json "value" in
      let* snapshot = required_string_field value "snapshot" in
      let* owner = thinking_owner value in
      Ok (Chunk_thinking_snapshot { operation_id = outer_op_id; snapshot; owner })
  | "masc.KEEPER_MODEL_CONTENT_ACTIVITY" ->
      let* value = required_object_field json "value" in
      let* activity = decode_model_content_activity value in
      Ok (Chunk_model_content { operation_id = outer_op_id; activity })
  | "masc.KEEPER_STREAM_MESSAGE_START" ->
      let* value = required_object_field json "value" in
      let* stream_scope = required_nonnegative_int_field value "stream_scope" in
      let* content_generation = required_nonnegative_int_field value "content_generation" in
      Ok (Chunk_model_response_start { operation_id = outer_op_id; content_generation; stream_scope })
  | "masc.KEEPER_STREAM_MESSAGE_STOP" ->
      let* value = required_member json "value" in
      let* owner = Wire_chat_journal.decode_response_owner ~owner_field:"value" value in
      Ok (Chunk_model_response_stop { operation_id = outer_op_id; owner })
  | "masc.KEEPER_REPLY_DETAILS" ->
      let* value = required_object_field json "value" in
      let* reply = required_string_field value "reply" in
      let* turn_outcome = optional_nonblank_string value "turn_outcome" in
      let* turn_ref = optional_nonblank_string value "turn_ref" in
      Ok
        (Chunk_reply_details
           { operation_id = outer_op_id; reply; turn_outcome; turn_ref })
  | "masc.KEEPER_TOOL_RESULT_READY" ->
      let* value = required_object_field json "value" in
      let* tool_use_id = resolve_tool_use_id value in
      let* exec_camel = optional_nonblank_string value "executionId" in
      let* exec_snake = optional_nonblank_string value "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* name_camel = optional_nonblank_string value "toolCallName" in
      let* name_snake = optional_nonblank_string value "tool_name" in
      let tool_name =
        match name_camel with Some _ as x -> x | None -> name_snake
      in
      let* is_error_camel = optional_bool_field value "isError" in
      let* is_error_snake = optional_bool_field value "is_error" in
      let ok =
        match
          match is_error_camel with Some _ as x -> x | None -> is_error_snake
        with
        | Some is_err -> Some (not is_err)
        | None -> None
      in
      Ok
        (Chunk_tool_end
           {
             operation_id = outer_op_id;
             tool_use_id;
             tool_name;
             execution_id;
             ok;
             output_preview = None;
           })
  | "masc.KEEPER_NATIVE_TOOL_START" ->
      let* value = required_object_field json "value" in
      let* raw_tool_use_id, stream_scope, provider_tool_call_id =
        resolve_tool_reference value
      in
      let tool_use_id = namespace_native_tool_id raw_tool_use_id in
      let* name_opt = optional_nonblank_string value "toolCallName" in
      let tool_name = Option.value name_opt ~default:"native_tool" in
      Ok
        (Chunk_tool_start
           {
             operation_id = outer_op_id;
             tool_use_id;
             provider_tool_call_id;
             stream_scope;
             tool_name;
             args_preview = None;
           })
  | "masc.KEEPER_NATIVE_TOOL_END" ->
      let* value = required_object_field json "value" in
      let* raw_tool_use_id = resolve_tool_use_id value in
      let tool_use_id = namespace_native_tool_id raw_tool_use_id in
      let* tool_name = optional_nonblank_string value "toolCallName" in
      let* exec_camel = optional_nonblank_string value "executionId" in
      let* exec_snake = optional_nonblank_string value "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* comp_opt = optional_object_field value "completion" in
      let* ok =
        match comp_opt with
        | Some comp -> decode_native_completion_ok comp
        | None -> Ok None
      in
      Ok
        (Chunk_tool_end
           {
             operation_id = outer_op_id;
             tool_use_id;
             tool_name;
             execution_id;
             ok;
             output_preview = None;
           })
  | "masc.KEEPER_RUNTIME_ATTEMPT_STARTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None ->
          Ok
            (Chunk_runtime_attempt_started
               {
                 operation_id = outer_op_id;
                 runtime_id = None;
                 attempt_index = None;
               })
      | Some value ->
          let* runtime_id = optional_nonblank_string value "runtime_id" in
          let* attempt_index = optional_int_field value "attempt_index" in
          Ok
            (Chunk_runtime_attempt_started
               { operation_id = outer_op_id; runtime_id; attempt_index }))
  | "masc.KEEPER_PROVIDER_RETRY" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* attempt_obj = optional_object_field value "attempt" in
          let* runtime_id =
            match attempt_obj with
            | Some a -> optional_nonblank_string a "runtime_id"
            | None -> Ok None
          in
          let* retry_obj = optional_object_field value "retry" in
          match retry_obj with
          | None -> Ok Chunk_ignored
          | Some r ->
              let* attempt = optional_int_field r "attempt" in
              let* max_retries = optional_int_field r "max_retries" in
              let* retry_delay_ms = optional_int_field r "retry_delay_ms" in
              let* error_status = optional_int_field r "error_status" in
              Ok
                (Chunk_provider_retry
                   {
                     operation_id = outer_op_id;
                     runtime_id;
                     attempt = Option.value ~default:1 attempt;
                     max_retries = Option.value ~default:0 max_retries;
                     retry_delay_ms = Option.value ~default:0 retry_delay_ms;
                     error_status;
                   }))
  | "masc.KEEPER_CONTINUATION_CHECKPOINT" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* msg_opt = optional_nonblank_string value "message" in
          let* request_id = optional_nonblank_string value "request_id" in
          match msg_opt with
          | Some message ->
              Ok
                (Chunk_continuation_checkpoint
                   { operation_id = outer_op_id; message; request_id })
          | None -> Ok Chunk_ignored)
  | "masc.KEEPER_NATIVE_TOOL_PROGRESS" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value -> (
          let* raw_tool_use_id = resolve_tool_use_id value in
          let tool_use_id = namespace_native_tool_id raw_tool_use_id in
          let* tool_name = optional_nonblank_string value "toolCallName" in
          let* progress_opt = optional_object_field value "progress" in
          let progress_label =
            match progress_opt with
            | None -> None
            | Some p -> (
                match optional_nonblank_string p "kind" with
                | Ok (Some "output_observed") -> (
                    match optional_int_field p "byte_count" with
                    | Ok (Some n) -> Some (Printf.sprintf "%dB out" n)
                    | Ok None | Error _ -> Some "output")
                | Ok (Some "message_reported") -> (
                    match optional_nonblank_string p "message" with
                    | Ok (Some m) -> Some m
                    | Ok None | Error _ -> Some "progress")
                | Ok (Some "heartbeat_reported") -> (
                    match optional_int_field p "elapsed_seconds" with
                    | Ok (Some s) -> Some (Printf.sprintf "%ds" s)
                    | Ok None | Error _ -> Some "running")
                | Ok (Some "retry_reported") -> (
                    let att =
                      match optional_int_field p "attempt" with
                      | Ok (Some n) -> n
                      | Ok None | Error _ -> 1
                    in
                    let max_r =
                      match optional_int_field p "max_retries" with
                      | Ok (Some n) -> n
                      | Ok None | Error _ -> 0
                    in
                    let cat =
                      match optional_nonblank_string p "error_category" with
                      | Ok (Some c) -> " " ^ c
                      | Ok None | Error _ -> ""
                    in
                    Some (Printf.sprintf "retry %d/%d%s" att max_r cat))
                | Ok (Some "retry_cleared") -> Some "retry cleared"
                | Ok (Some other) -> Some other
                | Ok None | Error _ -> None)
          in
          match progress_label with
          | Some progress_label ->
              Ok
                (Chunk_native_tool_progress
                   {
                     operation_id = outer_op_id;
                     tool_use_id;
                     tool_name;
                     progress_label;
                   })
          | None -> Ok Chunk_ignored))
  | "masc.KEEPER_STREAM_PROTOCOL_ERROR" ->
      let* value = required_object_field json "value" in
      let* kind_opt = optional_nonblank_string value "kind" in
      let kind = Option.value ~default:"protocol_error" kind_opt in
      let* reason = optional_nonblank_string value "reason" in
      let* occurrence = optional_object_field value "quarantined_occurrence" in
      (match occurrence with
      | None -> Ok (Chunk_stream_protocol_error { operation_id = outer_op_id; kind; reason })
      | Some occurrence ->
          let* scope = required_nonnegative_int_field occurrence "toolStreamScope" in
          let* block = required_nonnegative_int_field occurrence "toolCallBlockIndex" in
          Ok (Chunk_tool_quarantined
                { operation_id = outer_op_id; tool_use_id = scoped_tool_use_id scope block; kind; reason }))
  | "masc.KEEPER_TOOL_APPROVAL_REQUESTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id =
            match resolve_tool_use_id value with
            | Ok id -> Ok id
            | Error _ -> required_nonblank_string value "tool_call_id"
          in
          let* tool_name =
            match optional_nonblank_string value "tool_call_name" with
            | Ok (Some _ as x) -> Ok x
            | Ok None -> optional_nonblank_string value "toolCallName"
            | Error _ as err -> err
          in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name;
                 status_label = awaiting_approval_label;
                 refresh_approvals = true;
               }))
  | "masc.KEEPER_TOOL_APPROVAL_SETTLED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id =
            match resolve_tool_use_id value with
            | Ok id -> Ok id
            | Error _ -> required_nonblank_string value "tool_call_id"
          in
          let* outcome_opt = optional_nonblank_string value "outcome" in
          let status_label =
            match outcome_opt with
            | Some o -> "approval: " ^ o
            | None -> "approval settled"
          in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name = None;
                 status_label;
                 refresh_approvals = true;
               }))
  | "masc.KEEPER_TOOL_CALL_ADMITTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id = resolve_tool_use_id value in
          let* tool_name = optional_nonblank_string value "toolCallName" in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name;
                 status_label = "admitted";
                 refresh_approvals = false;
               }))
  | "masc.KEEPER_TOOL_CALL_ARGS_REPLACED" ->
      (* The value carries the call's occurrence as TOOL_CALL_ARGS carries it
         in metadata.masc, so the same row takes the new text. *)
      let* value = required_object_field json "value" in
      let* tool_use_id = resolve_agui_tool_use_id value in
      let* snapshot = required_string_field value "snapshot" in
      Ok
        (Chunk_tool_args
           { operation_id = outer_op_id; tool_use_id; arguments = Args_replaced snapshot })
  | "masc.KEEPER_CHAT_BATCH_BOUND" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value -> (
          let* op_id = optional_nonblank_string value "operation_id" in
          let* exec_id = optional_nonblank_string value "execution_id" in
          match op_id, exec_id with
          | Some operation_id, Some execution_id ->
              Ok (Chunk_batch_bound { operation_id; execution_id })
          | Some _, None | None, Some _ | None, None -> Ok Chunk_ignored))
  | "masc.KEEPER_EXTERNAL_EFFECT_COMPLETED" ->
      Ok (Chunk_external_effect_completed { operation_id = outer_op_id })
  | "masc.KEEPER_ATTACHMENT" ->
      let* value = required_object_field json "value" in
      decode_keeper_attachment_payload ~outer_op_id value
  | "masc.KEEPER_MEDIA_DELTA" ->
      let* value = required_object_field json "value" in
      decode_keeper_media_delta_payload ~outer_op_id value
  | "masc.KEEPER_CONNECTED"
  | "masc.KEEPER_STREAM_MESSAGE_DELTA"
  | "masc.KEEPER_STREAM_PING"
  | "masc.KEEPER_CONTENT_BLOCK_START"
  | "masc.KEEPER_CONTENT_BLOCK_STOP"
  | "masc.KEEPER_THINKING_SIGNATURE_DELTA"
  | "masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED" ->
      Ok Chunk_ignored
  | other -> Error (Printf.sprintf "unknown CUSTOM chat stream event %S" other)

(* [stream_fields] holds the run and the occurrence: the chunk itself for
   tool_start, metadata.masc for TOOL_CALL_START. *)
let decode_tool_start ~stream_fields ~reference json =
  let* operation_id = chunk_operation_id stream_fields in
  let* tool_use_id, stream_scope, provider_tool_call_id = reference in
  let* name_camel = optional_nonblank_string json "toolCallName" in
  let* tool_name =
    match name_camel with
    | Some n -> Ok n
    | None -> required_nonblank_string json "tool_name"
  in
  let* args_preview = optional_string_field json "args_preview" in
  Ok
    (Chunk_tool_start
       {
         operation_id;
         tool_use_id;
         provider_tool_call_id;
         stream_scope;
         tool_name;
         args_preview;
       })

let decode_chat_stream_chunk json =
  let* kind = required_nonblank_string json "type" in
  match kind with
  | "CUSTOM" -> decode_custom_chat_chunk json
  | "accepted" ->
      let* operation_id = required_nonblank_string json "operation_id" in
      let* queued_count = required_nonnegative_int_field json "queued_count" in
      let* state = Wire_chat_operations.operation_state json in
      Ok
        (Chunk_accepted
           {
             operation_id;
             queued_count;
             state;
             interactive_outcome = None;
             control_token = None;
           })
  | "RUN_STARTED" -> decode_run_started_acceptance json
  | "TEXT_MESSAGE_START" | "TEXT_MESSAGE_END" -> Ok Chunk_ignored
  (* One provider thinking block is one reasoning; its content carries the
     response in metadata.masc.reasoningResponse (RFC-agui-1-0-conformance
     D2). The boundaries add nothing the deltas do not. *)
  | "REASONING_START" | "REASONING_MESSAGE_START" | "REASONING_MESSAGE_END"
  | "REASONING_END" ->
      Ok Chunk_ignored
  | "REASONING_MESSAGE_CONTENT" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* delta = required_string_field json "delta" in
      let* response = required_object_field masc "reasoningResponse" in
      let* owner =
        Wire_chat_journal.decode_response_owner ~owner_field:"reasoningResponse" response
      in
      Ok (Chunk_thinking_delta { operation_id; delta; owner })
  | "TEXT_MESSAGE_CONTENT" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* delta = required_string_field json "delta" in
      let* fields =
        match masc with
        | `Assoc fields -> Ok fields
        | bad -> field_type_error "TEXT_MESSAGE_CONTENT metadata.masc" "an object" bad
      in
      let* owner =
        Wire_chat_journal.decode_text_owner_fields ~owner_field:"textResponse"
          fields
      in
      Ok (Chunk_text_delta { operation_id; delta; owner })
  | "text_delta" ->
      let* operation_id = chunk_operation_id json in
      let* delta = required_string_field json "delta" in
      let* fields =
        match json with
        | `Assoc fields -> Ok fields
        | bad -> field_type_error "text_delta" "an object" bad
      in
      let* owner = Wire_chat_journal.decode_journal_text_owner fields in
      Ok (Chunk_text_delta { operation_id; delta; owner })
  | "thinking_delta" ->
      let* operation_id = chunk_operation_id json in
      let* delta = required_string_field json "delta" in
      let* owner = thinking_owner json in
      Ok (Chunk_thinking_delta { operation_id; delta; owner })
  | "tool_start" ->
      decode_tool_start ~stream_fields:json ~reference:(resolve_tool_reference json) json
  | "TOOL_CALL_START" ->
      let* masc = masc_metadata json in
      decode_tool_start ~stream_fields:masc ~reference:(resolve_agui_tool_reference masc) json
  | "TOOL_CALL_ARGS" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* tool_use_id = resolve_agui_tool_use_id masc in
      let* delta = required_string_field json "delta" in
      Ok (Chunk_tool_args { operation_id; tool_use_id; arguments = Args_appended delta })
  | "TOOL_CALL_END" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* tool_use_id = resolve_agui_tool_use_id masc in
      Ok (Chunk_tool_block_end { operation_id; tool_use_id })
  | "tool_end" ->
      let* operation_id = chunk_operation_id json in
      let* tool_use_id = resolve_tool_use_id json in
      let* name_camel = optional_nonblank_string json "toolCallName" in
      let* name_snake = optional_nonblank_string json "tool_name" in
      let tool_name =
        match name_camel with Some _ as x -> x | None -> name_snake
      in
      let* exec_camel = optional_nonblank_string json "executionId" in
      let* exec_snake = optional_nonblank_string json "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* ok = optional_bool_field json "ok" in
      let* output_preview = optional_string_field json "output_preview" in
      Ok
        (Chunk_tool_end
           { operation_id; tool_use_id; tool_name; execution_id; ok; output_preview })
  | "turn_done" ->
      let* operation_id = chunk_operation_id json in
      let* turn_ref = optional_nonblank_string json "turn_ref" in
      let* reply = optional_string_field json "reply" in
      Ok (Chunk_turn_done { operation_id; turn_ref; reply })
  | "RUN_FINISHED" -> (
      let* operation_id = chunk_operation_id json in
      let* outcome = required_object_field json "outcome" in
      let* kind = required_nonblank_string outcome "type" in
      match kind with
      | "success" -> Ok (Chunk_turn_done { operation_id; turn_ref = None; reply = None })
      | "cancelled" -> Ok (Chunk_run_cancelled { operation_id })
      | other -> Error (Printf.sprintf "unknown RUN_FINISHED outcome %S" other))
  | "error" ->
      let* operation_id = chunk_operation_id json in
      let* code = optional_nonblank_string json "code" in
      let* message = required_nonblank_string json "message" in
      Ok (Chunk_error { operation_id; code; message })
  (* RUN_ERROR names no run: it ends the run this stream has open. *)
  | "RUN_ERROR" ->
      let* code = optional_nonblank_string json "code" in
      let* message = required_nonblank_string json "message" in
      Ok (Chunk_error { operation_id = None; code; message })
  | other -> Error (Printf.sprintf "unknown chat stream chunk type %S" other)
