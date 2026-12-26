(** Chat stream wire codecs: every chunk of an answer as it arrives. *)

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
      operation_id : string option;
      tool_use_id : string;
      kind : string;
      reason : string option;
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
      (** [RUN_FINISHED] with outcome [cancelled]: the operation was cancelled
          while queued, before its first turn or between a continuation's
          turns. The cancel itself writes nothing. A running turn's cancel
          ends with [RUN_ERROR] instead. *)
  | Chunk_error of {
      operation_id : string option;
      code : string option;
      message : string;
    }
  | Chunk_ignored

val awaiting_approval_label : string
(** The [status_label] of a call that waits for a person's approval. *)

val decode_chat_stream_chunk : Yojson.Safe.t -> (chat_stream_chunk, string) result
(** Decode real server AG-UI SSE frames ([CUSTOM], [RUN_STARTED],
    [TEXT_MESSAGE_CONTENT], [TOOL_CALL_*], [RUN_FINISHED], [RUN_ERROR]) as well
    as legacy test aliases. Returns [Ok Chunk_ignored] for known non-visual
    AG-UI lifecycle/diagnostic frames and [Error] for unknown/malformed frames.
    A tool block can end before its tool result is observed. *)
