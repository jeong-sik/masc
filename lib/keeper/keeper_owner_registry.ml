type install_error =
  | Inventory_already_installed of string
  | Inventory_load_failed of
      { keeper_name : string option
      ; detail : string
      }

type lookup_error =
  | Inventory_not_installed of string
  | Owner_not_found of string
  | Owner_unavailable of string
  | Owner_initialization_failed of Keeper_owner_error.error
  | Own_process_refused of
      { keeper_name : string
      ; detail : string
      }
  | Inventory_stopping

type command_error =
  | Command_lookup_failed of lookup_error
  | Command_lifecycle_reserved of Keeper_lifecycle_reservation.snapshot
  | Command_rejected of Keeper_owner_error.error

type input_response_error =
  | Response_owner_lookup_failed of lookup_error
  | Response_owner_failed of Keeper_owner.input_response_error

exception Install_failed of install_error

type restart_journal_reader =
  keeper_name:string -> session_root:string ->
  Keeper_chat_operation_settlement.restart_native_call ->
  (Agent_core.Agent.execution_terminal_disposition option, string) result

type pool =
  { config : Workspace.config
  ; sw : Eio.Switch.t
  ; owners : (string, Keeper_owner.t) Hashtbl.t
  ; unavailable : (string, string) Hashtbl.t
  ; starting : (string, (Keeper_owner.t, lookup_error) result Eio.Promise.t) Hashtbl.t
  ; projection_hooks : (string, Eio.Switch.hook) Hashtbl.t
  ; owners_mu : Eio.Mutex.t
  ; owner_handles : Keeper_owner.t list Atomic.t
  ; stopping : bool Atomic.t
  ; operation_runner : Keeper_operation_runner.operation_runner option
  ; mutable restart_journal_reader : restart_journal_reader option
  ; prior_writers : Keeper_owner.prior_writers
  }

let pools : (string, pool) Hashtbl.t = Hashtbl.create 4
(* Base paths this process image has installed a pool for, under [pools_mu].
   Never shrinks: a pool installed again in this image may inherit calls that
   fibers of this image still write. *)
let installed_base_paths : (string, unit) Hashtbl.t = Hashtbl.create 4
let pools_mu = Stdlib.Mutex.create ()

let canonical_base_path base_path =
  Keeper_registry_types.canonical_base_path_exn base_path
;;

let pool_key base_path = canonical_base_path base_path

let install_error_to_string = function
  | Inventory_already_installed base_path ->
    Printf.sprintf "Keeper owner inventory already installed for BasePath %s" base_path
  | Inventory_load_failed { keeper_name; detail } ->
    (match keeper_name with
     | None -> "failed to load Keeper owner inventory: " ^ detail
     | Some keeper_name ->
       Printf.sprintf "failed to load Keeper owner %s: %s" keeper_name detail)
;;

let lookup_error_to_string = function
  | Inventory_not_installed base_path ->
    Printf.sprintf "Keeper owner inventory is not installed for BasePath %s" base_path
  | Owner_not_found keeper_name ->
    Printf.sprintf "Keeper owner not found: %s" keeper_name
  | Owner_unavailable keeper_name ->
    Printf.sprintf "Keeper owner unavailable: %s" keeper_name
  | Owner_initialization_failed error ->
    "Keeper owner initialization failed: " ^ Keeper_owner_error.error_to_string error
  | Own_process_refused { keeper_name; detail } ->
    Printf.sprintf "Keeper %s runs in a process of its own: %s" keeper_name detail
  | Inventory_stopping -> "Keeper owner inventory is stopping"
;;

let command_error_to_string = function
  | Command_lookup_failed error -> lookup_error_to_string error
  | Command_lifecycle_reserved owner ->
    "Keeper owner command rejected by lifecycle reservation: "
    ^ Keeper_lifecycle_reservation.snapshot_to_string owner
  | Command_rejected error -> Keeper_owner_error.error_to_string error
;;

let input_response_error_to_string = function
  | Response_owner_lookup_failed error -> lookup_error_to_string error
  | Response_owner_failed error -> Keeper_owner.input_response_error_to_string error
;;

let () =
  Printexc.register_printer (function
    | Install_failed error -> Some (install_error_to_string error)
    | _ -> None)
;;

let load config names =
  let reject keeper_name detail =
    Log.Keeper.error
      "keeper_owner: metadata owner unavailable keeper=%s error=%s"
      keeper_name
      detail
  in
  let rec loop metas unavailable = function
    | [] -> List.rev metas, List.rev unavailable
    | keeper_name :: rest ->
      (match Keeper_meta_store.read_meta config keeper_name with
       | Error detail ->
         reject keeper_name detail;
         loop metas ((keeper_name, detail) :: unavailable) rest
       | Ok None ->
         (* Absent, including a file the store could not decode (it has
            already said so at WARN). Nothing is fenced: [unavailable] has
            no removal path, and boot materialisation must be able to
            create the declared keeper through [create_meta]. *)
         loop metas unavailable rest
       | Ok (Some meta) when not (String.equal keeper_name meta.name) ->
         let detail =
           Printf.sprintf
             "metadata identity mismatch: path owner=%s payload owner=%s"
             keeper_name
             meta.name
         in
         reject keeper_name detail;
         loop metas ((keeper_name, detail) :: unavailable) rest
       | Ok (Some meta) -> loop (meta :: metas) unavailable rest)
  in
  loop [] [] names
;;

let store_for pool keeper_name : Keeper_meta_commit.store =
  { replace =
      (fun meta ->
         if not (String.equal meta.Keeper_meta_contract.name keeper_name)
         then
           Error
             (Printf.sprintf
                "owner snapshot identity mismatch: expected=%s actual=%s"
                keeper_name
                meta.name)
         else Keeper_meta_store.replace_snapshot pool.config meta)
  ; remove =
      (fun _meta -> Keeper_meta_store.remove_snapshot pool.config ~name:keeper_name)
  }
;;

let operation_store_path pool keeper_name =
  Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir pool.config) ~keeper_name
;;

let prepare_operation_store_path pool keeper_name =
  let path = operation_store_path pool keeper_name in
  let keeper_dir = Filename.dirname path in
  try
    Systhread_host.run ~label:"open Keeper chat operation store" (fun () ->
      (try Unix.mkdir keeper_dir 0o755 with
       | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      if not (Sys.is_directory keeper_dir)
      then
        Error
          (Keeper_owner_error.Store_unavailable
             (Printf.sprintf "Keeper runtime path is not a directory: %s" keeper_dir))
      else Ok path)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Keeper_owner_error.Store_unavailable
         (Printf.sprintf
            "failed to open Keeper chat operation store %s: %s"
            path
            (Printexc.to_string exn)))
;;

(* Immutable Failed rows are the retained intent for both projections. A
   process may stop after either append, so every start retries the same facts,
   not just failures whose cause happens to be Interrupted_by_restart. The
   transcript is read once for all of them, not once per failure. *)
let record_failed_operation_rows pool ~keeper_name operations =
  Keeper_chat_failure_projection.persist_all
    ~base_path:pool.config.Workspace.base_path ~keeper_name
    operations
  |> List.iter (fun ((operation : Keeper_chat_operation.t), outcome) ->
    let log_pending error =
      Log.Keeper.warn ~keeper_name
        "failed operation projection pending operation=%s: %s"
        (Keeper_chat_operation.Operation_id.to_string operation.operation_id)
        (Keeper_chat_failure_projection.error_to_string error) in
    match outcome with
    | Ok Keeper_chat_failure_projection.Not_failed -> ()
    | Ok (Projected {transcript; journal}) ->
      (match transcript with Ok () -> () | Error error -> log_pending error);
      (match journal with None | Some (Ok _) -> () | Some (Error error) -> log_pending error)
    | Error error -> log_pending error)
;;

let test_on_record_failed_operations : (keeper_name:string -> Keeper_owner.t -> unit) option Atomic.t =
  Atomic.make None
;;

let record_failed_operations pool ~keeper_name owner =
  (match Atomic.get test_on_record_failed_operations with
   | None -> ()
   | Some hook -> hook ~keeper_name owner);
  record_failed_operation_rows pool ~keeper_name (Keeper_owner.failed_operations_at_start owner)
;;

let refresh_owner_handles pool =
  let owner_handles =
    Hashtbl.to_seq_values pool.owners
    |> List.of_seq
    |> List.sort (fun left right ->
      let name owner =
        match (Keeper_owner.projection owner).Keeper_owner_reducer.meta with
        | Some meta -> meta.name
        | None -> ""
      in
      String.compare (name left) (name right))
  in
  Atomic.set pool.owner_handles owner_handles
;;

let remove_projection_hook_opt = function
  | None -> ()
  | Some hook -> ignore (Eio.Switch.try_remove_hook hook : bool)
;;

let safe_broadcast_changed ~keeper_name =
  try Keeper_turn_broadcast.changed ~keeper_name with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Keeper.warn ~keeper_name
      "keeper_owner_registry: turn broadcast notification failed: %s"
      (Printexc.to_string exn)
;;

let quarantine_faulted_owner pool ~keeper_name faulted_owner exn =
  (* Yield onto a fresh daemon fiber so we never re-enter [pool.owners_mu]
     synchronously if a fault ever occurs during startup. *)
  if not (Atomic.get pool.stopping)
  then
    try
      Eio.Switch.check pool.sw;
      Eio.Fiber.fork_daemon ~sw:pool.sw (fun () ->
        (try
           Eio.Fiber.yield ();
           let detail =
             Printf.sprintf "keeper bulkhead fault: %s" (Printexc.to_string exn)
           in
           let quarantined_hook =
             Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
               match Hashtbl.find_opt pool.owners keeper_name with
               | Some current when current == faulted_owner ->
                 let hook = Hashtbl.find_opt pool.projection_hooks keeper_name in
                 Hashtbl.remove pool.owners keeper_name;
                 Hashtbl.remove pool.projection_hooks keeper_name;
                 Hashtbl.replace pool.unavailable keeper_name detail;
                 refresh_owner_handles pool;
                 Some hook
               | Some _ | None -> None)
           in
           match quarantined_hook with
           | None -> ()
           | Some hook ->
             remove_projection_hook_opt hook;
             Keeper_owner_projection.remove
               ~base_path:pool.config.base_path
               ~keeper_name
               faulted_owner;
             safe_broadcast_changed ~keeper_name
         with
         | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
         | cleanup_exn ->
           Log.Keeper.error ~keeper_name
             "keeper_owner_registry: failed to quarantine faulted keeper: %s"
             (Printexc.to_string cleanup_exn));
        `Stop_daemon)
    with
    | Eio.Cancel.Cancelled _ as exn ->
      (match Eio.Switch.check pool.sw with
       | () -> raise exn
       | exception (Eio.Cancel.Cancelled _ | Invalid_argument _) -> ())
    | Invalid_argument _ -> ()
;;

let start_owner pool ~keeper_name ~initial_meta =
  match prepare_operation_store_path pool keeper_name with
  | Error _ as error -> error
  | Ok operation_store_path ->
    (match
       Keeper_owner.start_supervised
         ~on_bulkhead_fault:(quarantine_faulted_owner pool ~keeper_name)
         ~stored_answer:
           (Keeper_chat_stored_answer.hand_over ~base_path:pool.config.base_path ~keeper_name)
         ~sw:pool.sw
         ~base_path:pool.config.base_path
         ~store:(store_for pool keeper_name)
         ~operation_store_path
         ~session_root:(Keeper_fs.session_store_path pool.config)
         (* NDT-OK: wall time is injected once at the Owner persistence boundary. *)
         ~now:Unix.gettimeofday
         ~operation_runner:pool.operation_runner
         ~keeper_name
         ~initial_meta
     with
     | Error _ as error -> error
     | Ok owner ->
       (try
          record_failed_operations pool ~keeper_name owner;
          Ok owner
        with
        | exn ->
          let bt = Printexc.get_raw_backtrace () in
          (try
             Eio.Cancel.protect (fun () ->
               ignore
                 (Keeper_owner.begin_stopping owner : (unit, Keeper_owner_error.error) result))
           with
           | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as stop_exn ->
             raise stop_exn
           | stop_exn ->
             Log.Keeper.error ~keeper_name
               "keeper_owner_registry: failed to stop owner after failed-operation projection error: %s"
               (Printexc.to_string stop_exn));
          Printexc.raise_with_backtrace exn bt))
;;

type restart_completion_error =
  | Restart_inventory_stopping
  | Restart_owner_unavailable
  | Restart_child_active of Keeper_owner_error.error

let settle_restart_owner pool ~journal_terminal ~keeper_name owner =
  if Atomic.get pool.stopping then Error Restart_inventory_stopping
  else
    let session_root = Keeper_fs.session_store_path pool.config in
    match Keeper_owner.complete_restart_settlement owner ~prior_writers:pool.prior_writers
        ~journal_terminal:(journal_terminal ~keeper_name ~session_root) with
    | Ok failed ->
      (match failed with
       | [] -> ()
       | _ :: _ -> record_failed_operation_rows pool ~keeper_name failed);
      Ok ()
    | Error error ->
      (* The failed startup actor closes its Store. Preserve the existing child
         drain before removing its receipt lookup from the registry. *)
      ignore (Keeper_owner.begin_stopping owner : (unit, Keeper_owner_error.error) result);
      if Option.is_some (Keeper_owner.turn_in_flight owner)
      then Error (Restart_child_active error)
      else (
        let detail = Keeper_owner_error.error_to_string error in
        let removed_hook =
          Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
            match Hashtbl.find_opt pool.owners keeper_name with
            | Some current when current == owner ->
              let hook = Hashtbl.find_opt pool.projection_hooks keeper_name in
              Hashtbl.remove pool.owners keeper_name;
              Hashtbl.remove pool.projection_hooks keeper_name;
              Hashtbl.replace pool.unavailable keeper_name detail;
              refresh_owner_handles pool;
              Some hook
            | Some _ | None -> None)
        in
        (match removed_hook with
         | None -> ()
         | Some hook ->
           remove_projection_hook_opt hook;
           Keeper_owner_projection.remove
             ~base_path:pool.config.base_path
             ~keeper_name
             owner);
        Log.Keeper.error ~keeper_name "restart settlement unavailable: %s" detail;
        safe_broadcast_changed ~keeper_name;
        Error Restart_owner_unavailable)
;;

let complete_registered_restart pool ~keeper_name owner =
  (* Reader installation and registration use the same mutex. If the reader
     is absent, the first completion snapshot must include this handle. If it
     is present, complete outside the lock before returning it to creation. *)
  let reader = Eio.Mutex.use_ro pool.owners_mu (fun () -> pool.restart_journal_reader) in
  match reader with
  | None -> if Atomic.get pool.stopping then Error Inventory_stopping else Ok owner
  | Some journal_terminal ->
    (match settle_restart_owner pool ~journal_terminal ~keeper_name owner with
     | Ok () -> if Atomic.get pool.stopping then Error Inventory_stopping else Ok owner
     | Error Restart_inventory_stopping -> Error Inventory_stopping
     | Error Restart_owner_unavailable -> Error (Owner_unavailable keeper_name)
     | Error (Restart_child_active error) -> Error (Owner_initialization_failed error))
;;

(* [pool.owners_mu] only protects fast, non-raising in-memory table lookups and
   swaps. Running [start_owner], [Eio.Switch.on_release_cancellable], projection
   registration, or broadcast inside [Eio.Mutex.use_rw] would permanently poison
   [pool.owners_mu] on any non-cancellation exception or switch-finish race,
   bricking every Keeper in the workspace. Concurrent starters for the same
   keeper coalesce on a per-keeper [Eio.Promise.t] in [pool.starting]. *)
let ensure_owner_in_pool pool ~keeper_name ~initial_meta =
  if Atomic.get pool.stopping
  then Error Inventory_stopping
  else
    let decision =
      Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
        if Atomic.get pool.stopping
        then `Failed Inventory_stopping
        else
          match Hashtbl.find_opt pool.owners keeper_name with
          | Some owner -> `Existing owner
          | None ->
            (match Hashtbl.find_opt pool.starting keeper_name with
             | Some promise -> `Wait promise
             | None ->
               (match Hashtbl.find_opt pool.unavailable keeper_name with
                | Some _ -> `Failed (Owner_unavailable keeper_name)
                | None ->
                  let promise, resolver = Eio.Promise.create () in
                  Hashtbl.replace pool.starting keeper_name promise;
                  `Start (promise, resolver))))
    in
    let installed =
      match decision with
      | `Failed error -> Error error
      | `Existing owner -> Ok owner
      | `Wait promise -> Eio.Promise.await promise
      | `Start (promise, resolver) ->
        let resolved = ref false in
        let started_owner = ref None in
        let installed_hook = ref None in
        let resolve_once result =
          if not !resolved
          then (
            resolved := true;
            Eio.Promise.resolve resolver result)
        in
        let remove_starting_if_mine () =
          Eio.Cancel.protect (fun () ->
            Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
              match Hashtbl.find_opt pool.starting keeper_name with
              | Some current when current == promise ->
                Hashtbl.remove pool.starting keeper_name
              | Some _ | None -> ()))
        in
        let rollback_uncommitted_owner () =
          Eio.Cancel.protect (fun () ->
            (match !installed_hook with
             | Some hook ->
               installed_hook := None;
               (try remove_projection_hook_opt (Some hook) with
                | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
                  raise exn
                | cleanup_exn ->
                  Log.Keeper.error ~keeper_name
                    "keeper_owner_registry: failed to remove projection hook during rollback: %s"
                    (Printexc.to_string cleanup_exn))
             | None -> ());
            match !started_owner with
            | Some owner ->
              started_owner := None;
              (try
                 Keeper_owner_projection.remove
                   ~base_path:pool.config.base_path
                   ~keeper_name
                   owner
               with
               | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
                 raise exn
               | cleanup_exn ->
                 Log.Keeper.error ~keeper_name
                   "keeper_owner_registry: failed to remove owner projection during rollback: %s"
                   (Printexc.to_string cleanup_exn));
              (try
                 ignore (Keeper_owner.begin_stopping owner : (unit, Keeper_owner_error.error) result)
               with
               | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
                 raise exn
               | cleanup_exn ->
                 Log.Keeper.error ~keeper_name
                   "keeper_owner_registry: failed to stop rolled-back owner: %s"
                   (Printexc.to_string cleanup_exn))
            | None -> ())
        in
        let startup_error_of_exn detail =
          if Atomic.get pool.stopping
          then Inventory_stopping
          else Owner_initialization_failed (Keeper_owner_error.Store_unavailable detail)
        in
        let finalize_failure err =
          Fun.protect
            ~finally:(fun () ->
              Fun.protect
                ~finally:(fun () -> resolve_once (Error err))
                remove_starting_if_mine)
            rollback_uncommitted_owner
        in
        Fun.protect
          ~finally:(fun () ->
            if not !resolved
            then finalize_failure (startup_error_of_exn "owner startup aborted"))
          (fun () ->
             let started =
               try
                 match start_owner pool ~keeper_name ~initial_meta with
                 | Ok owner ->
                   started_owner := Some owner;
                   Ok owner
                 | Error error ->
                   let err = Owner_initialization_failed error in
                   finalize_failure err;
                   Error err
               with
               | Eio.Cancel.Cancelled _ as exn ->
                 finalize_failure (startup_error_of_exn "owner startup cancelled");
                 raise exn
               | (Out_of_memory | Stack_overflow | Sys.Break) as exn ->
                 finalize_failure (startup_error_of_exn (Printexc.to_string exn));
                 raise exn
               | exn ->
                 let err = startup_error_of_exn (Printexc.to_string exn) in
                 finalize_failure err;
                 Error err
             in
             match started with
             | Error _ as error -> error
             | Ok owner ->
               if Atomic.get pool.stopping
               then (
                 finalize_failure Inventory_stopping;
                 Error Inventory_stopping)
               else (
                 let hooked =
                   try
                     Keeper_owner_projection.install
                       ~base_path:pool.config.Workspace.base_path
                       ~keeper_name
                       owner;
                     let hook =
                       Eio.Switch.on_release_cancellable pool.sw (fun () ->
                         Keeper_owner_projection.remove
                           ~base_path:pool.config.base_path
                           ~keeper_name
                           owner)
                     in
                     installed_hook := Some hook;
                     Ok hook
                   with
                   | Eio.Cancel.Cancelled _ as exn ->
                     finalize_failure
                       (startup_error_of_exn "owner projection registration cancelled");
                     raise exn
                   | (Out_of_memory | Stack_overflow | Sys.Break) as exn ->
                     finalize_failure (startup_error_of_exn (Printexc.to_string exn));
                     raise exn
                   | exn ->
                     let err = startup_error_of_exn (Printexc.to_string exn) in
                     finalize_failure err;
                     Error err
                 in
                 match hooked with
                 | Error _ as error -> error
                 | Ok hook ->
                   let committed =
                     Eio.Cancel.protect (fun () ->
                       Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
                         (match Hashtbl.find_opt pool.starting keeper_name with
                          | Some current when current == promise ->
                            Hashtbl.remove pool.starting keeper_name
                          | Some _ | None -> ());
                         if Atomic.get pool.stopping
                         then Error Inventory_stopping
                         else (
                           let prev_hook =
                             Hashtbl.find_opt pool.projection_hooks keeper_name
                           in
                           Hashtbl.replace pool.owners keeper_name owner;
                           Hashtbl.replace pool.projection_hooks keeper_name hook;
                           refresh_owner_handles pool;
                           started_owner := None;
                           installed_hook := None;
                           Ok prev_hook)))
                   in
                   (match committed with
                    | Error err ->
                      finalize_failure err;
                      Error err
                    | Ok prev_hook ->
                      resolve_once (Ok owner);
                      remove_projection_hook_opt prev_hook;
                      safe_broadcast_changed ~keeper_name;
                      Ok owner)))
    in
    match installed with
    | Error _ as error -> error
    | Ok owner -> complete_registered_restart pool ~keeper_name owner
;;

let ensure_in_pool pool meta =
  ensure_owner_in_pool pool ~keeper_name:meta.Keeper_meta_contract.name ~initial_meta:(Some meta)
;;

let ensure_empty_in_pool pool keeper_name =
  ensure_owner_in_pool pool ~keeper_name ~initial_meta:None
;;

let install_named ~sw ~operation_runner config names =
  let base_path = pool_key config.Workspace.base_path in
  let names =
    List.filter
      (fun keeper_name -> not (Keeper_own_process.runs_already ~base_path ~keeper_name))
      names
  in
  let metas, unavailable = load config names in
  let installed =
    Stdlib.Mutex.protect pools_mu (fun () ->
      if Hashtbl.mem pools base_path
      then None
      else (
        let prior_writers =
          if Hashtbl.mem installed_base_paths base_path
          then Keeper_owner.Prior_writers_unproven
          else (
            Hashtbl.replace installed_base_paths base_path ();
            Keeper_owner.Prior_writers_exited)
        in
        let pool =
          { config
          ; sw
          ; owners = Hashtbl.create (max 16 (List.length metas))
          ; unavailable = Hashtbl.of_seq (List.to_seq unavailable)
          ; starting = Hashtbl.create 16
          ; projection_hooks = Hashtbl.create (max 16 (List.length metas))
          ; owners_mu = Eio.Mutex.create ()
          ; owner_handles = Atomic.make []
          ; stopping = Atomic.make false
          ; operation_runner
          ; restart_journal_reader = None
          ; prior_writers
          }
        in
        Hashtbl.add pools base_path pool;
        Some pool))
  in
  match installed with
  | None -> Error (Inventory_already_installed base_path)
  | Some pool -> (
    Eio.Switch.on_release sw (fun () ->
      Atomic.set pool.stopping true;
      Stdlib.Mutex.protect pools_mu (fun () ->
        match Hashtbl.find_opt pools base_path with
        | Some current when current == pool -> Hashtbl.remove pools base_path
        | Some _ | None -> ()));
    let rec start_all count = function
      | [] -> Ok count
      | meta :: rest ->
        (* One owner at a time: each one tells the startup watchdog that the
           boot is moving, so a long history of Keepers is not mistaken for
           a hang. *)
        Startup_progress.beat ();
        (match ensure_in_pool pool meta with
         | Ok _ -> start_all (count + 1) rest
         | Error (Owner_initialization_failed error) ->
           let detail = Keeper_owner_error.error_to_string error in
           Log.Keeper.error
             "keeper_owner: owner unavailable keeper=%s error=%s"
             meta.name
             detail;
           Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
             Hashtbl.replace pool.unavailable meta.name detail);
           safe_broadcast_changed ~keeper_name:meta.name;
           start_all count rest
         | Error Inventory_stopping ->
           Error
             (Inventory_load_failed
                { keeper_name = Some meta.name
                ; detail = "root switch stopped during owner installation"
                })
         | Error
             ( Inventory_not_installed _ | Owner_not_found _ | Owner_unavailable _
             | Own_process_refused _ ) ->
           Error
             (Inventory_load_failed
                { keeper_name = Some meta.name
                ; detail = "owner inventory installation invariant failed"
                }))
    in
    start_all 0 metas)
;;

let install_from_store ~sw ~operation_runner config =
  match Keeper_meta_store.keeper_names_result config with
  | Error detail -> Error (Inventory_load_failed { keeper_name = None; detail })
  | Ok names -> install_named ~sw ~operation_runner config names
;;

let install_one_from_store ~sw ~operation_runner ~keeper_name config =
  install_named ~sw ~operation_runner config [ keeper_name ]
;;

(* Why a caller looks the inventory up. [begin_stopping_all] raises the stop
   flag before it asks each owner to stop, and from then on every [Admission]
   lookup fails with [Inventory_stopping]. An installed owner still drains its
   running child while it stops. A call the stop cuts keeps its journal open
   and gets no terminal ([Keeper_owner_signals.is_server_stop]). A call that
   ended just before the stop still has its last checkpoint and terminal to
   record, and [Native_call_receipt] lets the child read its native call and
   record both in the owner it runs under. When the child ends, the owner
   settles the operation from that receipt, or leaves it Running when the call
   is still open. A child whose answer is
   already delivered reads its own operation the same way, to report how it
   ended ([operation_of_draining_child]). The owner answers these
   commands while it stops and refuses new work on its own. *)
type lookup_purpose =
  | Admission
  | Native_call_receipt

let find_pool_key ~purpose base_path =
  Stdlib.Mutex.protect pools_mu (fun () ->
    match Hashtbl.find_opt pools base_path with
    | None -> Error (Inventory_not_installed base_path)
    | Some pool when Atomic.get pool.stopping ->
      (match purpose with
       | Admission -> Error Inventory_stopping
       | Native_call_receipt -> Ok pool)
    | Some pool -> Ok pool)
;;

let find_pool ~purpose base_path = find_pool_key ~purpose (pool_key base_path)

let find_owner_in_pool pool keeper_name =
  Eio.Mutex.use_ro pool.owners_mu (fun () ->
    match Hashtbl.find_opt pool.owners keeper_name with
    | Some owner -> Ok owner
    | None ->
      (match Hashtbl.find_opt pool.unavailable keeper_name with
       | Some _ -> Error (Owner_unavailable keeper_name)
       | None -> Error (Owner_not_found keeper_name)))
;;

let find_owner ~purpose ~base_path ~keeper_name =
  Result.bind (find_pool ~purpose base_path) (fun pool -> find_owner_in_pool pool keeper_name)
;;

type seat =
  | Here of Keeper_owner.t
  | Elsewhere of Keeper_own_process.t

let find_seat ~purpose ~base_path ~keeper_name =
  match Keeper_own_process.find ~base_path ~keeper_name with
  | Some process -> Ok (Elsewhere process)
  | None ->
    find_owner ~purpose ~base_path ~keeper_name |> Result.map (fun owner -> Here owner)
;;

type process_refusal =
  | Refused of command_error
  | Ask_again  (** The process ended without it, and the Keeper is back. *)

let command_process ~keeper_name (process : Keeper_own_process.t) command =
  match process.command command with
  | Ok _ as accepted -> accepted
  | Error (Rejected error) -> Error (Refused (Command_rejected error))
  | Error (Not_taken detail) ->
    Error (Refused (Command_lookup_failed (Own_process_refused { keeper_name; detail })))
  | Error Ended_without_it ->
    Eio.Promise.await process.given_back;
    Error Ask_again
;;

let or_again again = function
  | Ok _ as accepted -> accepted
  | Error (Refused error) -> Error error
  | Error Ask_again -> again ()
;;

let get ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok (Here owner) -> Ok owner
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    Error
      (Own_process_refused
         { keeper_name; detail = "its Owner is not in this process" })
;;

(* A read of the operation store. The Owner of a Keeper in this process answers
   in its mailbox, after the writes asked before; the store of a Keeper that
   runs in its own is read from the file. *)
let read_operations ~purpose ~base_path ~keeper_name ~label read =
  match find_seat ~purpose ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Here owner) ->
    Keeper_owner.read_operations owner ~label read
    |> Result.map_error (fun error -> Command_rejected error)
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    (match find_pool ~purpose base_path with
     | Error error -> Error (Command_lookup_failed error)
     | Ok pool ->
       let path = operation_store_path pool keeper_name in
       Keeper_operation_inventory.run_operation_store ~label (fun () ->
         Keeper_chat_operation_store.read_file ~path read)
       |> Result.map_error (fun error ->
         Command_rejected (Keeper_owner_error.owner_error_of_operation_error error)))
;;

(* The operation a process has just changed. *)
let operation_after ~base_path ~keeper_name operation_id =
  match
    read_operations ~purpose:Admission ~base_path ~keeper_name
      ~label:"read the operation its process changed" (fun store ->
        Keeper_chat_operation_store.get store operation_id)
  with
  | Error _ as error -> error
  | Ok (Some operation) -> Ok operation
  | Ok None ->
    Error
      (Command_rejected
         (Keeper_owner_error.Operation_rejected
            (Keeper_chat_operation_store.Unknown_operation operation_id)))
;;

(* {1 Handover}

   One process at a time holds a Keeper. The server has its Owner until the
   Keeper's own process is to run, and again once that process has ended. *)

let rec hand_over ~base_path ~keeper_name process =
  match find_pool ~purpose:Admission base_path with
  | Error _ as error -> error
  | Ok pool ->
    let taken =
      Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
        match Hashtbl.find_opt pool.starting keeper_name with
        | Some starting -> `Wait starting
        | None ->
          let owner = Hashtbl.find_opt pool.owners keeper_name in
          let hook = Hashtbl.find_opt pool.projection_hooks keeper_name in
          Hashtbl.remove pool.owners keeper_name;
          Hashtbl.remove pool.projection_hooks keeper_name;
          Keeper_own_process.holds_keeper process ~base_path ~keeper_name;
          refresh_owner_handles pool;
          `Taken (owner, hook))
    in
    (match taken with
     | `Wait starting ->
       ignore (Eio.Promise.await starting : (Keeper_owner.t, lookup_error) result);
       hand_over ~base_path ~keeper_name process
     | `Taken (owner, hook) ->
       remove_projection_hook_opt hook;
       Option.iter
         (fun owner ->
            (match Keeper_owner.begin_stopping owner with
             | Ok () -> ()
             | Error error ->
               Log.Keeper.error ~keeper_name "the Owner handed over did not stop cleanly: %s"
                 (Keeper_owner_error.error_to_string error));
            Keeper_owner_projection.remove ~base_path:pool.config.base_path ~keeper_name owner)
         owner;
       safe_broadcast_changed ~keeper_name;
       Ok ())
;;

(* While a process holds the Keeper, a shutdown is reserved in the intake fence
   alone, and the Owner that is opened after it learns it from there. *)
let reserve_fenced_shutdown ~base_path ~keeper_name owner =
  match Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name with
  | None -> Ok ()
  | Some operation_id ->
    (match Keeper_owner.restore_shutdown owner ~operation_id with
     | Ok (Shutdown_restored | Shutdown_already_restored) -> Ok ()
     | Ok (Shutdown_restore_conflict other) ->
       Error
         (Printf.sprintf "shutdown %s is reserved in its owner, %s in the intake fence"
            (Keeper_shutdown_types.Operation_id.to_string other)
            (Keeper_shutdown_types.Operation_id.to_string operation_id))
     | Error error -> Error (Keeper_owner_error.error_to_string error))
;;

let open_here ~base_path ~keeper_name =
  match find_pool ~purpose:Admission base_path with
  | Error error -> Error (lookup_error_to_string error)
  | Ok pool ->
    (match Keeper_meta_store.read_meta pool.config keeper_name with
     | Error detail -> Error detail
     | Ok None -> Ok ()
     | Ok (Some meta) ->
       let open Result.Syntax in
       let* owner = ensure_in_pool pool meta |> Result.map_error lookup_error_to_string in
       let* () = reserve_fenced_shutdown ~base_path ~keeper_name owner in
       complete_registered_restart pool ~keeper_name owner
       |> Result.map (fun (_ : Keeper_owner.t) -> ())
       |> Result.map_error lookup_error_to_string)
;;

let take_back ~base_path ~keeper_name process =
  Fun.protect
    ~finally:(fun () -> Keeper_own_process.gave_keeper_back process ~base_path ~keeper_name)
    (fun () -> open_here ~base_path ~keeper_name)
;;

type observation =
  { stopping : bool
  ; meta : Keeper_meta_contract.keeper_meta option
  ; operations : Keeper_operation_inventory.operation_projection
  ; chat_control_token : string
  ; meta_write_unsettled : bool
  ; turn_in_flight : Keeper_turn_slot.turn_in_flight option
  ; shutdown_operation_id : Keeper_shutdown_types.Operation_id.t option
  }

let observe ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok (Here owner) ->
    let { Keeper_owner_reducer.meta; stopping; _ } = Keeper_owner.projection owner in
    Ok
      { stopping
      ; meta
      ; chat_control_token = Keeper_owner.chat_control_token owner
      ; meta_write_unsettled = Keeper_owner.meta_write_unsettled owner
      ; operations = Keeper_owner.operation_projection owner
      ; turn_in_flight = Keeper_owner.turn_in_flight owner
      ; shutdown_operation_id = Keeper_owner.shutdown_operation_id owner
      }
  | Ok (Elsewhere process) ->
    (match process.observation () with
     | None -> Error (Own_process_refused { keeper_name; detail = "it is starting" })
     | Some
         { operations
         ; turn_in_flight
         ; chat_control_token
         ; meta_write_unsettled
         ; phase = _
         ; conditions = _
         } ->
       Ok
         { stopping = false
         ; meta =
             Keeper_registry.get ~base_path keeper_name
             |> Option.map (fun (entry : Keeper_registry.registry_entry) -> entry.meta)
         ; operations
         ; turn_in_flight
         ; chat_control_token
         ; meta_write_unsettled
         ; shutdown_operation_id =
             Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name
         })
;;

let observed_busy { turn_in_flight; operations; _ } =
  Option.is_some turn_in_flight || operations.queued_count > 0
;;

let clear_unavailable ~base_path ~keeper_name =
  match find_pool ~purpose:Admission base_path with
  | Error _ as error -> error
  | Ok pool ->
    let cleared =
      Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
        if Hashtbl.mem pool.unavailable keeper_name
        then (
          Hashtbl.remove pool.unavailable keeper_name;
          true)
        else false)
    in
    if cleared then safe_broadcast_changed ~keeper_name;
    Ok cleared
;;

let complete_restart_settlements ~base_path ~journal_terminal =
  let unavailable detail = Error (Inventory_load_failed { keeper_name = None; detail }) in
  match find_pool ~purpose:Admission base_path with
  | Error error -> unavailable (lookup_error_to_string error)
  | Ok pool ->
    let owners = Eio.Mutex.use_rw ~protect:true pool.owners_mu (fun () ->
      pool.restart_journal_reader <- Some journal_terminal;
      Hashtbl.to_seq pool.owners |> List.of_seq
      |> List.sort (fun (left, _) (right, _) -> String.compare left right)) in
    let rec complete count = function
      | [] -> Ok count
      | (keeper_name, owner) :: rest ->
        Startup_progress.beat ();
        (match settle_restart_owner pool ~journal_terminal ~keeper_name owner with
         | Ok () -> complete (count + 1) rest
         | Error Restart_inventory_stopping -> unavailable "inventory stopped during restart settlement"
         | Error Restart_owner_unavailable -> complete count rest
         | Error (Restart_child_active _) ->
           Error (Inventory_load_failed
             { keeper_name = Some keeper_name
             ; detail = "startup settlement refused while an Owner child remains active" }))
    in
    complete 0 owners
;;

let operation_projection ~base_path ~keeper_name =
  observe ~base_path ~keeper_name |> Result.map (fun observed -> observed.operations)
;;

let rec wake_operation_drain ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere process) ->
    command_process ~keeper_name process Wake_operation_drain
    |> or_again (fun () -> wake_operation_drain ~base_path ~keeper_name)
  | Ok (Here owner) ->
    Keeper_owner.wake_operation_drain owner
    |> Result.map_error (fun error -> Command_rejected error)
;;

let shutdown_operation_id ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    Ok (Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name)
  | Ok (Here owner) -> Ok (Keeper_owner.shutdown_operation_id owner)
;;

let shutdown_fence_error detail =
  Command_rejected
    (Keeper_owner_error.Store_unavailable ("shutdown intake fence conflict: " ^ detail))
;;

let begin_shutdown ~base_path ~keeper_name ~operation_id =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere process) ->
    let in_flight =
      Option.bind (process.observation ())
        (fun (observed : Keeper_own_process.observation) -> observed.turn_in_flight)
    in
    (match Keeper_shutdown_intake_fence.begin_shutdown ~base_path ~keeper_name ~operation_id with
     | Reserved { operation_id } ->
       Ok (Keeper_turn_slot.Shutdown_reserved { operation_id; in_flight })
     | Already_reserved { operation_id } ->
       Ok (Shutdown_already_reserved { operation_id; in_flight }))
  | Ok (Here owner) ->
    Eio.Cancel.protect (fun () ->
      match Keeper_owner.begin_shutdown owner ~operation_id with
      | Error error -> Error (Command_rejected error)
      | Ok owner_result ->
        let owner_id =
          match owner_result with
          | Keeper_turn_slot.Shutdown_reserved reservation
          | Keeper_turn_slot.Shutdown_already_reserved reservation ->
            reservation.operation_id
        in
        let fence_result =
          Keeper_shutdown_intake_fence.begin_shutdown
            ~base_path
            ~keeper_name
            ~operation_id:owner_id
        in
        let fence_id =
          match fence_result with
          | Keeper_shutdown_intake_fence.Reserved reservation
          | Keeper_shutdown_intake_fence.Already_reserved reservation ->
            reservation.operation_id
        in
        if Keeper_shutdown_types.Operation_id.equal owner_id fence_id
        then Ok owner_result
        else
          Error
            (shutdown_fence_error
               (Printf.sprintf
                  "keeper=%s owner=%s intake=%s"
                  keeper_name
                  (Keeper_shutdown_types.Operation_id.to_string owner_id)
                  (Keeper_shutdown_types.Operation_id.to_string fence_id))))
;;

let rollback_shutdown ~base_path ~keeper_name ~operation_id =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    (match
       Keeper_shutdown_intake_fence.rollback_shutdown ~base_path ~keeper_name ~operation_id
     with
     | Rolled_back -> Ok Keeper_turn_slot.Shutdown_rolled_back
     | Not_reserved -> Ok Shutdown_not_reserved
     | Reserved_by_other other -> Ok (Shutdown_reserved_by_other other))
  | Ok (Here owner) ->
    Eio.Cancel.protect (fun () ->
      match
        Keeper_shutdown_intake_fence.rollback_shutdown
          ~base_path
          ~keeper_name
          ~operation_id
      with
      | Keeper_shutdown_intake_fence.Reserved_by_other existing ->
        Error
          (shutdown_fence_error
             (Printf.sprintf
                "keeper=%s rollback_owner=%s intake_owner=%s"
                keeper_name
                (Keeper_shutdown_types.Operation_id.to_string operation_id)
                (Keeper_shutdown_types.Operation_id.to_string existing)))
      | Keeper_shutdown_intake_fence.Rolled_back
      | Keeper_shutdown_intake_fence.Not_reserved ->
        Keeper_owner.rollback_shutdown owner ~operation_id
        |> Result.map_error (fun error -> Command_rejected error))
;;

(* A Keeper that is stored and has no Owner is the one a server before this one
   left in a process: installing opens every other one. *)
let left_in_its_process ~base_path ~keeper_name =
  match find_pool ~purpose:Admission base_path with
  | Error error -> Error (Command_lookup_failed error)
  | Ok pool ->
    Keeper_meta_store.read_meta pool.config keeper_name
    |> Result.map Option.is_some
    |> Result.map_error (fun detail -> Command_rejected (Keeper_owner_error.Store_unavailable detail))
;;

let rec restore_shutdown ~base_path ~keeper_name ~operation_id =
  let in_the_fence_alone () =
    match
      Keeper_shutdown_intake_fence.restore_shutdown ~base_path ~keeper_name ~operation_id
    with
    | Restored -> Ok Keeper_turn_slot.Shutdown_restored
    | Already_restored -> Ok Shutdown_already_restored
    | Restore_conflict other -> Ok (Shutdown_restore_conflict other)
  in
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error (Owner_not_found _ as error) ->
    (match left_in_its_process ~base_path ~keeper_name with
     | Error _ as error -> error
     | Ok false -> Error (Command_lookup_failed error)
     | Ok true ->
       let restored = in_the_fence_alone () in
       (* Its Owner may have been opened before the fence was written. *)
       (match find_seat ~purpose:Admission ~base_path ~keeper_name with
        | Ok (Here _) -> restore_shutdown ~base_path ~keeper_name ~operation_id
        | Ok (Elsewhere _) | Error _ -> restored))
  | Error
      (( Inventory_not_installed _ | Owner_unavailable _ | Own_process_refused _
       | Owner_initialization_failed _ | Inventory_stopping ) as error) ->
    Error (Command_lookup_failed error)
  | Ok (Elsewhere (_ : Keeper_own_process.t)) -> in_the_fence_alone ()
  | Ok (Here owner) ->
    Eio.Cancel.protect (fun () ->
      match
        Keeper_shutdown_intake_fence.restore_shutdown
          ~base_path
          ~keeper_name
          ~operation_id
      with
      | Keeper_shutdown_intake_fence.Restore_conflict existing ->
        Error
          (shutdown_fence_error
             (Printf.sprintf
                "keeper=%s restore_owner=%s intake_owner=%s"
                keeper_name
                (Keeper_shutdown_types.Operation_id.to_string operation_id)
                (Keeper_shutdown_types.Operation_id.to_string existing)))
      | Keeper_shutdown_intake_fence.Restored
      | Keeper_shutdown_intake_fence.Already_restored ->
        Keeper_owner.restore_shutdown owner ~operation_id
        |> Result.map_error (fun error -> Command_rejected error))
;;

let operation_id_label = function
  | None -> "none"
  | Some operation_id -> Keeper_shutdown_types.Operation_id.to_string operation_id
;;

(* The Owner and the intake fence each name the shutdown operation that holds
   the Keeper's admission, and a handoff moves both or neither. The fence moves
   first: it is the step that refuses when another operation holds it, and
   putting it back is one compare-and-set under the slot mutex that never
   waits. Putting the Owner back would be another mailbox request, which a
   closed Owner refuses. Moving the Owner first leaves Owner=B and intake=C on
   an intake conflict, and no retry of A -> B can repair that because the
   Owner no longer names A (#28637).

   The two writes are still two steps, and no lock spans them. While the Owner
   request is queued, another writer sees the fence moved and the Owner not
   yet: [begin_shutdown] re-installs the Owner's operation into a fence this
   call opened, the same window [rollback_shutdown] has. A put-back that finds
   the slot moved leaves it and names both values. Both records live only in
   memory: a process exit drops them together, and boot recovery restores them
   from the durable shutdown records. *)
let transition_shutdown
      ~base_path
      ~keeper_name
      ~from_operation_id
      ~to_operation_id
  =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    (match
       Keeper_shutdown_intake_fence.transition_shutdown ~base_path ~keeper_name
         ~from_operation_id ~to_operation_id
     with
     | Transition_applied { previous = _ } -> Ok Keeper_turn_slot.Shutdown_transition_applied
     | Transition_already_applied -> Ok Shutdown_transition_already_applied
     | Transition_reserved_by_other other -> Ok (Shutdown_transition_reserved_by_other other))
  | Ok (Here owner) ->
    Eio.Cancel.protect (fun () ->
      let handoff_conflict ~owner ~intake =
        shutdown_fence_error
          (Printf.sprintf
             "keeper=%s handoff=%s->%s owner=%s intake=%s"
             keeper_name
             (Keeper_shutdown_types.Operation_id.to_string from_operation_id)
             (operation_id_label to_operation_id)
             owner
             intake)
      in
      (* [put_fence_back] answers what the fence holds after it ran: [Ok] when
         that is the state before this call, [Error] when another writer moved
         it in between. *)
      let move_owner ~put_fence_back =
        let refused ~owner_refusal ~error_after_put_back =
          match put_fence_back () with
          | Ok intake_id -> Error (error_after_put_back ~intake_id)
          | Error intake_id ->
            Error
              (handoff_conflict
                 ~owner:owner_refusal
                 ~intake:
                   (Printf.sprintf
                      "%s (moved by another writer during the handoff)"
                      (operation_id_label intake_id)))
        in
        match
          Keeper_owner.transition_shutdown owner ~from_operation_id ~to_operation_id
        with
        | Ok
            (( Keeper_turn_slot.Shutdown_transition_applied
             | Keeper_turn_slot.Shutdown_transition_already_applied ) as moved) ->
          Ok moved
        | Ok (Keeper_turn_slot.Shutdown_transition_reserved_by_other owner_id) ->
          (* The fence named [from_operation_id], the successor or nobody, so
             the two records disagree. Nothing is released. *)
          refused
            ~owner_refusal:(Keeper_shutdown_types.Operation_id.to_string owner_id)
            ~error_after_put_back:(fun ~intake_id ->
              handoff_conflict
                ~owner:(Keeper_shutdown_types.Operation_id.to_string owner_id)
                ~intake:(operation_id_label intake_id))
        | Error error ->
          refused
            ~owner_refusal:(Keeper_owner_error.error_to_string error)
            ~error_after_put_back:(fun ~intake_id:_ -> Command_rejected error)
      in
      match
        Keeper_shutdown_intake_fence.transition_shutdown
          ~base_path
          ~keeper_name
          ~from_operation_id
          ~to_operation_id
      with
      | Keeper_shutdown_intake_fence.Transition_reserved_by_other intake_id ->
        (* Nothing moved. Another operation holds admission only when the Owner
           names it too. Otherwise [from_operation_id] may still hold the
           Owner, and its caller has to see a failure and retry. *)
        (match Keeper_owner.shutdown_operation_id owner with
         | Some owner_id
           when Keeper_shutdown_types.Operation_id.equal owner_id intake_id ->
           Ok (Keeper_turn_slot.Shutdown_transition_reserved_by_other intake_id)
         | (None | Some _) as owner_id ->
           Error
             (handoff_conflict
                ~owner:(operation_id_label owner_id)
                ~intake:(Keeper_shutdown_types.Operation_id.to_string intake_id)))
      | Keeper_shutdown_intake_fence.Transition_applied { previous } ->
        move_owner ~put_fence_back:(fun () ->
          match
            Keeper_shutdown_intake_fence.revert_transition
              ~base_path
              ~keeper_name
              ~applied:to_operation_id
              ~previous
          with
          | Keeper_shutdown_intake_fence.Reverted -> Ok previous
          | Keeper_shutdown_intake_fence.Revert_conflict current -> Error current)
      | Keeper_shutdown_intake_fence.Transition_already_applied ->
        (* The fence already named the successor; this call wrote nothing to
           it and has nothing to put back. *)
        move_owner ~put_fence_back:(fun () -> Ok to_operation_id))
;;

let rec await_idle_after_shutdown ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere process) ->
    Eio.Promise.await process.given_back;
    await_idle_after_shutdown ~base_path ~keeper_name
  | Ok (Here owner) ->
    (match Keeper_owner.await_idle_after_shutdown owner with
     | Error error -> Error (Command_rejected error)
     | Ok () ->
       Keeper_shutdown_intake_fence.await_idle_after_shutdown
         ~base_path
         ~keeper_name;
       Ok ())
;;

let run_autonomous_turn ~base_path ~keeper_name run =
  match get ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok owner ->
    Keeper_owner.run_autonomous_turn owner run
    |> Result.map_error (fun error -> Command_rejected error)
;;

(* The files of a Keeper belong to the process that holds it. So the process of
   an idle one ends, the Owner that is opened here runs [f], and the process
   starts again when [f] has returned. *)
let rec with_owner_at_rest ?(defer_to_chat = false) ~base_path ~keeper_name ~not_found ~rejected f =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (not_found error)
  | Ok (Here owner) -> f owner
  | Ok (Elsewhere process) ->
    let over, resume = Eio.Promise.create () in
    Fun.protect ~finally:(Eio.Promise.resolve resume) (fun () ->
      match process.rest ~defer_to_chat ~over with
      | Ok block -> Ok (`Busy block)
      | Error Ended_without_it ->
        Eio.Promise.await process.given_back;
        with_owner_at_rest ~defer_to_chat ~base_path ~keeper_name ~not_found ~rejected f
      | Error (Rejected error) -> Error (rejected error)
      | Error (Not_taken detail) ->
        Error (not_found (Own_process_refused { keeper_name; detail })))
;;

let run_maintenance_if_idle ?(defer_to_chat = false) ~base_path ~keeper_name run =
  let rejected error = Command_rejected error in
  with_owner_at_rest ~defer_to_chat ~base_path ~keeper_name ~rejected
    ~not_found:(fun error -> Command_lookup_failed error)
    (fun owner ->
       Keeper_owner.run_maintenance_if_idle ~defer_to_chat owner run
       |> Result.map_error rejected)
;;

let refresh_registry_projection ?lifecycle_token entry meta =
  let result =
    match lifecycle_token with
    | None ->
      Keeper_registry.update_entry_exact entry (fun current -> { current with meta })
    | Some token ->
      Keeper_registry.update_entry_exact_for_lifecycle token entry (fun current ->
        { current with meta })
  in
  match result with
  | Keeper_registry.Exact_updated
  | Keeper_registry.Exact_update_missing
  | Keeper_registry.Exact_update_replaced -> ()
  | Keeper_registry.Exact_update_invalid error ->
    Log.Keeper.warn
      "keeper_owner: committed metadata registry projection rejected keeper=%s error=%s"
      entry.Keeper_registry.name
      (Keeper_registry.registry_entry_validation_error_to_string error)
;;

let read_committed_meta ~base_path ~keeper_name =
  match find_pool_key ~purpose:Admission (Keeper_registry_types.Registry_base_path.to_string base_path) with
  | Error error -> Error (Command_lookup_failed error)
  | Ok pool ->
    Keeper_meta_store.read_effective_meta pool.config keeper_name
    |> Result.map_error (fun detail -> Command_rejected (Keeper_owner_error.Store_unavailable detail))
;;

let committed_meta ~base_path ~keeper_name =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere (_ : Keeper_own_process.t)) ->
    read_committed_meta
      ~base_path:(Keeper_registry_types.Registry_base_path.of_input_exn base_path)
      ~keeper_name
  | Ok (Here owner) ->
    Keeper_owner.exact_projection owner
    |> Result.map (fun (projection : Keeper_owner_reducer.projection) -> projection.meta)
    |> Result.map_error (fun error -> Command_rejected error)
;;

let rec apply_meta_resolved ?lifecycle_token ~base_path ~keeper_name command =
  let seat_authorized =
    Keeper_lifecycle_reservation.with_key_lock_for_base_path
      ~base_path
      ~keeper_name
      (fun () ->
         let seat =
           match Keeper_own_process.find_for_base_path ~base_path ~keeper_name with
           | Some process -> Ok (Elsewhere process)
           | None ->
             Result.bind
               (find_pool_key ~purpose:Admission
                  (Keeper_registry_types.Registry_base_path.to_string base_path))
               (fun pool -> find_owner_in_pool pool keeper_name)
             |> Result.map (fun owner -> Here owner)
         in
         match seat with
         | Error error -> Error (Command_lookup_failed error)
         | Ok seat ->
           (match
              Keeper_lifecycle_reservation.authorize_for_base_path
                ?token:lifecycle_token
                ~base_path
                ~keeper_name
                ()
            with
            | Error reservation -> Error (Command_lifecycle_reserved reservation)
            | Ok () ->
              (match seat with
               | Elsewhere process -> Ok (`Ask process)
               | Here owner ->
                 let observed_entry = Keeper_registry.get_for_base_path ~base_path keeper_name in
                 (match Keeper_owner.apply_meta owner command with
                  | Error error -> Error (Command_rejected error)
                  | Ok meta -> Ok (`Committed (meta, observed_entry))))))
  in
  let refresh meta entry = refresh_registry_projection ?lifecycle_token entry meta in
  match seat_authorized with
  | Error _ as error -> error
  | Ok (`Committed (Some meta, observed_entry)) ->
    Option.iter (refresh meta) observed_entry;
    Ok (Some meta)
  | Ok (`Committed (None, _)) -> Ok None
  | Ok (`Ask process) ->
    (* Outside the lock: what the process says meanwhile is written to the
       Keeper's registry entry under the same lock. *)
    (match command_process ~keeper_name process (Apply_meta command) with
     | Error (Refused error) -> Error error
     | Error Ask_again -> apply_meta_resolved ?lifecycle_token ~base_path ~keeper_name command
     | Ok `Removed -> Ok None
     | Ok `Kept ->
       let committed = read_committed_meta ~base_path ~keeper_name in
       (match committed with
        | Ok (Some meta) ->
          Option.iter (refresh meta) (Keeper_registry.get_for_base_path ~base_path keeper_name)
        | Ok None | Error _ -> ());
       committed)
;;

let apply_meta ?lifecycle_token ~base_path ~keeper_name command =
  apply_meta_resolved ?lifecycle_token
    ~base_path:(Keeper_registry_types.Registry_base_path.of_input_exn base_path)
    ~keeper_name command
;;

let apply_meta_for_base_path ~base_path ~keeper_name command =
  apply_meta_resolved ~base_path ~keeper_name command
;;

(* Admission changes and their exact cancellation capability are serialized by
   the Owner, under the same lifecycle reservation as ordinary Pause/Resume. A
   process that holds the Keeper is asked after the lock is given back, for the
   reason [apply_meta_resolved] gives. *)
let rec with_chat_admission_command ~base_path ~keeper_name ~elsewhere run =
  let result = Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    match find_seat ~purpose:Admission ~base_path ~keeper_name with
    | Error error -> Error (Command_lookup_failed error)
    | Ok seat ->
      match Keeper_lifecycle_reservation.authorize ~base_path ~keeper_name () with
      | Error reservation -> Error (Command_lifecycle_reserved reservation)
      | Ok () ->
        match seat with
        | Elsewhere process -> Ok (`Ask process)
        | Here owner ->
          let entry = Keeper_registry.get ~base_path keeper_name in
          match run owner with
          | Error error -> Error (Command_rejected error)
          | Ok result -> Ok (`Done (result, entry, (Keeper_owner.projection owner).meta))) in
  match result with
  | Error _ as error -> error
  | Ok (`Ask process) ->
    elsewhere process
    |> or_again (fun () -> with_chat_admission_command ~base_path ~keeper_name ~elsewhere run)
  | Ok (`Done (result, entry, meta)) ->
    Option.iter (fun meta -> Option.iter (fun entry -> refresh_registry_projection entry meta) entry) meta;
    Ok result
;;

let pause_observed_turn ~base_path ~keeper_name ~interrupt_token =
  with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun process ->
      command_process ~keeper_name process (Pause_observed_turn interrupt_token))
    (fun owner ->
       Keeper_owner.pause_and_interrupt owner (Keeper_turn_slot.Observed_turn { interrupt_token }))
;;

let pause_running_operation ?expected_control_token ~base_path ~keeper_name operation_id =
  with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun process ->
      command_process ~keeper_name process
        (Pause_running_operation { operation_id; expected_control_token }))
    (fun owner ->
       Keeper_owner.pause_and_interrupt ?expected_control_token owner
         (Keeper_turn_slot.Direct_operation operation_id))
;;

let not_carried ~keeper_name what =
  Error
    (Refused
       (Command_lookup_failed
          (Own_process_refused { keeper_name; detail = what ^ " does not reach its process" })))
;;

let stop_matching_operations ~base_path ~keeper_name ~matches ~authorize =
  let open Result.Syntax in
  let* pending = with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun (_ : Keeper_own_process.t) ->
      not_carried ~keeper_name "the stop of a conversation's operations")
    (fun owner -> Keeper_owner.begin_operation_stop owner ~matches ~authorize) in
  (* A child can need this same lifecycle lock to finish. *)
  Keeper_owner.await_operation_stop pending
  |> Result.map_error (fun error -> Command_rejected error)
;;

let run_next_operation ?(priority_predecessors = []) ~base_path ~keeper_name ~operation_id ~interrupt_token () =
  with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun process ->
      command_process ~keeper_name process
        (Run_next_operation { operation_id; priority_predecessors; interrupt_token }))
    (fun owner ->
       let observed = Option.map (fun interrupt_token ->
         Keeper_turn_slot.Observed_turn { interrupt_token }) interrupt_token in
       Keeper_owner.run_next_operation ~priority_predecessors owner ~operation_id ~observed)
;;

let allocate_turn ~base_path ~keeper_name =
  match
    apply_meta
      ~base_path
      ~keeper_name
      (Keeper_owner_reducer.Allocate_turn
         { updated_at = Keeper_meta_contract.now_iso () })
  with
  | Error _ as error -> error
  | Ok (Some (meta : Keeper_meta_contract.keeper_meta)) -> Ok meta.runtime.last_turn_id
  (* Only [Delete_if_snapshot] commits leave no meta; an allocation over a
     removed meta is the reducer's [Meta_missing]. *)
  | Ok None ->
    Error
      (Command_rejected (Keeper_owner_error.Reducer_rejected Keeper_owner_reducer.Meta_missing))
;;

let commit_turn_runtime ~base_path ~keeper_name ~before ~after =
  match Keeper_owner_reducer.turn_runtime_delta_of_snapshots ~before ~after with
  | Error error -> Error (Command_rejected (Keeper_owner_error.Reducer_rejected error))
  | Ok delta ->
    apply_meta
      ~base_path
      ~keeper_name
      (Keeper_owner_reducer.Commit_turn_runtime delta)
;;

let with_owner_command ~base_path ~keeper_name f =
  match get ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok owner ->
    f owner |> Result.map_error (fun error -> Command_rejected error)
;;

let with_native_call_receipt_command ~base_path ~keeper_name f =
  match find_owner ~purpose:Native_call_receipt ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok owner ->
    f owner |> Result.map_error (fun error -> Command_rejected error)
;;

let direct_checkpoint ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.direct_checkpoint owner ~operation_id)
;;
let defer_direct_checkpoint ~base_path ~keeper_name ~operation_id ~execution_digest ~checkpoint ~receipt_waits =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.defer_direct_checkpoint ~receipt_waits owner ~operation_id ~execution_digest ~checkpoint)
let receipt_arrived ~base_path ~keeper_name ~request_id ~resolution =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.receipt_arrived owner ~request_id ~resolution)
let settle_lost_receipt ~base_path ~keeper_name ~request_id ~retain =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.settle_lost_receipt owner ~request_id ~retain)
let respond_direct_input_wait ~base_path ~keeper_name ~net ~operation_id ~observed ~response =
  with_owner_at_rest ~base_path ~keeper_name
    ~not_found:(fun error -> Response_owner_lookup_failed error)
    ~rejected:(fun error -> Response_owner_failed (Response_owner_error error))
    (fun owner ->
       Keeper_owner.respond_direct_input_wait owner ~net ~operation_id ~observed ~response
       |> Result.map_error (fun error -> Response_owner_failed error))
let direct_input_wait ~base_path ~keeper_name ~operation_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.direct_input_wait owner ~operation_id)
let direct_input_restart ~base_path ~keeper_name ~operation_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.direct_input_restart owner ~operation_id)
let defer_direct_input_wait ~base_path ~keeper_name ~operation_id ~request =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.defer_direct_input_wait owner ~operation_id ~request)
let direct_native_call ~base_path ~keeper_name ~operation_id =
  read_operations ~purpose:Native_call_receipt ~base_path ~keeper_name
    ~label:"read direct native execution" (fun store ->
      Keeper_chat_native_call.direct_native_call store ~operation_id)
let native_call_writer ~base_path ~keeper_name ~call_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner -> Keeper_owner.native_call_writer owner ~call_id)
(* Binding admits a native call for dispatch, fresh or resumed, so it stays
   behind the stop fence; a stopping Owner refuses it as well. *)
let current_input_checkpoint ~base_path ~keeper_name =
  with_native_call_receipt_command ~base_path ~keeper_name Keeper_owner.current_input_checkpoint
let begin_history_clear ~base_path ~keeper_name =
  with_owner_command ~base_path ~keeper_name Keeper_owner.begin_history_clear
let commit_history_clear ~base_path ~keeper_name ~writer ~receipt =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.commit_history_clear owner ~writer ~receipt)
let begin_input_checkpoint ~base_path ~keeper_name ~trace_id =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.begin_input_checkpoint owner ~trace_id)
let input_checkpoint ~base_path ~keeper_name ~trace_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner -> Keeper_owner.input_checkpoint owner ~trace_id)
let advance_autonomous_input_checkpoint ~allow_turn_reset ~base_path ~keeper_name ~writer ~checkpoint =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.advance_autonomous_input_checkpoint ~allow_turn_reset owner ~writer ~checkpoint)
let advance_direct_input_checkpoint ~allow_turn_reset ~base_path ~keeper_name ~writer ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.advance_direct_input_checkpoint ~allow_turn_reset owner ~writer ~operation_id ~execution_digest ~call_id ~observed ~checkpoint)
let bind_retired_input_cut ~base_path ~keeper_name ~writer ~operation_id ~execution_digest ~observed ~call ~cut =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.bind_retired_input_cut owner ~writer ~operation_id ~execution_digest ~observed ~call ~cut)
let bind_direct_native_call ~base_path ~keeper_name ~operation_id ~execution_digest ~observed ~call =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.bind_direct_native_call owner ~operation_id ~execution_digest ~observed ~call)
let checkpoint_direct_native_call ~base_path ~keeper_name ~operation_id ~execution_digest ~call_id ~observed ~checkpoint =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.checkpoint_direct_native_call owner ~operation_id ~execution_digest ~call_id ~observed ~checkpoint)
let terminal_direct_native_call ~base_path ~keeper_name ~operation_id ~execution_digest ~call_id ~disposition =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.terminal_direct_native_call owner ~operation_id ~execution_digest ~call_id ~disposition)
let go_on_from_direct_native_call ~base_path ~keeper_name ~operation_id ~execution_digest ~call_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.go_on_from_direct_native_call owner ~operation_id ~execution_digest ~call_id)
let begin_answer_send ~base_path ~keeper_name ~operation_id ~turn_ref =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.begin_answer_send owner ~operation_id ~turn_ref)
let confirm_answer_send ~base_path ~keeper_name ~operation_id =
  with_native_call_receipt_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.confirm_answer_send owner ~operation_id)
let resume_direct_checkpoint ~base_path ~keeper_name ~operation_id ~observed =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.resume_direct_checkpoint owner ~operation_id ~observed)
;;

let direct_runtime_retry ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.direct_runtime_retry owner ~operation_id)
;;
let defer_direct_runtime_retry ~base_path ~keeper_name ~operation_id ~execution_digest ~continuation ~retry_wait =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.defer_direct_runtime_retry ?retry_wait owner ~operation_id ~execution_digest ~continuation)
;;
let resume_direct_runtime_retry ~base_path ~keeper_name ~operation_id ~observed =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.resume_direct_runtime_retry owner ~operation_id ~observed)
;;
let defer_direct_input_restart ~base_path ~keeper_name ~operation_id ~execution_digest ~restart =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.defer_direct_input_restart owner ~operation_id ~execution_digest ~restart)
;;
let begin_direct_input_restart ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.begin_direct_input_restart owner ~operation_id)
;;

let batch_operations ~base_path ~keeper_name operation_id =
  read_operations ~purpose:Admission ~base_path ~keeper_name ~label:"read shared chat execution"
    (fun store -> Keeper_chat_operation_store.batch_operations store ~operation_id)
;;

let undelivered_replies ~base_path ~keeper_name =
  read_operations ~purpose:Admission ~base_path ~keeper_name
    ~label:"read the undelivered chat replies" Keeper_chat_operation_store.undelivered_replies
;;

let read_operation ~purpose ~base_path ~keeper_name operation_id =
  read_operations ~purpose ~base_path ~keeper_name ~label:"lookup Keeper chat operation"
    (fun store -> Keeper_chat_operation_store.get store operation_id)
;;

let exact_operation = read_operation ~purpose:Admission
let operation_of_draining_child = read_operation ~purpose:Native_call_receipt

let operations_beginning_with ~base_path ~keeper_name ~prefix ~counted =
  read_operations ~purpose:Admission ~base_path ~keeper_name
    ~label:"find Keeper chat operations by id beginning" (fun store ->
      Keeper_chat_operation_store.operations_beginning_with store ~prefix ~counted)
;;

type interactive_target = Observed_turn_token of Keeper_interrupt_token.t | Direct_operation_id of Keeper_owner.Chat_operation.Operation_id.t
let announce_working_context ~base_path ~keeper_name result =
  (match result with
   | Ok _ -> Keeper_working_context_signal.changed ~base_path ~keeper_name
   | Error _ -> ());
  result
;;

let accepted_by_process ~base_path ~keeper_name ~operation_id
      ({ existing; queued_count } : Keeper_own_process.acceptance)
  =
  operation_after ~base_path ~keeper_name operation_id
  |> Result.map (fun operation ->
    { Keeper_operation_inventory.operation; existing; queued_count })
  |> Result.map_error (fun error -> Refused error)
;;

let submit_interactive_operation ~base_path ~keeper_name ~operation_id ~source ~input ~control_token ~target =
  let target =
    Option.map
      (function
        | Direct_operation_id id -> Keeper_turn_slot.Direct_operation id
        | Observed_turn_token interrupt_token -> Keeper_turn_slot.Observed_turn { interrupt_token })
      target
  in
  let intent = { Keeper_turn_slot.control_token; target } in
  with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun process ->
      let open Result.Syntax in
      let* acceptance, receipt =
        command_process ~keeper_name process
          (Submit_interactive_operation { operation_id; source; input; intent })
      in
      let* acceptance = accepted_by_process ~base_path ~keeper_name ~operation_id acceptance in
      Ok (acceptance, receipt))
    (fun owner ->
       Keeper_owner.submit_interactive_operation owner ~operation_id ~source ~input ~intent)
  |> announce_working_context ~base_path ~keeper_name
;;

let submit_to_process ~base_path ~keeper_name ~operation_id ~source ~input process =
  Result.bind
    (command_process ~keeper_name process (Submit_operation { operation_id; source; input }))
    (accepted_by_process ~base_path ~keeper_name ~operation_id)
;;

let submit_connector_operation ~base_path ~keeper_name ~operation_id ~source ~input ~offer =
  let result = with_chat_admission_command ~base_path ~keeper_name
    ~elsewhere:(fun process ->
      (* The offer to answer in a fork beside the turn is not made to a process:
         the message waits its turn in the queue. *)
      submit_to_process ~base_path ~keeper_name ~operation_id ~source ~input process
      |> Result.map (fun acceptance -> Keeper_operation_inventory.Ordinary_turn acceptance))
    (fun owner ->
       Keeper_owner.submit_connector_operation owner ~operation_id ~source ~input ~offer) in
  (match result with
   | Ok (Keeper_operation_inventory.Ordinary_turn _) -> Keeper_working_context_signal.changed ~base_path ~keeper_name
   | Ok (Channel_fork _) | Error _ -> ());
  result
;;

(* A command of the queue: the Owner here, or the one in its process. *)
let rec with_queue_command ~base_path ~keeper_name ~elsewhere run =
  match find_seat ~purpose:Admission ~base_path ~keeper_name with
  | Error error -> Error (Command_lookup_failed error)
  | Ok (Elsewhere process) ->
    elsewhere process
    |> or_again (fun () -> with_queue_command ~base_path ~keeper_name ~elsewhere run)
  | Ok (Here owner) -> run owner |> Result.map_error (fun error -> Command_rejected error)
;;

let submit_operation ~base_path ~keeper_name ~operation_id ~source ~input =
  with_queue_command ~base_path ~keeper_name
    ~elsewhere:(submit_to_process ~base_path ~keeper_name ~operation_id ~source ~input)
    (fun owner -> Keeper_owner.submit_operation owner ~operation_id ~source ~input)
  |> announce_working_context ~base_path ~keeper_name
;;

let list_queued_operations ~base_path ~keeper_name ~after_sequence ~limit =
  read_operations ~purpose:Admission ~base_path ~keeper_name
    ~label:"list queued Keeper chat operations" (fun store ->
      Keeper_chat_operation_queue.list_queued store ~after_sequence ~limit)
;;

let change_in_process ~base_path ~keeper_name operation_id command process =
  Result.bind (command_process ~keeper_name process command) (fun () ->
    operation_after ~base_path ~keeper_name operation_id
    |> Result.map_error (fun error -> Refused error))
;;

let edit_queued_operation ~base_path ~keeper_name ~operation_id ~input =
  with_queue_command ~base_path ~keeper_name
    ~elsewhere:
      (change_in_process ~base_path ~keeper_name operation_id
         (Edit_queued_operation { operation_id; input }))
    (fun owner -> Keeper_owner.edit_queued_operation owner ~operation_id ~input)
  |> announce_working_context ~base_path ~keeper_name
;;

let move_queued_operation_to_end ~base_path ~keeper_name operation_id =
  with_queue_command ~base_path ~keeper_name
    ~elsewhere:
      (change_in_process ~base_path ~keeper_name operation_id
         (Move_queued_operation_to_end operation_id))
    (fun owner -> Keeper_owner.move_queued_operation_to_end owner operation_id)
;;

let cancel_queued_operation ~base_path ~keeper_name operation_id =
  with_queue_command ~base_path ~keeper_name
    ~elsewhere:
      (change_in_process ~base_path ~keeper_name operation_id
         (Cancel_queued_operation operation_id))
    (fun owner -> Keeper_owner.cancel_queued_operation owner operation_id)
;;

let create_meta_unfenced ?initial_input ~base_path meta =
  match find_pool ~purpose:Admission base_path with
  | Error error -> Error (Command_lookup_failed error)
  | Ok pool ->
    Keeper_lifecycle_reservation.with_key_lock
      ~base_path
      ~keeper_name:meta.Keeper_meta_contract.name
      (fun () ->
         match
           Keeper_lifecycle_reservation.authorize
             ~base_path
             ~keeper_name:meta.name
             ()
         with
         | Error reservation -> Error (Command_lifecycle_reserved reservation)
         | Ok () ->
           (match ensure_empty_in_pool pool meta.name with
            | Error error -> Error (Command_lookup_failed error)
            | Ok owner ->
              (match
                 (match initial_input with
                  | None -> Keeper_owner.apply_meta owner (Keeper_owner_reducer.Create meta)
                  | Some seed -> Keeper_owner.create_from_input_birth owner meta seed)
               with
               | Error error -> Error (Command_rejected error)
               | Ok committed -> Ok committed)))
;;

let create_meta ?intake_token ?initial_input ~base_path meta =
  match intake_token with
  | Some token ->
    if
      Keeper_shutdown_intake_fence.intake_token_matches
        token
        ~base_path
        ~keeper_name:meta.Keeper_meta_contract.name
    then create_meta_unfenced ?initial_input ~base_path meta
    else
      Error
        (shutdown_fence_error
           (Printf.sprintf "keeper=%s create_meta_intake_token_not_live" meta.name))
  | None ->
    (match
       Keeper_shutdown_intake_fence.run_durable_intake_if_open
         ~base_path
         ~keeper_name:meta.Keeper_meta_contract.name
         (fun _intake_token -> create_meta_unfenced ?initial_input ~base_path meta)
     with
     | Keeper_shutdown_intake_fence.Intake_committed result -> result
     | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
       Error
         (shutdown_fence_error
            (Printf.sprintf
               "keeper=%s create_meta_operation=%s"
               meta.name
               (Keeper_shutdown_types.Operation_id.to_string operation_id))))
;;

let all_projections ~base_path =
  match find_pool ~purpose:Admission base_path with
  | Error _ as error -> error
  | Ok pool ->
    Ok (List.map Keeper_owner.projection (Atomic.get pool.owner_handles))
;;

(* A count, not an admission: a stopping inventory still has turns running,
   and server shutdown waits for exactly those, so the lookup ignores the
   stopping fence that [find_pool] applies. *)
let turns_in_flight ~base_path =
  let base_path = pool_key base_path in
  Stdlib.Mutex.protect pools_mu (fun () -> Hashtbl.find_opt pools base_path)
  |> Option.map (fun pool ->
    List.filter_map Keeper_owner.turn_in_flight (Atomic.get pool.owner_handles))
;;

(* A stop of an Owner without a running turn shorter than this is the
   ordinary immediate answer and is not logged (#49684). *)
let slow_idle_stop_sec = 0.5

let begin_stopping_all ~base_path =
  let base_path = pool_key base_path in
  match
    Stdlib.Mutex.protect pools_mu (fun () -> Hashtbl.find_opt pools base_path)
  with
  | None -> Error (Inventory_not_installed base_path)
  | Some pool ->
    Atomic.set pool.stopping true;
    let owners = Atomic.get pool.owner_handles in
    (* Server shutdown waits here for every Owner whose turn is still running,
       and it cannot be cut by the hook timeout (#49684). Each such stop names
       its Keeper, the turn's lane and age, and how long the stop took. An
       Owner without a turn normally answers at once; when its drain loop is
       busy with an earlier command the answer can still be late, so a stop
       without a turn that takes [slow_idle_stop_sec] or more is named too. *)
    let keeper_name_of owner =
      match (Keeper_owner.projection owner).Keeper_owner_reducer.meta with
      | Some meta -> Some meta.name
      | None -> None
    in
    let stop owner =
      match Keeper_owner.turn_in_flight owner with
      | None ->
        (* NDT-OK: wall time only measures this stop for the operator log. *)
        let requested_at = Unix.gettimeofday () in
        let result = Keeper_owner.begin_stopping owner in
        let stop_s = Unix.gettimeofday () -. requested_at in
        if stop_s >= slow_idle_stop_sec
        then
          Log.Keeper.info ?keeper_name:(keeper_name_of owner)
            "keeper_owner: shutdown stopped an owner without a running turn stop_s=%.2f outcome=%s"
            stop_s
            (match result with Ok () -> "ok" | Error _ -> "error");
        result
      | Some turn ->
        (* NDT-OK: wall time only measures this stop for the operator log. *)
        let requested_at = Unix.gettimeofday () in
        let result = Keeper_owner.begin_stopping owner in
        Log.Keeper.info ?keeper_name:(keeper_name_of owner)
          "keeper_owner: shutdown stopped a running turn lane=%s turn_age_s=%.1f stop_s=%.2f outcome=%s"
          (Keeper_turn_slot.turn_lane_to_string turn.Keeper_turn_slot.lane)
          (requested_at -. turn.Keeper_turn_slot.started_at)
          (Unix.gettimeofday () -. requested_at)
          (match result with Ok () -> "ok" | Error _ -> "error");
        result
    in
    let results = Eio.Fiber.List.map stop owners in
    Ok results
;;

(* The fence goes up before the first child is cancelled, and it refuses what a
   child asks its Owner in between. The refusal is the stop, not a failure of
   the turn, and the cancellation that follows says so. *)
let join_stop_under_way ~base_path =
  match
    Stdlib.Mutex.protect pools_mu (fun () -> Hashtbl.find_opt pools (pool_key base_path))
  with
  | Some pool when Atomic.get pool.stopping -> Eio.Fiber.await_cancel ()
  | Some _ | None -> ()
;;

let earlier_message_waits ~base_path (row : Keeper_fork_store.row) address =
  match find_pool ~purpose:Admission base_path with
  | Error error -> Error (lookup_error_to_string error)
  | Ok pool ->
    Keeper_fork_order.returned_before ~path:(operation_store_path pool row.input.keeper) row address
;;

module For_testing = struct
  let installed_owner_count ~base_path =
    match find_pool ~purpose:Admission base_path with
    | Error _ -> 0
    | Ok pool -> Eio.Mutex.use_ro pool.owners_mu (fun () -> Hashtbl.length pool.owners)
  ;;

  let quarantine_faulted_owner ~base_path ~keeper_name faulted_owner exn =
    match find_pool ~purpose:Admission base_path with
    | Error _ -> ()
    | Ok pool -> quarantine_faulted_owner pool ~keeper_name faulted_owner exn
  ;;

  let ensure_in_pool ~base_path meta =
    match find_pool ~purpose:Admission base_path with
    | Error _ as error -> error
    | Ok pool -> ensure_in_pool pool meta
  ;;

  let with_record_failed_operations_hook hook f =
    let prev = Atomic.exchange test_on_record_failed_operations (Some hook) in
    Fun.protect
      ~finally:(fun () -> Atomic.set test_on_record_failed_operations prev)
      f
  ;;
end

(* For [Heap_roots]: walk the table under its own lock, so the diagnostic
   never counts a bucket array another domain is resizing. Never called from
   inside this module's critical sections; the lock is not reentrant. *)
let heap_root walk = Stdlib.Mutex.protect pools_mu (fun () -> walk (Obj.repr pools))

let direct_gate_state ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.direct_gate_state owner ~operation_id)
let direct_gate_waits ~base_path ~keeper_name =
  with_owner_command ~base_path ~keeper_name Keeper_owner.direct_gate_waits
let direct_gate_obligations ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.direct_gate_obligations owner ~operation_id)
let direct_gate_told ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.direct_gate_told owner ~operation_id)
let defer_direct_gate ~base_path ~keeper_name ~operation_id ~execution_digest ~waiting =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.defer_direct_gate owner ~operation_id ~execution_digest ~waiting)
let resolve_direct_gate ~base_path ~keeper_name ~operation_id ~resolution =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.resolve_direct_gate owner ~operation_id ~resolution)
let resume_direct_gate ~base_path ~keeper_name ~operation_id ~waiting ~resolution =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.resume_direct_gate owner ~operation_id ~waiting ~resolution)
let discharge_direct_gate ~base_path ~keeper_name ~operation_id ~obligation =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.discharge_direct_gate owner ~operation_id ~obligation)

let defer_direct_gate_reconciliation ~base_path ~keeper_name ~operation_id ~execution_digest ~binding ~diagnostic =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.defer_direct_gate_reconciliation owner ~operation_id ~execution_digest ~binding ~diagnostic)

let direct_gate_binding ~base_path ~keeper_name ~operation_id =
  with_owner_command ~base_path ~keeper_name (fun owner -> Keeper_owner.direct_gate_binding owner ~operation_id)

let direct_gate_bindings ~base_path ~keeper_name =
  with_owner_command ~base_path ~keeper_name Keeper_owner.direct_gate_bindings
let reconcile_direct_gate_binding ~base_path ~keeper_name ~operation_id ~binding ~waiting =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.reconcile_direct_gate_binding owner ~operation_id ~binding ~waiting)

let direct_preparation_wait ~base_path ~keeper_name ~operation_id =
  read_operations ~purpose:Admission ~base_path ~keeper_name
    ~label:"read a direct preparation wait" (fun store ->
      Keeper_chat_preparation_wait.direct_preparation_wait store ~operation_id)
let wait_direct_preparation ~base_path ~keeper_name ~operation_id ~execution_digest ~observed ~failure =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.wait_direct_preparation owner ~operation_id ~execution_digest ~observed ~failure)
let retry_direct_preparation ~base_path ~keeper_name ~operation_id ~expected_revision ~execution_digest =
  with_queue_command ~base_path ~keeper_name
    ~elsewhere:
      (change_in_process ~base_path ~keeper_name operation_id
         (Retry_direct_preparation { operation_id; expected_revision; execution_digest }))
    (fun owner ->
       Keeper_owner.retry_direct_preparation owner ~operation_id ~expected_revision ~execution_digest)

let enter_direct_preparation ~base_path ~keeper_name ~operation_id ~execution_digest =
  with_owner_command ~base_path ~keeper_name (fun owner ->
    Keeper_owner.enter_direct_preparation owner ~operation_id ~execution_digest)
