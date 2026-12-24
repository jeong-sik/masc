(** Unified persistent ACP v1 (Agent Client Protocol) JSON-RPC 2.0 over stdio
    client for official subscription CLIs: Antigravity ([agy acp]), Kimi Code
    ([kimi acp]), Mistral Vibe ([vibe-acp]), Muse Code ([muse acp]) and Grok
    Build ([grok agent stdio]).

    Each client value owns one persistent child process bound to a per-Keeper
    [Eio.Switch.t], amortizing CLI cold start across turns while keeping crash
    and stall blast radius strictly isolated to a single Keeper. *)

(** {1 Closed driver algebra} *)

type driver =
  | Antigravity
  | Kimi_code
  | Mistral_vibe
  | Muse_code
  | Grok_build
[@@deriving show, eq]

val all_drivers : driver list
val driver_to_string : driver -> string

val driver_label : driver -> string
(** What the client calls itself. *)

val driver_of_string : string -> driver option

(** Whether the host may use the content of its sessions to train future
    models. Only [Muse_code] has the setting; the host reads it from the
    operator's settings unless the process is started with
    [--contributor-mode]. *)
type contributor_mode =
  | Contributor_off
  | Contributor_on
[@@deriving show, eq]

val all_contributor_modes : contributor_mode list
val contributor_mode_to_string : contributor_mode -> string
val contributor_mode_of_string : string -> contributor_mode option

val default_contributor_mode : contributor_mode
(** The mode of a runtime that does not declare one: [Contributor_off]. *)

val validate_contributor_mode : driver:driver -> contributor_mode -> (unit, string) result
(** Check whether the driver has a contributor mode to declare. Only
    [Muse_code] does. *)

type model_selection = private
  | Keep_cli_default
  | Explicit_model of string
[@@deriving show, eq]

val keep_cli_default : model_selection
(** Keep the ACP CLI's active default model without issuing [session/set_model]
    or [session/set_config_option]. *)

val model_selection_of_string : string -> model_selection
(** Parse a configured ACP model identifier at the config boundary: empty strings
    and case-insensitive ["default"] become {!Keep_cli_default}; every other
    non-empty trimmed identifier becomes {!Explicit_model}. *)

val model_selection_to_string : model_selection -> string
(** Canonical diagnostic string for {!model_selection} (["default"] for
    {!Keep_cli_default}, the model id for {!Explicit_model}). *)

val effort_of_driver_string : driver:driver -> string -> Llm_provider.Reasoning_effort.t option
(** Parse a reasoning effort string at the TOML or ACP wire boundary using a
    single driver-scoped alias table: accepts the 8 canonical
    {!Llm_provider.Reasoning_effort} values for every driver, plus ["off"]
    as {!Llm_provider.Reasoning_effort.None_} exclusively for {!Mistral_vibe}
    (live-verified against [vibe-acp 3.1.0]; [agy acp 1.5.14] advertises
    [low/medium/high/xhigh] and [kimi acp 2.7.2] advertises [low/high/max]).
    [muse 1.5.1] lists the eight canonical values for the setting its process
    takes ({!Effort_at_start}). *)

val effort_values_for_log : driver:driver -> string
(** Human-readable list of effort values accepted by {!effort_of_driver_string}
    for [driver], suitable for startup validation error diagnostics. *)

val resolve_effective_effort
  :  ?turn_effort:Llm_provider.Reasoning_effort.t
  -> ?model_effort:Llm_provider.Reasoning_effort.t
  -> ?provider_effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> Llm_provider.Reasoning_effort.t option
(** Canonical ACP reasoning-effort precedence:
    [turn_effort > model_effort > provider_effort] (most-specific per-turn hook
    override, then binding/model declaration, then provider-wide ACP default).
    The last two are resolved once, into [Runtime_execution.acp_client.effort];
    a Keeper's turn puts its own over that. *)

type mcp_wiring =
  | Session_new_http_mcp
      (** Driver accepts [mcpServers] directly in [session/new] and
          [session/load] (Kimi Code, Mistral Vibe, Muse Code). *)
  | Gemini_dir_mcp_config
      (** Driver reads [<gemini_dir>/config/mcp_config.json] at startup and
          ignores ACP [mcpServers] (Antigravity [agy acp]). No [eager] map is
          emitted so all MASC tools stay on [agy]'s lazy list past its 62 KB
          eager ceiling. *)

type mcp_server_isolation =
  | Single_pinned_server of string
      (** Client process owns an isolated MCP configuration declaring ONLY
          the named MASC MCP server (Antigravity's private [--gemini-dir]
          with a single-entry [mcp_config.json]; live-verified against
          [agy acp 1.5.14] to ignore [<cwd>/.gemini/{settings,config/mcp_config}.json]
          while MASC sends [mcpServers = []] on [session/new]). An unqualified
          {!Implicit_mcp_kind} wire frame can only originate from that named
          pinned server. *)
  | Shared_or_multi_server
      (** Client process may attach additional host, plugin, or user-scoped
          MCP servers alongside MASC (e.g. [Session_new_http_mcp] drivers
          sharing operator [$HOME], or an Antigravity process started without
          a MASC-owned [mcp_config.json]). Unqualified {!Implicit_mcp_kind}
          frames cannot prove server provenance and MUST fail closed. *)
[@@deriving show, eq]

type system_prompt_channel =
  | Meta_antigravity_append
      (** Delivered via [_meta.antigravity.systemPrompt.append] in
          [session/new]. *)
  | Framed_in_first_prompt
      (** Prepended to the opening [session/prompt] turn. *)

type input_accounting =
  | Inclusive_of_cached
      (** Wire [inputTokens] already includes [cachedReadTokens] and
          [cachedWriteTokens] (e.g. Mistral Vibe, Kimi Code). *)
  | Exclusive_of_cached
      (** Wire [inputTokens] reports only uncached prompt tokens, excluding
          [cachedReadTokens] and [cachedWriteTokens] (e.g. Antigravity). *)

type output_accounting =
  | Inclusive_of_thought
      (** Wire [outputTokens] already includes [thoughtTokens] (e.g.
          Antigravity, Mistral Vibe, Kimi Code). *)
  | Exclusive_of_thought
      (** Wire [outputTokens] excludes [thoughtTokens]. *)

type usage_channel =
  | Usage_over_acp
      (** The host reports token counts in the [session/prompt] result or in
          [usage_update] frames, over the span its {!usage_count_span} names:
          the prompt or the session. [usage_update.used], ACP's
          "tokens currently in context", is the newest model request's input
          plus output as the provider counted them: checked on 2026-11-26
          against the request logs of Antigravity 1.5.16 and Kimi Code 2.7.2
          and the installed source of Mistral Vibe 3.1.0. *)
  | Usage_in_muse_session_journal
      (** The host reports no counts over ACP. It writes the counts of every
          model request and approval review to its session journal, and those
          of its observer children to their own journals, which {!prompt}
          reads ({!Runtime_muse_session_log}). Its [usage_update.used] is an
          estimate ({!Runtime_muse_session_log}), so [context_used] after a
          prompt, and [replayed_context_used] after a load or resume, are the
          newest request's counted input plus output from the journal. *)
  | Usage_in_grok_prompt_meta
      (** The host reports the turn's counts, summed over its model calls, in
          the [session/prompt] result's [_meta.usage] (Grok Build 1.0.92). It
          sends no [usage_update], so [context_used] stays unknown. *)

(** How far a host's token counts reach back: to the start of the prompt or
    to the start of the session. The spend ledger takes a prompt's count as
    the turn's total, and a session's count as a running total whose turn is
    the difference from the count the turn before it left. That count is the
    Keeper's usage cursor. A turn that resumes a session whose count the
    cursor does not hold, because it names another runtime or session or is
    absent, spends nothing ([Baseline_missing]) and moves the cursor to its
    own count. *)
type usage_count_span =
  | Counts_per_prompt
      (** Each prompt's counts start from zero. In the cost ledger of
          2026-11-01..12-01, a conversation's prompt counts go up and down in
          77 of 91 Muse Code and 7 of 10 Grok Build conversations of two or
          more prompts, and in the one such Antigravity conversation. Kimi
          Code's prompts there carry no count. *)
  | Counts_per_session
      (** The counts only grow over the session: every [usage_update] and the
          [session/prompt] result carry the session's totals so far. Mistral
          Vibe 3.1.0 sends [stats.session_prompt_tokens],
          [session_completion_tokens] and [session_cached_tokens] as
          [usage_update._meta] and as the prompt result's [usage]
          ([vibe/acp/agent.py], [_send_usage_update] and [_usage]), and a
          loaded session starts from the totals it saved ([_seed_stats]). In
          the cost ledger of 2026-11-01..12-01 the counts of all 200 Vibe
          conversations of two or more prompts only grow. *)

(** Where {!prompt} sees that the host compacted its own session. *)
type compaction_record =
  | Compaction_in_usage
      (** The prompt's usage shows it: a counted [usage_update.used] lower
          than the one before it, or for [Usage_in_muse_session_journal] the
          journal's compaction records. Antigravity and Mistral Vibe send a
          count after each model request, so a compaction shows as a drop
          within the prompt. *)
  | Compaction_in_kimi_session_record
      (** [kimi acp] sends one count per prompt, after its response, so a
          prompt that compacted and then grew past the previous prompt's count
          shows no drop. Its session record holds a [full_compaction.begin]
          and a [context.apply_compaction] record per compaction, which
          {!prompt} reads ({!Runtime_kimi_session_log}). *)

type mcp_identifier_syntax =
  | Mcp_call_wrapper
      (** Structured [call_mcp_tool] wrapper carrying [ServerName]/[ToolName]
          in [rawInput] (Antigravity). *)
  | Mcp_paren_wrapper
      (** [mcp(<server>/<tool>)] or [mcp(<server>:<tool>)] wrapper
          (Antigravity). *)
  | Mcp_double_underscore
      (** [mcp__<server>__<tool>] identifier (live-verified against
          [kimi acp 2.7.2] and [muse acp 1.4.25]). *)
  | Mcp_dot_prefix
      (** [mcp_<server>.<tool>] identifier (Mistral Vibe). *)
  | Mcp_underscore_prefix
      (** [mcp_<server>_<tool>] identifier (Antigravity, Mistral Vibe). *)
  | Server_underscore_prefix
      (** [<server>_<tool>] identifier scoped to the active MASC server name
          (Mistral Vibe). *)
  | Implicit_vendor_mcp_kind
      (** Unqualified tool name paired with wire [kind = "mcp"]. *)
  | Grok_use_tool_wrapper
      (** The host's native [use_tool], named in [_meta."x.ai/tool".name],
          carrying [<server>__<tool>] in [rawInput.tool_name] (live-verified
          against [grok 1.0.92]). *)
[@@deriving show, eq]

(** How a driver's host takes the name of the MCP server the Keeper passes with
    [session/new]. The host puts the name in the names of its tools
    ([mcp__<server>__<tool>] for muse). *)
type bridge_naming =
  | Shared_name of string
      (** Every bridge of the driver has this name. *)
  | Per_owner_name of string
      (** The bridge is named [<stem>_<8 hex digits>], the digits from the
          SHA-256 of the owner (see [bridge_server_name]). The host refuses a
          session server named like one in the operator's settings, a plugin
          or a [.mcp.json] it loads, and the operator can write any fixed
          name. *)

(** How a driver's host takes its reasoning effort. *)
type effort_channel =
  | Effort_in_session of { config_id : string }
      (** An option of each session, set under the id [config_id], so one host
          can run its sessions at different efforts. *)
  | Effort_at_start
      (** A setting of the process, for every session it serves (Muse Code,
          [-c reasoning_effort="<level>"]). Another effort is another host. *)

(** How a driver's host takes the point at which it compacts its own session
    during a turn (checked 2026-11-26). *)
type compaction_point_channel =
  | Muse_compaction_settings
      (** [-c context_compaction.*] settings (Muse Code 1.4.25): the limit as
          [provider_context_limit_tokens], the point as [soft_threshold], and
          [hard_threshold] at the whole limit, since the soft fraction must
          stay below the hard one (0.9 unless set). *)
  | No_compaction_point
      (** The host takes none per process for every model: Kimi Code 2.7.2;
          Mistral Vibe 3.1.0, whose [VIBE_AUTO_COMPACT_THRESHOLD] fills only a
          model without a threshold of its own; Antigravity 1.5.18, whose
          [AGY_CLI_AUTO_COMPACT_OVERRIDE] reaches its interactive client but
          not [agy acp]. *)

(** How much of one prompt message a host keeps whole. *)
type message_limit =
  | Keeps_messages_through of { max_bytes : int }
      (** The host keeps a message of [max_bytes] bytes or fewer whole and
          cuts a larger one without refusing it. *)
  | Message_limit_not_measured
      (** No cut was measured. MASC sends the message as it is. *)

type message_over_limit =
  { message_bytes : int
  ; max_bytes : int
  }

val antigravity_message_max_bytes : int
(** 191,579: the largest message, in bytes, that agy keeps whole through
    [agy acp] or the CLI. agy keeps the first 192,000 bytes of the user step
    it builds around one message (15 bytes before it, up to 405 after it on
    the CLI) and replaces the rest with a notice, with no refusal. Measured on
    agy's stored steps: 192,161 bytes long (192,000 and a 161-byte notice) on
    2026-11-25 over [agy acp], and 1,492 of 1,557 Keeper CLI steps cut at byte
    192,000 on 2026-11-27 (#41906). *)

type driver_profile =
  { driver : driver
  ; default_command : string
  ; default_args : string list
  ; env_set : (string * string) list
  ; default_strip_env : string list
  ; default_strip_env_prefixes : string list
      (** Every variable whose name starts with one of these is left out too. *)
  ; mcp_wiring : mcp_wiring
  ; bridge_naming : bridge_naming
  ; mcp_identifier_syntaxes : mcp_identifier_syntax list
  ; system_prompt_channel : system_prompt_channel
  ; input_accounting : input_accounting
  ; output_accounting : output_accounting
  ; usage_channel : usage_channel
  ; usage_count_span : usage_count_span
  ; compaction_record : compaction_record
  ; supports_skills_dir_flag : bool
  ; mode_for_native_none : string
  ; mode_for_native_read : string
  ; mode_for_native_full : string
  ; model_config_id : string
  ; effort_channel : effort_channel
  ; compaction_point : compaction_point_channel
  ; message_limit : message_limit
      (** [Keeps_messages_through antigravity_message_max_bytes] for
          Antigravity, [Message_limit_not_measured] for the others. *)
  }

val profile_of_driver : driver -> driver_profile

val check_message_bytes
  :  driver
  -> message_bytes:int
  -> (unit, message_over_limit) result
(** [Error] when the driver's {!message_limit} is
    [Keeps_messages_through { max_bytes }] and [message_bytes > max_bytes]:
    the host would cut the message. *)

val bridge_server_name : driver -> owner:string -> string
(** The name the bridge of [owner] gives its MCP server in the host's session:
    the profile's shared name, or for a [Per_owner_name] profile its stem and
    eight hex digits of the SHA-256 of [owner]. [owner] is the Keeper's name
    for a Keeper's bridge, the runtime id for runtime verification and the
    driver's name for [masc-acp-probe]. The same driver and owner give the
    same name on every call, so the history of a session resumed after the
    host restarted names the tools the new bridge serves. The digits come from
    a name that is not secret: no entry has the name by accident, but this is
    no defense against an entry written to match it. Only [A-Za-z0-9_], no
    [__] and no trailing [_]: the muse host replaces [-] and [.] in a server
    name (other characters were not tried), and the Keeper reads the server
    back from [mcp__<server>__<tool>] up to the first [__]. Read the name of a
    started bridge from the bridge
    ([Runtime_official_client_mcp_http.server_name]). *)

val mode_of_posture : driver -> Runtime_native_tools.posture -> string

val resolve_mode_for_posture
  :  driver:driver
  -> posture:Runtime_native_tools.posture
  -> configured_mode:string option
  -> string
(** Resolve the ACP session mode bounded by [posture]:
    - [Native_none] always enforces [mode_for_native_none].
    - [Native_read] permits [configured_mode] only when it matches the driver's
      declared [mode_for_native_none] or [mode_for_native_read]; any other
      value is clamped to [mode_for_native_read].
    - [Native_full] accepts any non-empty [configured_mode], defaulting to
      [mode_for_native_full]. *)

(** {1 Configuration & wire types} *)

type mcp_http_server =
  { name : string
  ; url : string
  ; headers : (string * string) list
  ; tool_names : string list
    (** The tools the server lists. [muse acp] is told to offer the server's
        tools only when this is non-empty: its tool list fails the first turn
        on a name that matches nothing, and a server that lists no tool
        matches nothing. *)
  }

val mcp_http_server_of_bridge : Runtime_official_client_mcp_http.t -> mcp_http_server
(** The server a host is started with for [bridge]. The name, URL, headers and
    tool names are all read from the bridge, so they cannot disagree with what
    the bridge serves. *)

(** Where the operator wants the host to compact its session during a turn:
    [threshold] of [limit_tokens], from the model's [agent-compaction-threshold]
    and the lane's limit. *)
type agent_compaction =
  { limit_tokens : int
  ; threshold : float
  }

val takes_compaction_point : driver -> bool
(** The driver's host takes a compaction point when it starts. *)

type config =
  { driver : driver
  ; cli_path : string
      (** The client command, looked for at each start
          ({!Runtime_official_cli_install.spawn_path}). *)
  ; args : string list
  ; strip_env : string list
  ; skills_dirs : string list
  ; contributor_mode : contributor_mode
      (** Passed to the host as [--contributor-mode] for [Muse_code]; the
          other drivers ignore it. *)
  ; start_effort : Llm_provider.Reasoning_effort.t option
      (** The effort an {!Effort_at_start} host starts with. [None] leaves the
          host's own default. The other drivers ignore it: their session calls
          take [?effort]. *)
  ; cwd : string
  ; oauth_source : string option
      (** Optional Antigravity OAuth token file; when [None] on Antigravity,
          the user's existing [~/.gemini/antigravity-cli] directory is linked
          into the managed [--gemini-dir] without mutating Keychains. *)
  ; dangerously_skip_permissions : bool
  ; agent_compaction : agent_compaction option
      (** Passed to the host through its {!compaction_point_channel} when it
          starts. [None] leaves the host's own default. {!start} refuses
          [Some _] for a driver whose host takes no compaction point. *)
  ; git_author_environment : (string * string) list
      (** Set on the host over the environment it inherits
          ({!Runtime_child_environment.set}): the names its git commits
          carry. A Keeper's turn gives the Keeper's names
          ([Keeper_official_client_host.git_author_environment]). [[]] leaves
          the host the git identity it inherits. *)
  }

val default_config : driver:driver -> cwd:string -> config

val install_client_of_driver : driver -> Runtime_official_cli_install.client
(** The official CLI install entry that locates a driver's executable. *)

val official_client_environment : driver:driver -> extra_strip_env:string list -> string array
(** The environment a host of [driver] starts from: the server's environment
    without the names the driver and [extra_strip_env] strip, plus the
    driver's fixed settings, before the native posture and the git identity
    a turn adds. A run of the same CLI outside a turn, such as a usage read,
    starts with it, so it signs in and updates as the host does. *)

type agent_capabilities =
  { load_session : bool
  ; resume_session : bool
  ; close_session : bool
  ; additional_directories : bool
  ; image_prompt : bool
  ; embedded_context : bool
  ; mcp_http : bool
  ; antigravity_system_prompt_append : bool
  ; antigravity_tier : string option
  }

val record_observed_image_prompt : driver:driver -> cli_path:string -> bool -> unit
(** Record the live [agentCapabilities.promptCapabilities.image] value observed
    from an ACP [initialize] handshake for [(driver, cli_path)]. Consulted by
    {!Runtime_instance.effective_media_capabilities}. *)

val observed_image_prompt : driver:driver -> cli_path:string -> bool option
(** Last live [promptCapabilities.image] observed for [(driver, cli_path)],
    or [None] before any handshake has completed for that command. *)

type config_option =
  { id : string
  ; name : string
  ; category : string option
  ; current_value : string
  ; available_values : string list
  }

type session_info =
  { session_id : string
  ; current_mode_id : string option
  ; available_modes : string list
  ; current_model_id : string option
      (** Effective selection, including an acknowledged request. *)
  ; reported_model_id : string option
      (** A model identified by the session itself. An acknowledgement
          without an updated identity cannot supply this field. *)
  ; reported_effort : string option
      (** Last explicit effort in this selection. A model-only update does
          not retract it. A new selection starts without a reported level. *)
  ; available_models : string list
  ; config_options : config_option list
  ; antigravity_tier : string option
  ; replayed_context_used : int option
  ; replayed_context_size : int option
  }

type usage =
  { input_tokens : int
  ; output_tokens : int
  ; cached_read_tokens : int option
  ; cached_write_tokens : int option
      (** [None]: the client's frame did not carry the count, which is not a
          count of zero. *)
  ; thought_tokens : int
  ; total_tokens : int
  ; context_used : int option
  ; context_size : int option
  }

val empty_usage : usage

type normalized_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  }

val normalize_usage : driver -> usage -> normalized_usage
(** Convert wire {!usage} into canonical inclusive input/output token counts
    using the driver's declared {!input_accounting} and {!output_accounting},
    preventing double-counting of cached or thought tokens. *)

type stop_reason =
  | End_turn
  | Max_tokens
  | Max_turn_requests
  | Refusal
  | Cancelled
  | Other_stop_reason of string

val stop_reason_to_string : stop_reason -> string

type prompt_block =
  | Text_block of string
  | Image_block of
      { mime_type : string
      ; base64_data : string
      }

(** Official ACP v1 [ToolKind] wire enum plus vendor ["mcp"] extension and
    diagnostic {!Tool_unknown}. Security policies treat {!Tool_unknown} as
    highest-restriction (always denied and effect-fenced). *)
type tool_kind =
  | Tool_read
  | Tool_edit
  | Tool_delete
  | Tool_move
  | Tool_search
  | Tool_execute
  | Tool_think
  | Tool_fetch
  | Tool_switch_mode
  | Tool_other
  | Tool_vendor_mcp
  | Tool_unknown of string
[@@deriving show, eq]

val tool_kind_of_string : string -> tool_kind
val tool_kind_to_string : tool_kind -> string

type mcp_server_qualifier =
  | Explicit_server of string
      (** Wire payload explicitly named an MCP server using a syntax declared
          in the active driver's {!driver_profile.mcp_identifier_syntaxes} or
          structured [_meta]. *)
  | Implicit_mcp_kind
      (** Wire payload declared ACP tool kind {!Tool_vendor_mcp} with an
          unqualified tool name. *)

(** What a host does inside its own session. It leaves nothing outside, so a
    turn that did only this can be sent again. Grok Build asks before the first
    two once MASC's [ask] rule applies ({!Runtime_grok_home}). *)
type host_session_tool =
  | Plan_list
      (** The session's plan list: Grok Build [todo_write], Mistral Vibe
          [vibe.todo]. *)
  | Mcp_tool_search
      (** Reads the schemas of the session's MCP servers: Grok Build
          [search_tool], Mistral Vibe [search_tool_functions]. *)
  | Session_wait
      (** Waits for time to pass or for the session's next input: Mistral Vibe
          [self.sleep] and [self.wait]. *)
  | Saved_result_read
      (** Reads back a tool result the host saved in its own folder and showed
          the model as a path: Antigravity [read_file] inside
          {!Runtime_antigravity_kept_dir.brain}. *)
  | Context_compaction
      (** The host puts a summary in place of what the session held. The model
          calls the four tools above; the host does this one on its own, so it
          does not show that the model answered. Mistral Vibe marks it in
          [_meta.checkpoint_kind]. Muse Code marks it only in its journal
          ({!Runtime_muse_session_log.compaction_calls}), which {!prompt} reads
          when the prompt is over. *)

type tool_call_identity =
  | Mcp_tool of
      { server : mcp_server_qualifier
      ; tool_name : string
      }
  | Managed_mcp_schema_read of
      { mcp_server_name : string
      ; path : string
      }
      (** Read-only lazy MCP schema file lookup strictly inside this client's
          MASC-managed [<gemini_dir>/antigravity-cli/mcp/<server>] directory. *)
  | Host_session_tool of
      { tool : host_session_tool
      ; name : string option
          (** The host's own name for the tool. [None] when it named none, as
              for a compaction. *)
      }
      (** Recognized only from the host's structured name under a driver
          that has such tools, with no kind, [think] or [other]; a
          [Saved_result_read] from the paths it names, with kind [read]. A
          policy that
          admits MASC's MCP tools admits it; [Allow_host_image_generation]
          and [Deny_all] do not. *)
  | Native_tool of
      { name : string option
      ; kind : tool_kind option
      ; read_paths : string list option
          (** The paths the call names in [locations] and in its input's
              path keys. [None] when it names none, or when its input has
              fields but no path key or a path that is not a non-empty
              string. *)
      }

type tool_call_status =
  | Tool_pending
  | Tool_in_progress
  | Tool_completed
  | Tool_failed
  | Tool_other_status of string

type media_output =
  { mime_type : string
  ; data_bytes : string
  ; message_id : string option
  ; tool_call_id : string option
  }

type stream_event =
  | Text_delta of
      { text : string
      ; message_id : string option
        (** The [messageId] the host put on the chunk. Chunks of one assistant
            message share it; [None] when the host sends no id. *)
      }
  | Media_output of media_output
      (** Decoded [type = "image"] content chunk emitted in [agent_message_chunk]. *)
  | Thought_delta of string
  | Tool_call_started of
      { tool_call_id : string
      ; title : string
      ; kind : tool_kind option
      ; status : tool_call_status
      ; raw_input : Yojson.Safe.t option
      ; identity : tool_call_identity
      }
  | Tool_call_updated of
      { tool_call_id : string
      ; title : string option
      ; kind : tool_kind option
      ; status : tool_call_status option
      ; raw_input : Yojson.Safe.t option
      ; raw_output : Yojson.Safe.t option
      ; identity : tool_call_identity option
      ; media_outputs : media_output list
      }
      (** Incremental [tool_call_update] notification: [title], [status], and
          [raw_output] reflect the update frame's own delta fields, whereas
          [kind], [raw_input], and [identity] reflect the monotonically merged
          [tool_call] + [tool_call_update] wire state ([identity = None] only
          when neither tracked prior state nor this frame carries identity
          fields). {!prompt} also sends one for a call of the prompt that Muse
          Code's journal turned out to name as a compaction; it holds nothing
          but [tool_call_id] and [identity]. *)
  | Usage_updated of
      { used : int option
      ; size : int option
      ; prompt_tokens : int option
      ; completion_tokens : int option
      ; cached_tokens : int option
      ; cached_write_tokens : int option
      ; thought_tokens : int option
      ; total_tokens : int option
      }
  | Mode_updated of string
  | Config_options_updated of config_option list

type permission_policy =
  | Allow_all
  | Allow_masc_mcp_only of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      }
  | Allow_read_and_masc_mcp of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      ; read_roots : read_root list
      }
    (** As [Allow_masc_mcp_only], and a native [think] call, and a native
        read or search call whose every named path resolves inside one of
        [read_roots]. A read or search that names no path, a relative path,
        or a path that does not resolve is refused. The check reads the
        path when the host asks; a file that turns into a link after the
        answer is outside it. *)
  | Allow_host_image_generation
    (** Only the host's own image tool: a native tool named as one
        ([image_gen], [generate_image], ...) whose frames say kind [other] or
        no kind. Every other native call, every MCP call, every host
        session tool and every call whose frames conflict is refused. Only
        calls the host asks about are judged; Grok Build asks about all of
        them but its web search ({!Runtime_grok_home}). An image generation
        run uses it only on Grok Build, which asks before it draws and names
        every tool in [_meta]. *)
  | Deny_all

(** A folder a [Native_read] host reads, as an absolute directory with no
    link in it. *)
and read_root

val read_root_of_dir : string -> (read_root, string) result
(** Resolves [dir] with [Unix.realpath]. Error when it is relative, does not
    resolve, or is not a directory. *)

val permission_policy_of_posture
  :  mcp_server_name:string
  -> allowed_tool_names:string list
  -> read_roots:read_root list
  -> Runtime_native_tools.posture
  -> permission_policy
(** [read_roots] are what a [Native_read] host reads. The other postures do
    not use them. *)

val should_allow_tool_call
  :  ?server_isolation:mcp_server_isolation
  -> policy:permission_policy
  -> tool_call_identity
  -> bool
(** Pure total permission decision over the closed {!tool_call_identity}
    variant. [server_isolation] defaults fail-closed to
    {!Shared_or_multi_server}, which rejects unqualified {!Implicit_mcp_kind}
    calls unless the caller proves {!Single_pinned_server} isolation from a
    live client handle via {!mcp_server_isolation}. *)

val is_read_only_tool_kind : tool_kind option -> bool
(** True for read-only local ACP tool kinds ({!Tool_read}, {!Tool_search},
    {!Tool_think}). Network {!Tool_fetch}, {!Tool_switch_mode},
    {!Tool_unknown}, and [None] are excluded so [Native_read] cannot bypass
    egress/SSRF or mode-switch boundaries. *)

(** Where [prompt_result.usage] came from. *)
type usage_source =
  | Usage_from_acp
      (** What the host sent over ACP. A host with no token counts there
          leaves them zero. *)
  | Usage_from_muse_journal of Runtime_muse_session_log.turn
      (** The token counts of the host's journal replace the ones in [usage];
          the context window stays the one the host sent over ACP, except
          that the input of the last request stands in for an occupancy the
          host did not send. The turn keeps the split between the model
          requests, the approval reviews and the observers that [usage] adds
          up. *)
  | Usage_unreadable of Runtime_muse_session_log.error
      (** The host's profile says its counts are in its journal and they could
          not be read. [usage] holds what the host sent over ACP, which for
          the Muse host is no token count at all. *)

(** Why {!prompt} cannot tell whether the host compacted its session. *)
type compaction_unknown =
  | Muse_journal_unreadable of Runtime_muse_session_log.error
  | Kimi_session_record_unreadable of Runtime_kimi_session_log.error

val compaction_unknown_to_string : compaction_unknown -> string

(** Whether the host shrank the session during the prompt, so that it no
    longer holds what was sent before as it was sent. *)
type context_compaction =
  | Not_compacted
  | Compacted
      (** A Muse prompt says so in its journal: a
          [context_compaction_installed] record of its runs. Over ACP, a counted
          [usage_update.used] lower than the one before it, the first compared
          with [prior_context_used]. A Kimi Code prompt also says so when its
          session record gained a [full_compaction.begin] or a
          [context.apply_compaction] record. *)
  | Compaction_unknown of compaction_unknown
      (** The record that would say it could not be read. *)

type prompt_result =
  { session_id : string
  ; stop_reason : stop_reason
  ; text : string
    (** Every message chunk of the turn, in order. *)
  ; final_message : string
    (** The last assistant message: the chunks that share the last [messageId]
        of the turn. A host that narrates before it calls a tool puts that
        narration in an earlier message, so a caller that reads an answer takes
        this field. Equal to [text] when no chunk carries an id. *)
  ; thought : string
  ; media_outputs : media_output list
    (** Decoded image chunks emitted during the prompt (from [agent_message_chunk]
        and [tool_call_update]), in observation order. *)
  ; usage : usage
  ; usage_source : usage_source
  ; context_compaction : context_compaction
  ; tool_calls_observed : int
  ; wall_duration_s : float
  }

(** What was last seen on an ACP client: the last frame the agent sent, the
    last request MASC sent it, or the last MASC tool call it waited on. *)
type agent_activity =
  | Request_sent of string
      (** MASC sent this request (method name) and has heard nothing since. *)
  | Agent_message
  | Agent_media_output
  | Agent_thought
  | Agent_tool_call_started of
      { title : string
      ; status : tool_call_status
      }
      (** The agent reported a tool call of its own ([tool_call]). *)
  | Agent_tool_call_updated of
      { title : string option
      ; status : tool_call_status option
      }
  | Agent_usage
  | Agent_mode of string
  | Agent_config_options
  | Agent_session_update of string option
      (** A [session/update] MASC turns into no event, by its [sessionUpdate]. *)
  | Agent_permission_request of string option
  | Masc_tool_started
  | Masc_tool_finished

type activity_trace =
  { last : agent_activity
  ; age_s : float  (** Seconds between [last] and the moment the trace was read. *)
  ; masc_tools_in_flight : int
      (** MASC tool calls bracketed by {!with_external_activity} still running. *)
  }

val tool_call_status_to_string : tool_call_status -> string
val agent_activity_to_string : agent_activity -> string
val activity_trace_to_string : activity_trace -> string

type error =
  | Invalid_config of string
  | Login_missing
      (** The login file the account names is not on this host: nobody logged in
          to the client, or somebody logged out. Nothing was started. *)
  | Spawn_refused of Process_eio.spawn_refusal
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_name : string
      ; code : int
      ; message : string
      ; data : Yojson.Safe.t option
      ; refusal : Llm_provider.Retry.signal_refusal option
      }
  | Timeout of Runtime_timeout_payload.t
  | Process_exited of
      { detail : string
      ; stderr_tail : string
      ; last_activity : activity_trace option
          (** Set when a request ended this way: what the agent last did and
              how long before the end. [detail] starts with the request's
              method name. [None] for a failure outside a request. *)
      }
  | Host_turn_failed of
      { code : string  (** The host's own error code. *)
      ; message : string
      ; refusal : Llm_provider.Retry.signal_refusal option
          (** The same reading of [message] an [Rpc_error] gets. *)
      }
      (** [session/prompt] answered with a stop reason, and the host's own
          session record says the prompt failed. [kimi acp] answers a prompt
          it could not run, such as one refused for the account's usage
          limit, with [end_turn] and no message; the cause is only in its
          record. Kimi Code 2.7.3 writes that record after the answer, so
          {!prompt} reads it again for up to 3 s until it holds the prompt's
          ending (#55292). If fewer starts than calls arrive before that
          deadline, an unassignable ending cannot establish a refusal. *)
  | Client_closed
  | Message_over_client_limit of message_over_limit
      (** {!validate_prompt_blocks} refused the message before it was sent:
          the host would cut it ({!check_message_bytes}). Nothing reached the
          host, and the account is not at fault. *)

val error_to_string : error -> string
(** The whole error, the host's message and data included. The client
    writes this text to the server log when an [Rpc_error] answer arrives
    and when {!prompt} reads a [Host_turn_failed] from the host's record.
    A Keeper row keeps only such an error's code and the message's length
    (#57370). *)

val rpc_error
  :  method_name:string
  -> code:int
  -> message:string
  -> data:Yojson.Safe.t option
  -> error
(** Decode provider refusal evidence at the RPC boundary. An HTTP status in
    [code] takes precedence over structured [data]. A string-valued [data]
    must be a complete JSON object or array. [message] is diagnostic text. *)

type jsonrpc_code =
  | Jsonrpc_parse_error
  | Jsonrpc_invalid_request
  | Jsonrpc_method_not_found
  | Jsonrpc_invalid_params
  | Jsonrpc_internal_error
  | Jsonrpc_server_error of int
  | Jsonrpc_http_status of int
  | Jsonrpc_other_code of int

val jsonrpc_code_of_int : int -> jsonrpc_code
(** Partition a JSON-RPC 2.0 error integer into its closed wire taxonomy so
    negative JSON-RPC protocol/server codes ([-32700..-32000]) are never
    conflated with HTTP refusal statuses ([400..599]). *)

val image_input_unsupported_detail : driver -> string
(** Canonical refusal detail when an ACP server advertises
    [agentCapabilities.promptCapabilities.image = false]. *)

val prompt_text_bytes : prompt_block list -> int
(** The bytes of the [Text_block]s as they are sent, broken UTF-8 replaced:
    the size {!validate_prompt_blocks} checks against the driver's
    {!message_limit}. *)

val validate_prompt_blocks
  :  driver:driver
  -> capabilities:agent_capabilities
  -> prompt_block list
  -> (unit, error) result
(** Before sending JSON-RPC: refuse with {!Message_over_client_limit} when
    the bytes of the [Text_block]s are over the driver's {!message_limit}.
    Then gate [Image_block] emission on [capabilities.image_prompt] and
    validate image media types and base64 payloads via
    {!Runtime_official_client_tool.validate_image_inputs}. *)

(** {1 Persistent client handle} *)

type t

val foreground_process_mgr
  :  clock:_ Eio.Time.clock
  -> ?grace_seconds:float
  -> unit
  -> Eio_unix.Process.mgr_ty Eio.Resource.t
(** Build a process-group-isolated {!Posix_spawn_process_mgr} foreground process
    manager suitable for {!start}, ensuring ACP subprocesses and any spawned
    grandchildren are reaped via [killpg SIGTERM -> grace -> SIGKILL]. *)

val create_isolated_workspace
  :  sw:Eio.Switch.t
  -> ?prefix:string
  -> unit
  -> (string, error) result
(** Create a canonicalized, [0700], PID-tagged empty workspace directory bound
    to [sw] (removed automatically on switch release; a removal that fails is
    logged). Use as ACP [cwd] for [Native_none] / [Deny_all] turns so
    official CLIs that auto-allow reads inside [cwd] can never access
    workspace state or [.masc/]. *)

(** A folder made for one host that its removal left, and why. *)
type folder_left =
  { path : string
  ; detail : string
  }

val folder_left_to_string : folder_left -> string

(** The removal of every folder made for one host: [Error] lists, oldest
    first, the folders that stayed. *)
type host_folders = (unit, folder_left * folder_left list) result

(** What one host's process did, as {!start}'s [on_host_event] hears it. *)
type host_event =
  | Host_began  (** The fiber that spawns and reaps the child started. *)
  | Host_ended of host_folders
      (** That fiber ended: the child was reaped, or never spawned, and the
          folders made for the host were removed after it, with this
          result. *)

val start
  :  ?on_initialize_error:(error -> unit)
  -> sw:Eio.Switch.t
  -> proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> ?fs:Eio.Fs.dir_ty Eio.Path.t
  -> config:config
  -> ?mcp_server:mcp_http_server
  -> ?native_posture:Runtime_native_tools.posture
  -> ?grok_host_use:Runtime_grok_home.host_use
  -> ?kept_home:string
  -> ?keeps_session:bool
  -> ?remove_with_host:string list
  -> ?on_host_event:(host_event -> unit)
  -> unit
  -> (t, error) result
(** Spawn the persistent ACP CLI child under [sw], register cleanup on [sw],
    and complete the ACP v1 [initialize] handshake. [on_initialize_error]
    observes a returned handshake error before closing the process.
    Preparation errors and cancellation do not run the observer.
    The agent must select the
    supported integer [protocolVersion]. A malformed or incompatible version
    closes the child and returns a [Protocol_error] at [initialize] before its
    capabilities are recorded. When [fs] is supplied, the
    child's working directory is resolved directly via [fs / config.cwd]
    without requiring a global [Eio_context]. When [native_posture] is
    supplied, Antigravity [settings.json] enforces posture-specific write,
    command, and [cwd] read denies and Kimi suppresses [--skills-dir] under
    [Native_none]. [muse acp] is started with [-c run.toolset] naming the
    tools [native_posture] allows and, when [mcp_server] lists any tool, the
    tools of that server; the host runs some native tools without a
    permission request, so refusing requests could not keep them off.

    A Kimi host at [Native_none] first gets
    {!Runtime_kimi_agent_profile.masc_only} written into [config.cwd], which
    must be an empty folder; a failed write returns [Invalid_config] and no
    host is spawned.

    A Grok Build host gets its own [HOME] holding the files of
    {!Runtime_grok_home.prepare}, whose agent profile lists the tools the host
    offers for [grok_host_use]. A start that gives none is a Keeper's
    ([Keeper_turn native_posture]); a run whose prompts are answered with
    another policy names its use, as Fusion does. Other drivers ignore
    [grok_host_use].

    [kept_home] is the Keeper's own folder for this driver, which outlives the
    host. An Antigravity host takes it as its [--gemini-dir] and leaves only
    its conversations there ({!Runtime_antigravity_kept_dir}), so a later host
    given the same folder can resume them; given none, its folder is made for
    it and removed with it. Muse Code takes it as described next. Other
    drivers ignore it.

    A Muse Code host starts with [HOME] set to [kept_home], the Keeper's own
    folder ([Keeper_native_cwd.muse_home]), or, when none is given, to an
    empty folder made for it and removed with it. Unless its posture is
    [Native_full], {!Runtime_muse_home.share_unpacked} links that folder to a
    shared copy of the skills muse would unpack from its own binary on every
    start, and the host does without muse's built-in plugins; when it cannot, a
    warning says why and the host unpacks its own copy of both.
    The variables of
    {!Runtime_muse_home.variables_left_out} are removed from its environment,
    and {!Runtime_muse_home.prepare} places the links to the operator's
    sign-in in that [HOME] first; a [HOME] it cannot prepare returns
    [Invalid_config] with nothing spawned.

    A Kimi Code or Mistral Vibe host saves its session in a folder made for
    this host ({!Runtime_acp_home}), so the session ends with the host. A
    folder that cannot be prepared returns [Invalid_config] with nothing
    spawned. With [keeps_session] (default [false]) it saves in the operator's
    own folder, where a later start can load it. Other drivers ignore
    [keeps_session].

    The folders made for one host are the [--gemini-dir] of an Antigravity host
    given no [kept_home] (given one, what it leaves there besides its
    conversations), the
    [HOME] made for a Grok Build host or a Muse Code host given no
    [kept_home], the folder a session that is not kept is saved in, and [remove_with_host],
    folders the caller made for this host alone. Once the host's fiber has reaped the child (or never spawned
    it), they are removed, the result goes to [on_host_event] as
    [Host_ended], and only then can {!close_awaiting_reap} return it. A host
    whose child is never reaped keeps them. A start that fails before it
    forks that fiber sends no event; the folders it made itself go with
    [sw], and [remove_with_host] stays the caller's. [on_host_event] runs on
    that fiber and must not raise. A removal that raises anything but a file
    system error leaves its folder, with the exception as its detail, and
    the fiber raises that exception after the reap is resolved, which fails
    [sw]. *)

val driver : t -> driver
val mcp_server_isolation : t -> mcp_server_isolation
(** Effective MCP server isolation proven for this live client handle
    ({!Single_pinned_server} only when MASC materialized an isolated single-entry
    [--gemini-dir/config/mcp_config.json]; {!Shared_or_multi_server} otherwise). *)
val capabilities : t -> agent_capabilities
val init_latency_ms : t -> int
val is_alive : t -> bool

(** The newest [usage_update] of an ACP session: [used] ("tokens currently
    in context") and [size]. *)
type session_context =
  { held_tokens : int
  ; window_tokens : int option
  }

(** What [session_id] held at its newest [usage_update], from any frame this
    client read, during a prompt or after it. Kimi Code answers
    [session/prompt] first and sends the turn's [usage_update] after it, so a
    prompt's {!usage} can miss the count this still has. [None] until the
    session sends a positive [used], and after {!close_session}. *)
val latest_session_context : t -> session_id:string -> session_context option
val stderr_tail : t -> string
(** Recent child stderr output, UTF-8-safe bounded and redacted with
    {!Secret_patterns.redact_text} plus any configured MCP server header
    secrets. *)

(** [before_send] runs under the writer lock before releasing the new
    session's system guidance to the client. A refusal writes no request.

    With [require_model], a requested explicit model must already be active
    or the driver must accept the selection. Readiness checks use this
    before sending their challenge. CLI defaults need no selection.
    Supplying [on_model_unavailable] for a required selection pins the
    active model across option updates. It observes an unavailable model
    or conflicting choice, including a retained choice after a menu change.
    A guarded session also watches for contradictory option updates
    between the session reply and its first prompt. Submitting that prompt
    checks the watch before writing any input. A strength encoded in the
    model ID cannot be silently lowered to match the advertised menu.
    Transport failures and rejected RPCs do not establish this condition.

    [effort] is what the session is to run at. An {!Effort_in_session} driver
    sets it on the session. An {!Effort_at_start} host runs every session at
    its [start_effort]: that effort leaves nothing to set, and another returns
    [Invalid_config] before any request is sent. The other session calls take
    [effort] the same way. *)
val new_session
  :  t
  -> cwd:string
  -> ?system_prompt_append:string
  -> ?before_send:(unit -> (unit, string) result)
  -> ?mcp_server:mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:model_selection
  -> ?require_model:bool
  -> ?on_model_unavailable:(unit -> unit)
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (session_info, error) result

val load_session
  :  t
  -> session_id:string
  -> cwd:string
  -> ?mcp_server:mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (session_info, error) result
(** Load an existing ACP session. Load and resume preserve the last
    reported model independently of the latest option menu. A model
    explicitly cleared by the session drops the observation. A current
    model in the response takes precedence over replayed events. *)

val resume_session
  :  t
  -> session_id:string
  -> cwd:string
  -> ?mcp_server:mcp_http_server
  -> ?additional_directories:string list
  -> ?mode:string
  -> ?model:model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (session_info, error) result

val reconfigure_session
  :  t
  -> session_info
  -> ?mode:string
  -> ?model:model_selection
  -> ?effort:Llm_provider.Reasoning_effort.t
  -> unit
  -> (session_info, error) result
(** Idempotently apply [mode], [model], and [effort] deltas to an already-open
    session. Sends zero RPCs when the desired values already match [session_info]. *)

val close_session : timeout_s:float -> t -> session_id:string -> (unit, error) result
(** Invoke ACP [session/close] to release server-side state for [session_id],
    waiting at most [timeout_s] for the agent to confirm: a close is best
    effort on a session the caller is leaving. *)

val set_mode : t -> session_id:string -> mode_id:string -> (unit, error) result

val set_model : t -> session_id:string -> model_id:string -> (unit, error) result
(** Invoke standard ACP [session/set_model] for drivers that advertise
    [models.availableModels] (e.g. Antigravity effort-qualified model IDs). *)

val set_config_option
  :  t
  -> session_id:string
  -> config_id:string
  -> value:string
  -> (config_option list, error) result

val with_external_activity : t -> (unit -> 'a) -> 'a
(** Bracket caller-owned work (such as executing a loopback MASC MCP tool call)
    so the client's activity trace records that the agent is waiting on MASC. *)

val last_activity : t -> activity_trace
(** What was last seen on this client and how long ago. *)

val session_after_event : driver:driver -> session_info -> stream_event -> session_info
(** Apply an attributed mode or options update to the current session.
    An options notification replaces the selectable options. A model field
    updates both identities, including an explicitly cleared value. *)

val keeps_named_model : driver:driver -> model:model_selection -> session_info -> bool
(** Check a selected model against a session snapshot and its latest report.
    A short Antigravity model name can identify an advertised full protocol
    ID when its reported effort agrees. Clearing the model loses the pin. *)

val prompt
  :  t
  -> session_id:string
  -> blocks:prompt_block list
  -> ?before_send:(unit -> (unit, string) result)
  -> ?on_prompt_sent:(unit -> unit)
  -> ?permission_policy:permission_policy
  -> ?on_event:(stream_event -> unit)
  -> ?prior_context_used:int
  -> unit
  -> (prompt_result, error) result
(** [before_send] can refuse the prompt under the writer lock. The
    [on_prompt_sent] notification follows a completed line write.

    Execute one [session/prompt] turn on an existing ACP session, streaming
    [session/update] notifications to [on_event] and answering server-initiated
    [session/request_permission] requests according to [permission_policy].
    The prompt has no silence deadline: an agent that is thinking, running its
    own tool or waiting on its provider may send nothing for a long time. It
    ends when the agent answers, when the agent refuses a line it could not
    read (an error whose id is null ends every request that waits), when the
    agent's stdout closes
    ([Process_exited] carrying the {!activity_trace} at that moment), or when
    the calling fiber is cancelled, which sends [session/cancel]. No other
    request ([initialize], [session/new], [session/load], [session/resume],
    [session/set_*]) has a silence deadline either. [prior_context_used] is
    the session's last counted occupancy before this prompt. When using ACP
    usage updates to detect compaction, the first update is compared with it. *)

val cancel : t -> session_id:string -> unit
(** Send a best-effort [session/cancel] notification for [session_id]. *)

(** How a closed host ended. *)
type close_outcome =
  | Closed  (** The child was reaped and every folder made for the host removed. *)
  | Child_not_reaped
      (** The child was not reaped within the client's reap grace plus one
          second. It may still run and write in its folders, which stay
          until it is reaped. *)
  | Host_folders_left of folder_left * folder_left list
      (** The child was reaped, but these folders made for the host stayed. *)

val close : t -> unit
(** Gracefully close stdin and stop the persistent child process. Idempotent.
    Waits for the child as {!close_awaiting_reap} does and logs a child that
    outlived the wait; a folder left is logged where its removal failed. *)

val close_awaiting_reap : t -> close_outcome
(** {!close}, and how the host ended. A later call waits for the same child
    again. *)

(** {1 Pure helpers exposed for testing} *)

module For_testing : sig
  val occupancy_fell : prior_context_used:int option -> int list -> bool

  val build_environment
    :  base_env:string array
    -> driver:driver
    -> extra_strip_env:string list
    -> string array

  (** {!build_environment} plus the variables the host takes its native
      posture through: Vibe's [VIBE_ENABLED_TOOLS] tool allowlist for
      [Native_none] and [Native_read] (and for no posture), none for
      [Native_full] or for another driver. [git_author_environment] is set
      last, over any entry of the same name. [start] spawns the host with it. *)
  val host_environment
    :  base_env:string array
    -> driver:driver
    -> extra_strip_env:string list
    -> git_author_environment:(string * string) list
    -> ?mcp_server:mcp_http_server
    -> Runtime_native_tools.posture option
    -> string array

  val build_argv
    :  ?native_posture:Runtime_native_tools.posture
    -> ?mcp_server:mcp_http_server
    -> config
    -> gemini_dir:string option
    -> string list
  val utf8_safe_suffix : max_bytes:int -> string -> string
  val redact_stderr_text : ?extra_secrets:string list -> string -> string
  val should_allow_permission
    :  driver:driver
    -> policy:permission_policy
    -> title:string
    -> kind:tool_kind option
    -> bool

  val classify_tool_call_json
    :  driver:driver
    -> ?managed_schema_root:string * string
    -> ?saved_results_root:string
    -> ?mcp_server_name:string
    -> Yojson.Safe.t
    -> tool_call_identity

  val merge_tool_kind : prior:tool_kind option -> incoming:tool_kind option -> tool_kind option
  val choose_permission_option : allow:bool -> Yojson.Safe.t list -> string option
  val parse_config_options : Yojson.Safe.t -> config_option list
  val parse_session_info : Yojson.Safe.t -> (session_info, string) result

  val resolve_model_option_value
    :  driver:driver
    -> requested:model_selection
    -> option:config_option
    -> string option

  val resolve_effort_option_value
    :  driver:driver
    -> requested:Llm_provider.Reasoning_effort.t
    -> option:config_option
    -> string option

  val parse_capabilities : Yojson.Safe.t -> agent_capabilities
  val parse_session_update : driver:driver -> Yojson.Safe.t -> stream_event option
  val parse_prompt_usage : Yojson.Safe.t -> usage

  (** Grok Build's counts from the prompt result's [_meta.usage]. *)
  val parse_grok_prompt_usage : Yojson.Safe.t -> usage

  (** The [HOME], [GROK_HOME] and [GROK_AUTH_PATH] a Grok Build host is
      spawned with: [isolated_home], [isolated_home/.grok], and the
      operator's sign-in file from [env] ([GROK_AUTH_PATH], else
      [$GROK_HOME/auth.json], else [$HOME/.grok/auth.json]). [Error] when
      none is set or the path is relative. *)
  val grok_home_environment
    :  env:string array
    -> isolated_home:string
    -> ((string * string) list, string) result

  (** [args] with [--no-leader --agent-profile profile_path] right after the
      [agent] subcommand. [Error] when [args] has no [agent], or carries any word
      but [--no-auto-update], [agent] and [stdio]. *)
  val grok_agent_args : profile_path:string -> string list -> (string list, string) result

  (** The path in a completed image tool's [rawOutput]
      [{type: "ImageGen"; path; ...}], the form Grok Build answers with. *)
  val host_saved_image_path : Yojson.Safe.t -> string option

  (** The picture at [path], when it is a regular file in
      [<sessions_root>/<one folder>/<session_id>/images/] after both are
      resolved, within the Keeper image byte limit, and its bytes read as an
      image. [Error] says which check refused it. *)
  val read_host_saved_image
    :  sessions_root:string
    -> session_id:string
    -> tool_call_id:string
    -> string
    -> (media_output, string) result

  val parse_stop_reason : string -> stop_reason
  val max_prompt_stream_bytes : int
  val max_ndjson_line_bytes : int

  type ndjson_read =
    | Ndjson_line of string
    | Ndjson_eof
    | Ndjson_line_too_long of { max_bytes : int }

  val read_ndjson_line : max_bytes:int -> Eio.Buf_read.t -> ndjson_read
  val ndjson_line_too_long_detail : max_bytes:int -> string
end
