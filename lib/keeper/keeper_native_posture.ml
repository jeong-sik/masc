open Result.Syntax

let config_error = Keeper_official_client_context_projection.config_error

type client =
  { label : string
  ; default : Runtime_native_tools.posture
  ; none_supported : bool
  }

let supports_none execution =
  Runtime_execution.own_tools_closed (Runtime_execution.own_tools ~measured:None execution)
;;

let client label default execution = { label; default; none_supported = supports_none execution }

let codex config =
  client "Codex" Runtime_native_tools.codex_default (Runtime_execution.Codex_app_server config)
;;

let claude_code config =
  client "Claude Code" Runtime_native_tools.claude_code_default (Runtime_execution.Claude_code config)
;;

let acp (config : Runtime_execution.acp_client) =
  let label = "ACP(" ^ Runtime_acp_client.driver_to_string config.driver ^ ")" in
  client label Runtime_native_tools.Native_none (Runtime_execution.Acp config)
;;

let label client = client.label

let admit_native_posture ~posture ~approval_mode ~none_supported ~client_label =
  match (posture : Runtime_native_tools.posture), none_supported with
  | Native_none, false ->
    Error
      (Printf.sprintf
         "%s cannot disable its built-in tools; declare native = \"read\" or \
          \"full\""
         client_label)
  | Native_full, _ ->
    (match (approval_mode : Keeper_tool_approval_mode.mode) with
     | Yolo -> Ok ()
     | Auto ->
       Error
         (Printf.sprintf
            "native = \"full\" runs %s built-in effects outside the approval \
             gate; set the keeper's tool-approval mode to yolo first"
            client_label))
  | Native_none, true | Native_read, _ -> Ok ()
;;

(* A profile contradiction changes when the assignment or declaration
   changes, whereas approval is a per-turn choice (#30408). Publish the
   former once until an honoring resolution re-arms it. Never call the
   event bus under the lock. *)
let contradictions = Hashtbl.create 16
let gate = Mutex.create ()

let report_degradation ~keeper_name ~client_label ~declared ~effective ~reason =
  let publish =
    match (declared : Runtime_native_tools.posture) with
    | Native_none ->
      Mutex.protect gate (fun () ->
        let key = keeper_name, client_label in
        if Hashtbl.mem contradictions key then false
        else (Hashtbl.add contradictions key (); true))
    | Native_read | Native_full -> true
  in
  if publish then (
    if declared = Native_none then
      Log.Keeper.warn
        "%s: profile declares native = \"none\" but %s cannot disable its built-in tools. \
         Account admission still applies to its \"read\" floor"
        keeper_name client_label;
    Keeper_event_publisher.publish_native_posture_degraded
      ~keeper_name ~client_label
      ~declared:(Runtime_native_tools.to_string declared)
      ~effective:(Runtime_native_tools.to_string effective)
      ~reason)
;;

type declaration =
  | Required of Runtime_native_tools.posture
  | Profile of Runtime_native_tools.posture option

let effective ~keeper_name { label = client_label; default; none_supported } declaration =
  let declared =
    match declaration with
    | Required posture -> posture
    | Profile value -> Option.value value ~default
  in
  let approval_mode =
    Keeper_tool_approval_mode.resolve (Keeper_tool_approval_mode.shared ()) ~keeper_name
  in
  match admit_native_posture ~posture:declared ~approval_mode ~none_supported ~client_label with
  | Ok () -> Ok (declared, None)
  | Error reason ->
    (match declaration with
     | Required _ -> Error (config_error ~field:"required_native_posture" reason)
     | Profile _ ->
       let effective =
         Runtime_native_tools.degrade_on_admission ~posture:declared ~none_supported ()
       in
       Ok (effective, Some (declared, reason)))
;;

let authorize ~keeper_name posture =
  let admission = Runtime_account_access.engine_keeper_admission keeper_name in
  let decision =
    match admission with
    | Runtime_account_access.Registered_operator_keeper ->
      Runtime_account_access.authorize_native_for
        (Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = None })
        posture
    | Runtime_account_access.Active_person_keeper _
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Unregistered_keeper
    | Runtime_account_access.Authz_uncertain ->
      Runtime_account_access.authorize_native posture
  in
  Result.map_error (fun refusal -> admission, refusal) decision
;;

(* Only a known isolation policy can make a client's minimum surface the
   cause. An unidentified owner in multi-account mode is not a host tool. *)
type isolation = Operator | Person | Workspace

let isolation ~admission refusal =
  let open Runtime_account_access in
  match refusal with
  | Native_tools_reach_person_homes _ ->
    (match admission with
     | Registered_operator_keeper -> Some Operator
     | Unregistered_keeper -> Some Workspace
     | Active_person_keeper _ | Owner_disabled _ | Authz_uncertain -> None)
  | Native_tools_reach_other_homes _ ->
    (match admission with
     | Active_person_keeper _ -> Some Person
     | Registered_operator_keeper | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> None)
  | Native_unpublished | Person_homes_unread _ -> None
;;

let read_limit ~keeper_name =
  match authorize ~keeper_name Runtime_native_tools.Native_read with
  | Ok () -> None
  | Error (admission, refusal) ->
    Option.map (fun limit -> limit, refusal) (isolation ~admission refusal)
;;

let allows_none = function
  | None | Some Runtime_native_tools.Native_none -> true
  | Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) -> false
;;

let account_error ~limit ~none_supported ~declaration refusal =
  match limit with
  | None | Some Workspace ->
    config_error ~field:"keeper.tools.native" (Runtime_account_access.native_refusal_to_string refusal)
  | Some (Operator | Person) ->
    let reason =
      match declaration with
      | Profile declared when not none_supported && allows_none declared ->
        Keeper_account_refusal.Client_needs_native_tools
      | Profile _ | Required _ -> Keeper_account_refusal.Native_posture_not_permitted
    in
    Keeper_account_refusal.core_error reason
;;

let load_profile ~base_path ~keeper_name =
  Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name
  |> Result.map_error (fun error ->
    config_error ~field:"keeper.tools.native" (Keeper_types_profile.keeper_toml_load_error_to_string error))
;;

(* A client which cannot run here must not mask an account refusal. This
   check yields no reusable grant. A runnable client is still authorized
   under its call slot, against the account it will actually launch on. *)
let check_account request = function
  | Runtime_execution.Codex_app_server config ->
    Keeper_turn_account.authorize request config.account_home |> Result.map ignore
  | Claude_code config ->
    Keeper_turn_account.authorize request config.account_home |> Result.map ignore
  | Acp config ->
    Keeper_turn_account.authorize_host request (Runtime_account_access.Acp_client config.driver)
    |> Result.map ignore
  | Agent_core _ -> Ok ()
;;

let cannot_close runtime_id =
  Keeper_required_tools.to_core_error { runtime_id; reason = Native_tools_cannot_be_disabled }
;;

let floor_error ~runtime_id ~declared limit refusal =
  match limit with
  | Workspace when allows_none declared -> cannot_close runtime_id
  | Workspace | Operator | Person ->
    account_error ~limit:(Some limit) ~none_supported:false ~declaration:(Profile declared) refusal
;;

let check_candidate ~base_path ~keeper_name ~required ~request ~runtime_id execution =
  if supports_none execution then Ok ()
  else
    match required with
    | Some Runtime_native_tools.Native_none -> Error (cannot_close runtime_id)
    | Some (Native_read | Native_full) -> Ok ()
    | None ->
      match read_limit ~keeper_name with
      | None -> Ok ()
      | Some (limit, refusal) ->
        let* () = check_account request execution in
        let* profile = load_profile ~base_path ~keeper_name in
        (* Every declaration ends here. In particular a rejected explicit
           posture cannot be re-read as an implicit one by the adapter. *)
        Error (floor_error ~runtime_id ~declared:profile.native_tool_posture limit refusal)
;;

let can_try_another error =
  Keeper_required_tools.should_try_next error
  || Option.exists Keeper_account_refusal.candidate_local (Keeper_account_refusal.of_core_error error)
;;

(* The assignment of a person's Keeper is one concrete binding. A
   projection cannot construct a person's live channel or request. *)
let check_projected_account ~keeper_name ~runtime_id execution = function
  | Workspace -> check_account Runtime_account_access.Operator_call execution
  | Operator ->
    check_account
      (Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id })
      execution
  | Person -> Ok ()
;;

(* This judgment precedes the session claim. The launcher's own account
   check remains in force even when admission succeeded. *)
let decide ?projection ~keeper_name client declaration =
  let* (posture, change) = effective ~keeper_name client declaration in
  match authorize ~keeper_name posture with
  | Ok () -> Ok (posture, change)
  | Error (admission, refusal) ->
    let limit = isolation ~admission refusal in
    match projection, limit, declaration with
    | Some (runtime_id, execution), Some limit, Profile declared when not client.none_supported ->
      let* () = check_projected_account ~keeper_name ~runtime_id execution limit in
      Error (floor_error ~runtime_id ~declared limit refusal)
    | (None | Some _), (None | Some _), (Profile _ | Required _) ->
      Error (account_error ~limit ~none_supported:client.none_supported ~declaration refusal)
;;

type t =
  { posture : Runtime_native_tools.posture
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; mcp_servers : Runtime_external_mcp_server.t list
  }

let resolve ~base_path ~keeper_name ~posture_source client =
  match (posture_source : Runtime_native_tools.posture_source) with
  | Program_defined declared ->
    let* (posture, _) = decide ~keeper_name client (Required declared) in
    Ok { posture; sandbox_profile = None; mcp_servers = [] }
  | Declared_on_disk ->
    let* profile = load_profile ~base_path ~keeper_name in
    let* (posture, change) = decide ~keeper_name client (Profile profile.native_tool_posture) in
    (* A surface read, a program override or a refused request is not an
       admitted profile turn. None can publish or re-arm a degradation. *)
    (match change with
     | None -> Mutex.protect gate (fun () -> Hashtbl.remove contradictions (keeper_name, client.label))
     | Some (declared, reason) ->
       report_degradation ~keeper_name ~client_label:client.label ~declared ~effective:posture ~reason);
    Ok { posture; sandbox_profile = profile.sandbox_profile; mcp_servers = profile.mcp_servers }
;;

let surface ~keeper_name ~runtime_id ~declared execution =
  let project client =
    decide ~projection:(runtime_id, execution) ~keeper_name client (Profile declared)
    |> Result.map (fun (posture, _) -> Some posture)
  in
  match execution with
  | Runtime_execution.Agent_core _ -> Ok None
  | Codex_app_server config -> project (codex config)
  | Claude_code config -> project (claude_code config)
  | Acp config -> project (acp config)
;;

module For_testing = struct
  let admit_native_posture = admit_native_posture
end
