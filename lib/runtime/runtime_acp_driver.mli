(** The closed ACP driver vocabulary, configuration values and profile types. *)

type driver =
  | Antigravity
  | Kimi_code
  | Mistral_vibe
  | Muse_code
  | Grok_build
[@@deriving show, eq]

val all_drivers : driver list

val install_client_of_driver : driver -> Runtime_official_cli_install.client
(** The official CLI install entry that locates a driver's executable. *)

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
