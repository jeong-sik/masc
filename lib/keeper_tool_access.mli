(** Shared [Names_keeper] argument parsing and authorization for MCP and Keeper
    turn dispatch (RFC keeper-events-reach-their-readers D7, layers 9b and 9c). *)

(** Split decision for [masc_agent_timeline], which serves both Keepers and
    ordinary workspace agents. Keeper membership comes solely from
    {!Keeper_meta_store}. *)
type timeline_target =
  | Timeline_keeper of Keeper_id.Keeper_name.t
  | Timeline_agent of string

(** Outcome of inspecting a tool call's {!Tool_catalog.keeper_column}. *)
type names_keeper_decision =
  | No_keeper_named
      (** The tool has no argument that names a Keeper, or its optional one was
          omitted (e.g. [masc_lane_evidence] without [keeper_name]). *)
  | Judged_keeper of Keeper_id.Keeper_name.t
      (** Parsed via {!Keeper_id.Keeper_name.of_string} (without trimming) and
          authorized for the tool's scope. *)
  | Judged_timeline of timeline_target
      (** [masc_agent_timeline] target partitioned into an authorized Keeper or
          a non-Keeper agent (uncanonical spellings land in [Timeline_agent] so
          they never load Keeper chat). *)
  | Refused of Tool_result.result
      (** Pre-effect validation, policy, or runtime refusal; the handler must not run. *)

(** Parse and judge the Keeper-naming argument of [tool_name] in [args] against
    the process's published authorization environment. *)
val judge_tool_call
  :  config:Workspace.config
  -> caller:Keeper_access.caller
  -> tool_name:string
  -> start_time:Tool_timing.started
  -> args:Yojson.Safe.t
  -> names_keeper_decision

(** Replace [argument] in a JSON object [args] with the canonical string of
    [keeper_name] when [argument] is already present, dropping any duplicate
    entries for [argument]. Absent keys and non-object values are returned
    unchanged. *)
val with_judged_keeper_arg
  :  argument:string
  -> keeper_name:Keeper_id.Keeper_name.t
  -> Yojson.Safe.t
  -> Yojson.Safe.t

(** Policy refusal result for an unauthorized Keeper tool call. *)
val policy_refusal
  :  tool_name:string
  -> start_time:Tool_timing.started
  -> string
  -> Tool_result.result

(** The result of a Keeper tool call that is refused before any effect: a
    [Policy_rejection] when the caller lacks the access, a [Runtime_failure]
    when the authorization records cannot be trusted. *)
val keeper_refusal
  :  tool_name:string
  -> start_time:Tool_timing.started
  -> Keeper_access.refusal
  -> Tool_result.result
