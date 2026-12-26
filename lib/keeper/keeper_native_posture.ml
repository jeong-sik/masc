open Result.Syntax

let config_error = Keeper_official_client_context_projection.config_error

type client =
  { label : string
  ; default : Runtime_native_tools.posture
  ; none_supported : bool  (** A profile's [none] is kept on ordinary turns. *)
  ; direct_mcp : bool
  }

(* A run whose program asks for [none] is kept without the client's own tools
   by every client: Claude Code leaves them out, an ACP client has them
   switched off or asks MASC first, and Codex starts a thread that holds
   MASC's tools only ({!Runtime_codex_config.config.native}). Codex starts
   such a thread fresh and never resumes it. An ordinary turn resumes one, so
   a Keeper that declares [none] runs at [read] on Codex. *)
let keeps_declared_none = function
  | Runtime_execution.Codex_app_server _ -> false
  | Agent_core _ | Claude_code _ | Acp _ -> true
;;

(* Only this adapter hands profile servers directly to the client. Tools
   served by the host still pass through its normal per-call hooks. *)
let supports_direct_mcp = function
  | Runtime_execution.Claude_code _ -> true
  | Agent_core _ | Acp _ | Codex_app_server _ -> false
;;

let client label default execution =
  { label; default; none_supported = keeps_declared_none execution
  ; direct_mcp = supports_direct_mcp execution }
;;

let codex config =
  client "Codex" Runtime_native_tools.codex_default (Runtime_execution.Codex_app_server config)
;;

let claude_code config =
  client "Claude Code" Runtime_native_tools.claude_code_default (Runtime_execution.Claude_code config)
;;

let acp (config : Runtime_execution.acp_client) =
  let label = "ACP(" ^ Runtime_acp_driver.driver_to_string config.driver ^ ")" in
  client label Runtime_native_tools.Native_none (Runtime_execution.Acp config)
;;

let label client = client.label

let admit_native_posture ~posture ~approval_mode ~none_supported ~client_label =
  match (posture : Runtime_native_tools.posture), none_supported with
  | Native_none, false ->
    Error
      (Printf.sprintf
         "%s keeps its built-in tools in a conversation it resumes; declare \
          native = \"read\" or \"full\""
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
        "%s: profile declares native = \"none\" but %s keeps its built-in tools in a \
         conversation it resumes. Account admission still applies to its \"read\" floor"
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

let effective ~keeper_name client declaration =
  let client_label = client.label in
  let declared, none_supported =
    match declaration with
    | Required posture -> posture, true
    | Profile value -> Option.value value ~default:client.default, client.none_supported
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
  match Runtime_account_access.authorize_native_for_keeper ~keeper_name Runtime_native_tools.Native_read with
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
    (* A read probe establishes the workspace restriction for both read
       and full. Report the operator's request even when the probe or
       approval mode checked only the lower client floor. *)
    let open Runtime_account_access in
    let refusal =
      match declaration, refusal with
      | Profile (Some ((Native_read | Native_full) as requested)), Native_tools_reach_person_homes _ ->
        Native_tools_reach_person_homes requested
      | (Profile (None | Some Native_none) | Required _), Native_tools_reach_person_homes _
      | (Profile _ | Required _), (Native_unpublished | Native_tools_reach_other_homes _ | Person_homes_unread _) ->
        refusal
    in
    config_error ~field:"keeper.tools.native" (native_refusal_to_string refusal)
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
  | Agent_core sealed -> Keeper_turn_account.authorize_api request sealed |> Result.map ignore
;;

let cannot_close runtime_id =
  Keeper_required_tools.to_core_error { runtime_id; reason = Native_tools_cannot_be_disabled }
;;

let floor_error ~allow_fallback ~runtime_id ~declared limit refusal =
  match limit with
  | Workspace when allow_fallback && allows_none declared -> cannot_close runtime_id
  | Workspace | Operator | Person ->
    account_error ~limit:(Some limit) ~none_supported:false ~declaration:(Profile declared) refusal
;;

let check_candidate ?(allow_fallback = true) ~base_path ~keeper_name ~required ~request ~runtime_id execution =
  match required with
  | Some (Runtime_native_tools.Native_none | Native_read | Native_full) -> Ok ()
  | None ->
    if keeps_declared_none execution then Ok ()
    else
      match read_limit ~keeper_name with
      | None -> Ok ()
      | Some (limit, refusal) ->
        let* () = check_account request execution in
        let* profile = load_profile ~base_path ~keeper_name in
        (* Every declaration ends here. In particular a rejected explicit
           posture cannot be re-read as an implicit one by the adapter. *)
        Error (floor_error ~allow_fallback ~runtime_id ~declared:profile.native_tool_posture limit refusal)
;;

let can_try_another error =
  Keeper_required_tools.should_try_next error
  || Option.exists Keeper_account_refusal.candidate_local (Keeper_account_refusal.of_core_error error)
  || Keeper_turn_driver_try_runtime.candidate_access_should_try_next error
;;

(* Check every projected binding, including an otherwise admissible client
   and a spare. This produces no account handle or turn grant. A person has
   one assigned runtime. Its live channel can only be authorized on a turn. *)
let check_projected_account ~keeper_name ~runtime_id execution =
  let open Runtime_account_access in
  let refused reason = Error (Keeper_account_refusal.core_error reason) in
  match engine_keeper_admission keeper_name with
  | Registered_operator_keeper ->
    check_account (Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id }) execution
  | Active_person_keeper { runtime_assigned; _ } ->
    (match runtime_assigned with
     | Some assigned when String.equal (Authz_types.Runtime_id.to_string assigned) runtime_id -> Ok ()
     | Some _ | None -> refused Runtime_reassigned)
  | Owner_disabled _ -> refused Owner_inactive
  | Authz_uncertain -> refused Authorization_zone_uncertain
  | Unregistered_keeper ->
    (match current () with
     | Some (Host_tool _) -> check_account Operator_call execution
     | Some (Operator_keeper_process _ | Multi_account _) -> refused Unknown_keeper
     | None -> refused Access_not_published)
;;

(* This judgment precedes the session claim. The launcher's own account
   check remains in force even when admission succeeded. *)
let decide ?(allow_fallback = true) ?projection ~keeper_name client declaration =
  let* (posture, change) = effective ~keeper_name client declaration in
  match Runtime_account_access.authorize_native_for_keeper ~keeper_name posture with
  | Ok () -> Ok (posture, change)
  | Error (admission, refusal) ->
    let limit = isolation ~admission refusal in
    match projection, limit, declaration with
    | Some runtime_id, Some limit, Profile declared when not client.none_supported ->
      Error (floor_error ~allow_fallback ~runtime_id ~declared limit refusal)
    | (None | Some _), (None | Some _), (Profile _ | Required _) ->
      Error (account_error ~limit ~none_supported:client.none_supported ~declaration refusal)
;;

type t =
  { posture : Runtime_native_tools.posture
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; mcp_servers : Runtime_external_mcp_server.t list
  }

(* A call that the client makes by itself passes neither a rule that asks a
   person nor a judge of a tool cable. One reading of the patches covers both
   such paths for this candidate. The settings projection still observes the
   declared profile. *)
let launch ~base_path ~keeper_name ~servers client declaration =
  let* posture, change = decide ~keeper_name client declaration in
  let full = posture = Runtime_native_tools.Native_full in
  let direct_mcp = client.direct_mcp && not (List.is_empty servers) in
  let review =
    (full || direct_mcp)
    && (let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
        (match Patchbay_toml.outside_text_rules_for ~config_root ~keeper_name with
         | Outside_text_laws.Rules_read [] -> false
         | Rules_read (_ :: _) | Rules_unread -> true)
        || Patchbay_tool_path.may_judge ~config_root ~keeper_name)
  in
  let* posture, change =
    if not (review && full) then Ok (posture, change)
    else
      let reason = "Patchbay cannot review the calls of full built-in tools" in
      match declaration with
      | Required _ -> Error (config_error ~field:"required_native_posture" reason)
      | Profile _ ->
        let safe =
          Runtime_native_tools.degrade_on_admission ~posture ~none_supported:client.none_supported ()
        in
        let* effective, _ = decide ~keeper_name client (Required safe) in
        Ok (effective, Some (posture, reason))
  in
  let servers =
    if review && direct_mcp then (
      Log.Keeper.warn ~keeper_name
        "%s direct MCP servers disabled for this turn. Patchbay cannot review calls made outside the host."
        client.label;
      [])
    else servers
  in
  Ok (posture, change, servers)
;;

let resolve ~base_path ~keeper_name ~posture_source client =
  match (posture_source : Runtime_native_tools.posture_source) with
  | Program_defined declared ->
    let* (posture, _, _) = launch ~base_path ~keeper_name ~servers:[] client (Required declared) in
    Ok { posture; sandbox_profile = None; mcp_servers = [] }
  | Declared_on_disk ->
    let* profile = load_profile ~base_path ~keeper_name in
    let* (posture, change, mcp_servers) =
      launch ~base_path ~keeper_name ~servers:profile.mcp_servers client
        (Profile profile.native_tool_posture)
    in
    (* A surface read, a program override or a refused request is not an
       admitted profile turn. None can publish or re-arm a degradation. *)
    (match change with
     | None -> Mutex.protect gate (fun () -> Hashtbl.remove contradictions (keeper_name, client.label))
     | Some (declared, reason) ->
       report_degradation ~keeper_name ~client_label:client.label ~declared ~effective:posture ~reason);
    Ok { posture; sandbox_profile = profile.sandbox_profile; mcp_servers }
;;

let surface ?(allow_fallback = true) ~keeper_name ~runtime_id ~declared execution =
  let* () = check_projected_account ~keeper_name ~runtime_id execution in
  let project client =
    decide ~allow_fallback ~projection:runtime_id ~keeper_name client (Profile declared)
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
