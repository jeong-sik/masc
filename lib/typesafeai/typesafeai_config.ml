(* The lane's settings are the [typesafeai] table of runtime.toml, published
   on load by [Runtime.set_loaded] into [Runtime_typesafeai_policy]; only the
   keys are read from the environment, because they are secrets, and each
   destination names the variable holding its own. *)

let policy () = Runtime_typesafeai_policy.current ()

type destinations = Typesafeai_client.destination * Typesafeai_client.destination list

type unavailable_reason =
  | Lane_disabled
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
  | No_armed_destination -> "no_armed_destination"
  | Board_attention_disabled -> "board_attention_disabled"
  | Context_review_disabled -> "context_review_disabled"
  | Skill_applicability_disabled -> "skill_applicability_disabled"
  | Workspace_memory_selection_disabled -> "workspace_memory_selection_disabled"
  | Keeper_excluded -> "keeper_excluded"
  | Access_unpublished -> "access_unpublished"
  | Host_account_not_shared -> "host_account_not_shared"
;;

let configured_destinations () = (policy ()).Runtime_schema.destinations

let has_key (destination : Runtime_schema.typesafeai_destination) =
  Env_config_core.raw_value_opt destination.api_key_env
  |> Env_config_core.trim_opt
  |> Option.is_some
;;

(* A destination is armed when the variable it names
   holds a non-blank key. The key is an account of the host, so it is read
   only with the proof that the access shares the accounts of the host (plan
   D4c). One that holds no key is left out of the walk; the table keeps
   naming it. *)
let arm (_ : Runtime_account_access.host_account) (destination : Runtime_schema.typesafeai_destination) =
  Env_config_core.raw_value_opt destination.api_key_env
  |> Env_config_core.trim_opt
  |> Option.map (fun api_key ->
    { Typesafeai_client.endpoint = destination.endpoint; model = destination.model; api_key })
;;

(* The destinations the walk leaves out while it still has one to ask: each
   names a variable that holds no key, so a misspelt variable name silently
   turns a reserve route off. With no destination armed the lane is simply
   off, and nothing is singled out. Only the presence of a key is read. *)
let unarmed_destinations () =
  let first, rest = configured_destinations () in
  let destinations = first :: rest in
  if List.exists has_key destinations
  then List.filter (fun destination -> not (has_key destination)) destinations
  else []
;;

(* The table turns the lane off; it cannot turn it on without a key, and a
   key in one named variable with the default table is enough to opt in. A
   process that does not share the accounts of its host sends nothing with
   their keys, whatever the table says. *)
let lane_destinations_with access =
  if not (policy ()).Runtime_schema.lane_enabled
  then Error Lane_disabled
  else (
    match access with
    | Error Runtime_account_access.Host_unpublished -> Error Access_unpublished
    | Error Runtime_account_access.Host_not_shared -> Error Host_account_not_shared
    | Ok host ->
      let first, rest = configured_destinations () in
      (match List.filter_map (arm host) (first :: rest) with
       | [] -> Error No_armed_destination
       | first :: rest -> Ok (first, rest)))
;;

let lane_destinations () = lane_destinations_with (Runtime_account_access.host_access ())

let is_enabled () = Result.is_ok (lane_destinations ())

(* One exclusion for all reviews: they reach the same destinations, so a
   keeper whose content must not leave is excluded whichever gate asks. *)
let is_excluded ~keeper_id = List.mem keeper_id (policy ()).Runtime_schema.excluded_keepers

let board_attention_confidence_floor () =
  (policy ()).Runtime_schema.board_attention_confidence_floor

(* One switch per gate on top of the lane's, then the exclusion. A key turns
   the lane on; each gate can still be turned off by name, so adding a gate
   does not switch on another one that nobody reviewed with it. The Board
   gate defaults to on. Every other gate defaults to off: each sends content
   to the vendor that a deployment which set its key for the Board gate did
   not choose. *)
(* The declared reasons come first: a gate the operator switched off, or a
   Keeper the operator excluded, is unavailable by declaration whatever the
   lane's state. Only a gate that is declared on reports the lane's own
   unavailability, so a reader can tell "not asked because told not to"
   from "meant to ask and could not". *)
let gate_destinations ~keeper_id ~switched_on ~off =
  if not switched_on
  then Error off
  else if is_excluded ~keeper_id
  then Error Keeper_excluded
  else (
    match Runtime_account_access.engine_keeper_admission keeper_id with
    | Runtime_account_access.Operator_mode
    | Runtime_account_access.Registered_operator_keeper ->
      lane_destinations_with
        (Runtime_account_access.host_access_for
           (Runtime_account_access.Operator_keeper_turn
              { keeper_name = keeper_id; runtime_id = "" }))
    | Runtime_account_access.Active_person_keeper _
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Unregistered_keeper
    | Runtime_account_access.Authz_uncertain -> Error Host_account_not_shared)
;;

let board_attention_destinations ~keeper_id =
  gate_destinations
    ~keeper_id
    ~switched_on:(policy ()).Runtime_schema.board_attention
    ~off:Board_attention_disabled
;;

let context_review_destinations ~keeper_id =
  gate_destinations
    ~keeper_id
    ~switched_on:(policy ()).Runtime_schema.context_review
    ~off:Context_review_disabled
;;

let skill_applicability_destinations ~keeper_id =
  gate_destinations
    ~keeper_id
    ~switched_on:(policy ()).Runtime_schema.skill_applicability
    ~off:Skill_applicability_disabled
;;

let is_board_attention_enabled () = is_enabled () && (policy ()).Runtime_schema.board_attention
let workspace_memory_selection_destinations ~keeper_id =
  gate_destinations ~keeper_id
    ~switched_on:(policy ()).Runtime_schema.workspace_memory_selection_enabled
    ~off:Workspace_memory_selection_disabled
;;

(* The names that exclude nobody: a keeper is excluded by its name, so a
   misspelt name silently excludes nothing. Boot asks this with the keepers
   it found and reports each. *)
let unknown_excluded_keepers ~known =
  List.filter (fun name -> not (List.mem name known)) (policy ()).Runtime_schema.excluded_keepers
;;

type readiness =
  | Off
  | Configured of { destinations : Typesafeai_client.destination_id list }

let readiness () =
  if not (policy ()).Runtime_schema.board_attention
  then Off
  else (
    match lane_destinations () with
    | Error (Lane_disabled | Access_unpublished | Host_account_not_shared | No_armed_destination) ->
      Off
    | Error
        ( Board_attention_disabled | Context_review_disabled
        | Skill_applicability_disabled | Workspace_memory_selection_disabled
        | Keeper_excluded ) ->
      (* [lane_destinations] answers only about the lane and its keys. *)
      Off
    | Ok (first, rest) ->
      Configured { destinations = List.map Typesafeai_client.identify (first :: rest) })
;;
