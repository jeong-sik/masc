(** In-process runtime handlers for descriptor-backed workspace tools.

    Hosts handlers for descriptors whose executor is [In_process] —
    pure OCaml-runtime functions with no sandbox, no host process spawn, no
    remote MCP. Dispatch uses producer-owned [Keeper_tool_execution.t]
    results; raw string entrypoints are compatibility projections only. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

val handle_tools_list
  :  capability_surface:Keeper_capability_surface.t
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Real Keeper-turn handler. The list surface has no search affordance. *)

val handle_capability_search
  :  capability_surface:Keeper_capability_surface.t
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

val network_read_gate_operation : string

type network_read_replay =
  | Replay_web_search of Yojson.Safe.t
  | Replay_web_fetch of Yojson.Safe.t

val network_read_replay_of_gate_input :
  Yojson.Safe.t -> (network_read_replay, string) result
(** Decode the exact producer-owned Gate envelope for WebSearch/WebFetch.
    Replay never reconstructs arguments or guesses a capability. *)

val network_read_call_summary : network_read_replay -> string option
(** The one line a network_read approval is about: WebSearch states its
    [query], WebFetch its [url], each read as that leaf's own argument. This
    is the network_read tool's declared call summary; the submitting handler
    and the replay engine both state it through this function. [None] when
    the leaf's argument is absent, not a string, or blank. *)

val network_read_gate_input : network_read_replay -> Yojson.Safe.t
(** The Gate envelope a network_read call submits:
    [{"capability": "web_search" | "web_fetch", "input": <args>}].
    {!network_read_replay_of_gate_input} reads it back to the same value. *)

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

val connector_post_replay_of_gate_input :
  Yojson.Safe.t -> (connector_post_replay, string) result
(** Decode the exact durable connector request emitted by
    [handle_surface_post_with_outcome]. The original JSON value is retained
    and used for one-shot Gate consumption; content, blocks, and the exact
    validated mention allowlist are never truncated or reconstructed for
    replay. *)

val connector_post_replay_target :
  connector_post_replay -> Keeper_surface_post.post_target
(** Recover the exact terminal surface target carried by the durable request.
    Host replay uses this receipt to settle the enclosing turn as an external
    effect instead of delivering a second assistant reply. *)

val connector_post_call_summary : connector_post_replay -> string option
(** The one line a connector_post approval is about: the connector, the
    channel, and the first non-blank line of the content, all from the typed
    request. This is the connector_post tool's declared call summary; the
    submitting handler and the replay engine both state it through this
    function. [None] when the content is blank. *)

val replay_connector_post_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  connector_post_replay ->
  Keeper_tool_execution.t
(** Spend the approved connector grant and send its exact durable request.
    This is the producer-owned continuation for connector posts; it does not
    ask the model to copy a potentially large approved payload. *)

val handle_web_search_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

val handle_web_fetch_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

val handle_context_status_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ctx_work:working_context
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

val handle_memory_write_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** Validate [args] and atomically upsert this Keeper's current Memory OS
    snapshot. This is an internal self-write, not an external Gate effect. *)

val handle_constitution_write_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** Write one norm into this world's constitution. An internal
    self-write like the memory tools, not an external Gate effect. *)

val handle_constitution_remove_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** Take one norm back out of this world's constitution. *)

val handle_memory_retract_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** Atomically retract one exact ordinary-current Memory OS fact. This is an
    internal self-write, not an external Gate effect. *)

val handle_browser_tabs_with_outcome : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t
(** One browser-lane queue hop (masc_browser_tabs); no gate — the verb set
    is closed and read-only at the state layer. *)

val handle_browser_read_with_outcome : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t

val handle_browser_session_with_outcome : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t

val handle_browser_interact_with_outcome : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t

val handle_browser_goto_with_outcome : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t



val handle_browser_act_with_outcome :
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config -> meta:keeper_meta ->
  args:Yojson.Safe.t -> Keeper_tool_execution.t

val handle_wiki_search_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t
val handle_wiki_read_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> args:Yojson.Safe.t -> Keeper_tool_execution.t

(** Destination from the handler's own argument, binding and channel checks,
    before reaching the Gate or a remote service. Slack reactions address a
    message rather than a thread. [Error] preserves the handler refusal. *)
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
(** A Slack read from a Slack turn requires the original registration in
    [continuation_channel] at each request and before returning the result.
    [principal] is whom the turn works for: a Slack thread read marks each
    message with its writer's standing to it ({!Outside_text_writer}). A
    refusal is a failed outcome whose class comes from its error code
    ({!Tool_args.failure_class_of_error_code}); a lane label the caller can
    correct is a [Policy_rejection]. Local pages use the chat store's physical
    cursor and apply the existing row limit before reading. Invalid/stale
    cursors and unreadable rows fail without publishing a next-page cursor. *)

val discord_rest_error : Discord_rest_client.error -> Keeper_tool_execution.t
(** Preserve the typed Discord REST cause in the error code and failed
    disposition. Exposed to test the read path without live network calls. *)

val replay_connector_reaction_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_reaction.reaction ->
  Keeper_tool_execution.t
(** Spend the approved grant and add exactly the approved reaction, after
    checking again that the channel is bound. *)

val replay_connector_thread_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_thread.thread ->
  Keeper_tool_execution.t
(** Spend the approved grant and start exactly the approved thread, after
    checking again that the channel is bound. *)

val replay_connector_slack_session_with_outcome :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  Keeper_surface_slack_session.session_control ->
  Keeper_tool_execution.t
(** Spend the approved grant and apply exactly the approved Slack session
    rename or close, after checking again that the channel is reachable. *)

val handle_surface_slack_session_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Rename or close a Slack agent session ([keeper_surface_slack_session]). *)

val handle_surface_start_thread_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Start a Discord thread from a message ([keeper_surface_start_thread]). *)

val handle_surface_react_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** [keeper_surface_react]: one emoji reaction on a Discord message in a bound
    channel or a thread under one, or on a Slack message in a channel or DM
    the Keeper's own app belongs to ([reactions.add]). It does not end the
    turn. *)

val handle_surface_post_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?turn_ref:Ids.Turn_ref.t
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** Dashboard posts retain the original invocation's outer Keeper [turn_ref].
    [None] means the caller has no turn context; metadata is not used to infer
    one. Connector delivery authority and the post's terminal receipt are
    independent of this transcript provenance. *)

(** [handle_voice_with_outcome] dispatches to
    [Keeper_tool_voice_runtime.handle_voice_tool_with_outcome] by [name]. Caller
    must pass a name in the voice cluster. *)
val handle_voice_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [handle_masc_task_with_outcome] is the descriptor-projection
    cluster handler for [masc_task_*] tools (add_task / batch_add_tasks /
    claim_next / task_history / tasks / transition / update_priority).
    Constructs a [Task.Handlers.context] from
    [config + meta.name + sw=None] and calls [Task.Tool.dispatch]. *)
val handle_masc_task_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** [handle_masc_plan_with_outcome] is the descriptor-projection
    cluster handler for the [masc_plan_*] tools (set_task / get_task /
    clear_task). Uses the same Task actor as Keeper Task dispatch. *)
val handle_masc_plan_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** [handle_masc_run_with_outcome] is the descriptor-projection
    cluster handler for [masc_run_*] tools (deliverable / get / init /
    list / log / plan). Constructs a [Tool_run.context] from [config] and
    keeper [meta], then calls [Tool_run.dispatch]. *)
val handle_masc_run_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** [handle_masc_agent_with_outcome] is the descriptor-projection
    cluster handler for [masc_get_metrics] / [masc_agent_fitness] /
    [masc_agent_card].
    Constructs a [Tool_agent.context] from [config + meta.name] and calls
    [Tool_agent.dispatch]. *)
val handle_masc_agent_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** [handle_masc_workspace_with_outcome] is the descriptor-projection
    cluster handler for [masc_status] / [masc_heartbeat] / [masc_check] /
    [masc_goal_*]. Constructs a [Tool_workspace.context] from
    [config + meta.name] and calls [Tool_workspace.dispatch_for_keeper]. *)
val handle_masc_workspace_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

(** [handle_masc_misc_with_outcome] is the descriptor-projection
    cluster handler for [masc_config] / [masc_dashboard] / [masc_tool_help] /
    [masc_web_search] / [masc_web_fetch].
    Constructs a [Tool_misc.context] from [config + meta.name] and calls
    [Tool_misc.dispatch]. [source_context] is the frozen invocation snapshot;
    missing original execution remains unobserved rather than using [meta].
    [continuation_channel] is the channel of the running turn; a question
    asked with [masc_ask] in a Slack conversation records it as the place its
    answer returns to, and is shown there as a post of this Keeper, through the
    Gate [gate_context] and [gate_grant] belong to. *)
val handle_masc_misc_with_outcome
  : config:Workspace.config -> meta:keeper_meta
  -> source_context:Keeper_tool_call_log_context.turn_context option
  -> continuation_channel:Keeper_continuation_channel.t option
  -> ?turn_ref:Ids.Turn_ref.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> name:string -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [handle_masc_agent_timeline_with_outcome] is the
    descriptor-projection singleton handler for [masc_agent_timeline].
    Constructs a [Tool_agent_timeline.context] from [config + meta.name]
    and calls [Tool_agent_timeline.dispatch]. *)
val handle_masc_agent_timeline_with_outcome
  : config:Workspace.config -> meta:keeper_meta -> name:string -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t

val code_query_authorize
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> unit
  -> Keeper_tool_code_query.authorize
(** The Gate a language-server question passes: [keeper_code_query] as an
    effect ([Request_effect]), with the question and what it would run as the
    input the Gate stores. *)

val handle_keeper_code_query_with_outcome
  :  turn_sandbox_factory:Keeper_sandbox_factory.t option
  -> config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t
(** [keeper_code_query]: one language-server session in the Keeper's sandbox
    per question, judged by the Gate as an effect. A parked question is
    replayed by the host with [gate_grant]. *)

(** [handle_masc_schedule_with_outcome] is the descriptor-projection
    cluster handler for [masc_schedule_*] tools. [result_projection] is the
    projection the lane running the call applies to a result; a paged answer
    ([masc_schedule_notes_list]) cuts its page to that ceiling. *)
val handle_masc_schedule_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> result_projection:Tool_output.model_projection
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [handle_masc_fusion_with_outcome] is the in-process handler for the
    [masc_fusion] out-of-band panel+judge deliberation tool.  It loads the
    [fusion] policy from runtime.toml and delegates durable async submission to
    {!Fusion_tool.handle}. The common async lifecycle mints the run id.

    Resolves the server ROOT switch + net from {!Eio_context} (the
    deliberation must outlive the keeper turn, so the turn-scoped switch is
    NOT used).  When the root switch or net is unavailable it returns an
    explicit typed failure (no silent no-op). *)
val handle_masc_fusion_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [handle_masc_file_with_outcome] is the in-process
    handler for the [masc_file_{upload,delete}] provider Files tools: it
    resolves the server root switch + net from {!Eio_context} (same reason as
    fusion: the upload must not be tied to the keeper turn) and the API key
    from the [DEEPSEEK_API_KEY] environment. The key is an account of the
    host, so a call whose [account_request] the access refuses
    ({!Runtime_account_access.authorize_host_for} [Files_api], plan D4b)
    fails before it reads the key: a registered Operator Keeper's turn reads
    it, a person's Keeper's does not. Every failure is an explicit typed
    failure. *)
val handle_masc_file_with_outcome
  :  account_request:Runtime_account_access.request
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [fusion_status_json] projects the calling keeper's
    fusion runs to the masc_fusion_status tool's JSON string. With an empty
    [run_id] it lists every tracked run owned by [keeper]
    ([{ ok; count; runs }]); with a non-empty [run_id] it returns the owned
    single run ([{ ok; found; run }]) or a not-found envelope
    ([{ ok; found = false; run_id; status = "not_found" }]). A run owned by a
    different keeper is reported as not found. Each run's status is rendered as
    ["running"], ["completed"] (ok), or ["failed"] (denied / sink-failed /
    aborted). Pure over [registry] so tests can pass an isolated
    [Fusion_run_registry.create ()]. *)
val fusion_status_json
  :  registry:Fusion_run_registry.t
  -> keeper:string
  -> run_id:string
  -> string

(** in-process handler for the [masc_fusion_status]
    read-only tool. Parses the optional [run_id] argument and projects the
    process-wide [Fusion_run_registry.global], scoped
    to [meta.name]. Explicit run lookup also returns original durable Board
    evidence and separate Keeper decisions, even when the registry entry is
    not retained. *)
val handle_masc_fusion_status
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> unit
  -> string

(** [handle_analyze_image_with_outcome].
    Accepts exactly one stored [artifact] or sandbox [path]. A path is read
    through the existing sandbox runner, validated and stored for this Keeper
    before the ordinary vision sub-call. Requires [config] and Eio context for
    path ingestion; never reads arbitrary host files. [complete] is the existing
    provider injection used by feature tests. *)
val handle_analyze_image_with_outcome
  :  ?complete:Keeper_vision_tool.complete_fn
  -> ?config:Workspace.config
  -> ?turn_sandbox_factory:Keeper_sandbox_factory.t
  -> ?tool_use_id:string
     (* #35456: parent invocation identity for candidate-row join. *)
  -> ?trace_id:string
  -> ?sw:Eio.Switch.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** descriptor-projection cluster handler for the
    [masc_keeper_*] ctx-free tool surface.
    Dispatches via [Keeper_dispatch_ref] registered by [Keeper_tool_surface] at
    module load.  Receives [meta] so callers like [masc_keeper_status]
    can resolve the "self" target when the [name] argument is empty. *)
val handle_masc_keeper_with_outcome
  :  publication_recovery_provider:
       Keeper_publication_recovery_availability.provider
  -> ?sw:Eio.Switch.t
  -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
  -> ?proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t
  -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?mcp_session_id:string
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

val handle_masc_local_runtime_with_outcome
  :  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

module For_testing : sig
  val discord_live_read_view :
    mode:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
  (** The data a live Discord read of [mode] returns for the response body
      [data]: its shape check, then the fields the mode keeps. *)

  val discord_files_held :
    base_path:string -> keeper:string -> Keeper_surface_post.discord_files ->
    (unit, string) result
  (** The check a Discord post's files pass before approval: each id is
      readable by [keeper], and a voice message's bytes are audio MASC can
      transcode. It changes no file. *)

  val discord_files_promoted :
    base_path:string -> Keeper_surface_post.discord_files -> (unit, string) result
  (** Makes a Discord post's files durable. The post handler calls it last,
      after the binding, target and mention checks, right before the gate. *)

  val slack_files_held :
    base_path:string -> keeper:string -> Keeper_surface_post.slack_files ->
    (unit, string) result
  (** The check a Slack post's files pass before approval: each id is readable
      by [keeper]. It changes no file. *)

  val slack_files_promoted :
    base_path:string -> Keeper_surface_post.slack_files -> (unit, string) result
  (** Makes a Slack post's files durable right before the gate. *)

  val slack_post_blocks :
    mention_user_ids:string list ->
    content:string ->
    Keeper_surface_post.slack_files ->
    Keeper_surface_post.rich_block list option ->
    Keeper_surface_post.rich_block list
  (** The blocks a Slack post's approval pins. Beside files, custom blocks
      follow the mentions and content as blocks; files alone carry none. *)

  val replay_connector_post_with_senders :
    config:Workspace.config ->
    meta:keeper_meta ->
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
       (string option, Keeper_chat_slack.error) result) ->
    ?slack_question_edit:Keeper_ask_slack_message.edit ->
    ?slack_files_send:
      (channel_id:string ->
       thread_ts:string option ->
       message:Slack_rest_client.upload_message ->
       files:Slack_rest_client.upload_file_spec list ->
       (string list, Keeper_chat_slack.error) result) ->
    connector_post_replay ->
    Keeper_tool_execution.t
  (** Discord senders report text chunks via [on_posted]. Only the final
      document request calls [on_file_post], following the attempt and
      response callbacks of {!Discord_rest_client.post_document}. *)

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
    ?continuation_channel:Keeper_continuation_channel.t ->
    exec:
      (token:string ->
       Keeper_surface_slack_session.session_control ->
       (unit, Slack_chat_stream.error) result) ->
    Keeper_surface_slack_session.session_control ->
    Keeper_tool_execution.t
end
