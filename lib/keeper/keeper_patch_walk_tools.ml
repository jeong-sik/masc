(* See the interface. *)

module Laws = Patch_walk_laws
module Gate = Keeper_gate
module Network_read = Keeper_tool_in_process_runtime

type authority =
  | Gate_allowed of Gate.authorization_source
  | Walk_declaration of Gate.deferred_reason

type decision =
  | Run of authority
  | Refuse of Gate.unavailable_reason

(* User decision 2026-12-16: the operator who saved the walk's declaration
   approved its lookups, so a call the Gate would ask about runs. Each
   reason is named, so a new one is decided here before it compiles. *)
let decide = function
  | Gate.Would_allow source -> Run (Gate_allowed source)
  | Gate.Would_ask
      (( Gate.Human_requested | Gate.Judge_requested | Gate.Auto_judge_unavailable _
       | Gate.Mode_state_invalid _ | Gate.Already_asked | Gate.Cable_handover _ ) as reason) ->
    Run (Walk_declaration reason)
  | Gate.Would_be_unavailable
      (( Gate.Human_review_required | Gate.Queue_storage_unavailable _ | Gate.Approval_grant_unavailable _
       | Gate.Approval_grant_consumption_in_progress _ ) as reason) -> Refuse reason
;;

type call =
  { tool : Laws.walk_tool
  ; input : Yojson.Safe.t
  ; decision : decision
  ; result : Tool_result.result
  }

let decision_to_yojson decision =
  let fields =
    match decision with
    | Run (Gate_allowed source) ->
      [ "kind", `String "gate_allowed"
      ; "source", `String (Gate.authorization_source_to_string source)
      ]
    | Run (Walk_declaration reason) ->
      [ "kind", `String "walk_declaration"
      ; "gate_asked", `String (Keeper_gate_projection.deferred_reason_to_string reason)
      ]
    | Refuse reason ->
      [ "kind", `String "refused"
      ; "reason", `String (Gate.unavailable_reason_to_string reason)
      ]
  in
  `Assoc fields
;;

let call_to_yojson ~at { tool; input; decision; result } =
  `Assoc
    [ "at", `Float at
    ; "tool", `String (Patchbay_walks.walk_tool_name tool)
    ; "input", input
    ; "decision", decision_to_yojson decision
    ; "result", Tool_result.to_json result
    ]
;;

type context =
  { workspace_base : string
  ; host : string
  ; keeper_always_allow : bool
  ; record_tool_call : call -> unit
  }

(* The request the host Keeper's own search would put to its Gate, so the
   Gate reads the same mode, rules and switch for it. *)
let gate_request context replay : Gate.request =
  { Gate.keeper_name = context.host
  ; operation = Gate.network_read_gate_operation
  ; effect_kind = Network_read.network_read_effect replay
  ; input = Network_read.network_read_gate_input replay
  ; call_summary = Network_read.network_read_call_summary replay
  ; base_path = context.workspace_base
  ; causal_context = None
  ; task_id = None
  ; continuation_channel = None
  ; sandbox_profile = None
  }
;;

(* The Gate's reasons say the approval machinery could not act, so the call
   is reported as a dependency that was not there, before any effect. *)
let refused ~tool_name ~start_time reason =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Dependency_unavailable
    ~start_time
    ~effect_disposition:Tool_result.Proven_pre_effect
    (Printf.sprintf
       "This lookup did not run: the host Keeper's Gate could not answer (%s). The walk \
        can go on without it."
       (Gate.unavailable_reason_to_string reason))
;;

(* The host Keeper's search account, asked for as a tool of its turn. This is
   the search alone: opening the result pages would write their text to the
   blob store, and a walk's lookups write nothing (RFC §3.3). *)
let web_search context ~tool_name ~start_time args =
  Tool_misc_web_search.handle
    ~host:
      (Lane_addon_sources.host_account_for
         (Lane_addon_sources.Keeper context.host)
         Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args
;;

let handler ~web_search context tool args =
  let tool_name = Patchbay_walks.walk_tool_name tool in
  let start_time = Tool_timing.start () in
  let replay =
    match tool with
    | Laws.Web_search -> Network_read.Replay_web_search args
  in
  let decision =
    decide
      (Gate.standing
         ~keeper_always_allow:context.keeper_always_allow
         (gate_request context replay))
  in
  let result =
    match decision with
    | Refuse reason -> refused ~tool_name ~start_time reason
    | Run (Gate_allowed _ | Walk_declaration _) ->
      (match tool with
       | Laws.Web_search -> web_search ~tool_name ~start_time args)
  in
  context.record_tool_call { tool; input = args; decision; result };
  result
;;

(* The walk's own definition, without the parameters of [masc_web_search] that
   open result pages. Read once at start: a missing file refuses the boot. *)
let web_search_schema = Tool_definition_embedded.schema "patch_walk_web_search"

let schema = function
  | Laws.Web_search -> web_search_schema
;;

let tools_with ~web_search context declared =
  let tool_of tool =
    let { Masc_domain.description; input_schema; name = _ } = schema tool in
    Tool_bridge.agent_core_tool_of_masc
      ~name:(Patchbay_walks.walk_tool_name tool)
      ~description
      ~input_schema
      (handler ~web_search context tool)
  in
  let rec build = function
    | [] -> Ok []
    | tool :: rest ->
      Result.bind (tool_of tool) (fun built ->
        Result.map (fun others -> built :: others) (build rest))
  in
  build (Laws.run_tools declared)
;;

let tools context declared = tools_with ~web_search:(web_search context) context declared

module For_testing = struct
  let tools = tools_with
  let handler = handler
end
