open Masc

module Queue = Keeper_event_queue
module Persistence = Keeper_event_queue_persistence
module State = Keeper_event_queue_state
module Disposition_receipt = Keeper_paused_work_disposition_receipt
module Resume_transaction = Keeper_paused_work_resume_transaction

let require_ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let require_some label = function
  | Some value -> value
  | None -> Alcotest.failf "%s: expected Some" label
;;

let with_seeded_owner ?(registered = true) f =
  let base_path = Filename.temp_dir "keeper-paused-resume-transaction" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "paused-owner" in
       let meta =
         Masc_test_deps.meta_of_json_fixture
           (`Assoc
              [ "name", `String keeper_name
              ; "trace_id", `String "trace-paused-owner"
              ; "activation_mode", `String "manual"
              ])
         |> require_ok "parse Keeper metadata fixture"
       in
       let meta = { meta with paused = true } in
       Keeper_meta_store.replace_snapshot config meta |> require_ok "persist Keeper metadata";
       let persisted =
         Keeper_meta_store.read_meta config keeper_name
         |> require_ok "read persisted Keeper metadata"
         |> require_some "persisted Keeper metadata"
       in
       (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> Alcotest.(check int) "installed owner count" 1 count
        | Error error ->
          Alcotest.fail
            (Keeper_owner_registry.install_error_to_string error));
       let source : Queue.stimulus =
         { post_id = "accepted-source"
         ; urgency = Queue.Normal
         ; arrived_at = 1.
         ; payload = Queue.Bootstrap
         }
       in
       Persistence.update_result ~base_path ~keeper_name (fun pending ->
         Queue.enqueue pending source)
       |> require_ok "seed accepted source";
       if registered
       then (
         ignore (Keeper_registry.For_testing.register ~base_path keeper_name persisted);
         match
           Keeper_registry.dispatch_event
             ~base_path
             keeper_name
             Keeper_state_machine.Operator_pause
         with
         | Ok _ -> ()
         | Error error ->
           Alcotest.failf
             "pause live Keeper owner: %s"
             (Keeper_state_machine.transition_error_to_string error));
       f config keeper_name source)
;;

let check_resume_released = function
  | Keeper_lifecycle_reservation.Released -> ()
  | Keeper_lifecycle_reservation.Release_missing ->
    Alcotest.fail "Resume_owner lifecycle reservation disappeared before release"
  | Keeper_lifecycle_reservation.Release_not_owner owner ->
    Alcotest.failf
      "Resume_owner lifecycle reservation owner changed: %s"
      (Keeper_lifecycle_reservation.snapshot_to_string owner)
;;

let resume_request operation_id : Resume_transaction.request =
  { operator_operation_id = operation_id }
;;

let test_resume_owner_commits_receipt_and_preserves_pending () =
  with_seeded_owner (fun config keeper_name source ->
    let request = resume_request "operator-resume-1" in
    let first =
      Resume_transaction.resume config ~keeper_name request
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "commit Resume_owner"
    in
    check_resume_released first.reservation_release;
    (match first.commit_status with
     | Resume_transaction.Committed -> ()
     | Resume_transaction.Already_committed ->
       Alcotest.fail "first Resume_owner call replayed an existing receipt");
    (match first.projection with
     | Resume_transaction.Applied phase ->
       Alcotest.(check bool)
         "Resume_owner leaves paused phase"
         false
         (phase = Keeper_state_machine.Paused)
     | Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string
            { cause = failure; reservation_release = None }));
    let durable =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read resumed durable owner"
      |> require_some "resumed durable owner"
    in
    Alcotest.(check bool) "durable pause cleared" false durable.paused;
    let registered =
      Keeper_registry.get ~base_path:config.Workspace.base_path keeper_name
      |> require_some "resumed registry owner"
    in
    Alcotest.(check bool) "registry pause cleared" false registered.meta.paused;
    let queue_state =
      Persistence.load_state_result
        ~base_path:config.Workspace.base_path
        ~keeper_name
      |> require_ok "load resumed pending queue"
    in
    Alcotest.(check bool)
      "Resume_owner preserves exact pending work"
      true
      (Queue.to_list (State.pending queue_state) = [ source ]);
    let stored =
      Disposition_receipt.load
        config
        ~keeper_name
        ~operator_operation_id:request.operator_operation_id
      |> require_ok "load Resume_owner receipt"
      |> require_some "Resume_owner receipt"
    in
    Alcotest.(check bool)
      "returned receipt is the durable receipt"
      true
      (Disposition_receipt.equal first.receipt stored);
    let replay =
      Resume_transaction.resume config ~keeper_name request
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "replay Resume_owner"
    in
    check_resume_released replay.reservation_release;
    (match replay.projection with
     | Resume_transaction.Applied _ -> ()
     | Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string
            { cause = failure; reservation_release = None }));
    (match replay.commit_status with
     | Resume_transaction.Already_committed -> ()
     | Resume_transaction.Committed ->
       Alcotest.fail "Resume_owner replay created a second receipt");
    let second_operation = resume_request "operator-resume-2" in
    (match Resume_transaction.resume config ~keeper_name second_operation with
     | Error
         { Resume_transaction.cause = Resume_transaction.Durable_owner_not_paused
         ; _
         } -> ()
     | Error error -> Alcotest.fail (Resume_transaction.error_to_string error)
     | Ok _ -> Alcotest.fail "active owner accepted a second Resume_owner receipt");
    match
      Disposition_receipt.load
        config
        ~keeper_name
        ~operator_operation_id:second_operation.operator_operation_id
    with
    | Ok None -> ()
    | Ok (Some _) -> Alcotest.fail "active owner persisted a second Resume_owner receipt"
    | Error detail -> Alcotest.fail detail)
;;

let test_tui_resume_attempts_use_distinct_receipts () =
  with_seeded_owner (fun config keeper_name source ->
    let resume request =
      Resume_transaction.resume config ~keeper_name request
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "resume with TUI operation id"
    in
    let first_request = resume_request ("masc-tui-resume-" ^ keeper_name ^ "-1") in
    let first = resume first_request in
    (match first.commit_status, first.projection with
     | Resume_transaction.Committed, Resume_transaction.Applied _ -> ()
     | Resume_transaction.Already_committed,
       (Resume_transaction.Applied _ | Resume_transaction.Committed_followup_failed _) ->
       Alcotest.fail "first attempt reused a receipt"
     | Resume_transaction.Committed, Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string { cause = failure; reservation_release = None }));
    let replay = resume first_request in
    (match replay.commit_status with
     | Resume_transaction.Already_committed -> ()
     | Resume_transaction.Committed -> Alcotest.fail "same attempt did not replay its receipt");
    let pause =
      Keeper_owner_reducer.Pause
        { reason = Keeper_latched_reason.Operator_paused
            { operator_actor = Keeper_latched_reason.operator_actor_directive }
        ; updated_at = Keeper_meta_contract.now_iso ()
        }
    in
    let paused =
      Keeper_owner_registry.apply_meta ~base_path:config.Workspace.base_path ~keeper_name pause
      |> Result.map_error Keeper_owner_registry.command_error_to_string
      |> require_ok "pause owner again"
      |> require_some "paused owner"
    in
    Alcotest.(check bool) "second pause is durable" true paused.paused;
    (match Keeper_registry.dispatch_event ~base_path:config.Workspace.base_path
             keeper_name Keeper_state_machine.Operator_pause with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (Keeper_state_machine.transition_error_to_string error));
    let next_request = resume_request ("masc-tui-resume-" ^ keeper_name ^ "-2") in
    Alcotest.(check bool) "new attempt has a fresh receipt id" false
      (String.equal first_request.operator_operation_id next_request.operator_operation_id);
    let next = resume next_request in
    (match next.commit_status, next.projection with
     | Resume_transaction.Committed, Resume_transaction.Applied _ -> ()
     | Resume_transaction.Already_committed,
       (Resume_transaction.Applied _ | Resume_transaction.Committed_followup_failed _) ->
       Alcotest.fail "new attempt replayed the old receipt"
     | Resume_transaction.Committed, Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string { cause = failure; reservation_release = None }));
    let stored =
      Disposition_receipt.load config ~keeper_name
        ~operator_operation_id:next_request.operator_operation_id
      |> require_ok "load new Resume_owner receipt"
      |> require_some "new Resume_owner receipt"
    in
    Alcotest.(check bool) "new attempt persisted its own receipt" true
      (Disposition_receipt.equal next.receipt stored);
    let next_replay = resume next_request in
    (match next_replay.commit_status with
     | Resume_transaction.Already_committed -> ()
     | Resume_transaction.Committed -> Alcotest.fail "new attempt did not replay its own receipt");
    let queue =
      Persistence.load_state_result ~base_path:config.Workspace.base_path ~keeper_name
      |> require_ok "load pending queue after both attempts"
    in
    Alcotest.(check bool) "both attempts preserve pending work" true
      (Queue.to_list (State.pending queue) = [ source ]))
;;

let test_resume_owner_completes_prepared_receipt_projection () =
  with_seeded_owner (fun config keeper_name _source ->
    let request = resume_request "operator-resume-prepared" in
    let durable =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read prepared Resume_owner durable owner"
      |> require_some "prepared Resume_owner durable owner"
    in
    let prepared : Disposition_receipt.t =
      { keeper_name
      ; expected_trace_id = durable.runtime.trace_id
      ; operator_operation_id = request.operator_operation_id
      ; requested_at = 5.0
      ; operation = Disposition_receipt.Resume_owner
      }
    in
    (match
       Disposition_receipt.with_keeper_lock config ~keeper_name (fun lock ->
         Disposition_receipt.save_if_absent lock config prepared)
     with
     | Ok (Ok Disposition_receipt.Created) -> ()
     | Ok (Ok Disposition_receipt.Queue_conflict) -> Alcotest.fail "resume id taken"
     | Ok (Ok (Disposition_receipt.Existing _)) ->
       Alcotest.fail "prepared Resume_owner receipt already existed"
     | Ok (Error detail) | Error detail -> Alcotest.fail detail);
    Keeper_registry.For_testing.clear ();
    let interrupted =
      Resume_transaction.resume config ~keeper_name request
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "observe prepared Resume_owner without registry projection"
    in
    check_resume_released interrupted.reservation_release;
    (match interrupted.projection with
     | Resume_transaction.Committed_followup_failed
         Resume_transaction.Registry_owner_missing -> ()
     | Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string
            { cause = failure; reservation_release = None })
     | Resume_transaction.Applied _ ->
       Alcotest.fail "Resume_owner claimed registry projection without a lane");
    let durably_resumed =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read interrupted Resume_owner owner"
      |> require_some "interrupted Resume_owner owner"
    in
    Alcotest.(check bool)
      "receipt projects durable resume before reporting missing registry"
      false
      durably_resumed.paused;
    ignore
      (Keeper_registry.For_testing.register
         ~base_path:config.Workspace.base_path
         keeper_name
         durably_resumed);
    (match Keeper_registry.get ~base_path:config.Workspace.base_path keeper_name with
     | Some _ -> ()
     | None -> Alcotest.fail "failed to restore registry lane for replay");
    let replay =
      Resume_transaction.resume config ~keeper_name request
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "complete prepared Resume_owner receipt"
    in
    check_resume_released replay.reservation_release;
    (match replay.projection with
     | Resume_transaction.Applied _ -> ()
     | Resume_transaction.Committed_followup_failed failure ->
       Alcotest.fail
         (Resume_transaction.error_to_string
            { cause = failure; reservation_release = None }));
    (match replay.commit_status with
     | Resume_transaction.Already_committed -> ()
     | Resume_transaction.Committed ->
       Alcotest.fail "prepared Resume_owner receipt was written twice");
    let resumed =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read prepared-receipt projection"
      |> require_some "prepared-receipt projection"
    in
    Alcotest.(check bool) "prepared receipt clears durable pause" false resumed.paused)
;;

let test_resume_owner_commits_for_unregistered_durable_lane () =
  with_seeded_owner
    ~registered:false
    (fun config keeper_name source ->
       let request = resume_request "operator-resume-unregistered" in
       let outcome =
         Resume_transaction.resume config ~keeper_name request
         |> Result.map_error Resume_transaction.error_to_string
         |> require_ok "commit Resume_owner for unregistered lane"
       in
       check_resume_released outcome.reservation_release;
       (match outcome.commit_status with
        | Resume_transaction.Committed -> ()
        | Resume_transaction.Already_committed ->
          Alcotest.fail "unregistered Resume_owner replayed on first commit");
       (match outcome.projection with
        | Resume_transaction.Committed_followup_failed
            Resume_transaction.Registry_owner_missing -> ()
        | Resume_transaction.Committed_followup_failed failure ->
          Alcotest.fail
            (Resume_transaction.error_to_string
               { cause = failure; reservation_release = None })
        | Resume_transaction.Applied _ ->
          Alcotest.fail "unregistered Resume_owner claimed a live projection");
       let durable =
         Keeper_meta_store.read_meta config keeper_name
         |> require_ok "read unregistered resumed owner"
         |> require_some "unregistered resumed owner"
       in
       Alcotest.(check bool) "unregistered durable pause cleared" false durable.paused;
       let queue_state =
         Persistence.load_state_result
           ~base_path:config.Workspace.base_path
           ~keeper_name
         |> require_ok "load unregistered resumed queue"
       in
       Alcotest.(check bool)
         "unregistered Resume_owner preserves exact pending work"
         true
         (Queue.to_list (State.pending queue_state) = [ source ]))
;;

let test_a_resume_id_its_receipt_cannot_keep () =
  with_seeded_owner (fun config keeper_name _source ->
    match
      Resume_transaction.resume config ~keeper_name (resume_request "resume-\255")
    with
    | Error { cause = Resume_transaction.Invalid_request _; _ } -> ()
    | Error error -> Alcotest.fail (Resume_transaction.error_to_string error)
    | Ok _ -> Alcotest.fail "a resume that its receipt cannot answer for was accepted")
;;

(* The scheduler withdraws the seeded source under this id. *)
let test_a_resume_cannot_take_the_schedulers_id () =
  with_seeded_owner (fun config keeper_name source ->
    let load () =
      Persistence.load_state_result ~base_path:config.Workspace.base_path ~keeper_name
      |> require_ok "load queue"
    in
    let before = load () in
    let admitted_revision =
      match State.pending_selections before with
      | [ selection ] -> selection.admitted_revision
      | _ -> Alcotest.fail "expected only the seeded source"
    in
    let operator_operation_id =
      State.schedule_cancel_operation_id ~keeper_name ~admitted_revision source
    in
    (match
       Resume_transaction.resume config ~keeper_name (resume_request operator_operation_id)
     with
     | Error { cause = Resume_transaction.Operation_conflict; _ } -> ()
     | Error error -> Alcotest.fail (Resume_transaction.error_to_string error)
     | Ok _ -> Alcotest.fail "a resume claimed the scheduler's id");
    Alcotest.(check bool) "no receipt is stored" true
      (Disposition_receipt.load config ~keeper_name ~operator_operation_id = Ok None);
    Alcotest.(check bool) "the queue is unchanged" true (before = load ());
    let meta =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read the refused owner"
      |> require_some "refused owner"
    in
    Alcotest.(check bool) "the Keeper stays paused" true meta.paused)
;;

let receipt_path config ~keeper_name ~operator_operation_id =
  let root =
    Filename.concat
      (Workspace.masc_dir config)
      ("paused-work-dispositions-" ^ Disposition_receipt.store_version)
  in
  Keeper_queue_receipt_store.paused_path
    ~directory:(Keeper_queue_receipt_store.paused_directory ~root ~keeper_name)
    ~operator_operation_id
;;

(* A receipt whose folder was never synced can be read and can still be lost.
   The resume acts on it only after a retry confirms the folder. *)
let test_resume_waits_for_a_confirmed_receipt () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_seeded_owner (fun config keeper_name _source ->
    let request = resume_request "operator-resume-unconfirmed" in
    let read_owner () =
      Keeper_meta_store.read_meta config keeper_name
      |> require_ok "read paused owner"
      |> require_some "paused owner"
    in
    let receipt : Disposition_receipt.t =
      { keeper_name
      ; expected_trace_id = (read_owner ()).runtime.trace_id
      ; operator_operation_id = request.operator_operation_id
      ; requested_at = 5.
      ; operation = Disposition_receipt.Resume_owner
      }
    in
    let path =
      receipt_path config ~keeper_name
        ~operator_operation_id:request.operator_operation_id
    in
    let directory = Filename.dirname path in
    let before_stage stage =
      if stage = Keeper_fs.Parent_directory_fsync_after_rename
      then raise (Unix.Unix_error (Unix.EIO, "fsync", directory))
    in
    (match
       Keeper_fs.For_testing.save_json_durable_atomic
         ~before_stage
         ~ownership_root:(Workspace.masc_dir config)
         ~pretty:false
         path
         (Disposition_receipt.to_yojson receipt)
     with
     | Error { renamed = true; _ } -> ()
     | Error error -> Alcotest.fail (Keeper_fs.durable_write_error_to_string error)
     | Ok () -> Alcotest.fail "expected a failed directory sync after rename");
    let resume () = Resume_transaction.resume config ~keeper_name request in
    let mode = (Unix.stat directory).st_perm in
    Unix.chmod directory 0o300;
    Fun.protect
      ~finally:(fun () -> Unix.chmod directory mode)
      (fun () ->
         (match Unix.openfile directory [ Unix.O_RDONLY ] 0 with
          | fd ->
            Unix.close fd;
            Alcotest.skip ()
          | exception Unix.Unix_error (Unix.EACCES, _, _) -> ());
         Alcotest.(check bool) "the receipt is visible" true
           (Disposition_receipt.load config ~keeper_name
              ~operator_operation_id:request.operator_operation_id
            = Ok (Some receipt));
         (match resume () with
          | Error { cause = Resume_transaction.Receipt_read_failed _; _ } -> ()
          | Error error -> Alcotest.fail (Resume_transaction.error_to_string error)
          | Ok _ -> Alcotest.fail "an unconfirmed receipt resumed the Keeper");
         Alcotest.(check bool) "the Keeper stays paused" true (read_owner ()).paused);
    let recovered =
      resume ()
      |> Result.map_error Resume_transaction.error_to_string
      |> require_ok "retry receipt confirmation"
    in
    Alcotest.(check bool) "the first receipt is kept" true
      (Disposition_receipt.equal recovered.receipt receipt);
    Alcotest.(check bool) "the retry resumes the Keeper" false (read_owner ()).paused)
;;

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let pool =
    Domain_pool.create
      ~sw
      ~domain_count:1
      (Eio.Stdenv.domain_mgr env)
  in
  Executor_pool_ref.For_testing.with_pool
    (Domain_pool.executor_pool pool)
  @@ fun () ->
  Alcotest.run
    "paused work resume transaction"
    [ ( "transaction"
      , [ Alcotest.test_case
            "Resume_owner commits receipt and preserves pending"
            `Quick
            test_resume_owner_commits_receipt_and_preserves_pending
        ; Alcotest.test_case
            "TUI resume attempts commit distinct receipts"
            `Quick
            test_tui_resume_attempts_use_distinct_receipts
        ; Alcotest.test_case
            "Resume_owner completes prepared receipt projection"
            `Quick
            test_resume_owner_completes_prepared_receipt_projection
        ; Alcotest.test_case
            "Resume_owner commits for unregistered durable lane"
            `Quick
            test_resume_owner_commits_for_unregistered_durable_lane
        ; Alcotest.test_case
            "a resume id its receipt cannot keep"
            `Quick
            test_a_resume_id_its_receipt_cannot_keep
        ; Alcotest.test_case
            "a resume cannot take the scheduler's id"
            `Quick
            test_a_resume_cannot_take_the_schedulers_id
        ; Alcotest.test_case
            "a resume waits for a confirmed receipt"
            `Quick
            test_resume_waits_for_a_confirmed_receipt
        ] )
    ]
;;
