(** A single-turn Codex app-server client.

    This is an agent-runtime boundary, not an {!Llm_provider.Llm_transport}
    implementation. Codex owns the whole turn. MASC owns process lifetime,
    typed CLI authentication admission, and terminal projection. *)

type subscription =
  | Chatgpt of { plan_type : string; email : string option }
  | Api_key
  | Provider_managed
  | Amazon_bedrock

val authentication_to_string : subscription -> string

type probe_result =
  { subscription : subscription
  ; user_agent : string option
  }

(** An account a CLI may start on ({!Runtime_account_access.authorize}). Every
    function that starts the app-server takes one; the config holds no
    account. *)
type authorized_account =
  Runtime_official_account.codex Runtime_account_access.authorized

(** A command Codex runs before a tool call, built-in or MASC's own, and
    obeys: exit status 2 refuses the call, and exit status 0 with nothing on
    standard output lets it run. The hook reads the call on standard input as
    JSON ([session_id], [tool_use_id], [tool_name], [tool_input]).

    The client gives the hook with [onFailure = "block"]. On codex-cli 0.177.4
    a hook that exits with status 1, is missing, prints what Codex cannot
    read, or has not answered within [hook_timeout_s] seconds then refuses
    the call as well. [hooks/list] does not report that setting, so nothing
    here confirms it for the executable in use.

    Codex does not ask the hook about every tool: on codex-cli 0.177.4 the
    script runner [exec] and its [wait] run unasked, and so does a hosted tool
    the provider runs. What a given executable, model and connection ask about
    is a measurement, not something this type promises. *)
type pre_tool_hook =
  { hook_command : string
  ; hook_timeout_s : int
  }

(** A hook with the key and the hash Codex gave it. Codex runs a hook only
    when it is started with a record of that hash under that key, and says
    nothing when it skips one, so a turn takes the hook in this form only.
    {!read_pre_tool_hook} makes one. *)
type trusted_pre_tool_hook = private
  { hook : pre_tool_hook
  ; hook_key : string
  ; trusted_hash : string
  }

(** A stdio MCP server {!run_turn} attaches to a client whose pre-tool hook
    is in force, under the name {!probe_mcp_server_name}. It is for measuring
    what the hook is asked: on codex-cli 0.179.0 a call that reads an MCP
    resource reaches the hook only when a server is attached, and ends before
    the hook is asked otherwise. A walk attaches none. *)
type probe_mcp_server =
  { probe_command : string
  ; probe_args : string list
  }

val probe_mcp_server_name : string

(** The folders a [Native_full] shell may not read, and the folders under
    them it may read and write again. A Keeper's turn refuses the workspace's
    [.masc], the user's MASC config directory and the account home, and
    reopens the Keeper's own HOME; the turn's workspace roots are always
    reopened. On both Linux and macOS, when the nearest of these folders
    holding the client's {!executable_folder} is a refused folder [R]:
    - if [executable_folder] equals [R], starting the client fails with
      [Invalid_config] before spawning rather than reopening [R];
    - if [executable_folder] lies strictly inside [R], [R] is replaced by deny
      entries for its siblings along the directory spine down to
      [executable_folder] (plus Codex runtime state entries when [R] is a
      Codex home), leaving [executable_folder] read-only under [:workspace]. *)
type full_shell_boundary =
  { refused : string list
  ; reopened : string list
  }

val executable_folder : string -> string
(** [executable_folder real_path] is the folder of the client's install that
    the full profile carves out when a refused folder strictly holds it (on
    both Linux and macOS). On Linux Codex's file-system sandbox helper runs
    the client's own executable inside bubblewrap, and under
    [extends = ":workspace"] a denied parent directory hides a ["read"] child.
    If a refused folder equals this folder, starting the client fails with
    [Invalid_config] before spawning instead of reopening the refused folder.
    [real_path] is the real path the client is started by.
    - The standalone installer's [releases/<version>/bin/codex]: the version
      folder, which holds [codex-package.json] and the tools the client runs.
    - npm's [node_modules/@openai/codex/bin/codex.js]: the [@openai] folder,
      which holds the platform package with the native executable.
    - Any other path is the executable itself: its folder. *)

type config =
  { cli_path : string
    (** The client command. A bare name is found on [PATH]
        ({!Runtime_official_cli_install.spawn_path}); the client is started by
        the real path the command resolves to, because Codex's file-system
        sandbox helper runs the client again by the path it was started
        with, and a link there stops the session. *)
  ; isolated_home : string option
    (** Private CODEX_HOME that {!Runtime_verification_codex_home.prepare}
        made, for verification, for a run that takes every tool from MASC or
        for a client with a hook, with projected auth and provider
        configuration. Its CLI overrides apply only here. The
        app-server starts with the environment of the authorized account and
        this home as its CODEX_HOME
        ({!Runtime_official_account.private_codex_environment}). [None]
        starts the client on the account home and turns off each MCP server
        that home's config.toml declares; a config.toml that cannot be read
        or parsed fails as config. *)
  ; model : string option
  ; context_window : int option
    (** Resolved MASC model window, passed to the actual client on both start
        and resume. [None] preserves the selected account's Codex setting. *)
  ; developer_instructions : string option
  ; native : Runtime_native_tools.posture
    (** Built-in tool posture: [Native_read] maps to MASC's
        [masc-keeper-read] permissions profile, which reads the workspace
        roots and the minimal system set only, and [Native_full] to
        [masc-keeper-full], the vendor's [:workspace] with
        [full_shell_boundary] applied. Both are defined on the client's
        command line and sent as [thread/start]'s [permissions], not values
        of the CLI's [SandboxMode] vocabulary, which belongs to the [sandbox]
        field this client never sends. Codex has no switch that removes
        every built-in tool, so [Native_none] runs under the read profile and
        fails as config, before the client starts, unless [isolated_home] is
        a home prepared as {!Runtime_verification_codex_home.Verification}
        (or, with [pre_tool_hook], as its [Asks_first]). What is left there
        stays inside the session: codex-cli 0.180.0 refused a write, had no
        shell, image or web tool, found no MCP server and gave a clock and
        empty lists (2026-12-23, a stand-in provider on loopback).
        [Native_full] fails as config without [full_shell_boundary]. *)
  ; pre_tool_hook : trusted_pre_tool_hook option
    (** [Some] starts the client with this hook: no thread starts until Codex
        lists it, alone and trusted, as the one hook before its tool calls,
        and the turn fails with [Pre_tool_hook_not_in_force] otherwise. It is
        admitted only with [native = Native_none], with
        [isolated_home] set to a home prepared as
        {!Runtime_verification_codex_home.Asks_first}, and on an [Ephemeral]
        thread, under the [masc-keeper-read] profile; anything else fails as
        config. *)
  ; admission_timeout_s : float
    (** Finite bound for post-spawn subscription/account checks, thread
        creation, history injection, the complete [turn/start] write, and
        every later stdin write. No read after the [turn/start] write waits
        under a window: the turn ends on [turn/completed], the client's exit,
        the owner's cancel or a protocol error. *)
  ; output_schema : Yojson.Safe.t option
    (** JSON Schema for the turn's final assistant message, sent as
        [outputSchema] on the v2 [turn/start] request. The flag documented for
        [codex exec] is a different surface; this transport speaks the
        app-server protocol, whose own generated schema declares the field.
        The schema binds the message itself, so unlike the Antigravity adapter
        there is no separate structured field to prefer. *)
  ; git_author_environment : (string * string) list
    (** Set on the app-server over the environment of its account
        ({!Runtime_child_environment.set}): the names its git commits carry.
        A Keeper's turn gives the Keeper's names
        ([Keeper_official_client_host.git_author_environment]). [[]] leaves
        the app-server the git identity it inherits. *)
  ; user_home : string option
    (** The [HOME] the app-server starts with, set over the environment of
        its account as [git_author_environment] is. Codex reads
        [$HOME/.agents/skills] as a user skill root, and the commands it runs
        read their settings through [HOME]. A Keeper's turn gives the
        Keeper's own folder ([Keeper_native_cwd.codex_home]), so the session
        lists no skill the operator installed in the server's HOME (#55195).
        [CODEX_HOME], where the login is, does not change. [None] leaves the
        app-server the HOME of the server. *)
  ; full_shell_boundary : full_shell_boundary option
    (** Required for [Native_full], the one posture that selects the full
        profile. *)
  }

val default_admission_timeout_s : float
val default_config : unit -> config

val mark_shutting_down : unit -> unit
(** Signal that the MASC host entered graceful shutdown so an EOF from the
    app-server is classified as {!error.Runtime_shutting_down}. Lock-free and
    async-signal-safe. *)

val is_shutting_down : unit -> bool
(** One image attached to a turn. [base64_data] is the raw base64 payload with
    no data-URL prefix and no newlines; the app-server [image] input variant
    takes an inline data URL, which this module builds. *)
type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

type thread_mode =
  | Start
  | Resume of { thread_id : string }

type thread =
  | Ephemeral
  (** [thread/start] with [ephemeral: true]. Codex writes no rollout file, no
      [threads] row and no turn history for it, so no later call can resume
      it. For a caller that never continues the conversation. *)
  | Persistent of thread_mode
  (** A thread on disk: [Start] opens one that a later [Resume] continues. *)

(* The per-turn counts the app-server reports on thread/tokenUsage/updated,
   its [last] breakdown. OpenAI counting: [input_tokens] already includes the
   cached prefix and [output_tokens] already includes reasoning, the same
   reading Backend_openai_parse makes of the API wire.
   [cache_write_input_tokens] is [None] when the breakdown has no
   [cacheWriteInputTokens]: rust-v0.150.0 and later write it on every
   breakdown, an older app-server does not report cache writes. *)
type token_usage =
  { input_tokens : int
  ; cached_input_tokens : int
  ; cache_write_input_tokens : int option
  ; output_tokens : int
  ; reasoning_output_tokens : int
  ; total_tokens : int
  }

(* What a frame's [last] breakdown is. Codex writes it two ways
   (rust-v0.156.1): after a response, that request's counts, whose
   [total_tokens] is [input_tokens + output_tokens]; after a compaction
   replaces the history, recompute_token_usage writes an estimate of the
   context the new history occupies as [total_tokens] with every other count
   zero. *)
type last_usage =
  | Request_usage of token_usage
  | Context_estimate of { estimated_tokens : int }

(* One thread/tokenUsage/updated frame. [Counted] is the ordinary frame:
   [last] and [thread_total], the thread's running count. [Context_window_filled]
   is the frame Codex sends when a request overflows the context window: its
   running count becomes zero counts with the window size as [total_tokens]
   (fill_to_context_window) and the turn fails right after. The count before
   it is the thread's last real count. *)
type frame_usage =
  | Counted of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Context_window_filled of { context_window : int }

(* A turn's frames, folded. [Thread_count] holds the newest [last] and the
   thread's running count, from which the turn's spend is resolved against
   the previous count of the same thread. [Thread_count_replaced] says a
   context-window fill replaced the running count during the turn: a count
   read after it starts again from zero, so no one count measures the turn. *)
type turn_usage =
  | Thread_count of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Thread_count_replaced

val frame_usage_of_breakdowns : last:token_usage -> thread_total:token_usage -> frame_usage

type media_output =
  { item_id : string
  ; mime_type : string
  ; data_bytes : string
  ; revised_prompt : string option
  }

type turn_result =
  { thread_id : string
  ; turn_id : string
  ; model : string
  ; text : string
  ; media_outputs : media_output list
    (** Decoded image payloads emitted by [imageGeneration] items during the turn. *)
  ; dynamic_tool_calls : int
  ; subscription : subscription
  ; user_agent : string option
  ; resumed : bool
  ; usage : turn_usage option
    (* The turn's thread/tokenUsage/updated frames, folded; [None] when none
       arrived before turn/completed. *)
  ; model_context_window : int option
    (* The model window the newest of those frames named
       ([tokenUsage.modelContextWindow]), apart from MASC's own shaping
       ceiling; [None] when none named one. The context that window holds is
       the newest [last]: its [input_tokens + output_tokens], or the
       estimate after a compaction. Never the thread's cumulative total. *)
  }

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

type undelivered_tool_result =
  { thread_id : string
  ; turn_id : string
  ; call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : Yojson.Safe.t
  }
(** A settled host result whose vendor turn ended before delivery. The
    response retains success/failure and the exact projected content. *)

type elicitation_mode = Form | Openai_form | Url

type elicitation_cancel_reason = Host_input_unavailable

type reasoning_part = Summary of int | Content of int

type text_completion_source = Item_content | Adopted_anonymous_content

(** How Codex reports one run of a hook ended. On codex-cli 0.179.0 a hook
    before a tool call that lets the call through is [Hook_run_completed], and
    one that refuses the call, exits with another status, is missing or runs
    past its time limit is [Hook_run_blocked]. A status this client does not
    know is carried by the name Codex gave it. *)
type hook_run_end =
  | Hook_run_completed
  | Hook_run_blocked
  | Hook_run_failed
  | Hook_run_stopped
  | Hook_run_end_unrecognized of string

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { item_id : string option
      ; delta : string
      }
      (** One [item/agentMessage/delta]. [item_id] is its [itemId], the
          agentMessage item the piece belongs to, so a reader can tell two
          assistant messages of one turn apart. [None] when the frame omits
          it or sends it blank; the delta still streams (#28010). *)
  | Thinking_delta of
      { item_id : string
      ; part : reasoning_part
      ; delta : string
      }
      (** Provider-exposed reasoning text, identified by item and summary/content
          part. Completed items contribute only the suffix not already streamed. *)
  | Text_completed of { item_id : string option; source : text_completion_source }
  | Thinking_completed of { item_id : string; part : reasoning_part }
  | Media_output of media_output
      (** Decoded image payload emitted when a Codex [imageGeneration] item completes. *)
      (** The matching model item/part completed, after its final missing
          suffix. [Adopted_anonymous_content] means the runtime reconciled an
          unnamed prefix against the completed item's text. Only that source
          may bind an unnamed adapter block to this completed item.
          A tool completion never produces these boundaries. *)
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Tool_delivery_closed of { pending_tool_calls : int }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of { item_id : string; progress : Runtime_native_tools.progress }
  | Compaction_observed
      (** An active turn's [contextCompaction] item completed. Previously
          delivered context may have been replaced, independently of usage
          notifications. This is not a native tool effect. *)
  | Pre_tool_hook_run_finished of hook_run_end
      (** One [hook/completed] of this thread for a hook before a tool call.
          It arrives on its own and names no call, so a reader counts these
          and does not pair one with a call. A frame this client cannot read
          is logged and emits nothing. *)
  | Elicitation_cancelled of
      { server_name : string
      ; mode : elicitation_mode
      ; reason : elicitation_cancel_reason
      }
  | Usage_windows_reported of Runtime_provider_usage_window.report
      (** The windows an [account/rateLimits/updated] notification reported,
          for the operator projection only; nothing that routes or retries
          reads it. *)
  | Usage_reported of
      { thread_id : string
      ; turn_id : string
      ; model : string
      ; frame : frame_usage
      }
      (** One [thread/tokenUsage/updated] frame for this turn, parsed: its
          [total] breakdown is the running count of [thread_id], or the
          fill that replaced it. A frame is not one
          response; the app-server repeats it on rate-limit updates,
          refusals and retries, and a repeat carries the same count. Emitted
          when the frame is read, before the turn's outcome is known, so a
          turn that ends in an error still reports its count.

          The count is the app-server's, with its gaps (rust-v0.156.1): a
          context-window overflow replaces it with zero counts and the
          window size as [total_tokens] (fill_to_context_window), after
          which it counts up from zero; remote compaction spend never enters
          it; and a response whose frame was not persisted before the
          process stopped is not in any later count. *)
  | Turn_finished of { text : string }

type history_role =
  | User
  | Assistant
  | Developer

type history_message =
  { role : history_role
  ; text : string
  }

val history_bytes : history_message list -> int
(** Bytes the history occupies on the wire. On a [Start] this is what
    [thread/inject_items] carries into the new thread; on a [Resume] the thread
    already holds it. Bytes this process sends, not provider tokens. *)

val dynamic_tool_bytes : dynamic_tool list -> int
(** Bytes the tool declarations occupy in [thread/start]'s [dynamicTools]. Sums
    each name, description, and serialized input schema; the protocol wrapper
    keys are excluded because they are fixed per tool. *)

(** The provider's own classification of a failed turn: [CodexErrorInfo] in
    the app-server's generated protocol schema (codex-cli 0.156.0), minus
    [contextWindowExceeded], which arrives as {!error.Context_window_exceeded}.
    A value the schema does not name is carried whole in [Unrecognized]. *)
module Codex_error_info : sig
  type non_steerable_turn_kind =
    | Review
    | Compact

  type t =
    | Session_budget_exceeded
    | Usage_limit_exceeded
    | Rate_limit_exceeded
    | Server_overloaded
    | Cyber_policy
    | Misalignment_policy_violation
    | Internal_server_error
    | Unauthorized
    | Bad_request
    | Thread_rollback_failed
    | Sandbox_error
    | Other
    | Http_connection_failed of { http_status_code : int option }
    | Response_stream_connection_failed of { http_status_code : int option }
    | Response_stream_disconnected of { http_status_code : int option }
    | Response_too_many_failed_attempts of { http_status_code : int option }
    | Active_turn_not_steerable of { turn_kind : non_steerable_turn_kind }
    | Unrecognized of Yojson.Safe.t
end

(** How Codex lists a hook it will not run as trusted. *)
type hook_distrust =
  | Hook_untrusted
    (** No hash is recorded for the hook. Codex skips it and says nothing. *)
  | Hook_modified
  | Hook_managed
  | Hook_trust_unrecognized of string

(** Why a [hooks/list] answer does not hold a client's pre-tool hook as the
    one hook before its tool calls. An event, source or handler name is the
    one Codex gave, carried whole. *)
type pre_tool_hook_refusal =
  | Hook_problems_reported of string list
    (** Every error and warning Codex reported about the hooks of the cwd. *)
  | No_hook_listed
    (** Also what codex-cli 0.179.0 answers when its hooks feature is off. *)
  | Several_hooks_listed
  | Hook_on_another_event of string
  | Hook_from_another_source of string
  | Hook_with_another_handler of string
  | Hook_command_differs
    (** The command Codex read is not the command the client gave. *)
  | Hook_runs_async
    (** The call would not wait for the hook's answer. *)
  | Hook_disabled
  | Hook_has_matcher
  | Hook_time_limit_differs
  | Hook_key_differs
  | Hook_hash_differs
  | Hook_not_trusted of hook_distrust

val pre_tool_hook_refusal_to_string : pre_tool_hook_refusal -> string

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
      (** The app-server process could not be started; nothing was sent. *)
  | Reasoning_effort_admission_failed of { model : string; detail : string }
      (* Account metadata refused an explicit effort before history or turn
         input was sent. Retrying this failure cannot replay a model turn. *)
  | Pre_tool_hook_not_in_force of pre_tool_hook_refusal
      (** [hooks/list] was read and does not hold the client's hook as the one
          hook before its tool calls. Found before thread/start: no thread
          exists and nothing of the turn was sent. *)
  | Turn_input_write_failed of string
      (* The client and thread were initialized, but complete turn-input
         transmission is unconfirmed. Partial delivery must not be replayed
         as a proven pre-spawn failure. *)
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_ : string
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Account_read_failed of
      { code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
      (** The startup handshake's [account/read], refused by the server. It
          is sent before [thread/resume] and [turn/start], so this exchange
          touched no session and a settled session's resume information
          must not be revised by it -- unlike an {!Rpc_error} on
          [thread/resume] itself, whose refusal really does leave the
          prior thread behind. *)
  | Subscription_required of string
  | Unsupported_server_request of string
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
        (** Derived from observed streamed/final text at the producer; the
            keeper fence intentionally reads only [tool_effect_attempted]
            (see the Codex runtime). *)
      }
  | Turn_failed of
      { detail : string
      ; codex_error_info : Codex_error_info.t option
        (** [None] when the failed turn carried no [codexErrorInfo]. *)
      ; tool_effect_attempted : bool
      ; response_emitted : bool (** Includes completed media output. *)
      }
  | Stopped_by_host of host_stop
  | Turn_interrupted
  | Runtime_shutting_down
      (** The MASC host entered graceful shutdown while this client was
          active. Kept distinct from {!Process_exited}: EOF is only the
          transport symptom here; host shutdown is the observed cause. *)
  | Process_exited of
      { detail : string
      ; turn_accepted : bool
      }
      (** [turn_accepted] is false when the client died before [turn/start] was
          accepted, which means no turn was submitted and another candidate may
          still be tried. *)
  | Timeout of Runtime_timeout_payload.t
      (** An admission-bounded step did not finish within
          [admission_timeout_s]. Codex producers set [turn_accepted = Some] so
          the keeper fence branch stays exact: [Some true] when the step was a
          stdin write or a callback after the complete [turn/start] write (the
          upstream turn may still be executing server-side, so the outcome is
          ambiguous and must not trigger lane rotation), [Some false] when
          nothing was started upstream and retrying elsewhere is safe. *)

val prompt_char_count : string -> (int, string) result
(** Count Unicode scalar values in the exact submitted prompt, matching Codex's
    input character unit. Reject malformed UTF-8; do not normalize text or count
    JSON escaping. The caller supplies the final prompt including any suffix. *)

type input_capacity = { actual_chars : int; max_chars : int }
val input_capacity_refusal : error -> input_capacity option
(** Decode only a structurally witnessed turn/start input limit refusal.
    Missing, ambiguous or malformed error data and other invalid-params errors
    remain ordinary RPC errors. Counts come from the server, never a local cap. *)

val error_to_string : error -> string
val login_environment : account_home:string -> (string array, error) result
(** The environment of the login CLI on [account_home], which the login
    creates the account in. It starts no CLI itself, and no turn or read runs
    on it: those take an {!authorized_account}. *)


val refused_for_spent_usage : error -> bool
(** [true] when the account refused the turn because its usage is spent: the
    provider's own [usageLimitExceeded] or [sessionBudgetExceeded]. The
    refusal states its reset time only in message text, never in a typed
    field, so a caller that records it records an exhaustion with no end. *)

val validate_turn :
  ?dynamic_tools:dynamic_tool list ->
  thread:thread ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  config ->
  prompt:string ->
  images:image_input list ->
  (unit, error) result
(** Validate every deterministic client-side admission condition. Keeper calls
    this before it durably claims a session; [run_turn] repeats the same check
    at the process boundary. One condition is read later, when the client
    starts: that a home given with a [pre_tool_hook] was prepared for it. *)

val probe_subscription :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account ->
  config ->
  (probe_result, error) result
(** Start the official app-server and measure only [initialize] plus
    [account/read]. No thread or model turn is created. *)

(** One hook of [hooks/list]. An event, source, handler or trust status this
    client does not act on is carried by the name Codex gave it. *)
type hook_event =
  | Pre_tool_use
  | Other_hook_event of string

type hook_source =
  | Session_flags
  (** Given on the command line of this client. *)
  | Other_hook_source of string

type hook_handler =
  | Command_handler of string
  (** The command line Codex will run, as it read it. *)
  | Other_hook_handler of string

type hook_trust_status =
  | Hook_trusted
  | Hook_distrusted of hook_distrust

type listed_hook =
  { listed_key : string
  ; listed_event : hook_event
  ; listed_source : hook_source
  ; listed_handler : hook_handler
  ; listed_async : bool
  ; listed_trust : hook_trust_status
  ; listed_enabled : bool
  ; listed_timeout_s : int
  ; listed_hash : string
  ; listed_matcher : string option
  }

type hook_listing =
  { hooks : listed_hook list
  ; hook_problems : string list
    (** Every error and warning Codex reported about the hooks of the cwd. *)
  }

val hook_listing_of_json : Yojson.Safe.t -> (hook_listing, error) result
(** Decoder for a [hooks/list] result that answers one cwd, in the shape
    codex-cli 0.179.0 gives. An answer in another shape is [Protocol_error]
    at stage ["hooks/list"]. *)

val trust_pre_tool_hook :
  pre_tool_hook -> hook_listing -> (trusted_pre_tool_hook, pre_tool_hook_refusal) result
(** The hook with the key and hash of a listing made by a client started with
    it. The listing has to hold this hook and nothing else: the same command,
    run before a tool call, given by this client's flags, holding the call
    until it answers, enabled, without a matcher, under the same time limit,
    with no problem reported. *)

val pre_tool_hook_in_force :
  trusted_pre_tool_hook -> hook_listing -> (unit, pre_tool_hook_refusal) result
(** [Ok ()] when the listing holds this hook and nothing else, as
    {!trust_pre_tool_hook} requires, under the same key and hash, and Codex
    lists it as trusted. {!run_turn} checks this itself before it starts a
    thread and fails with [Pre_tool_hook_not_in_force] otherwise. A listing
    it cannot read fails as [Protocol_error] at stage ["hooks/list"], and an
    executable that refuses the request as [Rpc_error]. *)

val read_pre_tool_hook :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account -> config -> pre_tool_hook ->
  (trusted_pre_tool_hook, error) result
(** Start a client with the hook and no record of its hash, and read its key
    and hash from [hooks/list] for [cwd]: [initialize] and [hooks/list] only,
    without account/read, thread/start or turn/start, and the hook is not
    run. [config] is the one the turn will use, with [native = Native_none]
    and the same [isolated_home]; its own [pre_tool_hook] is not used. A
    listing that does not show the hook as given fails with
    [Pre_tool_hook_not_in_force]. *)

val read_rate_limits :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account -> config -> (Runtime_provider_usage_window.report, error) result
(** Account admission followed by [account/rateLimits/read], without
    thread/start or turn/start. The windows are for the operator projection;
    the app-server's schema says clients must not infer recovery from them. *)

val delete_threads :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:authorized_account -> config -> string list ->
  ((string * (unit, error) result) list, error) result
(** [initialize] followed by one [thread/delete] per id, in order, without
    account/read. The app-server removes the thread's rollout and state rows.
    [Error] means the client did not start or the handshake failed; otherwise
    each id carries its own answer, the app-server's refusal kept whole. *)

type context_submission_method =
  | Thread_start
  | Thread_resume
  | Thread_inject_items
  | Turn_start
  | Dynamic_tool_response
(** Every context-bearing frame MASC writes to Codex stdin. The send site names
    the frame; the method is never re-read from the serialized JSON. A
    [Dynamic_tool_response] answers the app-server's [item/tool/call] with the
    tool's content items. Control traffic (initialize, account and model reads,
    notifications, refusals, elicitation cancels) is not reported. *)

val context_submission_method_label : context_submission_method -> string
(** The JSON-RPC method of a request, or for [Dynamic_tool_response] the
    method of the app-server request it answers. *)

val decode_image_generation_item_for_tests : Yojson.Safe.t -> media_output option
(** Pure decoder for a Codex [imageGeneration] item (exposed for unit tests). *)

type model_refusal = Selection_unavailable | Turn_rerouted

val run_turn :
  ?on_protocol_result:((turn_result, error) result -> unit) ->
  (* Called at most once, when the protocol returns a typed result,
     before closing stdin and reaping the child. Local admission and
     exceptions can bypass this callback. Cleanup can still interrupt
     the call. This observer runs synchronously. *)
  ?dynamic_tools:dynamic_tool list ->
  ?on_undelivered_tool_result:(undelivered_tool_result -> (unit, string) result) ->
  (* Persist before returning the ended turn. A persistence failure fails the
     attempt; a Keeper must replay the retained receipt into its next input,
     never replay the already executed tool or wait on an old exec cell. *)
  ?on_tool_response_confirmed:(call_id:string -> unit) ->
  (* A same-turn dynamicToolCall completed item independently matches the
     exact successful response written for this unique call. Failed responses
     are not confirmed because Codex can synthesize indistinguishable failures.
     This witnesses client receipt, not final model-input consumption. *)
  ?reasoning_effort:Llm_provider.Reasoning_effort.t ->
  thread:thread ->
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?history:history_message list ->
  ?developer_context:string list ->
  (* Explicit developer items appended on Start and Resume before turn/start.
     They retain developer authority and persist in the thread; this is not
     a temporary context replacement or an idempotent delivery API. Callers
     own retry/reconciliation and must not infer token savings from IPC bytes.
     Empty by default; Keeper production projection is unchanged. *)
  ?on_context_submission:(context_submission_method -> unit) ->
  (* Called with the method of every context-bearing frame after both payload
      and newline were written, outside the write deadline. A written
      turn/start sets the dispatch fence before this callback runs. *)
  ?on_prompt_sent:(unit -> unit) ->
  (* Called after the complete turn-input message is written to the CLI.
      This is transport evidence, not provider acceptance. Never called for
      preparation, spawn, handshake, or incomplete input-write failures. *)
  ?on_terminal_http_failure:(status:int -> received_at:Mtime.t -> unit) ->
  (* Only a matching failed turn/completed or non-retrying error notification
     with a structured HTTP 4xx/5xx code. The timestamp is captured when the
     dispatch reader receives the terminal, before waiting for tool workers. *)
  ?on_reasoning_effort_resolved:(model:string ->
    requested:Llm_provider.Reasoning_effort.t option ->
    effective:Llm_provider.Reasoning_effort.t option -> unit) ->
  (* Explicit effort is admitted against this account's paginated model/list
     before turn input is sent. Unsupported values snap to the nearest known
     lower advertised tier, or the lowest known tier. Unknown upstream strings
     remain discovery metadata; they never acquire an invented rank. An unset
     request leaves Codex's default in charge and sends no model/list request. *)
  ?on_model_refusal:(model_refusal -> unit) ->
  (* Pin the configured API model. [Selection_unavailable] precedes turn
     input. [Turn_rerouted] follows dispatch and disallows a vote or a
     second attempt. Omit this option for ordinary client selection. *)
  ?on_thread_ready:(thread_id:string -> (unit, string) result) ->
  ?on_turn_starting:(thread_id:string -> (unit, string) result) ->
  ?on_turn_started:(thread_id:string -> turn_id:string -> (unit, string) result) ->
  ?on_stream_event:(stream_event -> unit) ->
  ?probe_mcp_server:probe_mcp_server ->
  (* Admitted only with [config.pre_tool_hook] set; anything else fails as
     config. *)
  account:authorized_account ->
  (* The account the app-server starts on. Its environment comes from this
     value alone. *)
  config ->
  prompt:string ->
  images:image_input list ->
  (turn_result, error) result
(** [config.admission_timeout_s] finitely bounds initialization, account
    admission, thread preparation, and the complete [turn/start] write. After
    that write no read waits under a window.

    Registered dynamic-tool workers settle before the turn returns, including
    refusal at an already-closed terminal gate. Only handlers that crossed
    that gate produce their original tool outcome; registration does not
    grant permission for another effect after terminal closure. A peer
    failure cannot be hidden by an earlier completed or deferred host stop.
    Among host stops, failure takes priority over completion, then checkpoint
    yield; an earlier non-host failure, including the outer protocol reader's
    error before worker drain, remains authoritative. No tool effect
    is replayed to make this decision. *)
