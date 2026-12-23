(** Native-tool posture for official-client runtimes.

    Each CLI runtime (Claude Code, Codex, Antigravity) ships its own agent
    tools. MASC decides per keeper how much of that built-in surface a turn
    may use; effects beyond the declared posture run through MASC tools,
    which the approval gate can see. *)

type posture =
  | Native_none  (** Reads and effects both go through MASC tools only. *)
  | Native_read  (** Built-in read tools allowed; effects stay MASC-owned. *)
  | Native_full  (** The full built-in surface, effects included. *)

(** Where an official-client turn takes its native posture from. *)
type posture_source =
  | Declared_on_disk
      (** The operator's [keepers/<name>.toml] states it (or states nothing
          and the runtime default stands). A keeper nothing declares is
          refused at profile load (audit F386). *)
  | Program_defined of posture
      (** The program that created the keeper states it as a value. Such a
          keeper has no declaration on disk and none is looked for: the
          task-completion reviewer is one (#36066 fallout). *)

val posture_source_of_required : posture option -> posture_source
(** [None] at the turn driver's [?required_native_posture] means the keeper
    is declared on disk; [Some posture] is a program-defined one. *)

type action_identity =
  | Call_id of string
  | Provider_step of
      { conversation_id : string
      ; step_index : int
      }

type origin =
  | Built_in
  | Mcp_wrapper

type observation =
  { identity : action_identity option
  ; tool_name : string option
  ; origin : origin
  }
(** Bounded identity reported by an official CLI for one built-in tool step.
    Missing fields stay [None]; adapters must not turn a provider step ordinal
    into a call id. *)

type exact_action = action_identity * string
(** Admit only an exact built-in provider identity with a non-empty tool name.
    MCP wrapper steps are observed but their canonical MASC invocation is the
    action authority; the admitting projection stays internal to
    [observe_exact_action]. *)

type completion_outcome =
  | End_observed
  | Completion_unrecorded
  | Completion_reported
  | Error_reported
  | Decline_reported
  | Result_received of { is_error : bool option }
  | Unrecognized_status of string
(** Provider facts, never MASC execution receipts. [Completion_reported] does
    not establish exit zero. A Claude result may omit [is_error]; omission is
    retained rather than manufactured into an explicit success report.
    [End_observed] is an end seen live with no status reported.
    [Completion_unrecorded] is an end whose record carries no completion: an
    older writer did not keep one, so whether the provider reported a status
    is not known. It is never read as [End_observed], and it has no exit code. *)

type completion = { outcome : completion_outcome; exit_code : int option }
type finished = { observation : observation; completion : completion }

type retry_agent = { agent_id : string; subagent_type : string }
type retry_note =
  { agent : retry_agent
  ; attempt : int
  ; max_retries : int
  ; retry_delay_ms : int
  ; error_status : int option
  ; error_category : string
  }
type retry_observation =
  | Retry_reported of retry_note
  | Retry_cleared of retry_agent
(** A provider's Agent retry notice, or explicit clearing of that notice.
    Clearing proves neither success nor resumed model content. Agent identity
    names the child; the owning native occurrence separately names its call. *)

type progress =
  | Output_observed of { byte_count : int }
  | Message_reported of { message : string }
  | Heartbeat_reported of { elapsed_seconds : int }
  | Retry_observed of retry_observation

val progress_to_json : progress -> Yojson.Safe.t
(** Numeric progress fields use {!Shared_types.Json_safe_integer.of_json}: byte counts
    are positive and heartbeat seconds are nonnegative JSON safe integers.
    Retry integers retain signed safe integer provider values; no range is
    inferred from an attempt, delay or status field name. *)
val progress_of_json : Yojson.Safe.t -> (progress, string) result
val redact_progress : (string -> string) -> progress -> progress
(** Progress is provider observation, not output content or a completion.
    Output bytes count each received delta; equal deltas are separate observations.
    Heartbeat seconds are a nonnegative provider report, independent of local
    elapsed time. A later report may be smaller without being rejected. *)

val end_observed : completion
val completion_unrecorded : completion
(** The completion of a native end read from a journal row or a wire event
    that carries none. *)
val completion_to_json : completion -> Yojson.Safe.t
val completion_of_json : Yojson.Safe.t -> (completion, string) result
(** Strict closed-object decoder: duplicate fields and fields outside the
    selected outcome variant are errors, including contradictory reports.
    A non-null exit code uses {!Shared_types.Json_safe_integer.of_json}; negative safe
    integers remain valid provider facts. *)
val redact_completion : (string -> string) -> completion -> completion
val observe_exact_action :
  official_turn:int ->
  observe:(official_turn:int -> identity:action_identity -> tool_name:string -> unit) ->
  observation -> unit

val opens_native_block : observation -> bool
(** Whether the step opens its own native block on the keeper stream, on a
    lane whose MCP server is MASC's own bridge (Claude Code, Antigravity).
    A [Built_in] step does. An [Mcp_wrapper] step does not: it is the client's
    record of a call to a MASC tool, and the MASC tool path already opened
    that call's [tool_use] block. A step without a block has none for its
    progress or end to land on. Codex reaches MASC tools as dynamic tools, so
    its MCP items name another server's tool and that lane keeps their
    blocks. *)

val call_id : observation -> string option
(** Return a literal provider call id when one exists. A provider step is not
    flattened into this field. *)

val stream_content_type : string
(** Internal AGENT_CORE content-block discriminator used only to carry a typed
    native observation through the Keeper stream bridge. *)

val to_string : posture -> string
val of_string : string -> posture option

val valid_posture_strings : string list
(** For error messages, in declaration order. *)

(** Current hard-coded stance of each runtime, kept as the default when a
    keeper profile declares nothing. One value per runtime because the
    runtimes genuinely differ today; unifying them silently would change
    some lane's behaviour. *)

val claude_code_default : posture
val codex_default : posture

val degrade_on_admission : posture:posture -> none_supported:bool -> unit -> posture
(** The safest posture the client can run when admission cannot honor the
    declared one: [full] degrades to [read] (effects stay behind the MASC
    approval gate), [none] on a client without a disable switch degrades
    to [read]. Used with a typed event, never silently. *)

type claude_code_built_ins =
  | Granted of string list
      (** Exactly these built-ins may run. Every posture that grants a list
          grants only built-ins that leave the work unchanged, so
          the turn's effects all pass through MASC tool handlers. *)
  | Client_default
      (** The client's own default set, which MASC does not enumerate and
          whose effects it cannot observe. *)

val claude_code_resource_read_tool_name : string

val claude_code_built_ins : mcp_resources:bool -> posture -> claude_code_built_ins
(** The built-ins [--tools] lets Claude Code run under [posture]. The argv
    and the effect fence both read this one value. [mcp_resources] adds the
    resource reader, for a launch that declares an MCP server of its own. A
    declared server's tool calls are not on this list, so the effect fence
    counts each of them as an attempted effect. *)

val claude_code_tools_arg : mcp_resources:bool -> posture -> string
(** Value for the [--tools] flag, rendered from {!claude_code_built_ins}:
    ["default"] for the client's whole set, otherwise a comma-separated
    allowlist. *)

val claude_setting_sources_arg : string
(** The [--setting-sources=] argv token naming no settings layer: the CLI
    loads no skills, hooks, subagents, or CLAUDE.md from disk. A loaded layer
    could carry code that runs outside the MASC approval gate. It does not
    close the MCP servers and connectors of the account; [--strict-mcp-config],
    which [Runtime_claude_command.command] passes on every launch, does. *)

val claude_code_read_boundary_settings_args : string list
(** [--settings] with [permissions.blockReadsOutsideWorkingDirectories]: the
    built-in read tools refuse a path outside the launch's cwd, in every
    permission mode, symbolic links resolved. It applies with no settings
    layer loaded (Claude Code 2.1.353, measured 2026-12-19). Every Keeper
    launch passes it. *)
