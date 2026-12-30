open Alcotest
open Schedule_domain
open Schedule_store
open Test_schedule_store_fixture

(* Remove the primary ledger while leaving the .last-good mirror alone, the way an
   out-of-band deletion does (rm, partial rsync, a cleanup script). *)
let delete_primary config =
  Workspace_core.delete_path config (schedules_path config);
  check bool "primary ledger removed" false
    (Workspace_utils.path_exists config (schedules_path config))
;;

let test_startup_recovery_refuses_corrupt_ledger () =
  with_workspace
  @@ fun config ->
  let request = make_request ~schedule_id:"corrupt-recovery" () in
  ignore (insert_ok config request);
  corrupt_both config;
  let primary_before = Workspace_core.read_text config (schedules_path config) in
  let recovery_before = Workspace_core.read_text config (recovery_path config) in
  (match
     recover_running_on_startup config ~now:203.0
   with
   | Error (Corrupt_ledger _) -> ()
   | Error err -> fail ("expected Corrupt_ledger, got: " ^ store_error_to_string err)
   | Ok _ -> fail "startup recovery silently replaced corrupt ledger");
  check string "corrupt primary preserved" primary_before
    (Workspace_core.read_text config (schedules_path config));
  check string "corrupt recovery preserved" recovery_before
    (Workspace_core.read_text config (recovery_path config))
;;

let test_read_empty_when_file_absent () =
  with_workspace
  @@ fun config ->
  (* A pristine workspace has no schedules.json yet. *)
  let state =
    match read_state_result config with
    | Ok state -> state
    | Error error -> fail (read_error_to_string error)
  in
  check int "fresh store has no schedules" 0 (List.length state.schedules);
  check int "fresh store has no wakes" 0 (List.length state.wakes)
;;

let test_read_observation_preserves_source_without_repairing () =
  with_workspace @@ fun config ->
  let observe expected_source expected_count =
    match read_state_observed config with
    | Ok (state, source) ->
      check bool "exact read source" true (source = expected_source);
      check int "observed schedules" expected_count (List.length state.schedules)
    | Error error -> fail (read_error_to_string error)
  in
  observe Uninitialized 0;
  ignore (insert_ok config (make_request ()));
  observe Primary_ledger 1;
  Workspace_core.write_text config (schedules_path config) "{unreadable primary";
  let primary_before = Workspace_core.read_text config (schedules_path config) in
  let mirror_before = Workspace_core.read_text config (recovery_path config) in
  observe (Recovery_mirror Primary_unusable) 1;
  check string "observation does not repair primary" primary_before
    (Workspace_core.read_text config (schedules_path config));
  check string "observation preserves mirror" mirror_before
    (Workspace_core.read_text config (recovery_path config));
  delete_primary config;
  observe (Recovery_mirror Primary_missing) 1;
  check bool "observation does not recreate primary" false
    (Workspace_utils.path_exists config (schedules_path config));
  corrupt_both config;
  match read_state_observed config with
  | Error (Corrupt_read_ledger _) -> ()
  | Ok _ -> fail "unreadable store became an observed empty ledger"
;;

let test_read_error_when_both_unparseable () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  corrupt_both config;
  match read_state_result config with
  | Error (Corrupt_read_ledger { primary_err; recovery_err }) ->
    check bool "primary error is non-empty" true (String.length primary_err > 0);
    check bool "recovery error reported" true (Option.is_some recovery_err)
  | Ok _ -> fail "corrupt ledger returned a readable state"
;;

let test_read_state_raises_on_corrupt () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  corrupt_both config;
  match read_state config with
  | _ -> fail "read_state silently returned a state for a corrupt ledger"
  | exception Schedule_store.Corrupt_ledger_exn _ -> ()
;;

(* [load] decides over two probes — the primary ledger and its [.last-good]
   mirror — and an absent mirror is the only recovery result whose meaning
   depends on which way the primary failed: an uninitialised store is [Fresh],
   a broken primary with no mirror is [Corrupt].

   [corrupt_both] leaves the mirror present-but-unparseable, so neither of
   these two inputs was covered. Collapsing the primary axis would turn the
   second into an empty state, which is the silent-data-loss shape
   [test_mutation_refused_and_preserves_corrupt_ledger] exists to prevent. *)
let test_absent_mirror_separates_uninitialised_from_corrupt () =
  with_workspace
  @@ fun config ->
  (match Schedule_store.read_state_result config with
   | Ok state ->
     check int "an uninitialised store reads as empty" 0
       (List.length state.Schedule_store.schedules)
   | Error error ->
     failf
       "an uninitialised store must not read as corrupt: %s"
       (Schedule_store.read_error_to_string error));
  let req = make_request () in
  ignore (insert_ok config req);
  Workspace_core.write_text config (schedules_path config) "{not json";
  Workspace_core.delete_path config (recovery_path config);
  check bool "recovery mirror removed" false
    (Workspace_utils.path_exists config (recovery_path config));
  match Schedule_store.read_state_result config with
  | Ok _ -> fail "a broken primary with no mirror must not read as empty"
  | Error (Schedule_store.Corrupt_read_ledger { recovery_err; _ }) ->
    check (option string) "no mirror means no recovery detail" None recovery_err
;;

(* The core silent-failure-to-data-loss regression: a mutation on a corrupt
   ledger must be refused (typed [Corrupt_ledger]) and must NOT overwrite the
   present-but-corrupt files with an empty default. *)
let test_duplicate_schedule_id_is_not_a_deletion_target () =
  with_workspace @@ fun config ->
  let row = make_request ~schedule_id:"ambiguous" () in
  ignore (insert_ok config row);
  let before = read_state config in
  let duplicate = make_request ~schedule_id:row.schedule_id () in
  let serialized = Yojson.Safe.to_string
    (`Assoc [
        "version", `Int before.version;
        "updated_at", `Float before.updated_at;
        "schedules", `List (List.map Schedule_domain.schedule_request_to_yojson [row; duplicate]);
        "wakes", `List [] ]) in
  Workspace_core.write_text config (schedules_path config) serialized;
  check bool "ambiguous primary cannot authorize an all-terminal prune" true
    (Result.is_error (prune_completed ~scope:All_terminal config));
  check bool "ambiguous primary cannot authorize one instance either" true
    (Result.is_error (prune_completed ~scope:(Selected_terminal {
        schedule_id = row.schedule_id; instance_id = row.schedule_instance_id }) config));
  check string "repairable ledger remains untouched" serialized
    (Workspace_core.read_text config (schedules_path config))
;;

let test_mutation_refused_and_preserves_corrupt_ledger () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  corrupt_both config;
  let primary_before = Workspace_core.read_text config (schedules_path config) in
  let recovery_before = Workspace_core.read_text config (schedules_recovery_path config) in
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"sched-2" ()) with
   | Ok _ -> fail "insert on corrupt ledger unexpectedly succeeded"
   | Error (Corrupt_ledger _) -> ()
   | Error err -> fail ("expected Corrupt_ledger, got: " ^ store_error_to_string err));
  let primary_after = Workspace_core.read_text config (schedules_path config) in
  let recovery_after = Workspace_core.read_text config (schedules_recovery_path config) in
  check string "corrupt primary preserved" primary_before primary_after;
  check string "corrupt recovery preserved" recovery_before recovery_after
;;

let test_insert_surfaces_primary_write_failure () =
  with_workspace
  @@ fun config ->
  (* A directory at schedules_path breaks the *read* load_for_mutation does
     before ever reaching write_state (Eio.Io reports "Is a directory" on the
     readv, which load classifies as Corrupt_ledger) - it never exercises the
     write-failure path this test names. Inject a write-only failure instead:
     the ledger directory itself is made read-only *after* the (nonexistent-
     file) read succeeds, so save_file_atomic's temp-file creation for
     the write is what fails. *)
  let masc_dir = Workspace_utils.masc_dir config in
  Unix.chmod masc_dir 0o500;
  Fun.protect
    ~finally:(fun () -> Unix.chmod masc_dir 0o755)
    (fun () ->
       let request =
         make_request ~schedule_id:"persist-fail" ()
       in
       match insert_request config ~runner_tick_sec request with
       | Error (Persistence_failed msg) ->
         check bool "failure detail is surfaced" true (String.length msg > 0)
       | Error err ->
         fail ("expected Persistence_failed, got: " ^ store_error_to_string err)
       | Ok _ -> fail "insert unexpectedly succeeded when the ledger dir is read-only")
;;

let test_insert_keeps_primary_commit_when_recovery_write_fails () =
  with_workspace
  @@ fun config ->
  (* A directory at the mirror path breaks the mirror *write*. It also breaks the
     mirror *read*, and load probes the mirror whenever the primary is absent, so
     the injection needs a parseable primary in place first: load then resolves
     from the primary and never reaches the probe, leaving write_state's mirror
     write as the only failing step this test names. *)
  let committed = make_request ~schedule_id:"recovery-mirror-committed" () in
  ignore (insert_ok config committed);
  Workspace_core.delete_path config (schedules_recovery_path config);
  Unix.mkdir (schedules_recovery_path config) 0o755;
  let request =
    make_request ~schedule_id:"recovery-mirror-fail" ()
  in
  (match insert_request config ~runner_tick_sec request with
   | Ok stored -> check string "stored id" request.schedule_id stored.schedule_id
   | Error err ->
     fail
       ("recovery mirror failure should not fail committed primary write: "
        ^ store_error_to_string err));
  (match get_schedule config ~schedule_id:request.schedule_id with
   | Some stored -> check string "primary has schedule" request.schedule_id stored.schedule_id
   | None -> fail "primary schedule missing after recovery mirror failure");
  match get_schedule config ~schedule_id:committed.schedule_id with
  | Some stored ->
    check string "primary keeps the earlier schedule" committed.schedule_id
      stored.schedule_id
  | None -> fail "earlier schedule lost after recovery mirror failure"
;;

let test_cancel_refused_on_corrupt_ledger () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"cancel-corrupt" () in
  ignore (insert_ok config req);
  corrupt_both config;
  match cancel_request config ~schedule_id:"cancel-corrupt" with
  | Ok _ -> fail "cancel on corrupt ledger unexpectedly succeeded"
  | Error (Corrupt_ledger _) -> ()
  | Error err -> fail ("expected Corrupt_ledger, got: " ^ store_error_to_string err)
;;

(* [.last-good] must hold a parseable snapshot, never a mirror of corruption. *)
let test_last_good_is_parseable_after_good_write () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  let recovery_json = Workspace_core.read_json config (schedules_recovery_path config) in
  match Schedule_store.state_of_yojson recovery_json with
  | Ok state -> check int "last-good holds the schedule" 1 (List.length state.schedules)
  | Error msg -> fail (".last-good is not parseable: " ^ msg)
;;

(* The out-of-band-deletion arm of the same silent-failure-to-data-loss
   regression: an absent primary next to a parseable mirror is not a fresh
   store. The mirror remains readable evidence even though mutations cannot
   use it as authority. *)
let test_absent_primary_recovers_from_last_good () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"vanished-primary" () in
  ignore (insert_ok config req);
  delete_primary config;
  let recovered = read_state config in
  check int "schedule recovered from last-good" 1 (List.length recovered.schedules);
  check string "recovered schedule id" req.schedule_id
    (List.hd recovered.schedules).schedule_id
;;

let test_mutations_refuse_stale_mirror () =
  List.iter (fun cause ->
    with_workspace @@ fun config ->
    let request = insert_ok config (make_request ~schedule_id:"cancelled-primary" ()) in
    let stale_mirror = Workspace_core.read_text config (recovery_path config) in
    ignore (store_ok "cancel authoritative request"
      (cancel_request config ~schedule_id:request.schedule_id));
    ignore (insert_ok config (make_request ~schedule_id:"primary-only" ()));
    let authoritative = Workspace_core.read_text config (schedules_path config) in
    let finished = Workspace_core.read_text config (finished_schedules_path config) in
    Workspace_core.write_text config (recovery_path config) stale_mirror;
    let broken = "{unreadable file" in
    (match cause with
     | Primary_missing -> delete_primary config
     | Primary_unusable -> Workspace_core.write_text config (schedules_path config) broken
     | Finished_unusable ->
       Workspace_core.write_text config (finished_schedules_path config) broken);
    let check_preserved () =
      check string "stale mirror remains evidence" stale_mirror
        (Workspace_core.read_text config (recovery_path config));
      check bool "notes log is not created while primary is unavailable" false
        (Sys.file_exists (schedule_notes_path config));
      match cause with
      | Primary_missing -> check bool "missing primary is not recreated" false
          (Workspace_utils.path_exists config (schedules_path config))
      | Primary_unusable -> check string "unreadable primary is not replaced" broken
          (Workspace_core.read_text config (schedules_path config))
      | Finished_unusable ->
        check string "unreadable finished file is not replaced" broken
          (Workspace_core.read_text config (finished_schedules_path config));
        check string "the primary beside it is not written" authoritative
          (Workspace_core.read_text config (schedules_path config))
    in
    let operations =
      [ "insert", (fun () -> insert_request config ~runner_tick_sec
            (make_request ~schedule_id:"must-not-insert" ()) |> Result.map ignore)
      ; "update", (fun () -> update_request config ~authority:Operator_authority
            ~now:150.0 ~runner_tick_sec request |> Result.map ignore)
      ; "cancel", (fun () -> cancel_request config ~schedule_id:request.schedule_id
            |> Result.map ignore)
      ; "append note", (fun () -> append_note config ~schedule_id:request.schedule_id
            ~author_id:"operator" ~author_kind:Human_operator ~body:"must not append"
            ~now:201.0 |> Result.map ignore)
      ; "due tick", (fun () -> refresh_due config ~now:201.0 |> Result.map ignore)
      ; "retire consumer", (fun () -> cancel_matching config ~should_cancel:(fun _ -> true))
      ; "startup recovery", (fun () -> recover_running_on_startup config ~now:201.0
            |> Result.map ignore)
      ; "prune", (fun () -> prune_completed ~scope:All_terminal config |> Result.map ignore)
      ]
    in
    List.iter (fun (label, mutate) ->
      (match mutate () with
       | Error (Primary_ledger_unavailable observed) ->
         check bool (label ^ " preserves primary failure kind") true (observed = cause)
       | Error err -> fail (label ^ ": " ^ store_error_to_string err)
       | Ok () -> fail (label ^ " promoted a recovery mirror to authority"));
      check_preserved ()) operations;
    (match read_state_observed config with
     | Ok (state, Recovery_mirror observed) ->
       check bool "read retains provenance" true (observed = cause);
       check int "mirror remains readable" 1 (List.length state.schedules)
     | Ok (_, (Primary_ledger | Uninitialized)) -> fail "mirror became authoritative"
     | Error err -> fail (read_error_to_string err));
    check_preserved ();
    (* Restoring the known authoritative bytes permits subsequent mutations. *)
    Workspace_core.write_text config (schedules_path config) authoritative;
    Workspace_core.write_text config (finished_schedules_path config) finished;
    ignore (insert_ok config (make_request ~schedule_id:"after-authority-restored" ()));
    match get_schedule config ~schedule_id:request.schedule_id with
    | Some stored -> check_status "cancelled schedule stays cancelled" Cancelled stored.status
    | None -> fail "cancelled schedule disappeared")
    [Primary_missing; Primary_unusable; Finished_unusable]
;;

let test_startup_recovery_refuses_stale_running_mirror () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"already-settled" ()) in
  ignore (store_ok "due" (refresh_due config ~now:201.0));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id:request.schedule_id) in
  let running_mirror = Workspace_core.read_text config (recovery_path config) in
  ignore (store_ok "accept" (accept_running config ~now:203.0 ~attempt:started.attempt ()));
  Workspace_core.write_text config (recovery_path config) running_mirror;
  delete_primary config;
  (match recover_running_on_startup config ~now:204.0 with
   | Error (Primary_ledger_unavailable Primary_missing) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "startup recovery revived a settled wake from the mirror");
  check bool "startup recovery does not recreate primary" false
    (Workspace_utils.path_exists config (schedules_path config));
  check string "running mirror preserved" running_mirror
    (Workspace_core.read_text config (recovery_path config))
;;

let test_absent_primary_and_absent_mirror_reads_fresh () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ()));
  delete_primary config;
  Workspace_core.delete_path config (recovery_path config);
  match read_state_result config with
  | Ok state ->
    check int "no schedules when both files are gone" 0 (List.length state.schedules);
    check int "no wakes when both files are gone" 0 (List.length state.wakes)
  | Error error -> fail (read_error_to_string error)
;;

let test_absent_primary_with_unparseable_mirror_is_corrupt () =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ()));
  Workspace_core.write_text config (recovery_path config) "}also not json";
  delete_primary config;
  let mirror_before = Workspace_core.read_text config (recovery_path config) in
  (match read_state_result config with
   | Error (Corrupt_read_ledger { primary_err; recovery_err }) ->
     check bool "absent primary is described" true (String.length primary_err > 0);
     check bool "mirror error reported" true (Option.is_some recovery_err)
   | Ok _ ->
     fail "absent primary with an unparseable mirror returned a readable state");
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"sched-2" ()) with
   | Ok _ -> fail "insert unexpectedly succeeded against an unparseable mirror"
   | Error (Corrupt_ledger _) -> ()
   | Error err -> fail ("expected Corrupt_ledger, got: " ^ store_error_to_string err));
  check string "unparseable mirror preserved" mirror_before
    (Workspace_core.read_text config (recovery_path config));
  check bool "refused mutation did not recreate the primary" false
    (Workspace_utils.path_exists config (schedules_path config))
;;

let suites =
  [ ( "corruption"
    , [ test_case "absent ledger reads empty" `Quick
            test_read_empty_when_file_absent
      ; test_case "read provenance preserves bytes and source" `Quick
            test_read_observation_preserves_source_without_repairing
      ; test_case "both unparseable return read error" `Quick
            test_read_error_when_both_unparseable
      ; test_case "startup recovery refuses corrupt ledger" `Quick
            test_startup_recovery_refuses_corrupt_ledger
      ; test_case "read_state raises on corrupt ledger" `Quick
            test_read_state_raises_on_corrupt
      ; test_case "absent mirror separates uninitialised from corrupt" `Quick
            test_absent_mirror_separates_uninitialised_from_corrupt
      ; test_case "ambiguous public ids cannot authorize pruning" `Quick
            test_duplicate_schedule_id_is_not_a_deletion_target
      ; test_case "mutation refused and corrupt ledger preserved" `Quick
            test_mutation_refused_and_preserves_corrupt_ledger
      ; test_case "primary write failure is surfaced" `Quick
            test_insert_surfaces_primary_write_failure
      ; test_case "recovery mirror write failure preserves primary" `Quick
            test_insert_keeps_primary_commit_when_recovery_write_fails
      ; test_case "cancel refused on corrupt ledger" `Quick
            test_cancel_refused_on_corrupt_ledger
      ; test_case "last-good is parseable after good write" `Quick
            test_last_good_is_parseable_after_good_write
      ; test_case "absent primary recovers from last-good" `Quick
            test_absent_primary_recovers_from_last_good
      ; test_case "all mutations refuse a stale recovery mirror" `Quick
            test_mutations_refuse_stale_mirror
      ; test_case "startup recovery cannot revive a settled wake from a mirror" `Quick
            test_startup_recovery_refuses_stale_running_mirror
      ; test_case "absent primary and absent mirror read fresh" `Quick
            test_absent_primary_and_absent_mirror_reads_fresh
      ; test_case "absent primary with unparseable mirror is corrupt" `Quick
            test_absent_primary_with_unparseable_mirror_is_corrupt
      ] )
  ]
