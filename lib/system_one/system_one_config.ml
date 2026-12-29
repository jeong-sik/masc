type t = Runtime_schema.system_one

(* Orders, exclusions and opt-ins belong to the same runtime publication.
   A failed save cannot leave the previous model under new permissions. *)
let current () =
  match Runtime.source_config () with
  | Some source -> source.system_one
  | None ->
    (match Runtime_toml.shipped_system_one () with
     | Ok policy ->
       (* No file has supplied its exclusions. This also covers a refused
          file during setup, even if the default server has a key. *)
       { policy with lane_enabled = false }
     | Error errors ->
       let detail (error : Runtime_toml.parse_error) = error.path ^ ": " ^ error.message in
       raise (Env_config_core.Config_error (String.concat "; " (List.map detail errors))))
;;

let is_current policy =
  match Runtime.source_config () with
  | Some source -> source.system_one == policy
  | None -> false
;;

type destinations = System_one_client.destinations

type unavailable_reason =
  | Lane_disabled
  | Policy_changed
  | Order_unavailable of string
  | Route_unconfigured
  | No_armed_destination
  | Board_attention_disabled
  | Context_review_disabled
  | Skill_applicability_disabled
  | Workspace_memory_selection_disabled
  | Keeper_excluded
  | Access_unpublished
  | Host_account_not_shared

let unavailable_reason_to_string = function
  | Lane_disabled -> "lane_disabled"
  | Policy_changed -> "policy_changed"
  | Order_unavailable _ -> "order_unavailable"
  | Route_unconfigured -> "route_unconfigured"
  | No_armed_destination -> "no_armed_destination"
  | Board_attention_disabled -> "board_attention_disabled"
  | Context_review_disabled -> "context_review_disabled"
  | Skill_applicability_disabled -> "skill_applicability_disabled"
  | Workspace_memory_selection_disabled -> "workspace_memory_selection_disabled"
  | Keeper_excluded -> "keeper_excluded"
  | Access_unpublished -> "access_unpublished"
  | Host_account_not_shared -> "host_account_not_shared"
;;

let job_switch (policy : t) : Runtime_schema.system_one_job -> bool * unavailable_reason = function
  | Board_attention -> policy.board_attention, Board_attention_disabled
  | Context_review -> policy.context_review, Context_review_disabled
  | Skill_applicability -> policy.skill_applicability, Skill_applicability_disabled
  | Workspace_memory_selection ->
    policy.workspace_memory_selection_enabled, Workspace_memory_selection_disabled
;;

let enabled_jobs policy =
  List.filter (fun job -> fst (job_switch policy job)) Runtime_schema.all_of_system_one_job
;;

let configured_route (policy : t) job =
  match List.assoc_opt job policy.routes with
  | Some _ as route -> route
  | None -> policy.default_route
;;

let has_key (destination : Runtime_schema.system_one_destination) =
  Env_config_core.raw_value_opt destination.api_key_env
  |> String_util.option_trim
  |> Option.is_some
;;

(* A destination is armed when the variable it names
   holds a non-blank key. The key is an account of the host, so it is read
   only with the proof that the access shares the accounts of the host (plan
   D4c). One that holds no key is left out of the walk; the table keeps
   naming it. *)
let arm (_ : Runtime_account_access.host_account) (destination : Runtime_schema.system_one_destination) =
  Env_config_core.raw_value_opt destination.api_key_env
  |> String_util.option_trim
  |> Option.map (fun api_key ->
    { System_one_client.endpoint = destination.endpoint; model = destination.model; api_key })
;;

(* The destinations the walk leaves out while it still has one to ask: each
   names a variable that holds no key, so a misspelt variable name silently
   turns a reserve route off. With no destination armed the lane is simply
   off, and nothing is singled out. Only the presence of a key is read. *)
let unarmed_destinations () =
  let policy = current () in
  let destinations =
    enabled_jobs policy
    |> List.concat_map (fun job ->
      match configured_route policy job with
      | None | Some (Model_order _) -> []
      | Some (Decision_servers (first, rest)) -> first :: rest)
    |> List.sort_uniq Stdlib.compare
  in
  match Runtime_account_access.host_access_for Operator_call with
  | Error _ -> []
  | Ok _ ->
    if policy.lane_enabled && List.exists has_key destinations
    then List.filter (fun destination -> not (has_key destination)) destinations
    else []
;;

let lane_destinations ~account_request (policy : t) job =
  let armed route =
    if is_current policy
    then Ok { System_one_client.route; is_current = (fun () -> is_current policy) }
    else Error Policy_changed
  in
  if not policy.lane_enabled
  then Error Lane_disabled
  else if not (is_current policy)
  then Error Policy_changed
  else
    match configured_route policy job with
    | None -> Error Route_unconfigured
    | Some route ->
      match Runtime_account_access.host_access_for account_request with
      | Error Runtime_account_access.Host_unpublished -> Error Access_unpublished
      | Error Runtime_account_access.Host_not_shared -> Error Host_account_not_shared
      | Ok host ->
        match route with
        | Model_order name ->
          (match System_one_order.resolve host ~name with
           | Error detail -> Error (Order_unavailable detail)
           | Ok order -> armed (System_one_client.Order order))
        | Decision_servers (first, rest) ->
          (match List.filter_map (arm host) (first :: rest) with
           | [] -> Error No_armed_destination
           | first :: rest -> armed (System_one_client.Servers (first, rest)))
;;

let is_excluded (policy : t) ~keeper_id = List.mem keeper_id policy.excluded_keepers

let board_attention_confidence_floor (policy : t) = policy.board_attention_confidence_floor

(* Check the job switch and exclusion before account access. An unavailable
   server cannot change which jobs or Keepers may send content. *)
let for_keeper policy job ~keeper_id =
  let switched_on, off = job_switch policy job in
  if not switched_on
  then Error off
  else if is_excluded policy ~keeper_id
  then Error Keeper_excluded
  else (
    match Runtime_account_access.engine_keeper_admission keeper_id with
    | Runtime_account_access.Registered_operator_keeper ->
      lane_destinations
        ~account_request:(Runtime_account_access.keeper_tool_request ~keeper_name:keeper_id)
        policy job
    | Runtime_account_access.Active_person_keeper _
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Unregistered_keeper
    | Runtime_account_access.Authz_uncertain -> Error Host_account_not_shared)
;;

let same_recipients (previous : destinations) (next : destinations) =
  match previous.route, next.route with
  | Order before, Order after -> System_one_order.same_targets before after
  | Servers (first, rest), Servers (head, tail) ->
    (* Compare the armed destinations, including their bearer keys.
       The operator-facing projection deliberately omits those. *)
    first = head && rest = tail
  | Servers _, Order _ | Order _, Servers _ -> false
;;

let refresh_unsent policy job ~keeper_id previous failure =
  if not (System_one_client.withdrawn_before_dispatch failure) then None
  else (
    let fresh = current () in
    if not (Option.equal Runtime_schema.equal_system_one_route
              (configured_route policy job) (configured_route fresh job))
    then None
    else
      match for_keeper fresh job ~keeper_id with
      | Ok next when same_recipients previous next -> Some next
      | Ok _ | Error _ -> None)
;;

(* The names that exclude nobody: a keeper is excluded by its name, so a
   misspelt name silently excludes nothing. Boot asks this with the keepers
   it found and reports each. *)
let unknown_excluded_keepers ~known =
  List.filter (fun name -> not (List.mem name known)) (current ()).Runtime_schema.excluded_keepers
;;
