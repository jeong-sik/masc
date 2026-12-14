(* Server_routes_http_runtime_fleet_scan — keeper fleet scan,
   paused-keeper diagnostics, phase counts, and fleet safety health.

   Extracted from server_routes_http_runtime.ml during godfile decomposition.
   Depends on: Keeper_types, Keeper_types_profile, Keeper_meta_store, etc. *)

open Server_routes_http_common

module String_set = Set.Make (String)
module String_map = Map.Make (String)

type paused_keeper_scan = {
  names : string list;
  autoboot_enabled_names : string list;
  details : Yojson.Safe.t list;
  read_errors : (string * string) list;
}

let empty_paused_keeper_scan =
  { names = []; autoboot_enabled_names = []; details = []; read_errors = [] }

let sorted_unique_strings values = List.sort_uniq String.compare values

let configured_keeper_names ?profile_snapshot config =
  match profile_snapshot with
  | Some snapshot -> Keeper_types_profile.snapshot_configured_keeper_names snapshot
  | None -> Keeper_meta_store.configured_keeper_names config

let profile_defaults ?profile_snapshot config name =
  match profile_snapshot with
  | Some snapshot -> Keeper_types_profile.snapshot_profile_defaults snapshot name
  | None -> Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path:config.Workspace.base_path name

let effective_activation_mode ?profile_snapshot config name meta =
  match profile_defaults ?profile_snapshot config name with
  | Error _ -> meta.Keeper_meta_contract.activation_mode
  (* DET-OK: falls back to the keeper's own stored meta, not a random or clock-derived value. *)
  | Ok defaults -> Option.value defaults.activation_mode ~default:meta.Keeper_meta_contract.activation_mode

(* Whether the keeper's activation mode alone admits it. Not the answer to
   "should this keeper be running" -- that one reads [paused] as well and
   lives in [Keeper_runtime.autoboot_exclusion_reason]. The two readers left
   here ask about mode on purpose: the paused-keeper detail says which of
   the paused would boot if resumed, and the autoboot target count pairs it
   with its own [not meta.paused]. *)
let effective_autoboot_enabled ?profile_snapshot config name meta =
  match profile_defaults ?profile_snapshot config name with
  | Error _ -> false
  (* DET-OK: falls back to the keeper's own stored meta, not a random or clock-derived value. *)
  | Ok defaults -> Keeper_activation_mode.restore_owner
      (Option.value defaults.activation_mode ~default:meta.Keeper_meta_contract.activation_mode)

let declarative_autoboot_enabled ?profile_snapshot config name =
  match profile_defaults ?profile_snapshot config name with
  | Error _ -> false
  (* DET-OK: falls back to the fixed Autonomous default, not random or clock-derived. *)
  | Ok defaults -> Keeper_activation_mode.restore_owner
      (Option.value defaults.activation_mode ~default:Keeper_activation_mode.Autonomous)

type keeper_meta_read = {
  meta_name : string;
  meta_read : (Keeper_meta_contract.keeper_meta option, string) result;
}

type keeper_meta_reading = {
  scope : Workspace.config;
  profiles : Keeper_types_profile.keeper_profile_snapshot option;
  declared_names : string list;
  persisted_names : (string list, string) result;
  catalog_metas : keeper_meta_read list;
  declared_metas : keeper_meta_read list;
  owner_metas : keeper_meta_read list;
}

(* One projection asks about three populations: every declared or persisted
   Keeper (paused and autoboot counts), every registered or queue-holding
   Keeper (execution owners), and every declared Keeper (active-task
   bindings). The populations overlap, so each metadata file is read once
   here and the read is shared by every population that names it. *)
let read_keeper_metas ?profile_snapshot config =
  let base_path = config.Workspace.base_path in
  let declared_names =
    sorted_unique_strings (configured_keeper_names ?profile_snapshot config)
  in
  let persisted_names = Keeper_meta_store.keeper_names_result config in
  let catalog_names =
    sorted_unique_strings
      (declared_names
       @ (match persisted_names with
          | Ok names -> names
          | Error detail ->
            Log.Keeper.warn "keeper fleet reading: keeper names unread: %s" detail;
            []))
  in
  let owner_names =
    sorted_unique_strings
      ((Keeper_registry.all ~base_path ()
        |> List.map (fun (entry : Keeper_registry.registry_entry) -> entry.name))
       @ (Keeper_event_queue_persistence.discover_keeper_names_with_durable_state
            ~base_path)
           .keeper_names)
  in
  let all_read_names =
    sorted_unique_strings (catalog_names @ declared_names @ owner_names)
  in
  (* A worker may observe hundreds of names. Hand off the blocking
     reads together, with cancellation between files. Name discovery
     and profile interpretation remain on the calling fiber. *)
  let read_all ~check =
    List.fold_left
      (fun acc meta_name ->
         check ();
         let meta_read = Keeper_meta_store.read_meta config meta_name in
         check ();
         String_map.add meta_name { meta_name; meta_read } acc)
      String_map.empty
      all_read_names
  in
  let reads =
    if Executor_pool_ref.in_worker_context () && not (List.is_empty all_read_names)
    then Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ read_all
    else read_all ~check:Fun.id
  in
  (* Each of the three lists is a subset of [all_read_names]. *)
  let read meta_name = String_map.find meta_name reads in
  let catalog_metas = List.map read catalog_names in
  let declared_metas = List.map read declared_names in
  let owner_metas = List.map read owner_names in
  { scope = config;
    profiles = profile_snapshot;
    declared_names;
    persisted_names;
    catalog_metas;
    declared_metas;
    owner_metas }

(* Match Dashboard_http_keeper.running_keeper_count. The registry may
   also have owners that have no readable persisted metadata. Those
   count as fibers in the light view, but not as persisted runtimes. *)
let running_persisted_count reading =
  match reading.persisted_names with
  | Error detail ->
    Log.Keeper.warn "running_keeper_count: keeper names unread: %s" detail;
    0
  | Ok names ->
    let persisted = String_set.of_list names in
    List.fold_left
      (fun count { meta_name; meta_read } ->
         match meta_read with
         | Ok (Some meta)
           when String_set.mem meta_name persisted
                && Keeper_status_bridge.runtime_keepalive_running reading.scope meta ->
           count + 1
         | Ok (Some _ | None) | Error _ -> count)
      0
      reading.catalog_metas
;;

let with_matching_profiles reading profile_snapshot =
  let declared =
    Keeper_types_profile.snapshot_configured_keeper_names profile_snapshot
    |> sorted_unique_strings
  in
  if List.equal String.equal reading.declared_names declared
  then Some { reading with profiles = Some profile_snapshot }
  else None
;;

(* The effective view of one shared read: the same overlay
   [Keeper_meta_store.read_effective_meta] applies after its own read, over
   the projection's profile table when it holds one. *)
let effective_meta_of_read reading read =
  match read.meta_read with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some meta) ->
    match reading.profiles with
    | None ->
      Keeper_meta_contract.effective_meta_result
        ~base_path:reading.scope.Workspace.base_path meta
      |> Result.map Option.some
    | Some _ ->
      match profile_defaults ?profile_snapshot:reading.profiles reading.scope meta.name with
      | Error error -> Error (Printf.sprintf "invalid keeper profile for keeper %s: %s"
          meta.name (Keeper_types_profile.keeper_toml_load_error_to_string error))
      | Ok defaults ->
        Keeper_meta_contract.effective_meta_of_profile_defaults defaults meta
        |> Result.map Option.some

let pause_elapsed_sec now (meta : Keeper_meta_contract.keeper_meta) =
  match Workspace_resilience.Time.parse_iso8601_opt meta.updated_at with
  | Some updated_ts when updated_ts > 0.0 -> Some (max 0.0 (now -. updated_ts))
  | Some _ | None -> None

type pause_kind = Keeper_activation_readiness.pause_kind =
  | Active
  | Operator_paused
  | Unclassified_paused

let pause_kind = Keeper_activation_readiness.pause_kind
let pause_kind_to_wire = Keeper_activation_readiness.pause_kind_to_wire

let paused_keeper_detail_json ~now ~name ~activation_mode
    (meta : Keeper_meta_contract.keeper_meta) =
  let elapsed = pause_elapsed_sec now meta in
  `Assoc [
    ("name", `String name);
    ("activation_mode", Keeper_activation_mode.to_yojson activation_mode);
    ("pause_kind", `String (pause_kind_to_wire (pause_kind meta)));
    ("paused_elapsed_sec", Json_util.float_opt_to_json elapsed);
    ("missing_pause_root_cause", `Bool (Option.is_none meta.latched_reason));
  ]

let registry_paused_keeper_names () =
  Keeper_registry.all ()
  |> List.filter_map (fun (e : Keeper_registry.registry_entry) ->
       if e.meta.paused then Some e.name else None)
  |> sorted_unique_strings

let running_keeper_names ?base_path () =
  Keeper_registry.all ?base_path ()
  |> List.filter_map (fun (e : Keeper_registry.registry_entry) ->
       match e.phase with
       | Keeper_state_machine.Running ->
         if e.meta.paused then None else Some e.name
       | Keeper_state_machine.Offline
       | Keeper_state_machine.Draining
       | Keeper_state_machine.Paused
       | Keeper_state_machine.Stopped
       | Keeper_state_machine.Crashed
       | Keeper_state_machine.Restarting -> None)
  |> sorted_unique_strings

let paused_keepers_health_json_of_scan ~registry_paused_names durable_scan =
  let names = sorted_unique_strings (registry_paused_names @ durable_scan.names) in
  `Assoc [
    ("count", `Int (List.length names));
    ("names", `List (List.map (fun name -> `String name) names));
    ("registry_paused_count", `Int (List.length registry_paused_names));
    ("registry_paused_names", `List (List.map (fun name -> `String name) registry_paused_names));
    ("registry_paused_semantics", `String "registered keepers whose persisted meta has paused=true; this is not FSM phase=Running");
    ("durable_count", `Int (List.length durable_scan.names));
    ("durable_names", `List (List.map (fun name -> `String name) durable_scan.names));
    ( "autoboot_enabled_count",
      `Int (List.length durable_scan.autoboot_enabled_names) );
    ( "autoboot_enabled_names",
      `List (List.map (fun name -> `String name) durable_scan.autoboot_enabled_names) );
    ("details", `List durable_scan.details);
    ("read_error_count", `Int (List.length durable_scan.read_errors));
    ( "read_errors",
      `List
        (List.map
           (fun (keeper, error) ->
             `Assoc [ ("keeper", `String keeper); ("error", `String error) ])
           durable_scan.read_errors) );
  ]

type autoboot_keeper_scan = {
  autoboot_names : string list;
  read_errors : (string * string) list;
}

let empty_autoboot_keeper_scan = { autoboot_names = []; read_errors = [] }

type keeper_fleet_meta_scan = {
  paused_scan : paused_keeper_scan;
  autoboot_scan : autoboot_keeper_scan;
  bootable_names : string list;
}

type keeper_identity_drift_scan = {
  configured_names : string list;
  persisted_meta_names : string list;
  materializable_configured_names : string list;
  configured_without_meta_names : string list;
  meta_without_config_names : string list;
}

let sort_paused_keeper_details details =
  List.sort
    (fun left right ->
      let name = function
        | `Assoc fields -> (
          match List.assoc_opt "name" fields with
          | Some (`String value) -> value
          | _ -> "" )
        | _ -> ""
      in
      String.compare (name left) (name right))
    details

let keeper_fleet_meta_scan ?(include_paused_details = true) reading =
  (* The paused, autoboot, and bootable answers come from one pass over the
     projection's shared metadata reads. *)
  (* NDT-OK: request-boundary wall clock only for dashboard pause-age display. *)
  let now = Unix.gettimeofday () in
  let profile_snapshot = reading.profiles in
  let config = reading.scope in
  let declared_set = String_set.of_list reading.declared_names in
  let is_configured name = String_set.mem name declared_set in
  let should_count_autoboot_target name = is_configured name in
  let scan =
    reading.catalog_metas
    |> List.fold_left
         (fun acc { meta_name = name; meta_read } ->
           let add_autoboot acc name =
             {
               acc with
               autoboot_scan =
                 {
                   acc.autoboot_scan with
                   autoboot_names = name :: acc.autoboot_scan.autoboot_names;
                 };
             }
           in
           let add_bootable acc name =
             if is_configured name then { acc with bootable_names = name :: acc.bootable_names }
             else acc
           in
           match meta_read with
           | Ok (Some meta) ->
             let autoboot_enabled = effective_autoboot_enabled ?profile_snapshot config name meta in
             let acc =
               if
                 (not meta.paused)
                 && autoboot_enabled
                 && should_count_autoboot_target meta.name
               then add_autoboot acc meta.name
               else acc
             in
             let acc =
               if (not meta.paused) && autoboot_enabled
               then add_bootable acc meta.name
               else acc
             in
             if meta.paused
             then
               {
                 acc with
                 paused_scan =
                   {
                     acc.paused_scan with
                     names = meta.name :: acc.paused_scan.names;
                     autoboot_enabled_names =
                       (if autoboot_enabled
                        then meta.name :: acc.paused_scan.autoboot_enabled_names
                        else acc.paused_scan.autoboot_enabled_names);
                     details =
                       (if include_paused_details
                        then
                          paused_keeper_detail_json
                            ~now
                            ~name:meta.name
                            ~activation_mode:(effective_activation_mode ?profile_snapshot config name meta)
                            meta
                          :: acc.paused_scan.details
                        else acc.paused_scan.details);
                   };
               }
             else acc
           | Ok None ->
             if
               should_count_autoboot_target name
               && declarative_autoboot_enabled ?profile_snapshot config name
             then add_autoboot acc name |> fun acc -> add_bootable acc name
             else acc
           | Error err ->
             (* Preserve the existing conservative behavior: unreadable meta is
                still counted as autoboot/bootable for configured keepers so
                the operator sees a degraded fleet instead of a silently
                shrinking target. *)
             let acc =
               if should_count_autoboot_target name
               then add_autoboot acc name |> fun acc -> add_bootable acc name
               else acc
             in
             let autoboot_read_errors =
               if should_count_autoboot_target name
               then (name, err) :: acc.autoboot_scan.read_errors
               else acc.autoboot_scan.read_errors
             in
             {
               acc with
               paused_scan =
                 {
                   acc.paused_scan with
                   read_errors = (name, err) :: acc.paused_scan.read_errors;
                 };
               autoboot_scan =
                 {
                   acc.autoboot_scan with
                   read_errors = autoboot_read_errors;
                 };
             })
         {
           paused_scan = empty_paused_keeper_scan;
           autoboot_scan = empty_autoboot_keeper_scan;
           bootable_names = [];
         }
  in
  {
    paused_scan =
      {
        names = sorted_unique_strings scan.paused_scan.names;
        autoboot_enabled_names =
          sorted_unique_strings scan.paused_scan.autoboot_enabled_names;
        details = sort_paused_keeper_details scan.paused_scan.details;
        read_errors =
          List.sort
            (fun (a, _) (b, _) -> String.compare a b)
            scan.paused_scan.read_errors;
      };
    autoboot_scan =
      {
        autoboot_names = sorted_unique_strings scan.autoboot_scan.autoboot_names;
        read_errors =
          List.sort
            (fun (a, _) (b, _) -> String.compare a b)
            scan.autoboot_scan.read_errors;
      };
    bootable_names = sorted_unique_strings scan.bootable_names;
  }

(* [Keeper_runtime.bootable_keeper_names] over the shared reads: the boot
   path's exclusion rule, then a profile that loads. It differs from the meta
   scan's [bootable_names] in one case: a Keeper whose meta file is
   unreadable is bootable here only when its profile loads. *)
let boot_path_bootable_names reading =
  reading.declared_metas
  |> List.filter_map (fun { meta_name; meta_read } ->
    let profile =
      profile_defaults ?profile_snapshot:reading.profiles reading.scope meta_name
    in
    let excluded =
      match meta_read with
      | Ok meta ->
        Option.is_some (Keeper_runtime.autoboot_exclusion_reason_of_reads ~meta ~profile)
      | Error _ -> false
    in
    if (not excluded) && Result.is_ok profile then Some meta_name else None)

type keeper_phase_counts =
  { running : int
  ; failing : int
  ; recovering : int
  }

let empty_keeper_phase_counts =
  { running = 0; failing = 0; recovering = 0 }

type keeper_phase_snapshot =
  { counts : keeper_phase_counts
  ; running_names : string list
  ; recovering_names : string list
  ; configuration_blocked_names : string list
  ; official_client_recovery_required_names : string list
  }

(* The fleet counts a Keeper the way its health reads: a Running keeper is
   failing exactly while the registry holds a turn or heartbeat failure
   observation, whichever lane's turn wrote it. *)
type keeper_fleet_health =
  | Fleet_health_running
  | Fleet_health_failing
  | Fleet_health_not_running

let keeper_fleet_health (entry : Keeper_registry.registry_entry) =
  match Keeper_registry.Lifecycle_reading.of_entry entry with
  | { Keeper_registry.Lifecycle_reading.phase = Keeper_state_machine.Running
    ; failure = Keeper_registry.Failure_observed _
    } -> Fleet_health_failing
  | { Keeper_registry.Lifecycle_reading.phase = Keeper_state_machine.Running
    ; failure = Keeper_registry.No_failure_observed
    } -> Fleet_health_running
  | { Keeper_registry.Lifecycle_reading.phase =
        ( Keeper_state_machine.Offline
        | Keeper_state_machine.Draining
        | Keeper_state_machine.Paused
        | Keeper_state_machine.Stopped
        | Keeper_state_machine.Crashed
        | Keeper_state_machine.Restarting )
    ; failure = (Keeper_registry.Failure_observed _ | Keeper_registry.No_failure_observed)
    } -> Fleet_health_not_running
;;

let keeper_phase_snapshot ?base_path () =
  Keeper_registry.all ?base_path ()
  |> List.fold_left
       (fun acc (entry : Keeper_registry.registry_entry) ->
          let counts = acc.counts in
          let capacity_eligible = not entry.meta.paused in
          let health = keeper_fleet_health entry in
          let is_configuration_blocked =
            match health, entry.last_failure_reason with
            | Fleet_health_failing, Some (Keeper_registry.Turn_configuration_error _)
              when capacity_eligible ->
              true
            | ( Fleet_health_failing
              , Some
                  ( Keeper_registry.Turn_configuration_error _
                  | Keeper_registry.Operator_interrupt
                  | Keeper_registry.Turn_consecutive_failures _
                  | Keeper_registry.Provider_runtime_error _
                  | Keeper_registry.Official_client_recovery_required _
                  | Keeper_registry.Fiber_unresolved _
                  | Keeper_registry.Exception _ ) )
            | Fleet_health_failing, None
            | (Fleet_health_running | Fleet_health_not_running), _ -> false
          in
          let requires_session_recovery =
            match health, entry.last_failure_reason with
            | Fleet_health_failing, Some (Keeper_registry.Official_client_recovery_required _)
              when capacity_eligible -> true
            | ( Fleet_health_failing
              , Some
                  ( Keeper_registry.Official_client_recovery_required _
                  | Keeper_registry.Operator_interrupt
                  | Keeper_registry.Turn_consecutive_failures _
                  | Keeper_registry.Provider_runtime_error _
                  | Keeper_registry.Turn_configuration_error _
                  | Keeper_registry.Fiber_unresolved _
                  | Keeper_registry.Exception _ ) )
            | Fleet_health_failing, None
            | (Fleet_health_running | Fleet_health_not_running), _ -> false
          in
          (* Phase inventory is not execution truth. Executability is projected
             separately through the shared closed owner-execution ADT. A
             configuration or session recovery cause is failing but not
             recovering: another turn with the same configuration/session
             cannot resolve that cause. A failing entry with no reason falls
             through to recovering, so producers must not drop an actionable
             cause when its backing store is unreadable. *)
          let is_recovering =
            match health with
            | Fleet_health_failing ->
              capacity_eligible && (not is_configuration_blocked)
              && not requires_session_recovery
            | Fleet_health_running | Fleet_health_not_running -> false
          in
          let recovering =
            if is_recovering then counts.recovering + 1 else counts.recovering
          in
          let recovering_names =
            if is_recovering then entry.name :: acc.recovering_names
            else acc.recovering_names
          in
          let configuration_blocked_names =
            if is_configuration_blocked
            then entry.name :: acc.configuration_blocked_names
            else acc.configuration_blocked_names
          in
          let official_client_recovery_required_names =
            if requires_session_recovery
            then entry.name :: acc.official_client_recovery_required_names
            else acc.official_client_recovery_required_names
          in
          match health with
          | Fleet_health_running when capacity_eligible ->
            {
              counts = { counts with running = counts.running + 1 };
              running_names = entry.name :: acc.running_names;
              recovering_names;
              configuration_blocked_names;
              official_client_recovery_required_names;
            }
          | Fleet_health_running ->
            acc
          | Fleet_health_failing when capacity_eligible ->
            {
              acc with
              counts =
                { counts with failing = counts.failing + 1; recovering };
              recovering_names;
              configuration_blocked_names;
              official_client_recovery_required_names;
            }
          | Fleet_health_failing ->
            acc
          | Fleet_health_not_running ->
            acc)
       {
         counts = empty_keeper_phase_counts;
         running_names = [];
         recovering_names = [];
         configuration_blocked_names = [];
         official_client_recovery_required_names = [];
       }
  |> fun snapshot ->
  {
    snapshot with
    running_names = sorted_unique_strings snapshot.running_names;
    recovering_names = sorted_unique_strings snapshot.recovering_names;
    configuration_blocked_names =
      sorted_unique_strings snapshot.configuration_blocked_names;
    official_client_recovery_required_names =
      sorted_unique_strings snapshot.official_client_recovery_required_names;
  }

type keeper_execution_owner =
  { keeper_name : string
  ; truth : Keeper_activation_readiness.owner_execution_truth
  }

type keeper_execution_snapshot =
  { owners : keeper_execution_owner list
  ; executable_names : string list
  }

let empty_keeper_execution_snapshot =
  { owners = []; executable_names = [] }
;;

let keeper_execution_snapshot reading =
  let base_path = reading.scope.Workspace.base_path in
  let owners =
    List.map
      (fun read ->
        let keeper_name = read.meta_name in
        let meta_result =
          match effective_meta_of_read reading read with
          | Ok (Some meta) -> Ok meta
          | Ok None -> Error "durable keeper metadata missing"
          | Error detail -> Error detail
        in
        let admission =
          Keeper_owner_registry.shutdown_operation_id ~base_path ~keeper_name
        in
        let registry_entry = Keeper_registry.get ~base_path keeper_name in
        let runtime =
          Keeper_activation_readiness.owner_runtime_of_registry_entry
            registry_entry
        in
        let truth =
          match admission with
          | Error error ->
            Keeper_activation_readiness.Unknown
              (Keeper_owner_registry.lookup_error_to_string error)
          | Ok shutdown_operation_id ->
            Keeper_activation_readiness.classify_durable_demand_execution
              ~shutdown_operation_id
              ~runtime
              meta_result
        in
        {
          keeper_name;
          truth;
        })
      reading.owner_metas
  in
  let executable_names =
    owners
    |> List.filter_map (fun owner ->
      match owner.truth with
      | Keeper_activation_readiness.Executable -> Some owner.keeper_name
      | Keeper_activation_readiness.Recoverable
      | Keeper_activation_readiness.Retained_disabled _
      | Keeper_activation_readiness.Paused_dead _
      | Keeper_activation_readiness.Shutdown_fenced _
      | Keeper_activation_readiness.Unknown _ -> None)
  in
  { owners; executable_names }
;;

let owner_execution_truth snapshot ~keeper_name =
  match
    List.find_opt
      (fun owner -> String.equal owner.keeper_name keeper_name)
      snapshot.owners
  with
  | Some owner -> owner.truth
  | None ->
    Keeper_activation_readiness.Unknown
      "owner absent from canonical execution snapshot"
;;


let string_set_of_list values =
  List.fold_left (fun acc value -> String_set.add value acc) String_set.empty values

let json_string_list values = Json_util.json_string_list values

let configured_keeper_is_materializable config name =
  (* #22586: autoboot-disabled keepers carry no identity-drift materialization
     pressure. *)
  Keeper_meta_store.declarative_autoboot_enabled_by_default config name
  &&
  (* #22615: SSOT materializability predicate. #22616: the probe-load fallback
     is surfaced via the ProfileLoadFailures counter + warn inside
     Keeper_types_profile (replaces the previously silent inline check; the
     Cancelled re-raise discipline is preserved inside the helper). *)
  Keeper_types_profile.keeper_profile_defaults_materializable_for_name
    ~base_path:config.Workspace.base_path name

let keeper_identity_drift_scan config =
  let configured_names =
    Keeper_meta_store.configured_keeper_names config |> sorted_unique_strings
  in
  let persisted_meta_names =
    Keeper_meta_store.persisted_keeper_names config |> sorted_unique_strings
  in
  let materializable_configured_names =
    configured_names
    |> List.filter (configured_keeper_is_materializable config)
    |> sorted_unique_strings
  in
  let configured_set = string_set_of_list configured_names in
  let persisted_set = string_set_of_list persisted_meta_names in
  {
    configured_names;
    persisted_meta_names;
    materializable_configured_names;
    configured_without_meta_names =
      materializable_configured_names
      |> List.filter (fun name -> not (String_set.mem name persisted_set))
      |> sorted_unique_strings;
    meta_without_config_names =
      persisted_meta_names
      |> List.filter (fun name -> not (String_set.mem name configured_set))
      |> sorted_unique_strings;
  }

let keeper_identity_drift_health_json_of_scan scan =
  let configured_without_meta_count =
    List.length scan.configured_without_meta_names
  in
  let meta_without_config_count = List.length scan.meta_without_config_names in
  let blocking = meta_without_config_count > 0 in
  (* One closed value decides every derived field, so the JSON label and the
     operator flag can never disagree about what the scan found. *)
  let health =
    if blocking then `Blocked
    else if configured_without_meta_count > 0 then `Degraded
    else `Ok
  in
  let status =
    match health with
    | `Blocked -> "blocked"
    | `Degraded -> "degraded"
    | `Ok -> "ok"
  in
  let terminal_reason =
    match health with
    | `Blocked -> "runtime_meta_without_keeper_toml"
    | `Degraded -> "configured_keeper_without_runtime_meta"
    | `Ok -> "none"
  in
  `Assoc
    [
      ("schema", `String "masc.keeper_identity_drift.v1");
      ("status", `String status);
      ("blocking", `Bool blocking);
      ("terminal_reason", `String terminal_reason);
      ("operator_action_required", `Bool (match health with `Ok -> false | `Blocked | `Degraded -> true));
      ("configured_keeper_count", `Int (List.length scan.configured_names));
      ( "configured_keeper_names",
        json_string_list scan.configured_names );
      ( "materializable_configured_keeper_count",
        `Int (List.length scan.materializable_configured_names) );
      ( "materializable_configured_keeper_names",
        json_string_list scan.materializable_configured_names );
      ("persisted_meta_names", json_string_list scan.persisted_meta_names);
      ("configured_without_meta_count", `Int configured_without_meta_count);
      ( "configured_without_meta_names",
        json_string_list scan.configured_without_meta_names );
      ("meta_without_config_count", `Int meta_without_config_count);
      ( "meta_without_config_names",
        json_string_list scan.meta_without_config_names );
      ( "next_action",
        `String
          (if meta_without_config_count > 0 then
             "add_matching_keeper_toml_or_retire_stale_meta"
           else if configured_without_meta_count > 0 then
             "materialize_configured_keeper_or_disable_unused_toml"
           else "none") );
    ]

let keeper_identity_drift_health_json config =
  keeper_identity_drift_scan config |> keeper_identity_drift_health_json_of_scan


let active_task_owner_fiber_scan_semantics =
  "reports keeper-shaped active task owners without executable keeper fibers; \
   an owner with an executable fiber is never reported; a keeper the boot \
   path skips -- paused, or an activation mode that does not autoboot -- is \
   reported separately as an advisory autoboot-excluded owner row naming the \
   reason, never as a Keeper blocker; a keeper whose profile does not load is \
   a scan error, and its tasks are neither rows nor blockers; matching keeper \
   rows can degrade fleet status; AwaitingVerification obligations are \
   reported separately as system-LLM completion-authority pending rows and \
   never as Keeper blockers; task owners the authorization log knows as a \
   person or a Service are reported separately as advisory rows"

let excluded_keeper_active_task_owner_semantics =
  "active tasks owned by a keeper the boot path skips, with the reason it \
   skips it; the exclusion is a decision already made, so these rows never \
   degrade fleet status and never ask for operator action"



type active_task_owner_without_executable_fiber = {
  keeper_name : string option;
  agent_name : string;
  task_id : string;
  task_status : string;
}

type completion_authority_pending_task = {
  producer_agent_name : string;
  task_id : string;
  submitted_at : string;
  verification_id : string;
}

type non_keeper_active_task_owner = {
  agent_name : string;
  task_id : string;
  task_status : string;
  valid_next_actions : Masc_domain.task_action list;
}

(* A keeper the boot path skips, holding work. Not a fault: the exclusion is
   a decision somebody made -- an operator pause, a manual activation mode --
   and the work waits for that decision to change. Reported with the reason
   so the row says why nothing is moving, and not counted against the fleet:
   a fleet degraded by its operator's own pause asks them to undo it. *)
type excluded_keeper_active_task_owner = {
  excluded_keeper_name : string;
  excluded_task_id : string;
  excluded_task_status : string;
  exclusion_reason : Keeper_runtime.autoboot_exclusion_reason;
}

type active_task_owner_fiber_scan = {
  active_task_owner_without_executable_fibers :
    active_task_owner_without_executable_fiber list;
  completion_authority_pending_tasks : completion_authority_pending_task list;
  non_keeper_active_task_owners : non_keeper_active_task_owner list;
  excluded_keeper_active_task_owners : excluded_keeper_active_task_owner list;
  active_task_owner_scan_errors : (string * string) list;
}

let empty_active_task_owner_fiber_scan =
  {
    active_task_owner_without_executable_fibers = [];
    completion_authority_pending_tasks = [];
    non_keeper_active_task_owners = [];
    excluded_keeper_active_task_owners = [];
    active_task_owner_scan_errors = [];
  }

let compare_string_pair (left_name, left_detail) (right_name, right_detail) =
  let cmp = String.compare left_name right_name in
  if cmp <> 0 then cmp else String.compare left_detail right_detail

let compare_active_task_owner_without_executable_fiber left right =
  let cmp = Option.compare String.compare left.keeper_name right.keeper_name in
  if cmp <> 0 then cmp
  else
    let cmp = String.compare left.agent_name right.agent_name in
    if cmp <> 0 then cmp
    else String.compare left.task_id right.task_id

let compare_completion_authority_pending_task left right =
  let cmp = String.compare left.producer_agent_name right.producer_agent_name in
  if cmp <> 0 then cmp
  else
    let cmp = String.compare left.task_id right.task_id in
    if cmp <> 0 then cmp
    else String.compare left.verification_id right.verification_id

let compare_non_keeper_active_task_owner left right =
  let cmp = String.compare left.agent_name right.agent_name in
  if cmp <> 0 then cmp else String.compare left.task_id right.task_id

let compare_excluded_keeper_active_task_owner left right =
  let cmp = String.compare left.excluded_keeper_name right.excluded_keeper_name in
  if cmp <> 0 then cmp else String.compare left.excluded_task_id right.excluded_task_id

type active_task_assignment =
  | Keeper_task_owner of { assignee : string; task_status : string }
  | Completion_authority_pending of {
      producer_agent_name : string;
      submitted_at : string;
      verification_id : string;
    }

let active_task_assignment (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.AwaitingVerification { assignee; submitted_at; verification_id; _ } ->
      Some
        (Completion_authority_pending
           { producer_agent_name = assignee; submitted_at; verification_id })
  | (Types_core.Todo | Types_core.Claimed _ | Types_core.InProgress _ | Types_core.Done _ | Types_core.Cancelled _) as task_status -> Masc_domain.task_assignee_of_status task_status
      |> Option.map (fun assignee ->
             Keeper_task_owner
               {
                 assignee;
                 task_status = Workspace_task_schedule.task_status_label task_status;
               })

let active_task_owner_without_executable_fiber_json row =
  `Assoc
    [
      ("keeper_name", Json_util.string_opt_to_json row.keeper_name);
      ("agent_name", `String row.agent_name);
      ("task_id", `String row.task_id);
      ("task_status", `String row.task_status);
      ("executable", `Bool false);
    ]

let completion_authority_pending_task_json row =
  `Assoc
    [
      ("producer_agent_name", `String row.producer_agent_name);
      ("task_id", `String row.task_id);
      ("submitted_at", `String row.submitted_at);
      ("verification_id", `String row.verification_id);
      ("owner_kind", `String "system_llm_completion_authority");
      ("fleet_blocking", `Bool false);
    ]

let excluded_keeper_active_task_owner_json row =
  `Assoc
    [
      ("keeper_name", `String row.excluded_keeper_name);
      ("agent_name", `String row.excluded_keeper_name);
      ("task_id", `String row.excluded_task_id);
      ("task_status", `String row.excluded_task_status);
      ("owner_kind", `String "autoboot_excluded_keeper");
      ( "exclusion_reason",
        Keeper_runtime.autoboot_exclusion_reason_to_yojson row.exclusion_reason );
      ("executable", `Bool false);
      ("fleet_blocking", `Bool false);
    ]

let non_keeper_active_task_owner_json row =
  let schema =
    Masc_task_handlers.Tool_task_schemas.schema_for Tool_name.Task_name.Transition
  in
  `Assoc
    [
      ("agent_name", `String row.agent_name);
      ("task_id", `String row.task_id);
      ("task_status", `String row.task_status);
      ("owner_kind", `String "non_keeper_client");
      ("fleet_blocking", `Bool false);
      ("valid_next_actions",
       `List (List.map (fun action ->
           `String (Masc_domain.task_action_to_string action)) row.valid_next_actions));
      ("completion_submission", `Assoc
         [ ("tool", `String schema.name)
         ; ("task_id", `String row.task_id)
         ; ("action", `String
              (Masc_domain.task_action_to_string Masc_domain.Submit_for_verification))
         ; ("authenticated_agent", `String row.agent_name)
         ; ("guidance", `String
              "The current owner submits actual completion evidence through this public \
               tool, following its input schema for notes and handoff_context. \
               Authenticate as that owner; another actor cannot submit on their behalf. \
               The server rechecks the current task state when called.")
         ]);
    ]

(* Who the boot path expects to be running, and who it skips with a reason.

   Both answers come from [Keeper_runtime.autoboot_exclusion_reason], the
   function the boot path itself consults. This scan used to derive its own
   from the activation mode alone, which does not read [paused]: an
   operator-paused keeper read here as one that should be running, so the
   work it still owned became a fleet fault asking the operator to act on
   the pause they had just chosen (2026-09-15, keeper rondo, task-701). *)
type keeper_agent_binding_scan = {
  admitted_keeper_names : string list;
  excluded_keeper_reasons : (string * Keeper_runtime.autoboot_exclusion_reason) list;
  profile_read_errors : (string * string) list;
  binding_read_errors : (string * string) list;
}

let empty_keeper_agent_binding_scan =
  {
    admitted_keeper_names = [];
    excluded_keeper_reasons = [];
    profile_read_errors = [];
    binding_read_errors = [];
  }

let compare_excluded_keeper_reason (left_name, _) (right_name, _) =
  String.compare left_name right_name

let keeper_agent_bindings reading =
  let profile_snapshot = reading.profiles in
  let config = reading.scope in
  reading.declared_metas
  |> List.fold_left
       (fun scan { meta_name = name; meta_read } ->
         match meta_read with
         | Error err ->
             {
               scan with
               binding_read_errors = (name, err) :: scan.binding_read_errors;
             }
         | Ok meta -> (
             let keeper_name =
               match meta with
               | Some (meta : Keeper_meta_contract.keeper_meta) -> meta.name
               | None -> name
             in
             (* One read of each, handed to the rule the boot path applies,
                so the answer cannot come from a second read that raced a
                rewrite. When the rule admits the keeper because its profile
                does not load, this scan does not follow: admitting an
                unreadable keeper here names it a fleet blocker. The
                mode-only reader this replaced read the same keeper as
                disabled and said nothing, which is how a fixture with no
                [keeper.instructions] passed for a manual keeper. It is a
                scan error naming the keeper, kept apart from meta read
                errors: the meta was read, so the scan still knows every
                other name is not a keeper. *)
             let profile = profile_defaults ?profile_snapshot config keeper_name in
             match
               Keeper_runtime.autoboot_exclusion_reason_of_reads ~meta ~profile, profile
             with
             | Some reason, _ ->
                 {
                   scan with
                   excluded_keeper_reasons =
                     (keeper_name, reason) :: scan.excluded_keeper_reasons;
                 }
             | None, Error error ->
                 {
                   scan with
                   profile_read_errors =
                     ( keeper_name,
                       Keeper_types_profile.keeper_toml_load_error_to_string error )
                     :: scan.profile_read_errors;
                 }
             | None, Ok (_ : Keeper_types_profile.keeper_profile_defaults) ->
                 {
                   scan with
                   admitted_keeper_names = keeper_name :: scan.admitted_keeper_names;
                 }))
       empty_keeper_agent_binding_scan
  |> fun scan ->
  {
    admitted_keeper_names = sorted_unique_strings scan.admitted_keeper_names;
    excluded_keeper_reasons =
      List.sort_uniq compare_excluded_keeper_reason scan.excluded_keeper_reasons;
    profile_read_errors =
      List.sort_uniq compare_string_pair scan.profile_read_errors;
    binding_read_errors =
      List.sort_uniq compare_string_pair scan.binding_read_errors;
  }

let keeper_names_for_agent admitted_keeper_set assignee =
  if String_set.mem assignee admitted_keeper_set then [ assignee ] else []

(* The people and Services the authorization log knows: an active person
   under its User_id, a Service under the id of an open credential. A task
   such a principal holds is client work, never a Keeper blocker. Without
   published account access no principal is known; a log that cannot be
   read leaves every non-Keeper owner unknown. *)
let authz_client_names () =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Ok String_set.empty
  | Some (zone, (_ : unit -> int)) ->
    (match Authz_zone.read zone with
     | Error uncertain -> Error (Authz_zone.uncertain_to_string uncertain)
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       let principals = state.Authz_state.principals in
       let people =
         Authz_principal_state.bindings principals
         |> List.filter_map (fun (user_id, (_ : Authz_principal_state.principal)) ->
           if Authz_principal_state.is_active principals user_id
           then Some (Authz_types.User_id.to_string user_id)
           else None)
       in
       let services =
         Authz_service_credential_state.bindings state.Authz_state.service_credentials
         |> List.filter_map
              (fun ((_ : Authz_types.Service_credential_id.t),
                    (credential : Authz_service_credential_state.credential)) ->
                 match credential.status with
                 | Authz_service_credential_state.Open ->
                   Some (Authz_types.Service_id.to_string credential.service_id)
                 | Authz_service_credential_state.Revoked -> None)
       in
       Ok (string_set_of_list (people @ services)))

type owner_standing =
  | Client
  | Not_a_client
  | Standing_unknown

let non_keeper_owner_standing ~persisted_set ~clients assignee =
  match persisted_set with
  (* With no Keeper list, "not a Keeper" is not a fact this scan has. *)
  | None -> Not_a_client
  | Some set when String_set.mem assignee set -> Not_a_client
  | Some (_ : String_set.t) ->
    (match clients with
     | Ok names when String_set.mem assignee names -> Client
     | Ok (_ : String_set.t) -> Not_a_client
     | Error (_ : string) -> Standing_unknown)

let is_client_owner ~persisted_set ~clients assignee =
  match non_keeper_owner_standing ~persisted_set ~clients assignee with
  | Client -> true
  | Not_a_client | Standing_unknown -> false

let owner_standing_unknown ~persisted_set ~clients assignee =
  match non_keeper_owner_standing ~persisted_set ~clients assignee with
  | Standing_unknown -> true
  | Client | Not_a_client -> false

let active_task_owner_fiber_scan reading ~executable_names =
  let executable_set = string_set_of_list executable_names in
  let binding_scan = keeper_agent_bindings reading in
  let admitted_keeper_set = string_set_of_list binding_scan.admitted_keeper_names in
  let excluded_reasons_by_name =
    List.fold_left
      (fun acc (name, reason) ->
         if String_map.mem name acc then acc else String_map.add name reason acc)
      String_map.empty
      binding_scan.excluded_keeper_reasons
  in
  let profile_read_error_set =
    List.fold_left
      (fun acc (name, _) -> String_set.add name acc)
      String_set.empty
      binding_scan.profile_read_errors
  in
  let persisted_set =
    match reading.persisted_names with
    | Ok names -> Some (string_set_of_list names)
    | Error _ -> None
  in
  let meta_read_errors = binding_scan.binding_read_errors in
  let keeper_read_errors = meta_read_errors @ binding_scan.profile_read_errors in
  let clients = authz_client_names () in
  let client_read_errors =
    match clients with
    | Ok (_ : String_set.t) -> []
    | Error detail -> [ ("authorization log", detail) ]
  in
  match Workspace.read_backlog_observation_with_source_r reading.scope with
  | Error err ->
      {
        active_task_owner_without_executable_fibers = [];
        completion_authority_pending_tasks = [];
        non_keeper_active_task_owners = [];
        excluded_keeper_active_task_owners = [];
        active_task_owner_scan_errors =
          ("backlog", err) :: keeper_read_errors;
      }
  | Ok observation ->
      let backlog = observation.observed_backlog in
      let backlog_read_errors =
        match observation.recovered_from with
        | None -> []
        | Some recovery ->
          [ ( "backlog"
            , Printf.sprintf
                "primary backlog unavailable; observing recovery snapshot at %s: %s"
                recovery.recovery_path
                recovery.primary_error ) ]
      in
      let pending_rows, blocking_rows, non_keeper_rows, excluded_rows =
        backlog.tasks
        |> List.fold_left
             (fun (pending_rows, blocking_rows, non_keeper_rows, excluded_rows) task ->
             match active_task_assignment task with
             | None -> (pending_rows, blocking_rows, non_keeper_rows, excluded_rows)
             | Some
                 (Completion_authority_pending
                    { producer_agent_name; submitted_at; verification_id }) ->
                 ( { producer_agent_name
                   ; task_id = task.id
                   ; submitted_at
                   ; verification_id
                   }
                   :: pending_rows
                 , blocking_rows
                 , non_keeper_rows
                 , excluded_rows )
             | Some (Keeper_task_owner { assignee; task_status }) ->
                 let keeper_names = keeper_names_for_agent admitted_keeper_set assignee in
                 (* A live fiber answers the question whatever policy says: a
                    manual keeper a message started is doing the work it
                    holds, and a row saying it waits would be false. *)
                 if String_set.mem assignee executable_set
                 then (pending_rows, blocking_rows, non_keeper_rows, excluded_rows)
                 else (
                   match keeper_names with
                   | []
                     when is_client_owner ~persisted_set ~clients assignee ->
                       ( pending_rows
                       , blocking_rows
                       , {
                           agent_name = assignee;
                           task_id = task.id;
                           task_status;
                           valid_next_actions =
                             Workspace_task_lifecycle.valid_next_actions
                               ~same_agent:true ~task_status:task.task_status;
                         }
                         :: non_keeper_rows
                       , excluded_rows )
                   | [] -> (
                       (* The reason is a fact about this keeper, read from
                          its own meta; another keeper's unreadable file does
                          not take it away. *)
                       match String_map.find_opt assignee excluded_reasons_by_name with
                       | Some reason ->
                           ( pending_rows
                           , blocking_rows
                           , non_keeper_rows
                           , {
                               excluded_keeper_name = assignee;
                               excluded_task_id = task.id;
                               excluded_task_status = task_status;
                               exclusion_reason = reason;
                             }
                             :: excluded_rows )
                       | None
                         when String_set.mem assignee profile_read_error_set ->
                           (* Whether the boot path would run this keeper is
                              not known while its profile is unreadable. The
                              error is reported on its own. *)
                           (pending_rows, blocking_rows, non_keeper_rows, excluded_rows)
                       | None when meta_read_errors <> [] ->
                           (* The scan could not read every keeper's meta, so
                              "no keeper by this name" is not a fact it has.
                              The errors are reported on their own. *)
                           (pending_rows, blocking_rows, non_keeper_rows, excluded_rows)
                       | None
                         when owner_standing_unknown ~persisted_set ~clients assignee ->
                           (* Whether this owner is a person or a Service is
                              not known while the authorization log cannot be
                              read. The error is reported on its own. *)
                           (pending_rows, blocking_rows, non_keeper_rows, excluded_rows)
                       | None ->
                           ( pending_rows
                           , {
                               keeper_name = None;
                               agent_name = assignee;
                               task_id = task.id;
                               task_status;
                             }
                             :: blocking_rows
                           , non_keeper_rows
                           , excluded_rows ))
                   | keeper_names ->
                       ( pending_rows
                       , keeper_names
                         |> List.fold_left
                              (fun rows keeper_name ->
                                {
                                  keeper_name = Some keeper_name;
                                  agent_name = assignee;
                                  task_id = task.id;
                                  task_status;
                                }
                                :: rows)
                              blocking_rows
                       , non_keeper_rows
                       , excluded_rows )))
             ([], [], [], [])
      in
      let pending_rows =
        pending_rows
        |> List.sort_uniq compare_completion_authority_pending_task
      in
      let rows =
        blocking_rows
        |> List.sort_uniq compare_active_task_owner_without_executable_fiber
      in
      let non_keeper_rows =
        non_keeper_rows |> List.sort_uniq compare_non_keeper_active_task_owner
      in
      let excluded_rows =
        excluded_rows |> List.sort_uniq compare_excluded_keeper_active_task_owner
      in
      {
        active_task_owner_without_executable_fibers = rows;
        completion_authority_pending_tasks = pending_rows;
        non_keeper_active_task_owners = non_keeper_rows;
        excluded_keeper_active_task_owners = excluded_rows;
        active_task_owner_scan_errors =
          backlog_read_errors @ keeper_read_errors @ client_read_errors;
      }



let keeper_fleet_safety_health_json
    ~meta_reading
    ~bootable_names
    ~(autoboot_scan : autoboot_keeper_scan)
    ?phase_snapshot
    ~execution_snapshot
    ?base_path
    ?reaction_capacity_names
    ?keeper_bootstrap_enabled:keeper_bootstrap_enabled_override
    ~phase_counts
    ~paused_keepers_json
    () =
  let bootable_count = List.length bootable_names in
  let target_count = List.length autoboot_scan.autoboot_names in
  let keeper_bootstrap_enabled =
    match keeper_bootstrap_enabled_override with
    | Some value -> value
    | None -> Env_config.KeeperBootstrap.enabled ()
  in
  let runtime_base_path =
    match base_path with
    | Some _ as value -> value
    | None ->
      current_server_state_opt ()
      |> Option.map (fun state -> (Mcp_server.workspace_config state).base_path)
  in
  let executable_names = execution_snapshot.executable_names in
  let executable_count = List.length executable_names in
  let running_names =
    match phase_snapshot with
    | Some snapshot -> snapshot.running_names
    | None ->
      (match reaction_capacity_names with
       | Some names -> sorted_unique_strings names
       | None -> running_keeper_names ?base_path:runtime_base_path ())
  in
  let recovering_names =
    match phase_snapshot with
    | Some snapshot -> snapshot.recovering_names
    | None -> []
  in
  let autoboot_target_set = string_set_of_list autoboot_scan.autoboot_names in
  let is_autoboot_target name = String_set.mem name autoboot_target_set in
  let configuration_blocked_names =
    match phase_snapshot with
    | Some snapshot ->
      List.filter is_autoboot_target snapshot.configuration_blocked_names
    | None -> []
  in
  let configuration_blocked_count = List.length configuration_blocked_names in
  (* The unscoped reading of the same snapshot fact. [configuration_blocked_*]
     above answers an autoboot question -- would the fleet the operator
     auto-boots come up blocked -- and filters to the autoboot target set, so
     a configuration-blocked keeper outside it (manual activation, booted on
     request) is invisible there while still counting in failing. This pair
     names every failing keeper whose reason is Turn_configuration_error,
     which with recovering and official-client session recovery partitions
     the failing count exactly. *)
  let turn_configuration_error_names =
    match phase_snapshot with
    | Some snapshot -> snapshot.configuration_blocked_names
    | None -> []
  in
  let turn_configuration_error_count = List.length turn_configuration_error_names in
  let official_client_recovery_required_names =
    match phase_snapshot with
    | Some snapshot -> snapshot.official_client_recovery_required_names
    | None -> []
  in
  let official_client_recovery_required_count =
    List.length official_client_recovery_required_names
  in
  let target_official_client_recovery_required_names =
    List.filter is_autoboot_target official_client_recovery_required_names
  in
  let all_target_keepers_configuration_blocked =
    target_count > 0 && configuration_blocked_count >= target_count
  in
  (* The public recovery count is deliberately unscoped so that it partitions
     [phase_counts.failing] with the other two failure classes and also reports
     manual Keepers. Fleet admission is an autoboot question, however. Use the
     target-scoped subset here and combine both non-retryable causes: a fleet
     split between configuration errors and held session recovery is just as
     blocked as a fleet whose targets all share either one cause. *)
  let operator_blocked_target_count =
    sorted_unique_strings
      (configuration_blocked_names @ target_official_client_recovery_required_names)
    |> List.length
  in
  let all_target_keepers_operator_blocked =
    target_count > 0 && operator_blocked_target_count >= target_count
  in
  let active_task_owner_scan =
    match meta_reading with
    | Some reading -> active_task_owner_fiber_scan reading ~executable_names
    | None -> empty_active_task_owner_fiber_scan
  in
  let active_task_owner_without_executable_fiber_names =
    active_task_owner_scan.active_task_owner_without_executable_fibers
    |> List.filter_map (fun row -> row.keeper_name)
    |> sorted_unique_strings
  in
  let active_task_owner_without_executable_fiber_count =
    List.length active_task_owner_scan.active_task_owner_without_executable_fibers
  in
  let non_keeper_active_task_owner_count =
    List.length active_task_owner_scan.non_keeper_active_task_owners
  in
  let excluded_keeper_active_task_owner_count =
    List.length active_task_owner_scan.excluded_keeper_active_task_owners
  in
  let active_task_owner_without_executable_fiber =
    active_task_owner_without_executable_fiber_count > 0
  in
  let backlog_observation_degraded =
    List.exists
      (fun (source, _) -> String.equal source "backlog")
      active_task_owner_scan.active_task_owner_scan_errors
  in
  let completion_authority_pending_task_count =
    List.length active_task_owner_scan.completion_authority_pending_tasks
  in
  let completion_authority_pending = completion_authority_pending_task_count > 0 in
  let no_executable_keeper_fibers = target_count > 0 && executable_count = 0 in
  let reaction_capacity_shortfall_count =
    max 0 (target_count - executable_count)
  in
  let reaction_capacity_below_target =
    target_count > 0 && reaction_capacity_shortfall_count > 0
  in
  let keeper_bootstrap_blocked =
    (not keeper_bootstrap_enabled)
    && (no_executable_keeper_fibers || reaction_capacity_below_target)
  in
  let paused_total_count =
    match paused_keepers_json with
    | `Assoc fields ->
        (match List.assoc_opt "count" fields with
       | Some (`Int count) -> count
       | _ -> 0)
    | _ -> 0
  in
  let paused_autoboot_count =
    match paused_keepers_json with
    | `Assoc fields ->
        (match List.assoc_opt "autoboot_enabled_count" fields with
       | Some (`Int count) -> count
       | _ -> 0)
    | _ -> 0
  in
  let status =
    if no_executable_keeper_fibers then Keeper_fleet_grade.Fleet_blocked
    else if all_target_keepers_operator_blocked then Keeper_fleet_grade.Fleet_blocked
    else if turn_configuration_error_count > 0 then Keeper_fleet_grade.Fleet_degraded
    else if official_client_recovery_required_count > 0
    then Keeper_fleet_grade.Fleet_degraded
    else if reaction_capacity_below_target then Keeper_fleet_grade.Fleet_degraded
    else if active_task_owner_without_executable_fiber
    then Keeper_fleet_grade.Fleet_degraded
    else if backlog_observation_degraded then Keeper_fleet_grade.Fleet_degraded
    else Keeper_fleet_grade.Fleet_ok
  in
  (* Which keepers are not running is bootable minus executable, and both
     lists ship in this response. The subtraction belongs to whoever reads
     them, so it is not precomputed here. *)
  let blocker =
    if keeper_bootstrap_blocked then Some Keeper_fleet_blocker.Keeper_bootstrap_disabled
    else if no_executable_keeper_fibers
    then Some Keeper_fleet_blocker.No_executable_keeper_fibers
    else if turn_configuration_error_count > 0
    then Some Keeper_fleet_blocker.Turn_configuration_error
    else if official_client_recovery_required_count > 0
    then Some Keeper_fleet_blocker.Official_client_recovery_required
    else if reaction_capacity_below_target
    then Some Keeper_fleet_blocker.Reaction_capacity_below_target
    else if active_task_owner_without_executable_fiber
    then Some Keeper_fleet_blocker.Active_task_owner_without_executable_fiber
    else if paused_autoboot_count > 0
    then Some Keeper_fleet_blocker.Durable_paused_autoboot_enabled
    else None
  in
  `Assoc
    [ "schema", `String Keeper_fleet_blocker.reading_schema
    ; "status", `String (Keeper_fleet_grade.wire_name status)
    ; ( "blocker"
      , Json_util.string_opt_to_json (Option.map Keeper_fleet_blocker.wire_name blocker) )
    ; "keeper_bootstrap_enabled", `Bool keeper_bootstrap_enabled
      (* The setting the Keeper heartbeat loop reads for its periodic turns,
         read the same way, so a runtime override shows on the next scan. *)
    ; ( "proactive_interval_sec"
      , `Int (Runtime_params.get Runtime_settings.keeper_keepalive_interval_sec) )
    ; ( "keeper_bootstrap_blocker"
      , if keeper_bootstrap_blocked
        then
          `String
            (Keeper_fleet_blocker.wire_name
               Keeper_fleet_blocker.Keeper_bootstrap_disabled)
        else `Null )
    ; "bootable_keeper_count", `Int bootable_count
    ; ( "bootable_keeper_names"
      , `List (List.map (fun name -> `String name) bootable_names) )
    ; "autoboot_enabled_keeper_count", `Int target_count
    ; ( "autoboot_enabled_keeper_names"
      , `List (List.map (fun name -> `String name) autoboot_scan.autoboot_names) )
    ; ( "autoboot_enabled_read_errors"
      , `List
          (List.map
             (fun (keeper, error) ->
               `Assoc [ ("keeper", `String keeper); ("error", `String error) ])
             autoboot_scan.read_errors) )
    ; "running_keeper_fiber_count", `Int phase_counts.running
    ; "running_keeper_names", `List (List.map (fun name -> `String name) running_names)
    ; "failing_keeper_fiber_count", `Int phase_counts.failing
    ; "recovering_keeper_fiber_count", `Int phase_counts.recovering
    ; ( "recovering_keeper_names"
      , `List (List.map (fun name -> `String name) recovering_names) )
    ; "official_client_recovery_required_keeper_count", `Int official_client_recovery_required_count
    ; ( "official_client_recovery_required_keeper_names"
      , `List (List.map (fun name -> `String name) official_client_recovery_required_names) )
    ; "configuration_blocked_keeper_count", `Int configuration_blocked_count
    ; ( "configuration_blocked_keeper_names"
      , `List (List.map (fun name -> `String name) configuration_blocked_names) )
    ; "turn_configuration_error_keeper_count", `Int turn_configuration_error_count
    ; ( "turn_configuration_error_keeper_names"
      , `List (List.map (fun name -> `String name) turn_configuration_error_names) )
    ; ( "all_target_keepers_configuration_blocked"
      , `Bool all_target_keepers_configuration_blocked )
    ; "executable_keeper_fiber_count", `Int executable_count
    ; ( "executable_keeper_names"
      , `List (List.map (fun name -> `String name) executable_names) )
    ; "target_reaction_capacity_count", `Int target_count
    ; "no_executable_keeper_fibers", `Bool no_executable_keeper_fibers
    ; ( "active_task_owner_without_executable_fiber"
      , `Bool active_task_owner_without_executable_fiber )
    ; ( "active_task_owner_without_executable_fiber_count"
      , `Int active_task_owner_without_executable_fiber_count )
    ; ( "active_task_owner_without_executable_fiber_names"
      , `List
          (List.map
             (fun name -> `String name)
             active_task_owner_without_executable_fiber_names) )
    ; ( "active_task_owner_without_executable_fiber_tasks"
      , `List
          (List.map
             active_task_owner_without_executable_fiber_json
             active_task_owner_scan.active_task_owner_without_executable_fibers) )
    ; "completion_authority_pending", `Bool completion_authority_pending
    ; ( "completion_authority_pending_task_count"
      , `Int completion_authority_pending_task_count )
    ; ( "completion_authority_pending_tasks"
      , `List
          (List.map
             completion_authority_pending_task_json
             active_task_owner_scan.completion_authority_pending_tasks) )
    ; ( "completion_authority_pending_semantics"
      , `String
          "AwaitingVerification obligations awaiting a verdict from the system \
           LLM completion-authority lane; producer ownership is retained for \
           task identity but this row is never a Keeper fleet blocker" )
    ; ( "non_keeper_active_task_owner_count"
      , `Int non_keeper_active_task_owner_count )
    ; ( "non_keeper_active_task_owners"
      , `List
          (List.map
             non_keeper_active_task_owner_json
             active_task_owner_scan.non_keeper_active_task_owners) )
    ; ( "non_keeper_active_task_owner_semantics"
      , `String
          "active tasks owned by people or Services the authorization log \
           knows; visible for operators but not keeper fleet blockers" )
    ; ( "excluded_keeper_active_task_owner_count"
      , `Int excluded_keeper_active_task_owner_count )
    ; ( "excluded_keeper_active_task_owners"
      , `List
          (List.map
             excluded_keeper_active_task_owner_json
             active_task_owner_scan.excluded_keeper_active_task_owners) )
    ; ( "excluded_keeper_active_task_owner_semantics"
      , `String excluded_keeper_active_task_owner_semantics )
    ; ( "active_task_owner_fiber_scan_semantics"
      , `String active_task_owner_fiber_scan_semantics )
    ; ( "active_task_owner_scan_error_count"
      , `Int (List.length active_task_owner_scan.active_task_owner_scan_errors) )
    ; ( "active_task_owner_scan_errors"
      , `List
          (List.map
             (fun (source, error) ->
               `Assoc [ ("source", `String source); ("error", `String error) ])
             active_task_owner_scan.active_task_owner_scan_errors) )
    ; "reaction_capacity_below_target", `Bool reaction_capacity_below_target
    ; "reaction_capacity_shortfall_count", `Int reaction_capacity_shortfall_count
    ; "paused_keeper_count", `Int paused_total_count
    ; "paused_autoboot_enabled_keeper_count", `Int paused_autoboot_count
      (* [backlog_observation_degraded] belongs here because [status] above
         already counts it. The dashboard reads this schema through an
         equality, not two independent fields: store-normalizers.ts:594 asserts
         [operator_action_required === (status !== 'ok')] and, when the two
         disagree, discards the whole payload for a synthesized row reading
         status "blocked" with blocker "current_fact_invalid" -- a severity the
         fleet never reported and a blocker name the server never sends, with
         every real count replaced by null.

         That disagreement is reachable on its own. The term is true when the
         active-task-owner scan carries a "backlog" error, and one of those is
         raised on a *successful* mirror recovery (:947-953), where
         [observation.recovered_from] is [Some _] because the primary backlog
         file could not be read. Every Keeper can be healthy and this term
         still fires alone, leaving the other five false. It is worth an
         operator's attention on its own terms: the primary backlog is
         unreadable, and the recovery path already logs a warning. *)
    ; ( "operator_action_required"
      , `Bool
          (no_executable_keeper_fibers
           || turn_configuration_error_count > 0
           || official_client_recovery_required_count > 0
           || reaction_capacity_below_target
           || keeper_bootstrap_blocked
           || active_task_owner_without_executable_fiber
           || backlog_observation_degraded) )
    ]
