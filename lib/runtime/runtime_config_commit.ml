open Runtime_config_projection
open Runtime_config_error
open Runtime_instance
open Result.Syntax

let runtime_config_atomic_failure
    ~replacement_visible
    ~observation
    ~exact_output_registry
    (failure : Fs_compat.atomic_replace_failure)
  =
  if replacement_visible
  then
    let detail = Fs_compat.atomic_replace_failure_to_string failure in
    Ok
      (Runtime_config_projection.committed_receipt
         ~observation
         ~durability:(Durability_unconfirmed { detail })
         ~exact_output_registry)
  else
    match failure.Fs_compat.exception_ with
    | Eio.Cancel.Cancelled _ ->
      Printexc.raise_with_backtrace failure.exception_ failure.backtrace
    | _ -> Error (Config_commit_write_failed failure)
;;

let runtime_config_write_outcome
    ~replace_file
    ~on_replacement_visible
    ~path
    content
    ()
  =
  match replace_file path content with
  | Ok () ->
    on_replacement_visible ();
    Runtime_exact_output_registry.Committed `Durable
  | Error (failure : Fs_compat.atomic_replace_failure) ->
    (match failure.stage with
     | Fs_compat.Before_rename ->
       Runtime_exact_output_registry.Not_committed failure
     | Fs_compat.After_rename ->
       on_replacement_visible ();
       Runtime_exact_output_registry.Committed (`Durability_unconfirmed failure))
;;

type first_registry =
  { left_out :
      runtimes:t list
      -> turned_off_ids:string list
      -> lanes:Runtime_schema.exact_output_lane_decl list
      -> (string list, string) result
  ; publish : unit -> (unit, string) result
  }

let first_registry : first_registry option Atomic.t = Atomic.make None
let install_first_registry registry = Atomic.set first_registry (Some registry)

let config_commit_observer : (runtime_config_path:string -> unit) Atomic.t =
  Atomic.make (fun ~runtime_config_path:_ -> ())

let extra_config_commit_observers : (runtime_config_path:string -> unit) list Atomic.t =
  Atomic.make []

let install_config_commit_observer observer = Atomic.set config_commit_observer observer

let add_config_commit_observer observer =
  let rec loop () =
    let current = Atomic.get extra_config_commit_observers in
    if not (Atomic.compare_and_set extra_config_commit_observers current (observer :: current))
    then loop ()
  in
  loop ()
;;

let notify_config_commit_observers ~runtime_config_path =
  let run observer =
    try observer ~runtime_config_path with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Log.Server.warn
        "runtime config commit observer failed: %s"
        (Printexc.to_string exn)
  in
  run (Atomic.get config_commit_observer);
  List.iter run (Atomic.get extra_config_commit_observers)
;;

(* Nothing runs, and nothing starts with this text. *)
let write_without_a_model ~replace_file ~observation ~path content =
  let exact_output_registry = Exact_output_registry_unpublished { reason = None } in
  match replace_file path content with
  | Ok () ->
    Runtime.note_config_text_visible ();
    Ok
      (Runtime_config_projection.committed_receipt ~observation ~durability:Durable ~exact_output_registry)
  | Error (failure : Fs_compat.atomic_replace_failure) ->
    let replacement_visible =
      match failure.stage with
      | Fs_compat.Before_rename -> false
      | Fs_compat.After_rename -> true
    in
    if replacement_visible then Runtime.note_config_text_visible ();
    runtime_config_atomic_failure ~replacement_visible ~observation ~exact_output_registry failure
;;

let write_and_run
    ~check_catalog
    ~replace_file
    ~observation
    ~path
    ~loaded
    ~exact_output_lanes
    content
  =
  let previous_view = Runtime_exact_output_publication.exact_output_report_view () in
  (* Every branch below that leaves the new text visible ends here, with the
     registry settled. What waits for models reads that registry, so the wait
     ends last. *)
  let committed receipt =
    let receipt =
      Runtime_exact_output_publication.record_exact_output_commit
        ~path ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids ~previous_view receipt
    in
    if Runtime_startup_state.requires_setup () then Runtime_startup_state.set Available;
    receipt
  in
  (* Every branch below that leaves the new text visible calls this, a
     failure after the rename included. The text is on disk before the
     catalogue is published, so it is noted first: a raise from [set_loaded]
     cannot leave a visible text unannounced. *)
  let publish_runtimes () =
    Runtime.note_config_text_visible ();
    Runtime.set_loaded ~observation ~exact_output_lane_decls:exact_output_lanes loaded
  in
  let* plan =
    Runtime_exact_output_publication.plan_exact_output_commit
      ~config_path:path
      ~runtimes:loaded.Runtime_config_load.runtimes
      ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids
      ~lanes:exact_output_lanes
    |> Result.map_error (fun detail -> Config_commit_refused detail)
  in
  (* Validation can yield for credential or file I/O. Treat the last
     freshness check before committing the prepared values as the decision
     point. A later publication belongs to the next edit. *)
  let* () = check_catalog () in
  match plan with
  | Runtime_exact_output_publication.Commit_without_registry ->
    let publish () =
      publish_runtimes ();
      match Atomic.get first_registry with
      | None -> Exact_output_registry_unpublished { reason = None }
      | Some first ->
        (match first.publish () with
         | Ok () -> Exact_output_registry_replaced
         | Error reason -> Exact_output_registry_unpublished { reason = Some reason })
    in
    (match replace_file path content with
     | Ok () ->
       let exact_output_registry = publish () in
       Ok
         (committed
            (Runtime_config_projection.committed_receipt ~observation ~durability:Durable ~exact_output_registry))
     | Error (failure : Fs_compat.atomic_replace_failure) ->
       (match failure.stage with
        | Fs_compat.Before_rename ->
          runtime_config_atomic_failure
            ~replacement_visible:false
            ~observation
            ~exact_output_registry:(Exact_output_registry_unpublished { reason = None })
            failure
        | Fs_compat.After_rename ->
          let exact_output_registry = publish () in
          runtime_config_atomic_failure
            ~replacement_visible:true
            ~observation
            ~exact_output_registry
            failure
          |> Result.map committed))
  | Runtime_exact_output_publication.Commit_with_registry { prepared = prepared_replacement; application = exact_output_registry; _ } ->
    (match
       Runtime_exact_output_registry.transact_replacement
         prepared_replacement
         ~apply_write:
           (runtime_config_write_outcome
              ~replace_file
              ~on_replacement_visible:publish_runtimes
              ~path
              content)
     with
     | Error error ->
       Error
         (Config_commit_refused ("exact-output registry replacement reservation rejected: "
          ^ Runtime_exact_output_registry.publication_error_to_string error))
     | Ok (Runtime_exact_output_registry.Not_committed failure) ->
       runtime_config_atomic_failure
         ~replacement_visible:false
         ~observation
         ~exact_output_registry
         failure
     | Ok (Runtime_exact_output_registry.Committed `Durable) ->
       Ok
         (committed
            (Runtime_config_projection.committed_receipt ~observation ~durability:Durable ~exact_output_registry))
     | Ok
         (Runtime_exact_output_registry.Committed
           (`Durability_unconfirmed failure)) ->
       runtime_config_atomic_failure
         ~replacement_visible:true
         ~observation
         ~exact_output_registry
         failure
       |> Result.map committed)
;;

let commit_config_text_locked_attempt
    ?catalog
    ?(replace_file = Fs_compat.save_file_atomic_strict_staged)
    ?called
    ?order_names
    ?key_files
    ~runtime_config_path:path
    content
  =
  let check_catalog () =
    match catalog with
    | Some captured when not (Llm_provider.Catalog_snapshot.is_current captured) ->
      Error (Config_commit_refused "The model catalog changed during the edit. Read it again.")
    | None | Some _ -> Ok ()
  in
  let* () = check_catalog () in
  let observation = config_observation ~path content in
  let* checked =
    Runtime_config_check.validate_save_text ~config_path:path ?called ?order_names ?key_files content
    |> Result.map_error (fun detail -> Config_commit_refused detail)
  in
  match checked with
  | Runtime_config_check.No_model_yet ->
    let* () = check_catalog () in
    write_without_a_model ~replace_file ~observation ~path content
  | Loads (loaded, exact_output_lanes) ->
    write_and_run ~check_catalog ~replace_file ~observation ~path ~loaded ~exact_output_lanes content
;;

(* A failed commit can still have replaced the file (an atomic rename that
   lands before a later stage fails), so every attempt is reported. *)
let commit_checked_text_locked
    ?catalog
    ?replace_file
    ?called
    ?order_names
    ?key_files
    ~runtime_config_path
    content
  =
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_file.forget_config_observation_cache runtime_config_path;
      notify_config_commit_observers ~runtime_config_path)
    (fun () ->
      commit_config_text_locked_attempt
        ?catalog
        ?replace_file
        ?called
        ?order_names
        ?key_files
        ~runtime_config_path
        content)
;;

let commit_config_text_locked ?replace_file ~runtime_config_path content =
  commit_checked_text_locked ?replace_file ~runtime_config_path content
;;

let commit_runtime_config_text ?catalog ?replace_file ?key_files ~path content =
  commit_checked_text_locked ?catalog ?replace_file ?key_files ~runtime_config_path:path content
  |> Result.map_error (function
      | Config_commit_refused detail -> detail
      | Config_commit_write_failed failure -> Fs_compat.atomic_replace_failure_to_string failure)
;;

let save_config_text_with_replace_file
    ?runtime_config_path
    ~replace_file
    content
  =
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () in
  let* locked =
    Runtime_config_file.with_runtime_config_write_lock path (fun () ->
      commit_runtime_config_text ~replace_file ~path content)
  in
  let* receipt = locked.Runtime_config_file.value in
  Ok (Runtime_config_projection.attach_lock_warnings locked.Runtime_config_file.warnings receipt)
;;

let save_config_text ?runtime_config_path content =
  save_config_text_with_replace_file
    ?runtime_config_path
    ~replace_file:Fs_compat.save_file_atomic_strict_staged
    content
;;

let save_config_text_if_current
    ?runtime_config_path
    ?key_files
    ~expected_source_path
    ~expected_source_revision
    content
  =
  let failed detail = Config_edit_failed detail in
  let* () = if expected_source_path <> "" && not (String.contains expected_source_path '\000') then Ok ()
    else Error (failed "expected_source_path must be a nonempty path without NUL") in
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () |> Result.map_error failed in
  let* locked =
    Runtime_config_file.with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed path
      (fun () ->
        let* current_text = Runtime_config_file.load_file_result path |> Result.map_error failed in
        let current = config_observation ~path current_text in
        if not (String.equal expected_source_path current.path)
           || not (equal_config_source_revision expected_source_revision current.source_revision)
        then Error (Config_source_conflict current)
        else
          let* () =
            Keeper_config_journal.require_resolved ~runtime_config_path:path
            |> Result.map_error failed
          in
          commit_runtime_config_text ?key_files ~path content |> Result.map_error failed)
    |> Result.map_error failed
  in
  match locked.Runtime_config_file.value with
  | Ok receipt -> Ok (Runtime_config_projection.attach_lock_warnings locked.Runtime_config_file.warnings receipt)
  | Error error ->
    List.iter
      (function Config_lock_release_unconfirmed detail ->
        Log.Misc.warn "runtime source edit lock release unconfirmed: %s" detail)
      locked.Runtime_config_file.warnings;
    Error error
;;

(* The read-modify-write form of [save_config_text]. A caller that loads the
   file itself and then hands the edited text to [save_config_text] loses any
   write that landed in between, because only the write is inside the lock.
   Here the load, the edit and the commit are all inside it. Different
   processes edit different tables of this one file -- the server writes
   keeper assignments and lanes, the TUI writes the reader's [\[tui\]] keys --
   so that gap is reachable rather than theoretical. *)
let edit_config_text ?runtime_config_path edit =
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () in
  let* locked =
    Runtime_config_file.with_runtime_config_write_lock path (fun () ->
      let* content = Runtime_config_file.load_file_result path in
      let catalog = Llm_provider.Catalog_snapshot.observe () in
      commit_runtime_config_text ~catalog ~path (edit content))
  in
  let* receipt = locked.Runtime_config_file.value in
  Ok (Runtime_config_projection.attach_lock_warnings locked.Runtime_config_file.warnings receipt)
;;

type config_edit =
  | Config_text_unchanged of
      { observation : Runtime_config_projection.config_observation
      ; lock_warnings : Runtime_config_projection.config_lock_warning list
      }
  | Config_text_committed of Runtime_config_projection.config_commit_receipt

let edit_config_text_if_changed ?runtime_config_path edit =
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () in
  let* locked =
    Runtime_config_file.with_runtime_config_write_lock path (fun () ->
      let* content = Runtime_config_file.load_file_result path in
      let catalog = Llm_provider.Catalog_snapshot.observe () in
      let* edited = edit content in
      if String.equal edited content
      then Ok (`Unchanged (config_observation ~path content))
      else
        Result.map (fun receipt -> `Committed receipt) (commit_runtime_config_text ~catalog ~path edited))
  in
  let* outcome = locked.Runtime_config_file.value in
  match outcome with
  | `Unchanged observation ->
    Ok (Config_text_unchanged { observation; lock_warnings = locked.Runtime_config_file.warnings })
  | `Committed receipt -> Ok (Config_text_committed (Runtime_config_projection.attach_lock_warnings locked.Runtime_config_file.warnings receipt))
;;

type prepared =
  | Nothing_to_run
  | To_run of
      { loaded : Runtime_config_load.materialized_config
      ; lanes : Runtime_schema.exact_output_lane_decl list
      ; plan : Runtime_exact_output_publication.exact_output_commit_plan
      }

let prepare_config_text ?runtime_config_path ?called ?order_names ?key_files content =
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () in
  let* checked =
    Runtime_config_check.validate_save_text ~config_path:path ?called ?order_names ?key_files content
  in
  match checked with
  | Runtime_config_check.No_model_yet -> Ok Nothing_to_run
  | Loads (loaded, lanes) ->
    let+ plan =
      Runtime_exact_output_publication.plan_exact_output_commit
        ~config_path:path
        ~runtimes:loaded.Runtime_config_load.runtimes
        ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids
        ~lanes
    in
    To_run { loaded; lanes; plan }
;;

let validate_config_text ?runtime_config_path ?called ?key_files content =
  prepare_config_text ?runtime_config_path ?called ?key_files content
  |> Result.map (fun _ -> ())
;;

(* What the file says and the running registry does not follow. *)
let unapplied_exact_lanes = function
  | Exact_output_registry_replaced | Exact_output_registry_unpublished { reason = None } -> []
  | Exact_output_registry_unpublished { reason = Some reason } ->
    [ "The internal jobs do not run yet: " ^ reason ]
  | Exact_output_registry_kept _ as application ->
    [ "Exact-output registry " ^ Runtime_exact_output_publication.exact_output_registry_application_to_string application ]
;;

(* The preview judges the edited text alone: its runtimes, gaps and
   turned-off bindings, not the loaded file's. *)
let preview_config_text ?runtime_config_path content =
  let+ prepared = prepare_config_text ?runtime_config_path content in
  match prepared with
  | Nothing_to_run -> []
  | To_run { loaded; lanes; plan } ->
    (match plan with
    | Runtime_exact_output_publication.Commit_with_registry { prepared; application = Exact_output_registry_replaced; gaps } ->
      (match Runtime_exact_output_registry.replacement_candidate prepared with
       | None -> []
       | Some registry ->
         Runtime_exact_output_publication.rejected_exact_slot_refusals
           ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids
           ~gaps
           (Runtime_exact_output_registry.rejected_slots registry))
    | Runtime_exact_output_publication.Commit_with_registry
        { application = (Exact_output_registry_kept _ | Exact_output_registry_unpublished _) as application
        ; _
        } -> unapplied_exact_lanes application
    | Runtime_exact_output_publication.Commit_without_registry ->
      (match Atomic.get first_registry with
       | None -> []
       | Some first ->
         (match first.left_out ~runtimes:loaded.Runtime_config_load.runtimes ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids ~lanes with
          | Ok left_out -> left_out
          | Error reason ->
            unapplied_exact_lanes (Exact_output_registry_unpublished { reason = Some reason }))))
;;

module For_testing = struct
  type snapshot =
    { loaded_state : Runtime.loaded_state
    ; credential_refusals : Runtime_credential_refusal.For_testing.snapshot
    ; extra_config_commit_observers : (runtime_config_path:string -> unit) list
    }
  (* TEL-OK: this module only exposes pure state and validation test helpers. *)

  let copy_publication state =
    { state with
      Runtime.person_bindings = Atomic.make (Atomic.get state.Runtime.person_bindings)
    ; materialized = Atomic.make (Atomic.get state.Runtime.materialized)
    }
  ;;

  let snapshot () =
    { loaded_state = copy_publication (Runtime.runtime_state ())
    ; credential_refusals = Runtime_credential_refusal.For_testing.snapshot ()
    ; extra_config_commit_observers = Atomic.get extra_config_commit_observers
    }
  ;;

  let restore snapshot =
    Runtime_credential_refusal.For_testing.restore snapshot.credential_refusals;
    Atomic.set extra_config_commit_observers snapshot.extra_config_commit_observers;
    Runtime.publish_loaded_state (copy_publication snapshot.loaded_state)
  ;;
  let with_config_lock_with_journal_sync_parent ~sync_parent ~runtime_config_path action =
    Runtime_config_file.with_runtime_config_write_lock_using
      ~require_resolved:(Keeper_config_journal.For_testing.require_resolved_with_sync_parent ~sync_parent)
      File_lock_eio.with_durable_lock_observed runtime_config_path action
    |> Result.map (fun receipt -> receipt.Runtime_config_file.value)
  ;;
  let save_config_text_with_sync_parent
      ?runtime_config_path
      ~sync_parent
      content
    =
    save_config_text_with_replace_file
      ?runtime_config_path
      ~replace_file:
        (Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
           ~sync_parent)
      content
  ;;
end
;;
