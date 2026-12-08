(** Run one fusion panelist on an official-client runtime.

    Fusion panels are fanned out through {!Agent_core.Async_agent.all}, which
    can only drive [Runtime_execution.Agent_core] runtimes. A panelist naming a
    Claude Code / Codex / ACP runtime therefore never
    produced an answer:
    a panel made only of them ended in [Panels_unavailable], and a mixed panel
    completed on quorum while those panelists silently contributed nothing.

    This module is the missing execution path. It runs a panelist as a
    stateless one-shot turn — no session resume, no dynamic tools — because a
    panelist answers a question and does not act. *)

val is_official_client : runtime_id:string -> bool
(** Whether [runtime_id] resolves to an official-client runtime, i.e. one that
    {!Fusion_agent_core.build_agent} cannot build an agent for. [false] for an
    unknown id: an id that resolves to nothing is not this module's failure to
    report, and the Agent_core path already names it precisely. *)

(** Who a run is for, as far as an ACP host asks. An ACP host starts on an
    account of the host, and the host shares it only with a call of its
    operator ({!Runtime_account_access.authorize_host_for}). Claude Code and
    Codex start as {!Runtime_account_access.Operator_call} in both cases. *)
type caller =
  | Unnamed
      (** The run does not say who started it. A Fusion seat is one: the
          owner of a Keeper may start a Fusion run on that Keeper. The vision
          tool and image generation pass it too, as they did before this
          type. Only a single-user process shares the host with it
          ({!Runtime_account_access.authorize_host_without_request}). *)
  | Operator
      (** The one-shot answer of a [cli_slots] slot of an exact-output lane,
          the Librarian's among them. The lane serves every Keeper, a
          person's too, on the operator's account, as its HTTP, Claude Code
          and Codex slots do ({!Runtime_account_access.Operator_call}). *)

module For_testing : sig
  val host_account
    :  caller:caller
    -> Runtime_account_access.host_client
    -> (Runtime_account_access.host_account, Runtime_account_access.refusal) result
  (** The host account an ACP host of a run for [caller] starts on, or why
      the host keeps it. *)

  val claude_usage : Runtime_claude_code.turn_usage -> Fusion_types.usage
  val codex_usage : Runtime_codex_app_server.turn_usage -> Fusion_types.usage
  (** Account for vendor cache conventions and refuse replaced thread estimates. *)

  val missing_handle_detail : env_present:bool -> clock_present:bool -> string option
  (** The failure detail for an unresolvable Eio context, or [None] when both
      handles are present. Exposed because {!Eio_context} has no reset, so a
      test driving the real globals could reach these arms in only one order. *)

  val resolved_timeout_s
    :  turn_timeout_s:float option
    -> override_s:float option
    -> default_timeout_s:float
    -> float option
  (** Apply the already selected model's declaration without an ID lookup.
      [override_s] (the preset group's declared deadline) wins when present.
      An absent model declaration keeps [default_timeout_s]; a non-positive
      declaration removes the model-idle bound. Admission remains separate. *)

  val acp_run_deadline_s
    :  turn_timeout_s:float option
    -> override_s:float option
    -> float option
  (** The deadline of a whole ACP run. [override_s] wins when present;
      otherwise a positive model declaration. ACP has no adapter default, so
      an absent or non-positive declaration gives [None], an unbounded run. *)

  val bounded_claude_probe_config
    :  fallback_timeout_s:float
    -> Runtime_claude_code.config
    -> Runtime_claude_code.config
  (** Keep Claude's login-only process bounded when its following model turn
      explicitly declares no deadline. *)

  val claude_quota_standing
    :  Runtime_claude_code.quota_block
    -> Runtime_candidate_standing.observation
  (** What a blocked Claude Code panel turn records about its candidate: a
      spent window is a hard quota until its stated reset, a throttle is a
      rate limit with no stated wait. *)

  val acp_standing_of_error
    :  now:float
    -> Runtime_acp_client.error
    -> Runtime_candidate_standing.observation option
  (** Standing observation recorded on ACP RPC failures carrying hard quota,
      rate-limit, or auth refusals. *)
end

val run_panelist
  :  base_dir:string
  -> runtime_id:string
  -> system_prompt:string
  -> ?timeout_s:float
  -> ?output_schema:Yojson.Safe.t
  -> prompt:string
  -> unit
  -> (string * Fusion_types.usage, Fusion_types.panel_failure * Fusion_types.usage) result
(** Execute [prompt] as a single turn on [runtime_id] and retain reported token
    usage on success and observed failures from every official client.
    The panel route sums failed-attempt usage into a later answer or the failed
    seat when every candidate is exhausted. Judge errors retain it too. A
    seat runs for {!Unnamed}.

    Typed account quota and candidate rate rejections update the shared
    standing before error rendering. The scope is captured from the resolved runtime before dispatch,
    so catalog reloads cannot reattribute an in-flight result. Every official
    client transport success clears an observed exhaustion before the caller's
    output validation; provider-stated reset windows remain intact.

    [timeout_s] is the preset group's declared deadline. When present it wins
    over the selected model's declared turn timeout, because it is this request's
    explicit statement while the runtime value is a default shared by every
    consumer of that runtime. When absent the adapter uses the selected model's
    declaration, falling back to its captured admission value only when that
    declaration is absent. It does not move [admission_timeout_s], which bounds waiting for
    admission rather than the answer, on the clients that have one.

    On the Claude and Codex clients the turn timeout is the
    longest silence allowed between stream messages, not a whole-turn limit:
    a client that keeps streaming can continue until its terminal or owner
    cancellation. On Codex the window is suspended while a tool
    item runs, since the app-server may write nothing until it completes. The
    same preset key on an Agent_core runtime is a whole-call deadline
    ([body_timeout_s]). ACP requests have no silence window, so their
    deadline bounds the whole run, from spawn to answer: [timeout_s] when
    present, otherwise the selected model's declared turn timeout. ACP has
    no adapter default: a model that declares none, or a non-positive value,
    runs until the agent answers or exits.

    [output_schema] is a JSON Schema the client holds its own answer to. The
    Claude and Codex clients each have a channel for one and the two are not
    the same shape: [--json-schema] on the Claude CLI, [outputSchema] on the
    Codex v2 [turn/start] request. On the Claude CLI the mechanism is
    validation with a re-prompt, not constrained decoding, and the answer
    returned here is then the validated value rather than the narrated
    text.

    Codex carries it too, by a third route: the v2 [turn/start] request takes
    [outputSchema], which its own generated protocol schema describes as
    constraining the final assistant message. That binds the message itself, so
    there is no second field to prefer — the text returned here is already the
    constrained one.

    An ACP panelist (Muse Code among them) has no such channel: the schema is
    not sent, and the text returned is the agent's last message as written.

    [base_dir] is the directory the official client is spawned in. There is no
    global accessor for the MASC base path, so callers thread it down from
    {!Fusion_tool.handle}, which already receives it. An ACP panelist (Muse
    Code among them) is the exception: its session's working directory is a
    fresh empty [0700] directory created for the call
    ({!Runtime_acp_client.create_isolated_workspace}) and removed when the
    call ends, so it does not start in the operator's runtime state directory.
    This is a working coordinate, not a filesystem confinement guarantee. The
    client's managed read policy remains separate. A directory that cannot be
    created is an [Acp_failure] and no process starts; a failed removal is
    ignored.

    Requires the initialized Eio runtime: the process manager and clock come
    from {!Eio_context}, the same way the official-client login probe obtains
    them, so no fusion signature has to thread them through.

    Timeouts stay owned by each adapter's own configuration; this module adds no
    second turn deadline. Claude's login-only preflight remains bounded even
    when the following model turn explicitly has no deadline. *)


type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }
type media_output =
  { mime_type : string
  ; data_bytes : string
  }

type response =
  { text : string
  ; model : string
  ; usage : Fusion_types.usage
  ; media_outputs : media_output list
  }

(** The host tools a run may use when the host asks MASC before each call.
    Only an ACP host asks; Codex and Claude Code runs do not,
    so for them the grant changes nothing. *)
type host_tool_grant =
  | No_host_tool
    (** Every call the host asks about is refused. *)
  | Host_image_generation
    (** On Grok Build, only the host's own image tool
        ({!Runtime_acp_client.Allow_host_image_generation}); Grok saves the
        picture and answers with its path, and the file is read into
        [media_outputs]. Another ACP host names tools without Grok's
        structured name, so it gets {!No_host_tool}. *)

(** How an ACP host started for a run is set up. *)
type acp_host =
  { grok_host_use : Runtime_grok_home.host_use
      (** What a Grok Build host's agent profile offers; other drivers
          ignore it. *)
  ; permission_policy : Runtime_acp_client.permission_policy
      (** How the run's prompt answers the host's permission requests. *)
  }

val acp_host : driver:Runtime_acp_client.driver -> host_tool_grant -> acp_host
(** Both fields come from one match. {!Host_image_generation} on Grok Build
    gets {!Runtime_grok_home.Image_generation}, whose profile offers
    [image_gen] alone, and {!Runtime_acp_client.Allow_host_image_generation},
    which admits it. Every other pair gets {!Runtime_grok_home.Answer_only}
    and {!Runtime_acp_client.Deny_all}: the host keeps its own tools, because
    what it does with an empty list was not measured, and every call it asks
    about is refused. *)

type failure =
  | Missing_reply
      (** The provider turn completed without an assistant message required by this consumer. *)
  | Setup_failure of string
      (** A setup cause without runtime attribution. The renderer adds the
          runtime ID supplied by the caller exactly once. *)
  | Codex_failure of Runtime_codex_app_server.error
  | Claude_failure of Runtime_claude_code.error
  | Claude_admission_failure of Runtime_claude_code.error
  | Acp_failure of Runtime_acp_client.error

val failure_detail : runtime_id:string -> failure -> string
(** The adapter's own failure text, naming [runtime_id] once. A
    [Setup_failure] gains the ID here. For log and status lines that should keep what {!panel_failure}
    folds away, such as a timeout's seconds. *)

val panel_failure : runtime_id:string -> failure -> Fusion_types.panel_failure
(** Project a client failure onto the panel vocabulary. A setup cause gains
    [runtime_id] at this boundary. Each
    adapter's own [Timeout] becomes
    {!Fusion_types.Timeout}; every other adapter failure becomes
    [Provider_error] carrying the runtime id. Keep [failure] intact until
    transport-specific failover decisions have consumed its admission/effect
    observations. *)

val run_with_images
  :  ?on_usage:(Fusion_types.usage -> unit)
  -> ?host_tools:host_tool_grant
  -> caller:caller
  -> images:image_input list
  -> base_dir:string
  -> runtime:Runtime_instance.t
  -> system_prompt:string
  -> ?timeout_s:float
  -> ?output_schema:Yojson.Safe.t
  -> prompt:string
  -> unit
  -> (response, failure) result
(** Stateless official-client turn using the same admission, quota accounting,
    deadlines and output-schema channels as [run_panelist]. Candidate and quota
    observations and the model-idle declaration belong to the supplied runtime
    object, including across catalog reloads. A reload cannot replace a selected
    declaration, its absence or its explicit unbounded value. An answer clears
    candidate evidence and undated quota before final
    usage callbacks and caller validation; dated provider resets survive. Typed
    Codex rate refusals mark only this candidate, never sibling quota or a new
    Fleet failure recorder. Codex and Claude
    execute the admitted runtime snapshot and carry the supplied image bytes
    through their native transports. An ACP host without a system-prompt
    channel gets a nonempty [system_prompt] framed into its input
    ({!Antigravity_input_frame}); a missing frame label asset is a
    [Setup_failure]. [caller] decides whether an ACP host may start
    ({!caller}); a refusal is a [Setup_failure] and starts no process.
    [on_usage] observes reported counts before terminal failure is projected;
    counts are snapshots, not additive deltas. [model] is the transport's
    response identity. [usage] carries reported token counts; absent counts are
    not estimated. Claude prompt totals include cache tokens. Codex
    fresh-thread snapshots are retained up to a counter replacement; later reset
    counts are not added or substituted for the already reported spend. *)
