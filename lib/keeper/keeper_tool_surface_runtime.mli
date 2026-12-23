(** Discord and Slack surface tool runtime handlers extracted from
    {!Keeper_tool_in_process_runtime}:
    - [keeper_surface_read] (Discord / Slack / local lane reads)
    - [keeper_surface_post] + [replay_connector_post_with_outcome]
    - [keeper_surface_react] + [replay_connector_reaction_with_outcome]
    - [keeper_surface_start_thread] + [replay_connector_thread_with_outcome]
    - [keeper_surface_slack_session] + [replay_connector_slack_session_with_outcome]

    Parameterized over the external Gate executor via {!Make} so Gate
    admission stays owned by {!Keeper_tool_in_process_runtime} with zero
    dependency cycle. *)

open Keeper_meta_contract

type connector_post_replay = Keeper_connector_post_replay.connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; document : Discord_document.t option
      ; files : Keeper_surface_post.discord_files
      ; approved : Keeper_post_uploads.t
      ; reply_to_message_id : string option
      }
  | Replay_discord_ask_post of
      { input : Yojson.Safe.t
      ; ask_id : string
      ; channel_id : string
      ; content : string
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; ask_id : string option
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      ; approved : Keeper_post_uploads.t
      }

module type GATE = sig
  val with_external_gate_execution :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    operation:string ->
    input:Yojson.Safe.t ->
    call_summary:string option ->
    (Keeper_gate.authorization_source -> Keeper_tool_execution.t) ->
    Keeper_tool_execution.t

  (** The same for an effect with long work before it: a review by a model,
      files to read. The callback does that work and gives the effect, or gives
      the refusal that stands in for it. A call that comes with the approval of
      its request does the work first and spends the approval right before the
      effect. A refusal then spends nothing. *)
  val with_prepared_gate_execution :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    operation:string ->
    input:Yojson.Safe.t ->
    call_summary:string option ->
    (unit ->
     ( Keeper_gate.authorization_source -> Keeper_tool_execution.t
     , Keeper_tool_execution.t )
     result) ->
    Keeper_tool_execution.t
end

module Make (_ : GATE) : sig
  val surface_target :
    config:Workspace.config -> meta:keeper_meta ->
    continuation_channel:Keeper_continuation_channel.t option -> args:Yojson.Safe.t ->
    [ `Post | `Reaction | `Slack_session ] ->
    ([ `Target of Keeper_surface_post.post_target | `Slack_message of string * string ],
    Keeper_tool_execution.t) result

  val handle_surface_read_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> continuation_channel:Keeper_continuation_channel.t option
    -> principal:Outside_text_writer.principal
    -> args:Yojson.Safe.t
    -> Keeper_tool_execution.t

  val discord_rest_error : Discord_rest_client.error -> Keeper_tool_execution.t

  (** [release_post] is asked about every text for the conversation of
      [continuation_channel]: a post, a question, the name of a new thread or a
      session title. A Telegram or iMessage post goes out without it, since no
      cable answers those channels. It is asked after the Gate, or, when the
      call brings its approval, before that approval is spent. An [Error] sends
      nothing and the Keeper reads why. *)

  val replay_connector_post_with_outcome :
    config:Workspace.config ->
    meta:keeper_meta ->
    release_post:Keeper_chat_writer.release_post ->
    ?turn_ref:Ids.Turn_ref.t ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    connector_post_replay ->
    Keeper_tool_execution.t

  val replay_connector_reaction_with_outcome :
    config:Workspace.config ->
    meta:keeper_meta ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    Keeper_surface_reaction.reaction ->
    Keeper_tool_execution.t

  val replay_connector_thread_with_outcome :
    config:Workspace.config ->
    meta:keeper_meta ->
    release_post:Keeper_chat_writer.release_post ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    Keeper_surface_thread.thread ->
    Keeper_tool_execution.t

  val replay_connector_slack_session_with_outcome :
    config:Workspace.config ->
    meta:keeper_meta ->
    release_post:Keeper_chat_writer.release_post ->
    ?continuation_channel:Keeper_continuation_channel.t ->
    ?gate_context:(unit -> Keeper_gate.causal_context) ->
    ?gate_grant:Keeper_gate.cycle_grant ->
    Keeper_surface_slack_session.session_control ->
    Keeper_tool_execution.t

  val handle_surface_slack_session_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> release_post:Keeper_chat_writer.release_post
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:(unit -> Keeper_gate.causal_context)
    -> ?gate_grant:Keeper_gate.cycle_grant
    -> args:Yojson.Safe.t
    -> unit
    -> Keeper_tool_execution.t

  val handle_surface_start_thread_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> release_post:Keeper_chat_writer.release_post
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:(unit -> Keeper_gate.causal_context)
    -> ?gate_grant:Keeper_gate.cycle_grant
    -> args:Yojson.Safe.t
    -> unit
    -> Keeper_tool_execution.t

  val handle_surface_react_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:(unit -> Keeper_gate.causal_context)
    -> ?gate_grant:Keeper_gate.cycle_grant
    -> args:Yojson.Safe.t
    -> unit
    -> Keeper_tool_execution.t

  val surface_post_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> release_post:Keeper_chat_writer.release_post
    -> ?turn_ref:Ids.Turn_ref.t
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:(unit -> Keeper_gate.causal_context)
    -> ?gate_grant:Keeper_gate.cycle_grant
    -> ?ask:Keeper_ask.ask
    -> args:Yojson.Safe.t
    -> unit
    -> Keeper_tool_execution.t

  val handle_surface_post_with_outcome
    :  config:Workspace.config
    -> meta:keeper_meta
    -> release_post:Keeper_chat_writer.release_post
    -> ?turn_ref:Ids.Turn_ref.t
    -> ?continuation_channel:Keeper_continuation_channel.t
    -> ?gate_context:(unit -> Keeper_gate.causal_context)
    -> ?gate_grant:Keeper_gate.cycle_grant
    -> args:Yojson.Safe.t
    -> unit
    -> Keeper_tool_execution.t

  module For_testing : sig
    val discord_live_read_view :
      mode:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result

    val discord_live_read_writers :
      mode:string ->
      Yojson.Safe.t ->
      (Outside_text_writer.identity list, string) result

    val slack_files_held :
      base_path:string -> keeper:string -> Keeper_surface_post.slack_files ->
      (unit, string) result

    val slack_files_promoted :
      base_path:string -> Keeper_surface_post.slack_files -> (unit, string) result

    val slack_post_blocks :
      mention_user_ids:string list ->
      content:string ->
      Keeper_surface_post.slack_files ->
      Keeper_surface_post.rich_block list option ->
      Keeper_surface_post.rich_block list

    val replay_connector_post_with_senders :
      config:Workspace.config ->
      meta:keeper_meta ->
      ?release_post:Keeper_chat_writer.release_post ->
      ?turn_ref:Ids.Turn_ref.t ->
      ?continuation_channel:Keeper_continuation_channel.t ->
      ?gate_grant:Keeper_gate.cycle_grant ->
      ?discord_document_send:
        (on_file_post:(string Connector_laws.upload_status -> unit) ->
         Discord_rest_client.document -> (string, Channel_gate_discord_state.send_error) result) ->
      ?discord_send:
        (channel_id:string ->
         content:string ->
         reply_to_message_id:string option ->
         mention_user_ids:string list ->
         attachments:Channel_gate_discord_state.post_attachments option ->
         on_posted:(string -> unit) ->
         on_file_post:(string Connector_laws.upload_status -> unit) ->
         (string, Channel_gate_discord_state.post_error) result) ->
      ?slack_send:
        (thread_ts:string option ->
         channel:string ->
         content:string ->
         blocks:Yojson.Safe.t list ->
         mention_user_ids:string list ->
         (string option, Keeper_chat_slack_post.error) result) ->
      ?slack_question_edit:Keeper_ask_slack_message.edit ->
      ?slack_files_send:
        (channel_id:string ->
         thread_ts:string option ->
         message:Slack_rest_client.upload_message ->
         files:Slack_rest_client.upload_file_spec list ->
         (string list, Keeper_chat_slack_post.error) result) ->
      connector_post_replay ->
      Keeper_tool_execution.t
    (** Discord senders report text chunks via [on_posted]. Only the final
        document request calls [on_file_post], following the attempt and
        response callbacks of {!Discord_rest_client.post_document}. Without
        [release_post] no cable holds the text. *)

    val replay_connector_reaction_with_sender :
      config:Workspace.config ->
      meta:keeper_meta ->
      ?continuation_channel:Keeper_continuation_channel.t ->
      ?gate_context:(unit -> Keeper_gate.causal_context) ->
      ?gate_grant:Keeper_gate.cycle_grant ->
      discord_react:(authorize:Discord_rest_client.authorization ->
                     channel_id:Discord_rest_client.snowflake ->
                     message_id:Discord_rest_client.snowflake ->
                     emoji:Discord_rest_client.reaction_emoji ->
                     (unit, Channel_gate_discord_state.send_error) result) ->
      Keeper_surface_reaction.reaction ->
      Keeper_tool_execution.t
    (** Replay through the Gate with the Discord request replaced. The sender
        receives the same per-attempt authorization as the REST client. *)

    val replay_connector_slack_session_with_exec :
      config:Workspace.config ->
      meta:keeper_meta ->
      ?release_post:Keeper_chat_writer.release_post ->
      ?continuation_channel:Keeper_continuation_channel.t ->
      exec:
        (token:string ->
         Keeper_surface_slack_session.session_control ->
         (unit, Slack_chat_stream.error) result) ->
      Keeper_surface_slack_session.session_control ->
      Keeper_tool_execution.t
  end
end
