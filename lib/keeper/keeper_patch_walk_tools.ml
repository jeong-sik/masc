(* See the interface. *)

module Laws = Patch_walk_laws
module Gate = Keeper_gate
module Network_read = Keeper_tool_in_process_runtime
module Look = Keeper_patch_walk_look
module Fetch = Tool_misc_web_fetch

type authority =
  | Gate_allowed of Gate.authorization_source
  | Walk_declaration of Gate.deferred_reason
  | Named_sites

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
  ; sources : string list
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
    | Run Named_sites -> [ "kind", `String "named_sites" ]
    | Refuse reason ->
      [ "kind", `String "refused"
      ; "reason", `String (Gate.unavailable_reason_to_string reason)
      ]
  in
  `Assoc fields
;;

let call_to_yojson ~at { tool; input; decision; result; sources = _ } =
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
  ; sites : Url_host.t list
  ; browse : string -> (Look.landing, Look.failure) result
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
  Tool_misc_web_search.prepare
    ~host:
      (Lane_addon_sources.host_account_for
         (Lane_addon_sources.Keeper context.host)
         Runtime_account_access.Web_search)
    ~tool_name
    ~start_time
    args
;;

let names_of sites = String.concat ", " (List.map Url_host.to_string sites)

(* What the model gets back from a look. *)
let shown context ~tool_name ~start_time ~address outcome =
  let failed class_ detail =
    Tool_result.make_err
      ~tool_name
      ~class_
      ~start_time
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      detail
  in
  match (outcome : Look.outcome) with
  | Look.Seen { url; title; text; truncated; still_loading } ->
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`Assoc
           ([ "url", `String url
            ; "title", `String title
            ; "text", `String text
            ; "truncated", `Bool truncated
            ]
            @ if still_loading then [ "documentLoading", `Bool true ] else []))
      ()
  | Look.Not_listed ->
    failed
      Tool_result.Workflow_rejection
      (Printf.sprintf
         "This page was not opened: %s is not on a site this walk may open. Those are: %s."
         address
         (names_of context.sites))
  | Look.Left_the_sites landed ->
    failed
      Tool_result.Workflow_rejection
      (Printf.sprintf
         "Nothing of this page is shown: it leads on to %s, which is not a site this walk may \
          open. Those are: %s. Say in your answer that you could not read it."
         (Url_host.to_string landed)
         (names_of context.sites))
  | Look.Failed (Look.No_browser detail) ->
    failed
      Tool_result.Dependency_unavailable
      ("The page was not read: the browser cannot be used now. Say in your answer that you \
        could not look. " ^ detail)
  | Look.Failed (Look.Not_loaded detail) ->
    failed Tool_result.Runtime_failure ("The page was not read. " ^ detail)
;;

(* Where an address leads, without its query and fragment: they can hold a code
   that signs its reader in. *)
let place address =
  match Url_host.of_http address with
  | Error (_ : string) -> "not a web address"
  | Ok (_ : Url_host.t) ->
    Uri.to_string (Uri.with_uri ~query:None ~fragment:None (Uri.of_string address))
;;

(* What the walk's call record keeps of a look: how it ended and where. The
   page can be one that only its reader signs in to, so none of its text is
   kept, nor what the browser said about a page it did not read. *)
let kept ~tool_name ~start_time ~address outcome =
  let ended kind at =
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:(`Assoc [ "outcome", `String kind; "url", `String at ])
      ()
  in
  match (outcome : Look.outcome) with
  | Look.Seen { url; title = _; text = _; truncated = _; still_loading = _ } -> ended "seen" (place url)
  | Look.Not_listed -> ended "not_listed" (place address)
  | Look.Left_the_sites landed -> ended "left_the_sites" (Url_host.to_string landed)
  | Look.Failed (Look.No_browser (_ : string)) -> ended "no_browser" (place address)
  | Look.Failed (Look.Not_loaded (_ : string)) -> ended "not_loaded" (place address)
;;

let address_of args =
  match (args : Yojson.Safe.t) with
  | `Assoc fields ->
    (match List.assoc_opt "url" fields with
     | Some (`String address) -> Some address
     | Some
         (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
     | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* The arguments as the record keeps them, what the model gets, what the record
   keeps of that, and the page the model read. *)
let browser_look context ~tool_name ~start_time args =
  match address_of args with
  | None ->
    let refused =
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        ~effect_disposition:Tool_result.Proven_pre_effect
        "url is required: the http or https address to open."
    in
    `Assoc [], refused, refused, []
  | Some address ->
    let outcome = Look.look ~sites:context.sites context.browse address in
    let source_urls =
      match outcome with
      | Look.Seen page -> [ page.url ]
      | Look.Not_listed | Look.Left_the_sites (_ : Url_host.t) | Look.Failed (_ : Look.failure) -> []
    in
    ( `Assoc [ "url", `String (place address) ]
    , shown context ~tool_name ~start_time ~address outcome
    , kept ~tool_name ~start_time ~address outcome
    , source_urls )
;;

let handler ~web_search context tool args =
  let tool_name = Patchbay_walks.walk_tool_name tool in
  let start_time = Tool_timing.start () in
  let input, decision, result, recorded, source_urls =
    match tool with
    | Laws.Web_search ->
      let decision =
        decide
          (Gate.standing
             ~keeper_always_allow:context.keeper_always_allow
             (gate_request context (Network_read.Replay_web_search args)))
      in
      let { Fetch.source_urls; publish } =
        match decision with
        | Refuse reason -> Fetch.ready (refused ~tool_name ~start_time reason)
        | Run (Gate_allowed _ | Walk_declaration _ | Named_sites) ->
          web_search ~tool_name ~start_time args
      in
      let result = publish () in
      args, decision, result, result, source_urls
    | Laws.Browser_look ->
      let input, result, recorded, source_urls =
        browser_look context ~tool_name ~start_time args
      in
      input, Run Named_sites, result, recorded, source_urls
  in
  context.record_tool_call
    { tool
    ; input
    ; decision
    ; result = recorded
    ; sources = List.filter_map Fetch.source_host source_urls
    };
  result
;;

(* The walk's own definition, without the parameters of [masc_web_search] that
   open result pages. Read once at start: a missing file refuses the boot. *)
let web_search_schema = Tool_definition_embedded.schema "patch_walk_web_search"

let browser_look_schema = Tool_definition_embedded.schema "patch_walk_browser_look"

let schema context = function
  | Laws.Web_search -> web_search_schema
  | Laws.Browser_look ->
    { browser_look_schema with
      Masc_domain.description =
        browser_look_schema.Masc_domain.description
        ^ " The sites it opens: " ^ names_of context.sites ^ "."
    }
;;

let tools_with ~web_search context declared =
  let tool_of tool =
    let { Masc_domain.description; input_schema; name = _ } = schema context tool in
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
  let handler = handler
end
