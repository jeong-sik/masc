type runtime_target =
  { keeper_name : string
  ; meta : Keeper_meta_contract.keeper_meta
  }

type target =
  | Runtime_keeper of runtime_target
  | Configuration_only of { keeper_name : string }

type resolve_error =
  | Empty_requested_name
  | Invalid_requested_name of
      { requested_name : string
      ; detail : string
      }
  | Keeper_metadata_unreadable of
      { keeper_name : string
      ; metadata_path : string
      ; detail : string
      }
  | Keeper_metadata_name_mismatch of
      { expected_keeper_name : string
      ; persisted_keeper_name : string
      }
  | Keeper_owner_unavailable of
      { keeper_name : string
      ; detail : string
      }
  | Keeper_operation_unreadable of
      { keeper_name : string
      ; operation_id : Keeper_shutdown_types.Operation_id.t
      ; detail : string
      }
  | Keeper_purge_blocked of
      { keeper_name : string
      ; operation_id : Keeper_shutdown_types.Operation_id.t
      ; detail : string
      }

let resolve_error_to_string = function
  | Keeper_purge_blocked { keeper_name; operation_id; detail } ->
    Printf.sprintf
      "keeper purge %s is blocked and will not resume on its own: keeper=%s \
       failure=%s; release the admission fence with an operator supersession, \
       then reissue the purge"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
      keeper_name
      detail
  | Empty_requested_name -> "dashboard Keeper purge requires a non-empty target name"
  | Invalid_requested_name { requested_name; detail } ->
    Printf.sprintf
      "dashboard purge target name is invalid: target=%S error=%s"
      requested_name
      detail
  | Keeper_metadata_unreadable { keeper_name; metadata_path; detail } ->
    Printf.sprintf
      "dashboard Keeper purge cannot read exact owner metadata: keeper=%s path=%s error=%s"
      keeper_name
      metadata_path
      detail
  | Keeper_metadata_name_mismatch
      { expected_keeper_name; persisted_keeper_name } ->
    Printf.sprintf
      "dashboard Keeper purge metadata owner mismatch: expected=%s persisted=%s"
      expected_keeper_name
      persisted_keeper_name
  | Keeper_owner_unavailable { keeper_name; detail } ->
    Printf.sprintf
      "dashboard Keeper purge cannot read Owner shutdown state: keeper=%s error=%s"
      keeper_name
      detail
  | Keeper_operation_unreadable { keeper_name; operation_id; detail } ->
    Printf.sprintf
      "dashboard Keeper purge cannot load the operation owning admission: keeper=%s operation=%s error=%s"
      keeper_name
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
      detail
;;

(* A request names a Keeper or a plain agent. Keeper files are looked for only
   under a Keeper name: on a file system that does not tell case apart, a look
   under the agent name [Foo] finds the files of the Keeper [foo]. *)
type requested =
  | Keeper of Keeper_id.Keeper_name.t
  | Plain_agent

let parse_requested_name requested_name =
  let requested_name = String.trim requested_name in
  if String.equal requested_name ""
  then Error Empty_requested_name
  else
    match Keeper_id.Keeper_name.of_string requested_name with
    | Ok keeper -> Ok (Keeper keeper)
    | Error keeper_detail ->
      (match Workspace.validate_agent_name requested_name with
       | Ok _ -> Ok Plain_agent
       | Error _ ->
         Error
           (Invalid_requested_name
              { requested_name; detail = keeper_detail }))
;;

let resolve (config : Workspace.config) requested_name =
  match parse_requested_name requested_name with
  | Error _ as error -> error
  | Ok Plain_agent -> Ok None
  | Ok (Keeper keeper) ->
      let keeper_name = Keeper_id.Keeper_name.to_string keeper in
      let metadata_path = Keeper_types_profile.keeper_meta_path config keeper_name in
      let configuration_path =
        Config_dir_resolver.keeper_toml_path_opt_for_base_path
          ~base_path:config.base_path
          keeper_name
      in
      (match Keeper_meta_store.read_meta_file_path_read_only
         ~ownership_root:config.base_path metadata_path with
       | Error (Keeper_meta_store.Unreadable detail | Invalid_json detail | Not_current detail) ->
         Error
           (Keeper_metadata_unreadable { keeper_name; metadata_path; detail })
       | Ok (Some meta) when String.equal meta.name keeper_name ->
         (* The durable shutdown operation fences admission, joins the exact
            lane and settles tasks before deleting artifacts. Resolution only
            identifies the owner; it must not require the operator to race a
            separate stop request against the next turn. *)
         Ok (Some (Runtime_keeper { keeper_name; meta }))
       | Ok (Some meta) ->
         Error
           (Keeper_metadata_name_mismatch
              { expected_keeper_name = keeper_name
              ; persisted_keeper_name = meta.name
              })
       | Ok None ->
         (match configuration_path with
          | Some _ -> Ok (Some (Configuration_only { keeper_name }))
          | None -> Ok None))
;;

let existing_operation (config : Workspace.config) requested_name =
  match parse_requested_name requested_name with
  | Error _ as error -> error
  | Ok Plain_agent -> Ok None
  | Ok (Keeper keeper) ->
    let keeper_name = Keeper_id.Keeper_name.to_string keeper in
    let snapshot =
      match Keeper_owner_registry.shutdown_operation_id
        ~base_path:config.base_path
        ~keeper_name
      with
      | Error (Keeper_owner_registry.Owner_not_found _) ->
        (* Finalization can remove the Owner before artifact delivery. The
           independent intake reservation still names that durable operation.
           A plain Agent or never-started configuration has no Owner either;
           absence is not an unavailable inventory. *)
        Ok (Keeper_shutdown_intake_fence.shutdown_operation_id
          ~base_path:config.base_path ~keeper_name)
      | (Error (Keeper_owner_registry.Inventory_stopping | (Keeper_owner_registry.Inventory_not_installed _ | (Keeper_owner_registry.Owner_unavailable _ | Keeper_owner_registry.Owner_initialization_failed _))) | Ok _) as result -> result
    in
    (match snapshot with
     | Error error ->
       Error
         (Keeper_owner_unavailable
            { keeper_name
            ; detail = Keeper_owner_registry.lookup_error_to_string error
            })
     | Ok None -> Ok None
     | Ok (Some operation_id) ->
       (match Keeper_shutdown_store.load ~config ~keeper_name operation_id with
        | Error error ->
          Error
            (Keeper_operation_unreadable
               { keeper_name
               ; operation_id
               ; detail = Keeper_shutdown_store.error_to_string error
               })
        | Ok operation ->
          (match operation.cleanup_intent.reason with
           | Keeper_shutdown_types.Dashboard_keeper_purge _ ->
             (match operation.phase with
              | Keeper_shutdown_types.Blocked failure ->
                Error
                  (Keeper_purge_blocked
                     { keeper_name
                     ; operation_id
                     ; detail =
                         Printf.sprintf
                           "%s: %s"
                           (Keeper_shutdown_types.failure_stage_to_string
                              failure.Keeper_shutdown_types.stage)
                           failure.Keeper_shutdown_types.detail
                     })
              | Prepared
              | Joining_lanes
              | Joined_idle
              | Finalizing_tasks _
              | Cleanup_ready _
              | Reconciliation_required _
              | Finalized _
              | Owner_absent _
              | Operator_absence_acknowledged _
              | Superseded _ -> Ok (Some operation))
           | Operator_stop_retain_meta
           | Operator_stop_remove_meta
           | Supervisor_cleanup -> Ok None)))
;;

let submit ~config ~actor ({ keeper_name; meta } : runtime_target) =
  let context : Keeper_shutdown_types.dashboard_purge_context =
    { requested_name = keeper_name }
  in
  let request : Keeper_shutdown_prepare_join.request =
    { actor
    ; cleanup_intent =
        { reason = Keeper_shutdown_types.Dashboard_keeper_purge context
        ; remove_session = true
        }
    }
  in
  match Keeper_registry.get ~base_path:config.Workspace.base_path keeper_name with
  | Some entry ->
    Keeper_shutdown_runtime.submit ~config ~entry ~request
    |> Result.map (function
      | Keeper_shutdown_runtime.New_operation operation
      | Keeper_shutdown_runtime.Existing_operation operation -> operation)
  | None -> Keeper_shutdown_runtime.submit_dormant ~config ~meta ~request
;;
