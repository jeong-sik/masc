(* #38859: a [Blocked] shutdown at a stage that does not hold the admission
   fence used to be left alone at boot. The fence was released, nothing
   replayed or closed the record, and an operator stop whose metadata latch
   write failed ([Meta_update]) was silently lost: the Keeper autobooted and
   the record stayed on disk for every later boot.

   Boot recovery now replays such a record to completion, or closes it with a
   warning when the Keeper or a later operation overtook it. These cases take
   the server's boot steps in order, so the boot fence restore and the recovery
   run together. *)

open Alcotest
open Masc
open Keeper_shutdown_types

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let with_workspace f =
  let base = temp_dir "keeper_shutdown_blocked_replay_" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Keeper_shutdown_finalize.register_remove_pending_confirms_by_target
         (fun _config ~target_type:_ ~target_id:_ -> Ok 0);
       Fun.protect
         ~finally:(fun () ->
           Keeper_shutdown_finalize.For_testing
           .reset_remove_pending_confirms_by_target ();
           Fs_compat.clear_fs ())
         (fun () ->
            let config = Workspace.default_config base in
            let (_init_msg : string) = Workspace.init config ~agent_name:None in
            Eio.Switch.run @@ fun sw ->
            (match
               Keeper_owner_registry.install_from_store
                 ~sw
                 ~operation_runner:None
                 config
             with
             | Ok 0 -> ()
             | Ok count -> failf "unexpected initial owner count: %d" count
             | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
            f ~config))
;;

let trace_id_exn value =
  match Keeper_id.Trace_id.of_string value with
  | Ok trace_id -> trace_id
  | Error detail -> failf "trace id rejected: %s" detail
;;

let operation_trace = "trace-blocked-replay-test"

let write_keeper_meta_exn ~(config : Workspace.config) ~keeper_name ~trace =
  let json = `Assoc [ "name", `String keeper_name; "trace_id", `String trace ] in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta ->
    (match Keeper_owner_registry.create_meta ~base_path:config.base_path meta with
     | Ok (Some _) -> ()
     | Ok None -> fail "owner create removed metadata"
     | Error error ->
       failf "owner create failed: %s" (Keeper_owner_registry.command_error_to_string error))
  | Error detail -> failf "meta fixture rejected: %s" detail
;;

let make_operation ?(operation_id = Operation_id.generate ()) ~keeper_name ~phase ~created_at () =
  { schema_version = Keeper_shutdown_types.schema_version
  ; revision = 1
  ; operation_id
  ; keeper_name
  ; lane_ownership = Dormant_meta
  ; trace_id = trace_id_exn operation_trace
  ; actor = "operator"
  ; cleanup_intent = { reason = Operator_stop_retain_meta; remove_session = false }
  ; turn_disposition = No_inflight_turn
  ; expected_backlog_version = 0
  ; owned_task_ids = []
  ; join_evidence = None
  ; phase
  ; created_at
  ; updated_at = created_at
  }
;;

(* The issue's timeline: lanes joined and tasks settled, then the retained
   latch write failed. *)
let latch_write_failed =
  Blocked { stage = Meta_update; detail = "fixture: Retain_shutdown_latch write failed" }
;;

let persist_exn ~config operation =
  match Keeper_shutdown_store.persist_new ~config operation with
  | Ok () -> ()
  | Error error -> failf "persist_new failed: %s" (Keeper_shutdown_store.error_to_string error)
;;

let recovered_exn results (operation : Keeper_shutdown_types.t) =
  let matching =
    List.filter_map
      (function
        | Ok (recovered : Keeper_shutdown_types.t)
          when Operation_id.equal recovered.operation_id operation.operation_id ->
          Some recovered
        | Ok _ -> None
        | Error detail -> failf "boot recovery failed: %s" detail)
      results
  in
  match matching with
  | [ recovered ] -> recovered
  | outcomes -> failf "expected one outcome for the operation, got %d" (List.length outcomes)
;;

let keeper_meta_exn ~(config : Workspace.config) ~keeper_name =
  match Keeper_owner_registry.get ~base_path:config.base_path ~keeper_name with
  | Error error -> failf "owner lookup failed: %s" (Keeper_owner_registry.lookup_error_to_string error)
  | Ok owner ->
    (match (Keeper_owner.projection owner).meta with
     | Some meta -> meta
     | None -> fail "Keeper metadata disappeared")
;;

let check_reclaimed ~config (operation : Keeper_shutdown_types.t) =
  match Keeper_shutdown_store.load ~config ~keeper_name:operation.keeper_name operation.operation_id with
  | Error (Keeper_shutdown_store.Not_found _) -> ()
  | Error error -> failf "record load failed: %s" (Keeper_shutdown_store.error_to_string error)
  | Ok retained -> failf "record was retained in phase %s" (phase_to_string retained.phase)
;;

let check_admission_released ~(config : Workspace.config) ~keeper_name =
  match Keeper_owner_registry.shutdown_operation_id ~base_path:config.base_path ~keeper_name with
  | Ok None -> ()
  | Ok (Some held) -> failf "admission still held by %s" (Operation_id.to_string held)
  | Error error -> failf "owner lookup failed: %s" (Keeper_owner_registry.lookup_error_to_string error)
;;

(* The case #38859 names. The latch is applied at boot, the operation
   finalizes, admission is released and the record is reclaimed. *)
let test_meta_update_operator_stop_is_replayed () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-latch" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    check bool "fixture Keeper starts unpaused" false (keeper_meta_exn ~config ~keeper_name).paused;
    let operation =
      make_operation ~keeper_name ~phase:latch_write_failed ~created_at:(Masc_domain.now_iso ()) ()
    in
    persist_exn ~config operation;
    let recovered = recovered_exn (Masc_test_deps.recover_shutdowns_at_boot ~config) operation in
    (match recovered.phase with
     | Finalized { completion = Completion_not_requested; meta_removed = false; _ } -> ()
     | phase -> failf "replay ended in %s instead of finalized" (phase_to_string phase));
    let meta = keeper_meta_exn ~config ~keeper_name in
    check bool "operator stop latch is applied" true meta.paused;
    check
      bool
      "latch names the operator stop"
      true
      (match meta.latched_reason with
       | Some (Keeper_latched_reason.Operator_paused _) -> true
       | None -> false);
    check_admission_released ~config ~keeper_name;
    check_reclaimed ~config operation)
;;

(* The Keeper ran after the stop blocked: its trace moved on. Replaying the
   old snapshot would stop a different run, so the record is closed with a
   warning, reclaimed, and the Keeper is left as it is. *)
let test_trace_change_closes_instead_of_replaying () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-trace-moved" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:"trace-blocked-replay-later-run";
    let operation =
      make_operation ~keeper_name ~phase:latch_write_failed ~created_at:(Masc_domain.now_iso ()) ()
    in
    persist_exn ~config operation;
    let recovered = recovered_exn (Masc_test_deps.recover_shutdowns_at_boot ~config) operation in
    (match recovered.phase with
     | Superseded
         (Boot_replay_abandoned
            { blocked = { stage = Meta_update; _ }; abandonment = Keeper_trace_changed }) -> ()
     | phase -> failf "trace change ended in %s" (phase_to_string phase));
    check bool "Keeper is not paused by a stale stop" false (keeper_meta_exn ~config ~keeper_name).paused;
    check_admission_released ~config ~keeper_name;
    check_reclaimed ~config operation)
;;

(* A later operation exists for the same Keeper. Only the newest may act, so
   the older blocked stop is closed and reclaimed; the newer one keeps its
   own fence and is not disturbed. *)
let test_newer_operation_overtakes_blocked_stop () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-overtaken" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let older =
      make_operation ~keeper_name ~phase:latch_write_failed ~created_at:"2026-09-01T00:00:00Z" ()
    in
    let newer =
      make_operation
        ~keeper_name
        ~phase:(Blocked { stage = Meta_remove; detail = "fixture: newer fenced failure" })
        ~created_at:"2026-09-02T00:00:00Z"
        ()
    in
    persist_exn ~config older;
    persist_exn ~config newer;
    let results = Masc_test_deps.recover_shutdowns_at_boot ~config in
    let closed = recovered_exn results older in
    (match closed.phase with
     | Superseded (Boot_replay_abandoned { abandonment = Newer_operation by; _ }) ->
       check string "names the newer operation" (Operation_id.to_string newer.operation_id)
         (Operation_id.to_string by)
     | phase -> failf "older stop ended in %s" (phase_to_string phase));
    let kept = recovered_exn results newer in
    check bool "newer fenced operation keeps the fence" true (requires_admission_fence kept);
    check bool "Keeper is not paused by the overtaken stop" false (keeper_meta_exn ~config ~keeper_name).paused;
    check_reclaimed ~config older)
;;

(* The later operation is settled, so recovery reclaims its record.
   That record is the only evidence that the older blocked stop was overtaken.
   Records are recovered in operation id order, so the ids choose which of the
   two goes first; the Keeper the operator resumed stays unpaused either way. *)
let operation_id_exn value =
  match Operation_id.of_string value with
  | Ok operation_id -> operation_id
  | Error detail -> failf "operation id rejected: %s" detail
;;

let low_operation_id = "shutdown-00000000-0000-4000-8000-000000000001"
let high_operation_id = "shutdown-00000000-0000-4000-8000-000000000002"

let persist_overtaken_pair_exn
    ?(newer_created_at = "2026-09-02T00:00:00Z")
    ~config
    ~keeper_name
    ~older_id
    ~newer_id
    ()
  =
  let older =
    make_operation
      ~operation_id:(operation_id_exn older_id)
      ~keeper_name
      ~phase:latch_write_failed
      ~created_at:"2026-09-01T00:00:00Z"
      ()
  in
  let newer =
    make_operation
      ~operation_id:(operation_id_exn newer_id)
      ~keeper_name
      ~phase:(Superseded (Operator_metadata_update { actor = "operator" }))
      ~created_at:newer_created_at
      ()
  in
  persist_exn ~config older;
  persist_exn ~config newer;
  older, newer
;;

let check_overtaken_stop_closed
    ~config
    ~keeper_name
    ~older
    ~(newer : Keeper_shutdown_types.t)
  =
  let closed = recovered_exn (Masc_test_deps.recover_shutdowns_at_boot ~config) older in
  (match closed.phase with
   | Superseded (Boot_replay_abandoned { abandonment = Newer_operation by; _ }) ->
     check
       string
       "names the newer operation"
       (Operation_id.to_string newer.operation_id)
       (Operation_id.to_string by)
   | phase -> failf "older stop ended in %s" (phase_to_string phase));
  check_reclaimed ~config older;
  (* The newer record may outlive this boot; the next one reclaims it. *)
  ignore
    (Masc_test_deps.recover_shutdowns_at_boot ~config
     : (Keeper_shutdown_types.t, string) result list);
  check_reclaimed ~config newer;
  check
    bool
    "Keeper is not paused by the overtaken stop"
    false
    (keeper_meta_exn ~config ~keeper_name).paused;
  check_admission_released ~config ~keeper_name
;;

let test_settled_newer_operation_recovered_first () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-newer-first" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let older, newer =
      persist_overtaken_pair_exn
        ~config
        ~keeper_name
        ~older_id:high_operation_id
        ~newer_id:low_operation_id
        ()
    in
    check_overtaken_stop_closed ~config ~keeper_name ~older ~newer)
;;

let test_settled_newer_operation_recovered_last () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-older-first" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let older, newer =
      persist_overtaken_pair_exn
        ~config
        ~keeper_name
        ~older_id:low_operation_id
        ~newer_id:high_operation_id
        ()
    in
    check_overtaken_stop_closed ~config ~keeper_name ~older ~newer)
;;

(* The startup sweep of aged records removes settled operations too, before a
   later boot has closed the blocked stop. *)
let test_settled_newer_operation_survives_sweep () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-sweep" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let older, newer =
      persist_overtaken_pair_exn
        ~config
        ~keeper_name
        ~older_id:low_operation_id
        ~newer_id:high_operation_id
        ()
    in
    (match
       Keeper_shutdown_store.prune_terminal_and_empty_dirs
         ~now:(Unix.gettimeofday () +. 60.)
         ~config
         ~older_than_seconds:0.
         ()
     with
     | Ok (_ : Keeper_shutdown_store.prune_report) -> ()
     | Error error -> failf "sweep failed: %s" (Keeper_shutdown_store.error_to_string error));
    check_overtaken_stop_closed ~config ~keeper_name ~older ~newer)
;;

(* A record that cannot be read may be a blocked stop. The settled record stays
   while it is unreadable, so the stop is still overtaken once it reads again. *)
let test_settled_newer_operation_survives_unreadable_sibling () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-unreadable" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let older, newer =
      persist_overtaken_pair_exn
        ~config
        ~keeper_name
        ~older_id:low_operation_id
        ~newer_id:high_operation_id
        ()
    in
    let older_path =
      match Keeper_shutdown_store.path ~config ~keeper_name older.operation_id with
      | Ok path -> path
      | Error error -> failf "record path failed: %s" (Keeper_shutdown_store.error_to_string error)
    in
    let older_record = In_channel.with_open_bin older_path In_channel.input_all in
    let write_older_record content =
      Out_channel.with_open_bin older_path (fun channel ->
        Out_channel.output_string channel content)
    in
    write_older_record "{not-json";
    (match
       Keeper_shutdown_store.delete_terminal ~config ~keeper_name ~operation_id:newer.operation_id
     with
     | Error (Keeper_shutdown_store.Decode_error _) -> ()
     | Error error ->
       failf "unexpected delete error: %s" (Keeper_shutdown_store.error_to_string error)
     | Ok Keeper_shutdown_store.Terminal_deleted ->
       fail "settled record was deleted beside an unreadable one"
     | Ok Keeper_shutdown_store.Terminal_retained ->
       fail "the unreadable record was not reported");
    write_older_record older_record;
    check_overtaken_stop_closed ~config ~keeper_name ~older ~newer)
;;

(* [created_at] has whole seconds, so two operations can share one. Their order
   is then unknown and the stop is left unreplayed, on every later boot too:
   the first boot must not remove the record that says so. *)
let test_same_second_operation_keeps_stop_unreplayed () =
  with_workspace (fun ~config ->
    let keeper_name = "blocked-replay-same-second" in
    write_keeper_meta_exn ~config ~keeper_name ~trace:operation_trace;
    let blocked, _settled =
      persist_overtaken_pair_exn
        ~newer_created_at:"2026-09-01T00:00:00Z"
        ~config
        ~keeper_name
        ~older_id:low_operation_id
        ~newer_id:high_operation_id
        ()
    in
    List.iter
      (fun boot ->
         let left = recovered_exn (Masc_test_deps.recover_shutdowns_at_boot ~config) blocked in
         check
           bool
           (boot ^ " leaves the stop blocked")
           true
           (match left.phase with
            | Blocked _ -> true
            | _ -> false);
         check
           bool
           (boot ^ " leaves the Keeper unpaused")
           false
           (keeper_meta_exn ~config ~keeper_name).paused)
      [ "first boot"; "second boot" ])
;;

let () =
  run
    "keeper_shutdown_blocked_replay"
    [ ( "boot replay"
      , [ test_case
            "Meta_update operator stop is replayed to the latch"
            `Quick
            test_meta_update_operator_stop_is_replayed
        ; test_case
            "trace change closes instead of replaying"
            `Quick
            test_trace_change_closes_instead_of_replaying
        ; test_case
            "newer operation overtakes a blocked stop"
            `Quick
            test_newer_operation_overtakes_blocked_stop
        ; test_case
            "settled newer operation recovered first"
            `Quick
            test_settled_newer_operation_recovered_first
        ; test_case
            "settled newer operation recovered last"
            `Quick
            test_settled_newer_operation_recovered_last
        ; test_case
            "settled newer operation survives the sweep"
            `Quick
            test_settled_newer_operation_survives_sweep
        ; test_case
            "settled newer operation survives an unreadable sibling"
            `Quick
            test_settled_newer_operation_survives_unreadable_sibling
        ; test_case
            "same-second operation keeps the stop unreplayed"
            `Quick
            test_same_second_operation_keeps_stop_unreplayed
        ] )
    ]
;;
