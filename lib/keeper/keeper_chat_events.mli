(** Keeper_chat_events — channel-agnostic event bus for keeper chat turns.

    Decouples turn processing from delivery. Each turn gets its own
    event stream instance; adapters consume events and translate to
    channel-specific protocols (SSE, Discord REST, Slack REST).

    @since 2.145.0 *)

(** {1 Types} *)

type response_identity = Ag_ui.response_identity = { response_generation : int; response_scope : int }

(** A persisted generated block owned by its original producer response.
    [index] is local to that response; [media_ref] names the stored payload. *)
type generated_media =
  { index : int
  ; media_type : string
  ; source_type : Agent_core.Types.media_source_kind
  ; media_ref : string
  ; response : response_identity
  }

type text_response = Ag_ui.text_response =
  | Server_text
  | Observed_response of response_identity

val same_text_response : text_response -> text_response -> bool
(** Whether two texts belong to one response: the same generation and scope,
    or both written by the server. *)

type role = User | Assistant

type tool_stream_occurrence = Ag_ui.tool_stream_occurrence =
  { stream_scope : int
  ; provider_message_id : string option
  ; block_index : int
  }
(** Server-owned streamed tool occurrence. [stream_scope]/[block_index] is the
    live row authority. Provider message/call ids are optional correlation
    data and may be blank or reused. *)

type attachment_role =
  | Attachment_user
  | Attachment_tool of tool_stream_occurrence option
      (** Only the result's own occurrence can place the attachment on a
          tool card. Files without a binding stay visible in the message. *)
  | Attachment_assistant

val attachment_role_to_string : attachment_role -> string
val attachment_role_of_string :
  ?occurrence:tool_stream_occurrence -> string -> attachment_role option
val attachment_occurrence : attachment_role -> tool_stream_occurrence option

type stream_protocol_error_kind =
  | Tool_start_duplicate_index
  | Tool_start_missing_identity
  | Tool_args_without_start
  | Tool_stop_without_start
  | Tool_replay_mismatch
  | Tool_delta_invalid_kind
  | Tool_attempt_superseded
  | Tool_call_incomplete
      (** The provider left one function call unfinished. Its siblings
          can still complete in the same response. *)
  | Tool_message_start_conflict
  | Stream_event_after_terminal
  | Tool_occurrence_mapping_invalid
  | Media_delta_invalid_block
  | Media_source_unsupported
  | Media_decode_failed
  | Media_payload_too_large
  | Media_persist_failed
  | Sse_error
  | Ndjson_error
  | Sse_parse_failed
  | Sse_undeclared_reasoning_member
      (** The provider streamed reasoning under a documented member the
          runtime's [reasoning-streaming-format] does not declare. The
          chunk parsed; the runtime's declaration is wrong for this
          endpoint. Ends the attempt as [Sse_parse_failed] does. *)
  | Ndjson_parse_failed
  | Sse_unknown_event_type
  | Sse_unsupported_part
  | Sse_unsupported_response
  | Sse_stream_incomplete
  | Sse_timeout
      (** The transport's stream liveness bound expired (first event or idle
          gap) before the provider finished. Ends the attempt, not the turn. *)

val all_of_stream_protocol_error_kind : stream_protocol_error_kind list

type runtime_attempt_scope_disposition =
  | Preserve_previous_scope
  | Abandon_previous_scope
(** Pre-advance authority for a runtime fallback boundary. The durable stream
    accumulator decides whether the prior scope was sealed; worker transport
    and live projection carry this closed value without recomputing it. *)

type model_content_channel = Model_text | Model_thinking

type model_content_state = Content_observed | Content_ended

type model_content_activity =
  { content_generation : int
  ; content_scope : int
  ; content_index : int
  ; content_provider_message_id : string option
  ; channel : model_content_channel
  ; state : model_content_state
  }

type stream_protocol_error = {
  kind : stream_protocol_error_kind;
  quarantined_occurrence : tool_stream_occurrence option;
  (** Exact live row this error invalidated, when one was actually quarantined.
      Diagnostics that did not invalidate a tool row keep [None]. Consumers
      must not select a row from [tool_call_id] or [index]. *)
  index : int option;
  tool_call_id : string option;
  event_type : string option;
  reason : string option;
  raw_bytes : int option;
}

type reply_details =
  { reply : string
        (** Canonical terminal body after finalization. This flat string does
            not identify provider content blocks or authorize distributing
            its bytes over separate observed text stretches. *)
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; terminal_stream_scope : int option
      (** Stream scope whose terminal message emitted the recorded text.
          [None] means that provenance was not observed. *)
  }

type continuation_checkpoint =
  { message : string
  ; request_id : string option
  }

type native_tool =
  { occurrence : tool_stream_occurrence
  ; tool_call_id : string option
  ; tool_call_name : string option
  }
(** An official client's built-in tool observation. Missing provider identity
    stays absent. This is not a MASC tool execution receipt. *)

type approval_source = Live_answer | Stored_answer

type release_stop =
  | Recheck_denied
  | Recheck_timed_out
  | Recheck_cancelled
  | Recheck_failed

type approval_settlement =
  | Answered_approve
  | Answered_deny
  | Remembered_approve
  | Remembered_deny
  | Remembered_withheld
  | Stopped_after_approval of approval_source * release_stop
  | Timed_out
  | Displaced
  | Cancelled
  | Failed

val approved : approval_source -> approval_settlement
val approval_settlement_to_string : approval_settlement -> string
val approval_settlement_of_string : string -> approval_settlement option
(** Strict inverse of {!approval_settlement_to_string}; the journal decode
    refuses any other spelling instead of reading it back as a settled
    approval with an invented outcome. *)

type terminal_failure =
  { message : string
  ; issue : Keeper_chat_notice.t
  }

type keeper_chat_event =
  | Run_started of { run_id : string; thread_id : string }
  | Batch_bound of { operation_id : Keeper_chat_operation.Operation_id.t; execution_id : Keeper_chat_operation.Operation_id.t }
  | Text_message_start of { message_id : string; role : role }
  | Text_delta of { text : string; response : text_response }
      (** An observed response retains its complete captured generation/scope.
          [Server_text] is text the server writes itself, such as a terminal
          message; it names no provider response. *)
  | Text_message_end
  | External_effect_completed of
      { target : Keeper_surface_post.delivery_target }
      (** A terminal tool already delivered the reply outside this adapter.
          Connector adapters settle the receipt without emitting another
          text message. [target] names where the post actually landed. *)
  | Run_finished of { run_id : string }
  | Event_error of terminal_failure
  | Reply_details of reply_details
  | Continuation_checkpoint of continuation_checkpoint
  | Agent_core_stream_connected
  | Provider_retry_observed of
      { attempt : Runtime_native_tasks.attempt; retry : Runtime_claude_api_retry.t }
      (** Provider retry observation with original dispatch. It carries no
          model content or execution receipt and never advances a runtime lane. *)
  | Agent_core_runtime_attempt_started of
      { runtime_id : string option
      ; attempt_index : int option
      }
      (** Exact resolved-runtime attempt boundary. Readers discard unfinished
          text/thinking from the prior attempt while retaining finalized and
          quarantined tool evidence. *)
  | Agent_core_stream_message_start of
      { content_generation : int
      ; stream_scope : int
      ; provider_message_id : string
      ; model : string
      ; usage : Agent_core.Types.api_usage option
      }
      (** [content_generation] is the captured stream bridge generation,
          independent of provider message IDs.
          [stream_scope] is the bridge's producer-call identity, shared with
          tool occurrences and retained by an exact repeated MessageStart. *)
  | Agent_core_stream_message_delta of
      { content_generation : int
      ; stream_scope : int
      ; stop_reason : Agent_core.Types.stop_reason option
      ; usage : Agent_core.Types.delta_usage option
      }
  | Agent_core_stream_message_stop of response_identity
  | Agent_core_stream_ping
  | Agent_core_content_block_start of
      { index : int
      ; content_type : string
      ; tool_call_id : string option
      ; tool_call_name : string option
      }
  | Agent_core_content_block_stop of { index : int }
  | Model_content_activity of model_content_activity
  | Agent_core_thinking_delta of { index : int; delta : string; response : response_identity }
  | Agent_core_thinking_snapshot of { index : int; snapshot : string; response : response_identity }
  | Agent_core_thinking_signature_delta of { index : int; signature_bytes : int }
  | Agent_core_media_delta of generated_media
  | Agent_core_stream_protocol_error of stream_protocol_error
  | Tool_call_start of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      ; tool_call_name : string
      }
  | Tool_call_admitted of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      ; provider_tool_name : string
      ; tool_call_name : string
      }
      (** Admission recovered the registered name of this exact streamed call.
          This does not start another call or establish execution completion.
          The provider name remains original wire evidence. *)
  | Tool_call_args of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      ; delta : string
      }
  | Tool_call_args_snapshot of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      ; snapshot : string
      }
  | Tool_call_end of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      }
      (** Provider argument streaming ended. This is not execution completion. *)
  | Native_tool_start of native_tool
  | Native_tool_end of native_tool * Runtime_native_tools.completion
      (** The provider reported the native step's end and its available outcome
          metadata. This observation does not establish a MASC execution result. *)
  | Native_tool_progress of native_tool * Runtime_native_tools.progress
      (** Update an existing native row without closing a content channel or
          providing a MASC execution result. *)
  | Tool_approval_requested of
      { occurrence : tool_stream_occurrence option
        (** Same admission key as the future result. An unbound question
            stays on its own card, even when a provider id is present. *)
      ; tool_call_id : string
      ; approval_id : string
      ; tool_call_name : string
      ; args : string
      ; question : string
      ; because : string
      }
      (** The turn is held at this call until an operator answers or the wait
          runs out. Carries the call's arguments as sent, because a reader
          deciding whether to allow it needs to see what it would do -- the
          name alone does not distinguish reading a file from rewriting it.
          [because] is the policy's one-line reason for asking rather than
          running: the operator cannot see the policy table, only this. *)
  | Tool_approval_settled of
      { tool_call_id : string
      ; approval_id : string
      ; outcome : approval_settlement
      }
      (** State of one approval, keyed by [approval_id]. The first event closes
          the prompt. An approval may be refined once to [Stopped_after_approval]
          if the final check after publication prevents release. Neither an
          answer nor its publication is evidence of tool execution. *)
  | Tool_result_ready of
      { occurrence : tool_stream_occurrence
      ; tool_call_id : string option
      ; execution_id : Ids.Execution_id.t
      ; is_error : bool option
      }
      (** The exact tool result is durably readable from the tool-call store.
          [occurrence] is the streamed row authority, [tool_call_id] remains
          optional provider correlation data, and
          [execution_id] is the canonical cross-store join key. *)
  (** Exact transcript binding published only after chat append acknowledgement. *)
  | Tool_transcript_committed of
      { delivery_key : Keeper_chat_delivery_identity.delivery_key
      ; execution_id : Ids.Execution_id.t
      ; ordinal : int
      }
  | Link_block of
      { url : string
      ; title : string
      ; description : string option
      ; image : string option
      }
  | Attachment_emitted of
      { attachment_id : Agent_core_sha256.t
      ; role : attachment_role
      ; tool_call_id : string option
      ; caption : string option
      }
      (** A persisted attachment, by the digest its id names, emitted onto the
          live turn stream (user upload at turn start, tool-returned attachment
          on tool completion, or assistant-emitted attachment). Projected to
          AG-UI [CUSTOM:masc.KEEPER_ATTACHMENT] and journaled as
          ["attachment_emitted"] with its canonical [att_<64hex>] id. *)
  | Image_block of { url : string; caption : string option }
  | Status_block of Keeper_chat_blocks.status_block
      (** Typed control status for channel adapters. It is rendered as channel
          UI and never reclassified as assistant speech. *)
  | Audio_block of
      { token : string
      ; mime : string
      ; message_text : string
      ; duration_sec : float option
      }
  | Tool_context_block of
      { tool_call_id : string
      ; name : string
      ; args_summary : string
      ; result_summary : string option
      }

(** {1 Stream operations} *)

val bus_capacity : int
(** Events the bus holds for a reader that is behind. A full bus suspends the
    hand-over of the next event ({!publish}). *)

type t
(** Bounded per-turn event stream plus its optional recorder. One publisher
    fiber writes it; one adapter fiber reads it.

    The publisher ends the turn with {!close}. The reader keeps reading until
    it takes {!Closed}; terminal events ([Run_finished], [Event_error]) tell
    the reader what to deliver but do not end its reading. A reader that
    stopped early would leave the bus suspended in [Eio.Stream.add] once
    {!bus_capacity} events waited, and the turn would never settle. *)

(** What a read returns: the next value, or the publisher's declaration that
    no event follows. Once a reader has taken [Closed], every later read
    returns [Closed] without blocking. *)
type 'a next =
  | Next of 'a
  | Closed

(** One event as the bus stamped it: the 0-based publish-order sequence number
    and the publish-time clock reading. The journal line for this event (via
    the {!recorder}) and every live projection of it carry the same [seq] and
    [ts], so a journal replay reproduces the live wire bytes. *)
val event_error : ?issue:Keeper_chat_notice.t -> string -> keeper_chat_event
(** Keep the diagnostic for internal consumers. The default classification
    reveals nothing about the cause, even if the text resembles an error. *)

val public_error_code : string
val public_error_message : string
val public_protocol_error_message : string
val public_protocol_error_message_of_kind : stream_protocol_error_kind -> string
val public_content :
  redact_text:(string -> string) -> keeper_chat_event -> keeper_chat_event
(** The public copy redacts content with the captured Keeper exact-secret
    policy and replaces terminal diagnostics with a fixed message for
    the recorded {!Keeper_chat_notice.t}. Stream protocol diagnostics retain their closed kind and a fixed
    safe message selected by {!public_protocol_error_message_of_kind}, while
    provider diagnostic text stays internal.
    Event/correlation identities stay intact. The public replay journal stores
    this safe copy, so reconnects reproduce the public live event. This pure
    projection leaves the original in-process event and private operation
    failure intact for diagnostics.
    An approval's texts reach [redact_text] in parts ({!Approval_text_mask}),
    so a Keeper's values go through {!mask_approval_values} first. *)

val mask_approval_values :
  Keeper_secret_redaction.t -> keeper_chat_event -> keeper_chat_event
(** Replaces the Keeper's exact values in the whole texts of a
    [Tool_approval_requested]; any other event comes back unchanged. *)

type published =
  { seq : int
  ; ts : float
  ; event : keeper_chat_event
  }

(** Where the turn's events are kept before a reader sees them.

    [record] is given a batch, oldest first, and returns once the batch is
    kept; the bus then hands each event to the reader. One fiber at a time
    calls it. What it raises is logged and swallowed (except cancellation), so
    a journal failure can never break the live turn.

    [sw] owns the fiber that calls [record] behind the publisher. It must
    outlive the last {!publish} of a turn that is not interrupted. Once it is
    off, what is queued waits for the next event {!publish} does not queue, or
    for {!close}, and the publisher calls [record] itself. *)
type recorder =
  { sw : Eio.Switch.t
  ; record : published list -> unit
  }

(** [create ?first_seq ?now ?recorder ()] returns a new bounded event stream. Each turn
    should create its own stream instance. [first_seq] defaults to zero for a
    fresh operation; a continuation supplies the next durable journal sequence.
    [now] is the clock read once per
    [publish] (default [Time_compat.now]; injectable for deterministic tests). *)
val create :
  ?first_seq:int ->
  ?now:(unit -> float) ->
  ?recorder:recorder ->
  unit ->
  t

(** [publish t event] adds [event] to the stream, after the recorder (if any)
    has it.

    With a recorder, an event that comes once per chunk of something still
    being written is queued and this call returns: a text, thinking or
    tool-argument delta, a native tool's progress, or the usage so far of a
    response that has not stopped. The publisher is the fiber that reads the
    provider's stream, and it must not wait for the disk between chunks. What
    is queued while a batch is being recorded makes up the next batch. Any
    other event returns only once it and every event before it are recorded
    and handed to the reader, so what follows a boundary can rely on the
    journal up to it.

    A full stream suspends the hand-over until a reader frees a slot (Eio
    backpressure), and the publisher with it at the next event that waits.
    After {!reader_gone} the bus is skipped altogether. Without a recorder the
    event goes straight to the stream.

    @raise Invalid_argument after {!close}: a publish after the end of the
    turn is a publisher defect, never a delivery. *)
val publish : t -> keeper_chat_event -> unit

(** [close t] declares that no event follows. Idempotent. It returns once
    every event published before it is recorded. The reader takes it after
    those events; a full stream suspends this call exactly as it suspends
    [publish]. A close cancelled while suspended has
    added nothing and leaves the bus open, so a later close still ends the
    turn. The closed flag is set when this call returns, which can be after
    the reader has taken the sentinel; the one publisher fiber is inside this
    call for that window, so no [publish] can land in it. After
    {!reader_gone} there is nobody to hand the sentinel to and this call adds
    nothing. *)
val close : t -> unit

(** [reader_gone t] declares that the bus's consumer has stopped reading and
    will not read again. Idempotent, suspends nowhere, and releases whoever is
    already waiting for room.

    The bus holds one turn's events for one consumer, and its bounded window
    is backpressure on a consumer that is slower than the turn. A consumer
    that leaves instead — a failed adapter, an unconfigured connector, an
    operator interrupt — turns that window into a wedge: the turn fills it,
    suspends in [publish], never returns, and never releases the Owner's turn
    slot. Calling this on the way out replaces that with a drop: {!publish}
    keeps feeding the recorder, which holds the durable record, and stops
    feeding the bus, which nobody is reading.

    Every consumer reaches this whatever ends it, so no consumer has to read
    events it does not want in order to keep the turn alive. *)
val reader_gone : t -> unit

(** [subscribe t] blocks until an event is available and returns it, or
    returns [Closed] once the publisher has closed the bus and every earlier
    event has been read. *)
val subscribe : t -> keeper_chat_event next

(** [subscribe_published t] is {!subscribe} with the seq and ts the bus
    stamped at publish time. The wire adapter reads through this so the frame
    id is the journal seq and the projected timestamp is the journaled ts. *)
val subscribe_published : t -> published next

(** [take_nonblocking t] returns the next queued event, or [None] when the
    bus is empty or closed. Test support: it bypasses the blocking
    [subscribe] contract and must not sit on a live read path. *)
val take_nonblocking : t -> keeper_chat_event option

val api_usage_to_json : Agent_core.Types.api_usage -> Yojson.Safe.t

(** JSON for cumulative mid-stream counters and provider-reported charge:
    only reported fields appear, so "not reported" stays distinguishable from 0.
    Non-finite charges are omitted to keep live projection JSON valid. *)
val delta_usage_to_json : Agent_core.Types.delta_usage -> Yojson.Safe.t

val stream_protocol_error_kind_to_string : stream_protocol_error_kind -> string
val stream_protocol_error_kind_of_string :
  string -> stream_protocol_error_kind option
val stream_protocol_error_summary : stream_protocol_error -> string
val stream_protocol_error_to_json : stream_protocol_error -> Yojson.Safe.t

(** Exact run generation, server stream scope and content index own model activity. Provider
    message ids are optional correlation only. Observed requires a nonempty
    accepted payload; Ended closes only that occurrence, not the response,
    tool, or Keeper turn. The strict shared codec rejects duplicate/unknown
    keys, invalid indices and unknown channels/states. Generation, scope and
    index are nonnegative JSON safe integers via {!Shared_types.Json_safe_integer.of_json},
    so browser and server consumers share the same exact numeric identity. *)
val model_content_activity_to_json : model_content_activity -> Yojson.Safe.t
val model_content_activity_of_json : Yojson.Safe.t -> (model_content_activity, string) result

(** Publish and return the actual sequence assigned to this event. The same
    single-publisher/backpressure contract as [publish] applies. Run publishers
    use their Run_started sequence as the content generation, so worker-local
    scope counters can restart without colliding in an appended journal. *)
val publish_with_sequence : t -> keeper_chat_event -> int

(** A response identity is an indivisible generation/scope pair; malformed or
    partial objects reject. *)
val response_identity_to_json : response_identity -> Yojson.Safe.t
val response_identity_of_json : Yojson.Safe.t -> (response_identity, string) result

val generated_media_to_json : generated_media -> Yojson.Safe.t
val generated_media_of_json : Yojson.Safe.t -> (generated_media, string) result
(** Strict wire and journal value codec. Missing ownership, duplicate or
    unknown fields and invalid block coordinates are rejected. *)

(** The one [response] field of a journaled event. A missing, duplicate, null
    or malformed field rejects. *)
val response_identity_of_fields : (string * Yojson.Safe.t) list -> (response_identity, string) result

(** A complete observed response, or server text when [owner_field] is
    absent. A [scope_field], which only an older format wrote, rejects, so
    model text of that format is not read as server text. Duplicate fields
    and invalid identities reject. *)
val text_response_of_fields : owner_field:string -> scope_field:string -> (string * Yojson.Safe.t) list -> (text_response, string) result
