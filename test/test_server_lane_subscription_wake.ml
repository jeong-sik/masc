open Alcotest
open Masc

module Sub = Lane_addon_subscription
module Store = Lane_addon_store
module T = Lane_addon_types
module Wake = Lane_subscription_wake

let ok = function Ok value -> value | Error detail -> fail detail

let ok_sub = function
  | Ok value -> value
  | Error err -> fail (Sub.error_to_string err)

let ok_store = function
  | Ok value -> value
  | Error err -> fail (Schedule_store.store_error_to_string err)

let ok_service = function
  | Ok value -> value
  | Error err -> fail (Schedule_service.service_error_to_string err)

let with_workspace f =
  let base = Filename.temp_dir "lane-sub-wake-" "" in
  let old_reg = Atomic.get Workspace_hooks.schedule_wake_target_registered_fn in
  Atomic.set Workspace_hooks.schedule_wake_target_registered_fn (fun _config keeper ->
    Ok (String.equal keeper "researcher"));
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.schedule_wake_target_registered_fn old_reg;
      Fs_compat.remove_tree base)
    (fun () ->
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        let config = Workspace.default_config base in
        Fs_compat.mkdir_p (Workspace.masc_dir config);
        f config))

let current_revision config =
  let inspect =
    Sub.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration
      ~config
      ~caller:"operator"
      (`Assoc ["operation", `String "inspect"])
    |> ok_sub
  in
  Yojson.Safe.Util.member "source_revision" inspect

let save_subs config subs =
  let rev_fields =
    match current_revision config with
    | `Null -> []
    | rev -> ["expected_source_revision", rev]
  in
  Sub.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~access:Lane_addon_sources.Operator_configuration
    ~config
    ~caller:"operator"
    (`Assoc (("operation", `String "save") :: ("subscriptions", `List subs) :: rev_fields))
  |> ok_sub
  |> ignore

let write_producer ?(visibility = `Assoc ["kind", `String "shared"]) config instance_id seq =
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  Store.save_binding
    store
    ~instance_id
    (`Assoc
      [ "visibility", visibility
      ; "source_access", Lane_addon_sources.access_to_json Lane_addon_sources.Operator_configuration
      ; "instance_id", `String instance_id
      ; "run_id", `String "study"
      ; "configuration", `Assoc ["id", `String "documents"]
      ; "binding", `Assoc ["sources", `List []]
      ; "phase", T.phase_to_json T.Attached
      ; "observation_seq", `Int seq
      ; "package", `Assoc
          [ "outputs", `Assoc ["changes", `Assoc ["lanes", `List [`String "changes"]]]
          ; "resources", `Assoc ["max_reply_bytes", `Int 8192]
          ]
      ])
  |> ok

let lane_wake_rows config =
  let state = Schedule_store.read_state config in
  List.length
    (List.filter
       (fun (req : Schedule_domain.schedule_request) ->
          String.starts_with ~prefix:"lane-sub-wake:" req.schedule_id)
       state.schedules)

let active_wake_count config =
  let state = Schedule_store.read_state config in
  List.length
    (List.filter
       (fun (req : Schedule_domain.schedule_request) ->
          String.starts_with ~prefix:"lane-sub-wake:" req.schedule_id
          && match req.status with
             | Schedule_domain.Scheduled | Schedule_domain.Due | Schedule_domain.Running -> true
             | _ -> false)
       state.schedules)

let sub_json ~keeper ~wake =
  `Assoc
    [ "keeper_name", `String keeper
    ; "run_id", `String "study"
    ; "installation_id", `String "documents"
    ; "output_id", `String "changes"
    ; "wake", `Bool wake
    ]

let coalesces_burst_to_one_wake_and_cancels_on_disable_or_remove () =
  with_workspace (fun config ->
    let now = 1_780_000_000.0 in
    let expected_sub : Sub.subscription =
      { keeper_name = "researcher"
      ; run_id = "study"
      ; installation_id = "documents"
      ; output_id = "changes"
      ; wake = true
      }
    in
    let id_for ?(generation = 0) seq =
      Wake.schedule_id_of_candidate
        ~generation
        { subscription = expected_sub; instance_id = "inst-1"; after_sequence = 0; latest_sequence = seq }
    in
    write_producer config "inst-1" 1;
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    check int "wake=false creates no schedule" 0
      (List.length (Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok));
    check int "0 pending wakes when disabled" 0 (active_wake_count config);

    (* Enable wake=true; unregistered keeper 'ghost' is skipped cleanly. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:true; sub_json ~keeper:"ghost" ~wake:true];
    let seq1_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    let seq1_id = id_for 1 in
    check bool "registered keeper enqueued on seq 1" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq1_id | _ -> false) seq1_outcomes);
    check bool "unregistered keeper skipped" true
      (List.exists (function Wake.For_testing.Skipped_unregistered _ -> true | _ -> false) seq1_outcomes);
    check int "1 pending wake after seq 1" 1 (active_wake_count config);

    (* Burst observations 1 -> 2 -> 3 before Keeper reads: must coalesce into the single pending wake. *)
    write_producer config "inst-1" 2;
    let seq2_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "seq 2 coalesces onto existing seq 1 wake" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq1_id | _ -> false) seq2_outcomes);
    write_producer config "inst-1" 3;
    let seq3_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "seq 3 coalesces onto existing seq 1 wake" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq1_id | _ -> false) seq3_outcomes);
    check int "3 unread observations produce exactly 1 pending wake" 1 (active_wake_count config);
    check bool "seq 2 schedule was never created" true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:(id_for 2)));
    check bool "seq 3 schedule was never created" true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:(id_for 3)));

    (* Disabling wake=false cancels and immediately prunes the never-run seq 1 wake. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let disable_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "disabling wake cancels pending seq 1 wake" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq1_id | _ -> false) disable_outcomes);
    check int "0 pending wakes after wake=false" 0 (active_wake_count config);
    check bool "never-run cancelled seq 1 row is pruned" true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:seq1_id));
    check int "0 lane-sub-wake rows after pruning never-run cancelled wake" 0 (lane_wake_rows config);

    (* Re-enabling wake=true WITHOUT any new observation (still seq 3) enqueues seq 3 gen 0. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq3_gen0_id = id_for ~generation:0 3 in
    let seq3_gen0_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "re-enabling at unread seq 3 enqueues gen 0" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen0_id | _ -> false) seq3_gen0_outcomes);
    check int "1 pending wake after re-enable at seq 3" 1 (active_wake_count config);

    (* Repeated wake off/on toggles on the EXACT SAME unread seq 3 accumulate 0 cancelled rows and reuse gen 0. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let cancel_seq3_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "disabling cancels seq 3 gen 0" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq3_gen0_id | _ -> false) cancel_seq3_outcomes);
    check int "0 pending wakes after second disable" 0 (active_wake_count config);
    check int "0 lane-sub-wake rows after second disable" 0 (lane_wake_rows config);

    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq3_reenable_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "re-enabling on same seq 3 reuses gen 0 after prune" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen0_id | _ -> false) seq3_reenable_outcomes);
    check int "1 total lane-sub-wake row after toggle cycle" 1 (lane_wake_rows config);

    (* A leftover never-run Cancelled row (e.g. crash between cancel and prune) is swept during reconciliation. *)
    let leftover_req =
      match Schedule_store.get_schedule config ~schedule_id:seq3_gen0_id with
      | Some req -> req
      | None -> fail "expected seq 3 gen 0 schedule row before manual cancel"
    in
    let cancel_actor : Schedule_domain.actor =
      { id = "operator"; kind = Schedule_domain.Human_operator; display_name = Some "Operator" }
    in
    ignore
      (Schedule_service.cancel
         ~expected_instance_id:leftover_req.schedule_instance_id
         config
         ~authority:Schedule_store.Operator_authority
         ~schedule_id:leftover_req.schedule_id
         ~cancelled_by:cancel_actor
         ~reason:"simulate crash between cancel and prune"
         ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config)
       |> ok_service);
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let sweep_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check int "sweeping already-cancelled row emits no new cancel outcome" 0 (List.length sweep_outcomes);
    check int "0 lane-sub-wake rows after sweeping leftover cancelled row" 0 (lane_wake_rows config);

    (* Re-enable seq 3 gen 0, attach an operator note so it must be retained on cancel, and verify gen 1 on re-enable. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    ignore (Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok);
    ignore
      (Schedule_store.append_note
         config
         ~schedule_id:seq3_gen0_id
         ~author_id:"operator"
         ~author_kind:Schedule_domain.Human_operator
         ~body:"retain cancellation audit"
         ~now
       |> ok_store);
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let noted_cancel_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "disabling cancels noted seq 3 gen 0" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq3_gen0_id | _ -> false) noted_cancel_outcomes);
    (match Schedule_store.get_schedule config ~schedule_id:seq3_gen0_id with
     | Some req ->
       check bool "noted cancelled row is retained as Cancelled" true (req.status = Schedule_domain.Cancelled)
     | None -> fail "expected noted cancelled schedule row to be retained");

    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq3_gen1_id = id_for ~generation:1 3 in
    let seq3_gen1_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "re-enabling on same seq 3 with retained noted Cancelled row enqueues gen 1" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen1_id | _ -> false) seq3_gen1_outcomes);
    check int "1 pending wake for seq 3 gen 1" 1 (active_wake_count config);

    (* Removing the subscription cancels and prunes the unnoted gen 1 wake while preserving the noted gen 0 row. *)
    save_subs config [];
    let remove_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "removing subscription cancels pending seq 3 gen 1 wake" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq3_gen1_id | _ -> false) remove_outcomes);
    check int "0 pending wakes after subscription removal" 0 (active_wake_count config);
    check bool "unnoted cancelled gen 1 row is pruned" true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:seq3_gen1_id));
    check int "only noted gen 0 row remains retained" 1 (lane_wake_rows config))

let fail_schedule_row config ~schedule_id ~now ~finished_at ~failure_scope ~error =
  ignore
    (Schedule_store.refresh_due
       config
       ~now
       ~retention_days:Schedule_store.terminal_schedule_retention_days
     |> ok_store);
  let due_req =
    match Schedule_store.get_schedule config ~schedule_id with
    | Some req -> req
    | None -> fail ("missing schedule row " ^ schedule_id)
  in
  let (started : Schedule_store.started_dispatch) =
    Schedule_store.start_due_candidate ~started_at:now config ~now ~candidate:due_req
    |> ok_store
  in
  ignore
    (Schedule_store.fail_running
       ~finished_at
       config
       ~now
       ~attempt:started.attempt
       ~failure_scope
       ~error
     |> ok_store)

let write_keeper_meta config ~name ~created_at =
  let iso = Time_codec.rfc3339_of_unix created_at in
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String name
        ; "created_at", `String iso
        ; "updated_at", `String iso
        ])
    |> ok
  in
  Keeper_meta_store.replace_snapshot config meta |> ok

let failed_wake_blocks_duplicate_generations_until_keeper_recreated () =
  with_workspace (fun config ->
    let now = 1_780_000_000.0 in
    let expected_sub : Sub.subscription =
      { keeper_name = "researcher"
      ; run_id = "study"
      ; installation_id = "documents"
      ; output_id = "changes"
      ; wake = true
      }
    in
    let id_for ?(generation = 0) seq =
      Wake.schedule_id_of_candidate
        ~generation
        { subscription = expected_sub; instance_id = "inst-1"; after_sequence = 0; latest_sequence = seq }
    in
    write_producer config "inst-1" 1;
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq1_id = id_for ~generation:0 1 in
    ignore (Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok);
    fail_schedule_row
      config
      ~schedule_id:seq1_id
      ~now
      ~finished_at:(now +. 1.0)
      ~failure_scope:Schedule_store.Schedule_failure
      ~error:"rejected payload";

    (* Repeated scans on the same seq 1 must block on the permanent Schedule_failure row without minting gen 1/2. *)
    for _ = 1 to 2 do
      let outcomes =
        Wake.For_testing.enqueue_due_wakes_detailed
          ~now:(now +. 5.0)
          ~runner_tick_sec:15.0
          ~config
          ()
        |> ok
      in
      check bool "Schedule_failure blocks same-sequence re-enqueue" true
        (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq1_id | _ -> false) outcomes)
    done;
    check int "only 1 failed row retained for seq 1" 1 (lane_wake_rows config);

    (* Newer sequence 2 gets a fresh attempt even with seq 1 Failed retained. *)
    write_producer config "inst-1" 2;
    let seq2_gen0_id = id_for ~generation:0 2 in
    let seq2_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 6.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "seq 2 enqueues gen 0 despite seq 1 failure" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq2_gen0_id | _ -> false) seq2_outcomes);
    fail_schedule_row
      config
      ~schedule_id:seq2_gen0_id
      ~now:(now +. 6.0)
      ~finished_at:(now +. 10.0)
      ~failure_scope:Schedule_store.Occurrence_failure
      ~error:"keeper absent";

    (* Occurrence_rejected blocks while Keeper meta is absent. *)
    let absent_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 11.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "Occurrence_rejected blocks while keeper meta absent" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq2_gen0_id | _ -> false) absent_outcomes);
    check int "no gen 1 minted while keeper absent" 2 (lane_wake_rows config);

    (* Occurrence_rejected still blocks when existing Keeper meta predates failed_at. *)
    write_keeper_meta config ~name:"researcher" ~created_at:now;
    let older_meta_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 12.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "Occurrence_rejected blocks when keeper meta predates failure" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq2_gen0_id | _ -> false) older_meta_outcomes);
    check int "no gen 1 minted for older keeper meta" 2 (lane_wake_rows config);

    (* Once the Keeper is recreated strictly after failed_at, exactly one fresh generation (gen 1) is enqueued. *)
    write_keeper_meta config ~name:"researcher" ~created_at:(now +. 20.0);
    let seq2_gen1_id = id_for ~generation:1 2 in
    let recreated_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 21.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "recreated keeper retries seq 2 with gen 1" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq2_gen1_id | _ -> false) recreated_outcomes);
    check int "gen 0 evidence retained alongside gen 1" 3 (lane_wake_rows config);

    let repeat_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 22.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "subsequent scan coalesces onto pending seq 2 gen 1" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq2_gen1_id | _ -> false) repeat_outcomes);

    (* If gen 1 also fails with Occurrence_rejected after created_at, it blocks gen 2 (at most 1 retry per recreation). *)
    fail_schedule_row
      config
      ~schedule_id:seq2_gen1_id
      ~now:(now +. 22.0)
      ~finished_at:(now +. 25.0)
      ~failure_scope:Schedule_store.Occurrence_failure
      ~error:"keeper absent again";
    let post_fail_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 26.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "failed gen 1 blocks gen 2 without another keeper recreation" true
      (List.exists (function Wake.For_testing.Already_enqueued id -> String.equal id seq2_gen1_id | _ -> false) post_fail_outcomes);
    check int "no gen 2 minted without newer keeper creation" 3 (lane_wake_rows config);

    (* An orphaned append-only note left after an external prune prevents reusing that generation id. *)
    write_producer config "inst-1" 3;
    let seq3_gen0_id = id_for ~generation:0 3 in
    ignore
      (Wake.For_testing.enqueue_due_wakes_detailed
         ~now:(now +. 27.0)
         ~runner_tick_sec:15.0
         ~config
         ()
       |> ok);
    ignore
      (Schedule_store.append_note
         config
         ~schedule_id:seq3_gen0_id
         ~author_id:"operator"
         ~author_kind:Schedule_domain.Human_operator
         ~body:"orphaned audit note"
         ~now:(now +. 27.0)
       |> ok_store);
    let seq3_req =
      match Schedule_store.get_schedule config ~schedule_id:seq3_gen0_id with
      | Some req -> req
      | None -> fail "expected seq 3 gen 0 before cancel/prune"
    in
    let cancel_actor : Schedule_domain.actor =
      { id = "operator"; kind = Schedule_domain.Human_operator; display_name = Some "Operator" }
    in
    let cancelled =
      Schedule_service.cancel
        ~expected_instance_id:seq3_req.schedule_instance_id
        config
        ~authority:Schedule_store.Operator_authority
        ~schedule_id:seq3_req.schedule_id
        ~cancelled_by:cancel_actor
        ~reason:"simulate manual prune leaving orphaned note"
        ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config)
      |> ok_service
    in
    ignore
      (Schedule_service.prune
         ~scope:(Schedule_store.Selected_terminal
                   { schedule_id = cancelled.schedule_id; instance_id = cancelled.schedule_instance_id })
         config
       |> ok_service);
    check bool "seq 3 gen 0 removed by explicit prune" true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:seq3_gen0_id));
    let seq3_gen1_id = id_for ~generation:1 3 in
    let orphan_note_outcomes =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:(now +. 28.0)
        ~runner_tick_sec:15.0
        ~config
        ()
      |> ok
    in
    check bool "re-enqueue skips generation id with orphaned append-only note" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen1_id | _ -> false) orphan_note_outcomes);
    check int "seq 3 gen 1 added alongside prior failed rows" 4 (lane_wake_rows config))

let private_producer_emits_no_wake () =
  with_workspace (fun config ->
    let now = 1_780_000_000.0 in
    write_producer
      ~visibility:(`Assoc ["kind", `String "keeper"; "keeper", `String "other"])
      config
      "inst-priv"
      1;
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check int "foreign private producer wakes nobody" 0 (List.length outcomes);
    check int "0 pending wakes for foreign private producer" 0 (active_wake_count config))

(* While the authorization log cannot be trusted, nobody's access is judged.
   That takes no access away, so the wake that waits stays, and the list of
   subscriptions is refused, not empty. *)
let an_unjudged_access_withdraws_nothing () =
  with_workspace (fun config ->
    let scan () =
      Wake.For_testing.enqueue_due_wakes_detailed
        ~now:1_780_000_000.0 ~runner_tick_sec:15.0 ~config ()
    in
    write_producer config "inst-1" 1;
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    check int "one outcome" 1 (scan () |> ok |> List.length);
    check int "one wake waits" 1 (active_wake_count config);
    Masc_test_rbac_fixture.with_unreadable_zone (fun () ->
      check bool "the scan says that it could not tell" true (Result.is_error (scan ()));
      check bool "the subscriptions are refused" true
        (match
           Sub.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
             ~access:Lane_addon_sources.Operator_configuration ~config ~caller:"operator"
             (`Assoc ["operation", `String "inspect"])
         with
         | Error (Sub.Authorization_unread _) -> true
         | Error (Sub.Policy_rejected _ | Sub.Request_rejected _) | Ok _ -> false));
    check int "the wake still waits" 1 (active_wake_count config))

let save_while_admitting_wake () =
  with_workspace (fun config ->
    let now = 1_780_000_000.0 in
    let enqueue () = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    let enabled = sub_json ~keeper:"researcher" ~wake:true in
    let disabled = sub_json ~keeper:"researcher" ~wake:false in
    write_producer config "inst-1" 1;
    let registered = Atomic.get Workspace_hooks.schedule_wake_target_registered_fn in
    List.iter (fun updated ->
      save_subs config [enabled];
      (* Registration happens after discovery and before intake. A second
         caller saves and finishes its own reconciliation in that gap. *)
      Atomic.set Workspace_hooks.schedule_wake_target_registered_fn (fun _ _ ->
        Atomic.set Workspace_hooks.schedule_wake_target_registered_fn registered;
        save_subs config updated;
        ignore (enqueue ());
        Ok true);
      let outcomes = enqueue () in
      check bool "the old candidate was withdrawn" true
        (List.exists (function Wake.For_testing.Withdrawn _ -> true | _ -> false) outcomes);
      check int "nothing was inserted after the saving caller returned" 0 (lane_wake_rows config))
      [[disabled]; []];
    save_subs config [enabled];
    ignore (enqueue ());
    check int "a new choice can still wake" 1 (active_wake_count config))

let visible_save_reconciles_even_after_parent_failure () =
  with_workspace (fun config ->
    write_producer config "inst-1" 1;
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    ignore (Wake.For_testing.enqueue_due_wakes_detailed ~config () |> ok);
    check int "the subscription has a pending wake" 1 (active_wake_count config);
    Wake.install ();
    let replace_file path bytes = Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_parent:(fun path -> raise (Unix.Unix_error (Unix.EIO, "fsync", path))) path bytes in
    let saved = Sub.For_testing.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~replace_file ~sync_file:Unix.fsync ~sync_parent:Unix.fsync
      ~config ~caller:"operator"
      (`Assoc ["operation", `String "save"; "expected_source_revision", current_revision config;
         "subscriptions", `List [sub_json ~keeper:"researcher" ~wake:false]]) |> ok_sub in
    check bool "the answer tells the operator about the unsynced save" true
      (Yojson.Safe.Util.(member "write" saved |> member "durability") = `String "unconfirmed");
    check int "the visible opt-out has withdrawn the pending wake" 0 (active_wake_count config))

let () =
  run "Server lane subscription wake"
    [ "schedule wake dispatch",
      [ test_case "coalesces 3 unread observations into 1 wake and prunes never-run cancels" `Quick
          coalesces_burst_to_one_wake_and_cancels_on_disable_or_remove
      ; test_case "blocks duplicate generations on failed wakes until keeper recreation" `Quick
          failed_wake_blocks_duplicate_generations_until_keeper_recreated
      ; test_case "respects keeper read visibility for private producers" `Quick
          private_producer_emits_no_wake
      ; test_case "an access that nobody can judge withdraws nothing" `Quick
          an_unjudged_access_withdraws_nothing
      ; test_case "saving during registration withdraws a candidate before insertion" `Quick save_while_admitting_wake
      ; test_case "a visible save with failed parent sync still withdraws pending wakes" `Quick
          visible_save_reconciles_even_after_parent_failure
      ]
    ]
