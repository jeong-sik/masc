
(** Tool_misc — miscellaneous MASC tool handlers.

    Dispatches: transport_status,
    dashboard, verify_handoff, gc, tool_help, config introspection,
    and web helpers. *)

type tool_result = Tool_result.result
(** Re-exported from {!Tool_result}.
    Handlers return structured [Tool_result.result] records. *)

type context = {
  config : Workspace.config;
  agent_name : string;
  help_schemas : Masc_domain.tool_schema list;
}

(* The outcome type is referenced by name, never restated inline, so a
   variant added to the named type can never leave a stale copy here. *)
val with_web_search_simulation_for_test :
  outcomes:(string * Tool_misc_web_search.simulated_provider_outcome) list ->
  (unit -> 'a) ->
  'a

val with_web_fetch_http_get_for_test :
  (timeout_sec:int ->
   headers:(string * string) list ->
   max_response_bytes:int ->
   string ->
   (int option * string, Tool_local_runtime_http.transport_failure) result) ->
  (unit -> 'a) ->
  'a

(** The context carries the exact schema projection visible to the caller. *)
val dispatch :
  ?ask_source_turn_ref:Ids.Turn_ref.t ->
  ?ask_continuation_channel:Keeper_continuation_channel.t ->
  ?ask_discord_origin:Discord_ask_origin.t ->
  ?post_ask_to_slack:(Keeper_ask.ask -> Yojson.Safe.t option) ->
  ?post_ask_to_discord:(Keeper_ask.ask -> Yojson.Safe.t option) ->
  ?lane_access:Lane_addon_sources.access ->
  ?browser_principal:Lane_addon_call_context.principal ->
  ?keeper_caller:Keeper_access.caller ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  context -> name:string ->
  args:Yojson.Safe.t -> Tool_result.result option
(** [lane_access] is host-verified authority for Lane operations. An omitted
    value is unauthenticated. Keeper access supplies the canonical Lane caller;
    [context.agent_name] remains attribution for unrelated tools.
    [ask_source_turn_ref] is frozen host provenance, never a Tool argument;
    omission records an unobserved source. It grants no effect authority.
    [ask_continuation_channel] is the channel of the asking turn, from the same
    host provenance; the answer to a [masc_ask] asked in Slack or Discord goes
    back there. [ask_discord_origin] is who may answer in Discord, from how the
    asking turn was built; a question asked in Discord without it is refused.
    [post_ask_to_slack] and [post_ask_to_discord] show a recorded question in
    that conversation and return what the asking Keeper is told about it;
    omission shows nothing.
    [browser_principal] is verified by the caller; omission is anonymous and
    cannot execute a browser Add-on command.
    Successful Lane Evidence results attach the complete typed-result artifact
    manifest through the existing I/O executor after the Runtime returns,
    retaining the original evidence and
    delivery data. The explicit bounded inline projection includes that durable
    root; larger results use its marker. A manifest error retains the same data
    in a typed [Effect_outcome_unknown] failure without repeating Runtime or
    inferring delivery completion from evidence publication. *)

(** The Lane tools whose answer can hold what an Add-on put out. *)
type lane_read =
  | Lane_updates  (** [masc_lane_updates], whatever its operation *)
  | Lane_inspect
  | Lane_slice
  | Lane_action_status
  | Lane_evidence

val read_lane :
  ?lane_access:Lane_addon_sources.access ->
  ?keeper_caller:Keeper_access.caller ->
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  context -> lane_read -> name:string ->
  args:Yojson.Safe.t -> Tool_result.result * Outside_text_writer.identity list
(** The result {!dispatch} gives for the tool [name], with whose text it
    holds: {!Outside_text_laws.addon_writers} of the installations and
    outputs it shows. An update and a webhook name the output they came from;
    rows and receipts read by instance name the tool instead. A read that
    shows none, or that failed, names an unknown writer. Rows kept as
    evidence are not shown, so that answer names nobody. *)

val register_dashboard_handler :
  (tool_name:string ->
   start_time:Tool_timing.started ->
   context ->
   Yojson.Safe.t ->
   Tool_result.result) ->
  unit
