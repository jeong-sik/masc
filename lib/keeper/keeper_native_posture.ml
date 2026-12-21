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
  | Ok () ->
    Mutex.protect gate (fun () -> Hashtbl.remove contradictions (keeper_name, client_label));
    Ok declared
  | Error reason ->
    (match declaration with
     | Required _ -> Error (config_error ~field:"required_native_posture" reason)
     | Profile _ ->
       let effective =
         Runtime_native_tools.degrade_on_admission ~posture:declared ~none_supported ()
       in
       report_degradation ~keeper_name ~client_label ~declared ~effective ~reason;
       Ok effective)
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
let isolation ~admission refusal =
  let open Runtime_account_access in
  match admission, refusal with
  | Registered_operator_keeper, Native_tools_reach_person_homes _
  | Active_person_keeper _, Native_tools_reach_other_homes _ -> `Keeper
  | Unregistered_keeper, Native_tools_reach_person_homes _ -> `Workspace
  | _, (Native_tools_reach_person_homes _ | Native_tools_reach_other_homes _
       | Native_unpublished | Person_homes_unread _) -> `Unconfirmed
;;

let read_limit ~keeper_name =
  match authorize ~keeper_name Runtime_native_tools.Native_read with
  | Ok () -> None
  | Error (admission, refusal) ->
    match isolation ~admission refusal with
    | `Keeper -> Some `Keeper
    | `Workspace -> Some `Workspace
    | `Unconfirmed -> None
;;

let workspace_requires_native_none ~keeper_name = Option.is_some (read_limit ~keeper_name)

let allows_none = function
  | None | Some Runtime_native_tools.Native_none -> true
  | Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) -> false
;;

let profile_allows_native_none_fallback ~base_path ~keeper_name =
  match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name with
  | Error _ -> false
  | Ok profile -> allows_none profile.native_tool_posture
;;

let check_candidate ~base_path ~keeper_name ~required ~runtime_id execution =
  let cannot_close () =
    Error (Keeper_required_tools.to_core_error
      { runtime_id; reason = Native_tools_cannot_be_disabled })
  in
  if supports_none execution then Ok ()
  else
    match required with
    | Some Runtime_native_tools.Native_none -> cannot_close ()
    | Some (Native_read | Native_full) -> Ok ()
    | None ->
      match read_limit ~keeper_name with
      | Some limit when profile_allows_native_none_fallback ~base_path ~keeper_name ->
        (match limit with
         | `Workspace -> cannot_close ()
         | `Keeper -> Error (Keeper_account_refusal.core_error Client_needs_native_tools))
      | Some _ | None -> Ok ()
;;

let account_error ~admission ~client ~declaration refusal =
  match isolation ~admission refusal with
  | `Unconfirmed | `Workspace ->
    config_error ~field:"keeper.tools.native" (Runtime_account_access.native_refusal_to_string refusal)
  | `Keeper ->
    let reason =
      match declaration with
      | Profile declared when not client.none_supported && allows_none declared ->
        Keeper_account_refusal.Client_needs_native_tools
      | Profile _ | Required _ -> Keeper_account_refusal.Native_posture_not_permitted
    in
    Keeper_account_refusal.core_error reason
;;

(* This judgment precedes the session claim. The launcher's own account
   check remains in force even when admission succeeded. *)
let decide ~keeper_name client declaration =
  let* posture = effective ~keeper_name client declaration in
  match authorize ~keeper_name posture with
  | Ok () -> Ok posture
  | Error (admission, refusal) -> Error (account_error ~admission ~client ~declaration refusal)
;;

type t =
  { posture : Runtime_native_tools.posture
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; mcp_servers : Runtime_external_mcp_server.t list
  }

let resolve ~base_path ~keeper_name ~posture_source client =
  match (posture_source : Runtime_native_tools.posture_source) with
  | Program_defined declared ->
    let* posture = decide ~keeper_name client (Required declared) in
    Ok { posture; sandbox_profile = None; mcp_servers = [] }
  | Declared_on_disk ->
    (match
       Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
         ~base_path keeper_name
     with
     | Error error ->
       Error (config_error ~field:"keeper.tools.native"
                (Keeper_types_profile.keeper_toml_load_error_to_string error))
     | Ok profile ->
       let* posture = decide ~keeper_name client (Profile profile.native_tool_posture) in
       Ok { posture; sandbox_profile = profile.sandbox_profile; mcp_servers = profile.mcp_servers })
;;

let surface ~keeper_name ~declared execution =
  let project client =
    decide ~keeper_name client (Profile declared) |> Result.map Option.some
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
