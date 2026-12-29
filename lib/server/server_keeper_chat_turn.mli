(** Runs one chat turn: streams its events, writes its rows, and says how it was delivered. *)

(** {1 Owner operation turn execution} *)

type queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | Transcript_persist_failed
  | Stream_projection_failed

type turn_failure =
  { kind : queued_turn_failure_kind
  ; detail : string
  ; issue : Keeper_chat_notice.t  (** What the reader was told. *)
  ; turn_ref : Ids.Turn_ref.t option
      (** The turn whose answer or refusal this is. [None] when the turn failed
          before it said which one it was. *)
  }

type queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Handed_over of { outcome_ref : string }
      (** The request ended without an answer or a failure, and the Keeper's
          next turn takes the decision it waited for. *)
  | Failed of turn_failure

(** The claimed operation, as its Owner hands it to the turn. *)
type submission =
  { operation_id : Keeper_owner.Chat_operation.Operation_id.t
  ; run : Server_keeper_operation_transcript.run
      (** Which run of the operation the turn is. *)
  ; admission_token : Keeper_turn_dispatch_authority.token
  ; surface : Surface_ref.t
  ; speaker : Keeper_chat_store.speaker
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; extra_mentions : Keeper_identity.Keeper_id.t list
  ; slack_bot_id : Authz_types.Slack_bot_id.t option
  ; slack_secondary_content : bool option
      (* The same observation as the turn's quoted writers. *)
  ; passive_quote : Keeper_chat_store.passive_quote option
      (** What the turn quoted from its conversation's passive rows; its
          user row records it. *)
  ; dashboard_sender : Authz_types.User_id.t option
      (** The person the route admitted as the message's writer
          ({!Keeper_chat_operation_payload.dashboard_writer}); its user
          row records it. *)
  ; input_writers : Outside_text_writer.identity list
      (** Whose words the turn's rendered input carries
          ({!Keeper_input_entry.writers}). The turn adds them to its
          session record before it runs. *)
  ; input_marker : Keeper_input_marker.t
      (** The mark the rendered input's host lines open with
          ({!Keeper_input_entry.render}). The turn names it in the
          Admitted Request Source. *)
  ; chat_writer : Keeper_chat_writer.t
      (** Who wrote the message, read once when the turn was prepared.
          The input speaker, the turn owner and the principal all read
          this judgment. *)
  }

val process_single_turn :
  batch_binding:(Keeper_chat_operation.Operation_id.t * Keeper_chat_operation.Operation_id.t) option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  submission:submission ->
  state:Mcp_server.server_state ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  payload:Server_keeper_chat_request.keeper_chat_stream_request ->
  run_id:string ->
  message_id:string ->
  agent_name:string ->
  events:Keeper_chat_events.t ->
  queued_turn_outcome
(** Execute one already-claimed Owner operation and publish its live turn
    events. The operation owns transcript provenance, admission, cancellation,
    and terminal settlement; this function never creates another durable
    request identity. A reader that leaves changes nothing here: it says so to
    [events]. [user_row_origin] decides whether the operation appends the user
    row or observes an upstream append.

    A turn that ends with nothing to show is a failure, never an invented
    sentence. The cancellation of this fiber is raised, after the tools that
    ran got their rows; then no end is published. *)

val queued_turn_failure_kind_to_string : queued_turn_failure_kind -> string

val chat_operation_failure_kind_of_queued : queued_turn_failure_kind -> Keeper_chat_operation.failure_kind

val canonical_user_attachment_ids : Server_keeper_chat_request.keeper_chat_stream_request -> Agent_core_sha256.t list
(** The stored attachments the message came with, each once. *)

val tool_result_attachment_ids : dated_store_root:Dated_jsonl.Store.root -> keeper_name:string -> execution_id:Ids.Execution_id.t -> Agent_core_sha256.t list
(** The attachments a tool call stored, as its committed row names them. *)

val publish_turn_failure :
  Keeper_chat_events.t -> message:string -> turn_failure -> queued_turn_outcome
(** Tells the reader of [events] that the turn failed, with the failure's
    [issue], and answers that failure. The issue comes from here even when the
    journal failed to append its row: the last event of an earlier segment
    cannot identify this turn. *)
