open Alcotest
open Masc

module Sub = Lane_addon_subscription
module Store = Lane_addon_store
module T = Lane_addon_types
module Wake = Server_lane_subscription_wake

let ok = function Ok value -> value | Error detail -> fail detail

let rec remove path =
  if Sys.file_exists path then
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path

let with_workspace f =
  let base = Filename.temp_dir "lane-sub-wake-" "" in
  let old_cfg = Sys.getenv_opt "MASC_CONFIG_DIR" in
  let old_override = Sys.getenv_opt "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" in
  let old_reg = Atomic.get Workspace_hooks.schedule_wake_target_registered_fn in
  Unix.putenv "MASC_CONFIG_DIR" (Filename.concat base ".masc/config");
  Unix.putenv "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" "true";
  Atomic.set Workspace_hooks.schedule_wake_target_registered_fn (fun _config keeper ->
    Ok (String.equal keeper "researcher"));
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.schedule_wake_target_registered_fn old_reg;
      (match old_cfg with None -> Unix.unsetenv "MASC_CONFIG_DIR" | Some v -> Unix.putenv "MASC_CONFIG_DIR" v);
      (match old_override with
       | None -> Unix.unsetenv "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE"
       | Some v -> Unix.putenv "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" v);
      remove base)
    (fun () ->
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        let config = Workspace.default_config base in
        Fs_compat.mkdir_p (Workspace.masc_dir config);
        f config))

let current_revision config =
  let inspect =
    Sub.handle
      ~access:Lane_addon_sources.Operator_configuration
      ~config
      ~caller:"operator"
      (`Assoc ["operation", `String "inspect"])
    |> ok
  in
  Yojson.Safe.Util.member "source_revision" inspect

let save_subs config subs =
  let rev_fields =
    match current_revision config with
    | `Null -> []
    | rev -> ["expected_source_revision", rev]
  in
  Sub.handle
    ~access:Lane_addon_sources.Operator_configuration
    ~config
    ~caller:"operator"
    (`Assoc (("operation", `String "save") :: ("subscriptions", `List subs) :: rev_fields))
  |> ok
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
      ; "phase", T.phase_to_json T.Attached
      ; "observation_seq", `Int seq
      ; "package", `Assoc
          [ "outputs", `Assoc ["changes", `Assoc ["lanes", `List [`String "changes"]]]
          ; "resources", `Assoc ["max_reply_bytes", `Int 8192]
          ]
      ])
  |> ok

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

    (* Disabling wake=false cancels the pending seq 1 wake. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let disable_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "disabling wake cancels pending seq 1 wake" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq1_id | _ -> false) disable_outcomes);
    check int "0 pending wakes after wake=false" 0 (active_wake_count config);
    (match Schedule_store.get_schedule config ~schedule_id:seq1_id with
     | Some req ->
       check bool "seq 1 schedule recorded as Cancelled" true (req.status = Schedule_domain.Cancelled)
     | None -> fail "expected cancelled seq 1 schedule row to remain retained");

    (* Re-enabling wake=true WITHOUT any new observation (still seq 3) enqueues seq 3 gen 0. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq3_gen0_id = id_for ~generation:0 3 in
    let seq3_gen0_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "re-enabling at unread seq 3 enqueues gen 0" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen0_id | _ -> false) seq3_gen0_outcomes);
    check int "1 pending wake after re-enable at seq 3" 1 (active_wake_count config);

    (* Toggle wake off and immediately back on at the EXACT SAME unread seq 3: Cancelled row must not block gen 1. *)
    save_subs config [sub_json ~keeper:"researcher" ~wake:false];
    let cancel_seq3_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "disabling cancels seq 3 gen 0" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq3_gen0_id | _ -> false) cancel_seq3_outcomes);
    check int "0 pending wakes after second disable" 0 (active_wake_count config);

    save_subs config [sub_json ~keeper:"researcher" ~wake:true];
    let seq3_gen1_id = id_for ~generation:1 3 in
    let seq3_gen1_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "re-enabling on same seq 3 after Cancelled enqueues gen 1" true
      (List.exists (function Wake.For_testing.Enqueued id -> String.equal id seq3_gen1_id | _ -> false) seq3_gen1_outcomes);
    check int "1 pending wake for seq 3 gen 1" 1 (active_wake_count config);

    (* Removing the subscription altogether also cancels its pending wake. *)
    save_subs config [];
    let remove_outcomes = Wake.For_testing.enqueue_due_wakes_detailed ~now ~runner_tick_sec:15.0 ~config () |> ok in
    check bool "removing subscription cancels pending seq 3 gen 1 wake" true
      (List.exists (function Wake.For_testing.Cancelled_stale id -> String.equal id seq3_gen1_id | _ -> false) remove_outcomes);
    check int "0 pending wakes after subscription removal" 0 (active_wake_count config))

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

let () =
  run "Server lane subscription wake"
    [ "schedule wake dispatch",
      [ test_case "coalesces 3 unread observations into 1 wake and cancels on disable/remove" `Quick
          coalesces_burst_to_one_wake_and_cancels_on_disable_or_remove
      ; test_case "respects keeper read visibility for private producers" `Quick
          private_producer_emits_no_wake
      ]
    ]
