(** What MASC and an ACP host say to each other: the drivers and their profiles, the session data, prompt blocks and stream events, and the JSON readers they share. *)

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

type config =
  { driver : driver
  ; cli_path : string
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

(** A host tool that touches only the host's own session. Grok Build asks
    before these once MASC's [ask] rule applies ({!Runtime_grok_home}). *)
type host_session_tool =
  | Plan_list  (** Grok Build [todo_write]: the session's plan list. *)
  | Mcp_tool_search
  (** Grok Build [search_tool]: reads the schemas of the session's MCP servers. *)

val host_session_tool_name : host_session_tool -> string
(** The host's own name for the tool. *)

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
  | Host_session_tool of host_session_tool
      (** Recognized only from the host's structured tool name under a driver
          that has such tools, with no kind, [think] or [other]. A policy that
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
          fields). *)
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

val protocol_version : int

val parse_stop_reason : string -> stop_reason

val wire_text : string -> string

type 'a json_decoder = { decode : Yojson.Safe.t -> ('a, string) result }

val json_field : 'a -> [> `Assoc of ('a * 'b) list ] -> 'b option

val json_string_opt : 'a -> [> `Assoc of ('a * [> `String of 'b ]) list ] -> 'b option

val json_int_opt : 'a -> [> `Assoc of ('a * [> `Int of int | `Intlit of string ]) list ] -> int option

val json_bool_or : default:'a -> 'b -> [> `Assoc of ('b * [> `Bool of 'a ]) list ] -> 'a

val json_list_opt : 'a -> [> `Assoc of ('a * [> `List of 'b ]) list ] -> 'b option

val parse_tool_status : string -> tool_call_status

val config_snapshot : [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list ] list | `String of string ]) list ] list ]) list ] -> config_option list option

val parse_config_options : [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `List of [> `Assoc of (string * [> `String of string ]) list ] list | `String of string ]) list ] list | `String of string ]) list ] list ]) list ] -> config_option list

val first_non_empty_json_string : 'a list -> [> `Assoc of ('a * [> `String of string ]) list ] -> string option
