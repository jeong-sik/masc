module D = Keeper_durable_store
module M = Keeper_memory_os_current

let store_to_string : D.Refusing.t -> string = function
  | D.Refusing.Keeper_meta -> "keeper_meta"
  | D.Refusing.Memory_current -> "memory_current"
  | D.Refusing.Official_client_session -> "official_client_session"
  | D.Refusing.Event_queue -> "event_queue"

;;

type undecodable =
  { store : D.Refusing.t
  ; keeper : string
  ; path : string
  ; rejection : string
  ; memory_snapshot_sha256 : string option
  }

type discovery_failure =
  { store : D.Refusing.t
  ; path : string
  ; rejection : string
  }

type failure =
  { store : D.Refusing.t
  ; keeper : string
  ; path : string
  ; error : string
  }

type refusal =
  | Undecodable of undecodable
  | Unreadable of failure
  | Discovery_failed of discovery_failure
  | Quarantine_failed of failure

type examination =
  { readable : int
  ; undecodable : undecodable list
  ; unreadable : failure list
  ; discovery_failures : discovery_failure list
  }

let examine_keeper_meta ~base_path examination =
  let keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
  match Keeper_meta_store.persisted_keeper_names_in_base_path_read_only_result ~base_path with
  | Error error ->
    { examination with
      discovery_failures =
        { store = D.Refusing.Keeper_meta
        ; path = keepers_dir
        ; rejection = error
        } :: examination.discovery_failures
    }
  | Ok names ->
    List.fold_left
      (fun examination keeper ->
         let path =
           Filename.concat keepers_dir
             (Keeper_runtime_root_entry.keeper_basename ~keeper_name:keeper
                Keeper_runtime_root_entry.Metadata)
         in
         match Keeper_meta_store.validate_current_meta_file_result path with
         | Ok () -> { examination with readable = examination.readable + 1 }
         | Error (Keeper_meta_store.Unreadable error) ->
           { examination with
             unreadable =
               { store = D.Refusing.Keeper_meta; keeper; path; error } :: examination.unreadable
           }
         | Error
             ( Keeper_meta_store.Invalid_json rejection
             | Keeper_meta_store.Not_current rejection ) ->
           { examination with
             undecodable =
               { store = D.Refusing.Keeper_meta; keeper; path; rejection;
                 memory_snapshot_sha256 = None } :: examination.undecodable
           })
      examination
      names
;;

let snapshot_entry_exists ~keepers_dir ~path =
  try
    match Unix.lstat path with
    | _ -> Ok true
    | exception Unix.Unix_error (Unix.ENOENT,_,_) ->
      (match Unix.stat keepers_dir with
       | stat when stat.Unix.st_kind=Unix.S_DIR -> Ok false
       | _ -> Error (keepers_dir ^ ": not a directory"))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)
;;

let examine_memory_current ~base_path examination =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match M.list_keeper_ids_with_suffix ~keepers_dir ~suffix:M.suffix with
  | Error rejection ->
    { examination with discovery_failures =
        {store=D.Refusing.Memory_current;path=keepers_dir;rejection} :: examination.discovery_failures }
  | Ok keepers -> List.fold_left
    (fun examination keeper ->
       let path = M.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper in
       match snapshot_entry_exists ~keepers_dir ~path with
       | Error error ->
         { examination with unreadable =
             {store=D.Refusing.Memory_current;keeper;path;error} :: examination.unreadable }
       | Ok false -> examination
       | Ok true ->
         (match M.inspect_for_boot ~keepers_dir ~keeper_id:keeper with
          | M.Boot_absent -> examination
          | M.Boot_readable -> { examination with readable = examination.readable + 1 }
          | M.Boot_undecodable {rejection; snapshot_sha256} ->
            { examination with
              undecodable =
                { store = D.Refusing.Memory_current; keeper; path; rejection;
                  memory_snapshot_sha256 = Some snapshot_sha256 } :: examination.undecodable
            }
          | M.Boot_unreadable {detail} ->
            { examination with
              unreadable =
                { store = D.Refusing.Memory_current; keeper; path; error = detail } :: examination.unreadable
            }))
    examination
    keepers
;;

(* The traversal is the store's own, shared with the deploy preflight. A
   binding this build cannot decode stops every turn of its keeper
   (2026-09-26, #38986), so it refuses boot like a keeper meta does. *)
let examine_official_client_session ~base_path examination =
  match Keeper_official_client_session_store.stored_bindings ~base_path with
  | Error error ->
    { examination with discovery_failures =
        { store = D.Refusing.Official_client_session
        ; path = Common.keepers_runtime_dir_of_base ~base_path
        ; rejection = error
        } :: examination.discovery_failures }
  | Ok stored ->
    List.fold_left
      (fun examination (binding : Keeper_official_client_session_store.stored_binding) ->
         match binding.decoded with
         | Ok (_ : Keeper_official_client_session_store.t) ->
           { examination with readable = examination.readable + 1 }
         | Error
             ((Keeper_official_client_session_store.Invalid_path _
              | Keeper_official_client_session_store.Unreadable _) as error) ->
           { examination with
             unreadable =
               { store = D.Refusing.Official_client_session
               ; keeper = binding.keeper_name
               ; path = binding.path
               ; error = Keeper_official_client_session_store.read_error_to_string error
               } :: examination.unreadable
           }
         | Error
             ((Keeper_official_client_session_store.Invalid_json _
              | Keeper_official_client_session_store.Not_current _) as error) ->
           let rejection = Keeper_official_client_session_store.read_error_to_string error in
           { examination with
             undecodable =
               { store = D.Refusing.Official_client_session
               ; keeper = binding.keeper_name
               ; path = binding.path
               ; rejection
               ; memory_snapshot_sha256 = None
               }
               :: examination.undecodable
           })
      examination
      stored
;;

(* The persistence's own discovery and read-only validation, the same the
   deploy preflight runs. A queue this build cannot decode keeps its keeper
   from registering (#37900), so it refuses boot. The row names the file the
   read failed on; the move takes the snapshot and the WAL together. *)
let record_event_queue_failure ~keeper failure examination =
  let path =
    match failure with
    | Keeper_event_queue_persistence.State_failed (File_rejected { path; _ }) -> path
    | State_failed (State_missing _) | Owner_unresolved _ | Read_raised _ -> keeper
  in
  let detail = Keeper_event_queue_persistence.read_only_failure_to_string failure in
  match Keeper_event_queue_persistence.recovery_decision failure with
  | Refuse_recovery ->
    { examination with
      unreadable =
        { store = D.Refusing.Event_queue; keeper; path; error = detail }
        :: examination.unreadable
    }
  | Start_quarantine | Resume_quarantine ->
    { examination with
      undecodable =
        { store = D.Refusing.Event_queue; keeper; path; rejection = detail;
          memory_snapshot_sha256 = None }
        :: examination.undecodable
    }
;;

let examine_event_queue ~base_path examination =
  let discovery = Keeper_event_queue_persistence.discover_keeper_names_with_durable_state ~base_path in
  let examination =
    match discovery.read_error with
    | None -> examination
    | Some rejection ->
      { examination with discovery_failures =
          { store = D.Refusing.Event_queue
          ; path = Common.keepers_runtime_dir_of_base ~base_path
          ; rejection
          } :: examination.discovery_failures }
  in
  List.fold_left
    (fun examination keeper ->
       match
         Keeper_event_queue_persistence.validate_existing_state_read_only_classified_result
           ~base_path
           ~keeper_name:keeper
       with
       | Ok (_ : Keeper_event_queue_state.t) ->
         { examination with readable = examination.readable + 1 }
       | Error failure -> record_event_queue_failure ~keeper failure examination)
    examination
    discovery.keeper_names
;;

(* Read only: nothing is created, repaired or moved,
   and [load_source] logs nothing itself, so this is the one line. *)
let examine_goal_store (config : Workspace.config) =
  match Goal_store.load_source config with
  | Goal_store.Unavailable unavailable ->
    Log.Keeper.info "%s" (Goal_store.unavailable_to_string unavailable)
  | Goal_store.Available _ | Goal_store.Uninitialized -> ()
;;

let examine_refusing (store : D.Refusing.t) ~base_path examination =
  match store with
  | D.Refusing.Keeper_meta -> examine_keeper_meta ~base_path examination
  | D.Refusing.Memory_current -> examine_memory_current ~base_path examination
  | D.Refusing.Official_client_session ->
    examine_official_client_session ~base_path examination
  | D.Refusing.Event_queue -> examine_event_queue ~base_path examination

;;

let examine_reported (store : D.Reported.t) config =
  match store with
  | D.Reported.Goal_store -> examine_goal_store config
;;

(* Each store in the one list goes to the examiner its policy names. A
   [Refuse_boot] store records file rejections or inventory failures; a
   [Degrade_typed] store has no row there to land in; boot does not read a
   [Preflight_only] store.

   A [Refuse_boot] store is one blocking job. From a fiber each of its files,
   more than a thousand in all, would be its own trip to a system thread and
   back, waiting at every return for whatever else the domain runs. *)
let examine_stores ~base_path ~report =
  let examination =
    List.fold_left
      (fun examination id ->
         match D.reader id with
         | D.Refuse_boot (store, _) ->
           Fs_compat.Systhread_host.run ~label:"keeper-store-examination" (fun () ->
             examine_refusing store ~base_path examination)
         | D.Degrade_typed store ->
           report store;
           examination
         | D.Preflight_only _ -> examination)
      { readable = 0; undecodable = []; unreadable = []; discovery_failures = [] }
      D.Id.all
  in
  { examination with
    undecodable = List.rev examination.undecodable
  ; unreadable = List.rev examination.unreadable
  ; discovery_failures = List.rev examination.discovery_failures
  }
;;

let examine config =
  examine_stores ~base_path:config.Workspace.base_path ~report:(fun store ->
    examine_reported store config)
;;

let examine_refusing_stores ~base_path =
  examine_stores ~base_path ~report:(fun (_ : D.Reported.t) -> ())
;;

let admit ~accept_quarantine examination =
  let discovery = List.map (fun failure -> Discovery_failed failure) examination.discovery_failures in
  let unreadable = List.map (fun failure -> Unreadable failure) examination.unreadable in
  let undecodable = List.map (fun row -> Undecodable row) examination.undecodable in
  match unreadable @ discovery, undecodable, accept_quarantine with
  | [], [], (true | false) | [], _ :: _, true -> Ok examination
  | [], _ :: _, false -> Error undecodable
  | (_ :: _ as mandatory), _, (true | false) -> Error (mandatory @ undecodable)
;;

let admit_after_recovery ~recovery_refusals ~accept_quarantine examination =
  let admitted = admit ~accept_quarantine examination in
  match recovery_refusals, admitted with
  | [], result -> result
  | _ :: _, Ok admitted ->
    let undecodable = List.map (fun row -> Undecodable row) admitted.undecodable in
    Error (recovery_refusals @ undecodable)
  | _ :: _, Error refusals ->
    let duplicated = function
      | Unreadable failure ->
        List.exists (function
          | Unreadable original ->
            original.store=failure.store && original.keeper=failure.keeper && original.path=failure.path
          | Undecodable _ | Discovery_failed _ | Quarantine_failed _ -> false) recovery_refusals
      | Discovery_failed failure ->
        List.exists (function
          | Discovery_failed original -> original.store=failure.store && original.path=failure.path
          | Undecodable _ | Unreadable _ | Quarantine_failed _ -> false) recovery_refusals
      | Undecodable _ | Quarantine_failed _ -> false in
    Error (recovery_refusals @ List.filter (fun refusal -> not (duplicated refusal)) refusals)
;;

(* The flag by which an operator accepts quarantine, on [masc start] and on
   [masc restart]. Those commands parse this spelling, so the refusal offers
   the flag they take. *)
let accept_quarantine_flag = "accept-store-quarantine"
let accept_quarantine_argument = "--" ^ accept_quarantine_flag

(* The store audit under the name an installation has for it: [bin/dune]
   gives the helper this [public_name], and the installer and the releases
   ship it under it. *)
let validate_stores_command = "masc-deployment-preflight-helper validate-stores"

let run_validate_stores =
  Printf.sprintf "run `%s` against this base path" validate_stores_command
;;

(* What [--accept-store-quarantine] reaches and what it leaves, for the
   refusal that offers it, by the names [validate-stores] prints. The
   lists come from [D.reader] and [Lane_addon_store_preflight.Store.all],
   the lists [validate-stores] reads, so a store added to either is named
   here without editing this text. On 2026-12-06 a refused restart offered
   the flag while tool outbox receipts of an earlier format were still on
   disk, and nothing said the flag would leave them (#57468). *)
let quarantine_reach =
  let moved, left =
    List.fold_right
      (fun id (moved, left) ->
         match D.reader id with
         | D.Refuse_boot _ -> D.name id :: moved, left
         | D.Preflight_only _ -> moved, D.name id :: left
         | D.Degrade_typed _ -> moved, left)
      D.Id.all
      ([], [])
  in
  let left =
    left @ List.map Lane_addon_store_preflight.name Lane_addon_store_preflight.Store.all
  in
  [ Printf.sprintf
      "%s moves aside only files of the stores boot refuses on: %s"
      accept_quarantine_argument
      (String.concat ", " moved)
  ; Printf.sprintf
      "the flag leaves in place these stores, which boot does not refuse on; %s to read them: %s"
      run_validate_stores
      (String.concat ", " left)
  ]
;;

let undecodable_line (u : undecodable) =
  Printf.sprintf "  %s keeper=%s path=%s: %s" (store_to_string u.store) u.keeper u.path u.rejection
;;

(* What gets an operator past a refusal. An unavailable store, an unread
   inventory and a failed move each need a repair, and the first of them
   present, in this order, names it. Only a refusal made of undecodable files
   alone can be accepted. *)
type way_forward =
  | Repair_unavailable_store
  | Repair_inventory
  | Repair_failed_move
  | Accept_or_repair

let way_forward refusals =
  let has present = List.exists present refusals in
  if has (function Unreadable _ -> true | Undecodable _ | Discovery_failed _ | Quarantine_failed _ -> false)
  then Repair_unavailable_store
  else if has (function Discovery_failed _ -> true | Undecodable _ | Unreadable _ | Quarantine_failed _ -> false)
  then Repair_inventory
  else if has (function Quarantine_failed _ -> true | Undecodable _ | Unreadable _ | Discovery_failed _ -> false)
  then Repair_failed_move
  else Accept_or_repair
;;

let quarantine_offered refusals =
  match way_forward refusals with
  | Accept_or_repair -> true
  | Repair_unavailable_store | Repair_inventory | Repair_failed_move -> false
;;

let refusal_to_string undecodable =
  let guidance =
    match way_forward undecodable with
    | Accept_or_repair ->
      Printf.sprintf
        "strip or repair the files and %s, or start with %s to move them aside and start those keepers with empty stores"
        run_validate_stores
        accept_quarantine_argument
      :: quarantine_reach
    | Repair_unavailable_store ->
      [ Printf.sprintf "repair the reported store access, file kind, ownership or unavailable current state and %s before restarting; quarantine cannot bypass an unavailable store" run_validate_stores ]
    | Repair_inventory ->
      [ Printf.sprintf "repair directory access and %s before restarting; quarantine cannot bypass an unread inventory" run_validate_stores ]
    | Repair_failed_move ->
      [ Printf.sprintf "repair the reported quarantine failure and %s before restarting; accepting quarantine does not bypass a failed move" run_validate_stores ]
  in
  String.concat
    "\n"
    ((Printf.sprintf
        "boot refused: %d store(s) this build cannot read"
        (List.length undecodable)
      :: List.map
           (function
            | Undecodable u -> undecodable_line u
             | Unreadable failure ->
               Printf.sprintf "  %s keeper=%s path=%s: store unavailable: %s"
                 (store_to_string failure.store) failure.keeper failure.path failure.error
            | Discovery_failed failure ->
              Printf.sprintf "  %s inventory path=%s: %s (repair directory access; quarantine cannot recover an unread inventory)"
                (store_to_string failure.store) failure.path failure.rejection
            | Quarantine_failed failure ->
              Printf.sprintf "  %s keeper=%s path=%s: quarantine failed: %s"
                (store_to_string failure.store) failure.keeper failure.path failure.error)
           undecodable)
     @ guidance)
;;

let accepted_quarantine examination =
  admit ~accept_quarantine:true examination
  |> Result.map (fun (admitted : examination) ->
    match admitted.undecodable with
    | [] -> None
    | _ :: _ as rows ->
      Some
        (String.concat
           "\n"
           ((Printf.sprintf
               "Accepted quarantine: boot moves aside %d store(s) this build cannot read, and those keepers start with empty stores"
               (List.length rows)
             :: List.map undecodable_line rows)
            @ quarantine_reach)))
;;

type quarantined =
  { store : D.Refusing.t
  ; keeper : string
  ; path : string
  ; rejected_path : string
  ; moved_with : (string * string) option
  ; rejection : string
  }

type report =
  { examined : int
  ; readable : int
  ; quarantined : quarantined list
  ; failed : failure list
  }

(* [rename] replaces its destination, so a name already taken by an earlier
   quarantine gets a numbered suffix rather than being overwritten. *)
let unused_rejected_path ~path ~now =
  let base = Printf.sprintf "%s.rejected-%.0f" path now in
  if not (Sys.file_exists base)
  then base
  else (
    let rec next attempt =
      let candidate = Printf.sprintf "%s-%d" base attempt in
      if Sys.file_exists candidate then next (attempt + 1) else candidate
    in
    next 2)
;;

let quarantine_log ~store ~keeper ~path ~rejected_path ~moved_with ~rejection =
  Log.Keeper.warn
    ~keeper_name:keeper
    "boot reconcile: %s moved aside path=%s rejected_path=%s%s rejection=%s"
    (store_to_string store)
    path
    rejected_path
    (match moved_with with
     | None -> ""
     | Some (moved, rejected) -> Printf.sprintf " moved_with=%s rejected_with=%s" moved rejected)
    rejection
;;

let move_aside ~now ~base_path ~keepers_dir (u : undecodable) =
  match u.store with
  | D.Refusing.Keeper_meta ->
    let rejected_path = unused_rejected_path ~path:u.path ~now in
    (match Sys.rename u.path rejected_path with
     | () ->
       (* The Keeper left the stored metas, which name the Keepers the runtime
          document lists. *)
       Keeper_row_broadcast.roster_changed ();
       Ok (u.path, rejected_path, None)
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Error (Printexc.to_string exn ^ " (rejected: " ^ u.rejection ^ ")"))
  | D.Refusing.Memory_current ->
    (match u.memory_snapshot_sha256 with
     | None -> Error "rejected snapshot has no observed digest; quarantine refused"
     | Some expected_snapshot_sha256 ->
       Keeper_memory_os_current.move_aside_for_keepers_dir
         ~keepers_dir
         ~keeper_id:u.keeper
         ~now
         ~rejection:u.rejection
         ~expected_snapshot_sha256
         ()
       |> Result.map (fun rejected_path -> u.path, rejected_path, None))
  | D.Refusing.Official_client_session ->
    let rejected_path = unused_rejected_path ~path:u.path ~now in
    Keeper_official_client_session_store.move_aside
      ~base_path
      ~keeper_name:u.keeper
      ~binding_path:u.path
      ~rejected_path
    |> Result.map (fun () -> u.path, rejected_path, None)
    |> Result.map_error (fun error ->
      Keeper_official_client_session_store.move_error_to_string error
      ^ " (rejected: " ^ u.rejection ^ ")")
  | D.Refusing.Event_queue ->
    Keeper_event_queue_persistence.move_aside_undecodable_result
      ~base_path
      ~keeper_name:u.keeper
      ~rejected_path_of:(fun path -> unused_rejected_path ~path ~now)
    |> Result.map (fun (moved : Keeper_event_queue_persistence.moved_aside) ->
      (* The read under the lock names the file it rejected; that, not the
         row from [examine], is what moved. *)
      moved.path, moved.rejected_path, moved.moved_with)
    |> Result.map_error (fun error -> error ^ " (rejected: " ^ u.rejection ^ ")")
;;

let quarantine ~now (config : Workspace.config) (examination : examination) =
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  let report =
    List.fold_left
      (fun report (u : undecodable) ->
         match move_aside ~now ~base_path:config.Workspace.base_path ~keepers_dir u with
         | Ok (path, rejected_path, moved_with) ->
           quarantine_log
             ~store:u.store
             ~keeper:u.keeper
             ~path
             ~rejected_path
             ~moved_with
             ~rejection:u.rejection;
           { report with
             quarantined =
               { store = u.store
               ; keeper = u.keeper
               ; path
               ; rejected_path
               ; moved_with
               ; rejection = u.rejection
               }
               :: report.quarantined
           }
         | Error error ->
           Log.Keeper.error
             ~keeper_name:u.keeper
             "boot reconcile: %s was not moved aside path=%s error=%s"
             (store_to_string u.store)
             u.path
             error;
           { report with
             failed =
               { store = u.store; keeper = u.keeper; path = u.path; error } :: report.failed
           })
      { examined = examination.readable + List.length examination.undecodable
          + List.length examination.unreadable
      ; readable = examination.readable
      ; quarantined = []
      ; failed = List.rev examination.unreadable
      }
      examination.undecodable
  in
  { report with
    quarantined = List.rev report.quarantined
  ; failed = List.rev report.failed
  }
;;

let summary report =
  Printf.sprintf
    "boot reconcile: examined=%d readable=%d quarantined=%d failed=%d"
    report.examined
    report.readable
    (List.length report.quarantined)
    (List.length report.failed)
;;

module For_testing = struct
  let record_event_queue_failure = record_event_queue_failure
end
