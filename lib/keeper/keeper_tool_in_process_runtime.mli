(** In-process runtime handlers for descriptor-backed workspace tools.

    Hosts handlers for descriptors whose executor is [In_process] —
    pure OCaml-runtime functions with no sandbox, no host process spawn, no
    remote MCP. Dispatch uses producer-owned [Keeper_tool_execution.t]
    results; raw string entrypoints are compatibility projections only. *)

open Keeper_types
open Keeper_meta_contract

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

val network_read_effect : network_read_replay -> Outside_text_laws.effect_kind

val network_read_gate_input : network_read_replay -> Yojson.Safe.t
(** The Gate envelope a network_read call submits:
    [{"capability": "web_search" | "web_fetch", "input": <args>}].
    {!network_read_replay_of_gate_input} reads it back to the same value. *)

val handle_web_search_with_outcome
  :  fits_ceiling:(string -> bool)
  -> config:Workspace.config
  -> meta:keeper_meta
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?gate_context:(unit -> Keeper_gate.causal_context)
  -> ?gate_grant:Keeper_gate.cycle_grant
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

val handle_web_fetch_with_outcome
  :  fits_ceiling:(string -> bool)
  -> config:Workspace.config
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
    cluster handler for [masc_get_metrics] / [masc_agent_card].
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
    [Tool_misc.dispatch], or [Tool_misc.read_lane] for a tool that reads Lanes,
    whose result names the writers of the text it shows.
    [source_context] is the frozen invocation snapshot;
    missing original execution remains unobserved rather than using [meta].
    [continuation_channel] is the channel of the running turn; a question
    asked with [masc_ask] in a Slack conversation records it as the place its
    answer returns to, and is shown there as a post of this Keeper, through the
    Gate [gate_context] and [gate_grant] belong to. *)
val handle_masc_misc_with_outcome
  : config:Workspace.config -> meta:keeper_meta
  -> source_context:Keeper_tool_call_log_context.turn_context option
  -> continuation_channel:Keeper_continuation_channel.t option
  -> release_post:Keeper_chat_writer.release_post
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
(** [keeper_code_query]: a name or a file's outline read in the Keeper's
    sandbox, or one language-server session there per [question], which the
    Gate judges as an effect. A parked question is replayed by the host with
    [gate_grant]. *)

(** [handle_masc_schedule_with_outcome] is the descriptor-projection
    cluster handler for [masc_schedule_*] tools. [result_projection] is the
    projection the lane running the call applies to a result; a paged answer
    ([masc_schedule_notes_list]) cuts its page to that ceiling. [turn_ref] is
    the turn that makes the call: a schedule it writes names it
    ([Schedule_domain.written_in]). *)
val handle_masc_schedule_with_outcome
  :  config:Workspace.config
  -> meta:keeper_meta
  -> result_projection:Tool_output.model_projection
  -> ?continuation_channel:Keeper_continuation_channel.t
  -> ?turn_ref:Ids.Turn_ref.t
  -> name:string
  -> args:Yojson.Safe.t
  -> unit
  -> Keeper_tool_execution.t

(** [handle_masc_file_with_outcome] is the in-process
    handler for the provider Files tool [masc_file_list]: it
    resolves the server root switch + net from {!Eio_context} and the API key
    from the [DEEPSEEK_API_KEY] environment. The key is an account of the
    host, so a call whose [account_request] the access refuses
    ({!Runtime_account_access.authorize_host_for} [Files_api], plan D4b)
    fails before it reads the key: a registered Operator Keeper's turn reads
    it, a person's Keeper's does not. Every failure is an explicit typed
    failure. *)
val handle_masc_file_with_outcome
  :  account_request:Runtime_account_access.request
  -> name:string
  -> unit
  -> Keeper_tool_execution.t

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
