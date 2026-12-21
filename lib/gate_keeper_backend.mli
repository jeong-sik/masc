(** Gate_keeper_backend -- adapter between the Channel Gate and the keeper subsystem.

    This module owns the coupling to [Keeper_tool_surface], [Client_identity],
    and [Workspace].  The gate orchestrator ([Channel_gate]) calls
    {!dispatch} without knowing how keeper dispatch works internally.

    The return type {!Gate_protocol.dispatch_result} lives in
    [Gate_protocol] so that [Channel_gate] does not need to depend
    on this module for type definitions.

    @since 2.222.0 *)

(** {1 Connector delivery} *)

type mention_source =
  | Message_body
  | Authored_text of string
  | Recorded_mentions of Keeper_identity.Keeper_id.t list

type connector_delivery =
  { continuation_channel : Keeper_continuation_channel.t
  ; surface : Surface_ref.t
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; mention_source : mention_source
    (** Use [Message_body] only for a plain message. Supply [Authored_text]
        before adding display content (including the empty string) or
        [Recorded_mentions] when replaying a durable first observation. *)
  ; attachments : Keeper_chat_operation_payload.connector_attachment list
  ; fork_candidate : Keeper_fork_dialogue.address option
  }
(** Immutable projection of the connector-owned delivery coordinates. The leaf
    supplies [fork_candidate] only for a verified text dialogue. The
    adapter never derives eligibility from untrusted metadata.
    [workspace_id] is the connector workspace identity (Discord guild / Slack
    team); [None] is the explicit typed absence (e.g. a Discord DM), never an
    empty string. *)

val accept_connector :
  delivery:connector_delivery ->
  clock:_ Eio.Time.clock ->
  config:Workspace.config ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  keeper_name:string ->
  idempotency_key:string ->
  metadata:(string * string) list ->
  content:string ->
  Gate_protocol.dispatch_result
(** Commit one in-process connector event as a per-Keeper durable operation
    before returning. The connector leaf owns {!connector_delivery};
    this adapter neither identifies products nor derives routes from
    product-specific metadata. The producer's typed request identity is the
    receipt identity even when replaying an older operation. A channel
    fork reports its journal id separately from that identity. The typed [delivery.workspace_id] is persisted on
    the durable user row like the speaker identity; any disagreement between
    the typed delivery, the gate [channel_workspace_id], or the connector
    metadata fails closed instead of guessing a workspace. *)

val accept_connector_with_model :
  model_choice:Keeper_chat_operation_payload.discord_selection ->
  delivery:connector_delivery ->
  clock:_ Eio.Time.clock ->
  config:Workspace.config ->
  Channel_gate.dispatch_fn
(** Submit a confirmed direct model selection as an ordinary queued turn.
    Explicit automatic routing is also a selection. A sessionless fork would not
    see the selected lane or the original chat operation. *)

val dispatch :
  clock:_ Eio.Time.clock ->
  config:Workspace.config ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  keeper_name:string ->
  idempotency_key:string ->
  metadata:(string * string) list ->
  content:string ->
  Gate_protocol.dispatch_result
(** Commit a generic HTTP Gate message as one durable Keeper operation and
    return its operation-backed [message_request] immediately. *)

val agent_name_for_channel_actor :
  channel:string ->
  channel_workspace_id:string ->
  channel_user_id:string ->
  string
(** Deterministic keeper session key for one external actor inside one
    external workspace/thread. *)

type connector_turn_context =
  { guidance : string list
      (** Host guidance for the whole turn, one line each: the channel
          metadata, how the channel keeps a reply ([context.reply_delivery])
          and how to present rich content on Slack ([context.slack_drawing])
          or Discord ([context.discord_drawing]). A
          metadata value such as a channel name stays on its one line,
          whatever line break it carries. *)
  ; quoted : Keeper_input_entry.quoted list
      (** What the message answers and the room around it, one line each,
          with who wrote each line. *)
  }

val connector_turn_context :
  channel:string ->
  metadata:(string * string) list ->
  quoted:Keeper_input_entry.quoted list ->
  connector_turn_context
(** What a connector turn shows besides its tagged inputs
    ({!Keeper_input_entry.render}). Who wrote and where it came in are on
    the input's tag, not here. *)

val contextualize_message :
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  metadata:(string * string) list ->
  quoted:string list ->
  content:string ->
  string
(** Render a stable external-channel context envelope ahead of the raw
    user message so keeper memory can retain actor/channel metadata.
    [quoted] is what the message answers, one line each; it sits between the
    metadata and the message. The [context.reply_delivery] section of
    config/prompts/keeper.md tells the Keeper which text the channel keeps.
    Slack and Discord then add [context.slack_drawing] or
    [context.discord_drawing], with the channel's supported formats and
    the Skill to consult for examples. *)

val surface_context_for_metadata :
  channel:string -> (string * string) list -> Yojson.Safe.t option
(** Project connector-neutral [viewing_context] metadata into the durable
    [surface_context] object consumed by {!Keeper_turn.surface_context_to_instructions}. *)

val filesystem_safe_or_unknown : string -> string
(** Sanitize a value for use as a filesystem path component.
    Replaces everything outside [A-Za-z0-9_-] with '_'.
    Empty or fully-stripped values collapse to "unknown". *)
