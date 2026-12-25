(** Runs one chat turn: streams its events, writes its rows, and says how it was delivered. *)

(** {1 Owner operation turn execution} *)

type queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | No_visible_reply
  | Missing_turn_ref
  | Transcript_persist_failed
  | Stream_projection_failed

type queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Handed_over of { outcome_ref : string }
      (** The request ended without an answer or a failure, and the Keeper's
          next turn takes the decision it waited for. *)
  | Failed of
      { kind : queued_turn_failure_kind
      ; detail : string
      }

type turn_submission =
  | Owner_operation of
      { operation_id : Keeper_owner.Chat_operation.Operation_id.t
      ; admission_token : Keeper_turn_dispatch_authority.token
      ; execution_sw : Eio.Switch.t
      ; surface : Surface_ref.t
      ; speaker : Keeper_chat_store.speaker
      ; conversation_id : string option
      ; external_message_id : string option
      ; workspace_id : string option
      ; extra_mentions : Keeper_identity.Keeper_id.t list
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
  submission:turn_submission ->
  state:Mcp_server.server_state ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  closed:bool ref ->
  client_disconnects:(Eio.Switch.t * unit Eio.Stream.t) option ->
  payload:Server_keeper_chat_request.keeper_chat_stream_request ->
  run_id:string ->
  message_id:string ->
  agent_name:string ->
  events:Keeper_chat_events.t ->
  queued_turn_outcome option
(** Execute one already-claimed Owner operation and publish its live turn
    events. The operation owns transcript provenance, admission, cancellation,
    and terminal settlement; this function never creates another durable
    request identity. [closed] and [client_disconnects] affect only a live SSE
    projection, never the accepted operation. [user_row_origin] decides whether
    the operation appends the user row or observes an upstream append.

    With no visible blocks, the operation records a typed terminal failure
    rather than inventing assistant prose. *)

type keeper_stream_bridge_state = Keeper_chat_agent_core_stream_bridge.state
(** Per-stream AGENT_CORE event bridge state. Abstract outside tests so callers cannot
    construct synthetic stream correlation state. *)

type translated_keeper_stream_event =
  Keeper_chat_agent_core_stream_bridge.translated_event = {
  bridge_state : keeper_stream_bridge_state;
  chat_events : Keeper_chat_events.keeper_chat_event list;
}
(** Result of translating one typed AGENT_CORE stream event into keeper chat events. *)

val queued_turn_failure_kind_to_string : queued_turn_failure_kind -> string

val chat_operation_failure_kind_of_queued : queued_turn_failure_kind -> Keeper_chat_operation.failure_kind

val queued_delivery_outcome_of_turn_ref : Ids.Turn_ref.t option -> queued_turn_outcome

val committed_delivery_outcome : turn_ref:Ids.Turn_ref.t option -> (unit, 'a) result -> (queued_turn_outcome, 'a) result

val empty_reply_delivery_plan : has_visible_blocks:bool -> has_tool_calls:bool -> [> `Failure | `Tool_calls_only | `Visible_blocks ]

val control_turn_delivery : turn_outcome:Masc.Keeper_turn_outcome.t -> spoken:string option -> [> `Assistant_row of string | `Tool_calls_only ]

val publish_stream_events : redact_text:(string -> string) -> base_dir:string -> publish:(Masc.Keeper_chat_events.keeper_chat_event -> unit) -> Masc.Keeper_chat_agent_core_stream_bridge.state -> (int * Agent_core.Types.sse_event) list -> Masc.Keeper_chat_agent_core_stream_bridge.state

val canonical_user_attachment_ids : Server_keeper_chat_request.keeper_chat_stream_request -> string list

val tool_result_attachment_ids : dated_store_root:Dated_jsonl.Store.root -> keeper_name:string -> execution_id:Ids.Execution_id.t -> string list

val publish_turn_failure : Masc.Keeper_chat_events.t -> issue:Masc.Keeper_chat_notice.t -> message:string -> 'a -> 'a * Masc.Keeper_chat_notice.t option

val process_single_turn_with_outcome_ref : on_turn_ref:(Ids.Turn_ref.t -> unit) option -> batch_binding:(Keeper_chat_operation.Operation_id.t * Keeper_chat_operation.Operation_id.t) option -> user_row_origin:Masc.Keeper_chat_store.user_row_origin -> submission:turn_submission -> state:Masc.Mcp_server.server_state -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> thread_id:string -> continuation_channel:Keeper_continuation_channel.t -> closed:bool ref -> client_disconnects:(Eio.Switch.t * 'a Eio.Stream.t) option -> payload:Server_keeper_chat_request.keeper_chat_stream_request -> run_id:string -> message_id:string -> agent_name:string -> events:Masc.Keeper_chat_events.t -> queued_turn_outcome option * Masc.Keeper_chat_notice.t option
