open Result.Syntax
open Keeper_msg_async_types
open Keeper_msg_async_state
open Keeper_msg_async_store
module Laws = Background_run_laws

type tell = ended record -> (unit, string) result

type outcome =
  | In_other_hands
  | Not_open
  | Settled of ended record
  | Still_owed of
      { keeper_name : Keeper_id.Keeper_name.t option
      ; error : settle_error
      }

(* What the open record alone tells of a run whose worker is gone. *)
let absence ~now opened =
  let ending =
    match opened with
    | Queued -> Never_started { reason = "The server did not get to start this run." }
    | Running ->
      Cut_off { reason = "The server stopped before it recorded how this run ended." }
  in
  { ending; completed_at = now }
;;

(* An end record that is there is saved again: the write that made it may have
   been one that a power loss can take back, and a receipt must not say more
   than what stays. [None] means that the worker of the run goes on. *)
let save_the_end ~ops ~worker (opened : opened record) =
  let* saved =
    match load_ended ~base_path:opened.base_path ~request_id:opened.request_id with
    | Ok None -> Ok None
    | Ok (Some ended) when Keeper_msg_async_record.same_run opened ended ->
      Ok (Some ended.state)
    | Ok (Some _) -> Error (End_record_unreadable "it is the end of another run")
    | Error reason -> Error (End_record_unreadable reason)
  in
  match
    Laws.end_to_settle (absence ~now:(Time_compat.now ())) worker opened.state saved
  with
  | None -> Ok None
  | Some state ->
    let ended = { opened with state } in
    (match save_ended ~ops ended with
     | Ok () -> Ok (Some ended)
     | Error reason -> Error (End_not_saved reason))
;;

let tell_and_close ~ops ~tell opened ended =
  let* () = tell ended |> Result.map_error (fun reason -> Receipt_not_written reason) in
  remove_opened ~ops opened
  |> Result.map_error (fun reason -> Open_record_not_removed reason)
;;

let settle_error_to_string = function
  | Open_record_unreadable reason -> "the open record cannot be read: " ^ reason
  | End_record_unreadable reason -> "the end record cannot be read: " ^ reason
  | End_not_saved reason -> "the end was not saved: " ^ reason
  | Receipt_not_written reason -> "the receipt was not written: " ^ reason
  | Open_record_not_removed reason -> "the open record was not removed: " ^ reason
  | Settle_raised reason -> "settling it raised: " ^ reason
;;

let still_owed ?keeper_name (key : Request_key.t) error =
  Log.Keeper.warn
    ?keeper_name:(Option.map Keeper_id.Keeper_name.to_string keeper_name)
    "keeper_msg_async: run %s is still open: %s"
    key.request_id
    (settle_error_to_string error);
  Still_owed { keeper_name; error }
;;

let settle_run ~ops ~tell ~worker ~on_end_saved key (opened : opened record) =
  let still_owed = still_owed ~keeper_name:opened.keeper_name key in
  match
    let* ended = save_the_end ~ops ~worker opened in
    match ended with
    | None -> Ok None
    | Some ended ->
      on_end_saved ();
      tell_and_close ~ops ~tell opened ended |> Result.map (fun () -> Some ended)
  with
  | Ok (Some ended) -> Settled ended
  | Ok None -> In_other_hands
  | Error error -> still_owed error
  | exception ((Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
  | exception exn -> (* cancel-guard-ok: [settle] protects this from its caller's cancellation. One that comes out of a step is that step's failure. *)
    still_owed (Settle_raised (Printexc.to_string exn))
;;

let settle ~ops ~tell (key : Request_key.t) =
  Eio.Cancel.protect (fun () ->
    match claim key with
    | Taken -> In_other_hands
    | Held_here (opened, worker) ->
      let end_saved = ref false in
      let outcome =
        settle_run
          ~ops
          ~tell
          ~worker
          ~on_end_saved:(fun () -> end_saved := true)
          key
          opened
      in
      (* From here the end record says what the row said. *)
      if !end_saved then drop_row key else give_back key;
      outcome
    | Not_held_here ->
      (* The row is looked at before the files. A run that has none has no
         worker any more, so the files now read say how it ended. *)
      (match load_opened ~base_path:key.base_path ~request_id:key.request_id with
       | Ok None -> Not_open
       | Ok (Some opened)
         when not
                (Keeper_own_process.is_here ~base_path:opened.base_path
                   ~keeper_name:(Keeper_id.Keeper_name.to_string opened.keeper_name)) ->
         In_other_hands
       | Ok (Some opened) ->
         settle_run ~ops ~tell ~worker:Laws.No_worker ~on_end_saved:ignore key opened
       | Error reason -> still_owed key (Open_record_unreadable reason)))
;;

let empty_report =
  { answered = 0
  ; never_started = 0
  ; cut_off = 0
  ; staging_files_inspected = 0
  ; staging_files_deleted = 0
  ; staging_files_preserved = 0
  ; store_errors = []
  ; record_errors = []
  }
;;

let store_error ~store ~path reason report =
  { report with store_errors = { store; path; reason } :: report.store_errors }
;;

let count (ended : ended record) report =
  match ended.state.ending with
  | Answered _ -> { report with answered = report.answered + 1 }
  | Never_started _ -> { report with never_started = report.never_started + 1 }
  | Cut_off _ -> { report with cut_off = report.cut_off + 1 }
;;

let settle_file ~ops ~tell ~base_path ~dir report name =
  Eio_guard.fair_yield ();
  match request_id_of_record_filename name with
  | None -> report
  | Some request_id ->
    (match settle ~ops ~tell { base_path; request_id } with
     | In_other_hands | Not_open -> report
     | Settled ended -> count ended report
     | Still_owed { keeper_name; error } ->
       let path = Filename.concat dir name in
       { report with
         record_errors = { path; request_id; keeper_name; error } :: report.record_errors
       })
;;

let settle_store ~ops ~tell ~base_path report =
  let dir = active_request_dir ~base_path in
  let store_error = store_error ~store:Active_store ~path:dir in
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:base_path dir with
  | Ok Fs_compat.Owned_directory_missing -> report
  | Error rejection ->
    store_error (Fs_compat.owned_directory_chain_rejection_to_string rejection) report
  | Ok (Fs_compat.Owned_directory _) ->
    (match Fs_compat.read_dir dir with
     | names -> List.fold_left (settle_file ~ops ~tell ~base_path ~dir) report names
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> store_error (Printexc.to_string exn) report)
;;

let merge_staging_cleanup_report cleanup report =
  let record_cleaned size_class count =
    if count > 0
    then
      Otel_metric_store.inc_counter
        Otel_metric_store.metric_fs_atomic_orphans_cleaned
        ~labels:
          [ "size_class", Fs_compat.Atomic_orphan_size_class.to_label size_class ]
        ~delta:(Float.of_int count)
        ()
  in
  record_cleaned Fs_compat.Atomic_orphan_size_class.Empty cleanup.Fs_compat.deleted;
  record_cleaned
    Fs_compat.Atomic_orphan_size_class.With_data
    cleanup.Fs_compat.preserved;
  let report =
    { report with
      staging_files_inspected =
        report.staging_files_inspected + cleanup.Fs_compat.inspected
    ; staging_files_deleted = report.staging_files_deleted + cleanup.Fs_compat.deleted
    ; staging_files_preserved =
        report.staging_files_preserved + cleanup.Fs_compat.preserved
    }
  in
  List.fold_left
    (fun report failure ->
       store_error
         ~store:Atomic_staging_store
         ~path:failure.Fs_compat.path
         (Fs_compat.atomic_orphan_cleanup_failure_to_string failure)
         report)
    report
    cleanup.Fs_compat.failures
;;

let run_staging_cleanup_in_systhread ~ownership_root path =
  let result =
    Eio_guard.run_in_systhread ~label:"msg-async-cleanup-atomic-orphans" (fun () ->
      Fs_compat.cleanup_atomic_orphans
        ~ownership_root
        ~base_path:path
        ())
  in
  Eio_guard.check_if_ready ();
  result
;;

let sweep_request_staging_files ~base_path report =
  let staging = atomic_staging_dir ~base_path in
  let cleanup = run_staging_cleanup_in_systhread ~ownership_root:base_path staging in
  if cleanup.deleted + cleanup.preserved > 0
  then
    Log.Keeper.warn
      "keeper_msg_async: startup atomic staging cleanup deleted=%d preserved=%d staging=%s"
      cleanup.deleted
      cleanup.preserved
      staging;
  merge_staging_cleanup_report cleanup report
;;

let over_store ~base_path steps =
  match canonical_base_path base_path with
  | Ok base_path ->
    let report = steps ~base_path empty_report in
    { report with
      store_errors = List.rev report.store_errors
    ; record_errors = List.rev report.record_errors
    }
  | Error rejection ->
    store_error
      ~store:Active_store
      ~path:base_path
      (Yojson.Safe.to_string (Keeper_msg_async_record.access_rejection_to_json rejection))
      empty_report
;;

let settle_open_runs ~ops ~tell ~base_path = over_store ~base_path (settle_store ~ops ~tell)

let recover ~ops ~tell ~base_path =
  over_store ~base_path (fun ~base_path report ->
    sweep_request_staging_files ~base_path report |> settle_store ~ops ~tell ~base_path)
;;
