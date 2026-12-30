open Alcotest
open Masc
open Keeper_official_client_session_store

let temp_workspace prefix =
  let path = Filename.temp_file prefix "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let cleanup_tree root =
  try Fs_compat.remove_tree root with
  | _ -> ()
;;

let with_workspace prefix f =
  let base_path = temp_workspace prefix in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () -> f base_path)
;;

let owner_epoch = "11111111-1111-4111-8111-111111111111"
let next_owner_epoch = "22222222-2222-4222-8222-222222222222"
let empty_surface =
  tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none []

let test_context_message_schema_is_part_of_the_resume_digest () =
  let expected =
    `Assoc
      [ ( "context_message_schema"
        , `String Keeper_official_client_context_codec.schema )
      ; "native_posture", `String "none"
      ; "tools", `List []
      ]
    |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string
    |> Agent_core_sha256.to_hex
  in
  Alcotest.(check string)
    "context projection participates in the durable digest"
    expected
    (Agent_core_sha256.to_hex empty_surface);
  let bare_tool_list = Agent_core_sha256.digest_string "[]" in
  Alcotest.(check bool)
    "a tools-only digest cannot resume the new projection"
    false
    (Agent_core_sha256.equal bare_tool_list empty_surface);
  let full_surface =
    tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_full []
  in
  Alcotest.(check bool)
    "native posture participates in the durable digest"
    false
    (Agent_core_sha256.equal full_surface empty_surface)
;;

let claim_new ~base_path ~keeper_name ~client_kind ~runtime_id ~owner_epoch ~at =
  claim
    ~base_path
    ~keeper_name
    ~expected:None
    ~client_kind
    ~owner_epoch
    ~runtime_id
    ~tool_surface_sha256:empty_surface
    ~updated_at:at
  |> Result.get_ok
;;

let test_clear_missing_state_does_not_create_store () =
  with_workspace "masc-clear-missing-session-" (fun base_path ->
    let keeper_name = "missing-session" in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let keeper_dir = Filename.dirname (Filename.dirname state_path) in
    Fs_compat.mkdir_p keeper_dir;
    Unix.chmod keeper_dir 0o500;
    check bool "store starts absent" false (Sys.file_exists (Filename.dirname state_path));
    Fun.protect
      ~finally:(fun () -> Unix.chmod keeper_dir 0o700)
      (fun () ->
         match clear_then ~base_path ~keeper_name Fun.id with
         | Ok () -> ()
         | Error detail -> fail detail);
    check bool
      "clear does not create an absent store"
      false
      (Sys.file_exists (Filename.dirname state_path));
    check bool
      "clear does not create an absent store lock"
      false
      (Sys.file_exists (Filename.dirname state_path ^ ".lock")))
;;

let test_clear_removes_stale_epoch_claim () =
  with_workspace "masc-clear-stale-session-" (fun base_path ->
    let keeper_name = "stale-session" in
    let _claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.
    in
    (match clear_then ~base_path ~keeper_name Fun.id with
     | Ok () -> ()
     | Error detail -> fail detail);
    check bool
      "stale process epoch is not treated as live ownership"
      true
      (load ~base_path ~keeper_name = Ok None))
;;

let test_clear_then_removes_an_undecodable_binding () =
  with_workspace "masc-clear-undecodable-session-" (fun base_path ->
    let keeper_name = "undecodable-session" in
    let _claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.
    in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let output = open_out state_path in
    Fun.protect
      ~finally:(fun () -> close_out_noerr output)
      (fun () -> output_string output "{not-json\n");
    check bool "the corrupted binding cannot resume" true
      (Result.is_error (load ~base_path ~keeper_name));
    let callback_ran =
      clear_then ~base_path ~keeper_name (fun () -> true) |> Result.get_ok
    in
    check bool "paired clear still runs" true callback_ran;
    check bool "the corrupted binding is removed" false (Sys.file_exists state_path))
;;

let test_clear_then_preserves_callback_result_after_release_failure () =
  with_workspace "masc-clear-release-failure-" (fun base_path ->
    let keeper_name = "release-failure" in
    let _claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.
    in
    let lock_path =
      path ~base_path ~keeper_name
      |> Result.get_ok
      |> Filename.dirname
      |> fun directory -> directory ^ ".lock"
    in
    let release_failure =
      { File_lock_eio.lock_path
      ; phase = File_lock_eio.Release_process_lock
      ; cause =
          { File_lock_eio.error = Unix.EIO
          ; operation = "injected_release_after_clear"
          ; argument = lock_path
          }
      ; cleanup_failure = None
      }
    in
    let result =
      Keeper_official_client_session_store.For_testing.clear_then_with_release_failure
        ~release_failure
        ~base_path
        ~keeper_name
        (fun () -> "history-cleared")
      |> Result.get_ok
    in
    check string "completed paired clear result survives" "history-cleared" result;
    check bool "the binding was removed before release failed" true
      (load ~base_path ~keeper_name = Ok None))
;;

let test_clear_then_fences_new_claim_until_callback_finishes () =
  with_workspace "masc-clear-claim-fence-" (fun base_path ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let keeper_name = "claim-fence" in
    let _claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.
    in
    let claim_started, resolve_claim_started = Eio.Promise.create () in
    let claim_done, resolve_claim_done = Eio.Promise.create () in
    let callback_ran =
      clear_then ~base_path ~keeper_name (fun () ->
        Eio.Fiber.fork ~sw (fun () ->
          Eio.Promise.resolve resolve_claim_started ();
          Eio.Promise.resolve
            resolve_claim_done
            (claim
               ~base_path
               ~keeper_name
               ~expected:None
               ~client_kind:Codex
               ~owner_epoch:next_owner_epoch
               ~runtime_id:"codex.default"
               ~tool_surface_sha256:empty_surface
               ~updated_at:2.));
        Eio.Promise.await claim_started;
        Eio.Fiber.yield ();
        check bool
          "new claim stays fenced during paired mutation"
          false
          (Eio.Promise.is_resolved claim_done);
        true)
      |> Result.get_ok
    in
    check bool "paired mutation ran" true callback_ran;
    match Eio.Promise.await claim_done with
    | Ok claimed ->
      check bool
        "claim starts only after the clear transaction"
        true
        (load ~base_path ~keeper_name = Ok (Some claimed))
    | Error detail -> fail detail)
;;

let test_roundtrip_and_settlement () =
  with_workspace "masc-official-client-store-roundtrip-" (fun base_path ->
    let keeper_name = "roundtrip" in
    check bool "missing" true (load ~base_path ~keeper_name = Ok None);
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    (match
       claim
         ~base_path
         ~keeper_name
         ~expected:(Some claimed)
         ~client_kind:Claude_code
         ~owner_epoch
         ~runtime_id:"claude-code.default"
         ~tool_surface_sha256:empty_surface
         ~updated_at:1.5
     with
     | Error _ -> ()
     | Ok _ -> fail "incomplete claim changed official client identity");
    let active =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"session-1"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"session-1"
        ~updated_at:3.0
      |> Result.get_ok
    in
    (match
       mark_turn_started
         ~base_path
         ~keeper_name
         ~expected:starting
         ~session_id:"session-1"
         ~turn_id:"turn-regressed"
         ~turn_count:(starting.turn_count - 1)
         ~updated_at:3.5
     with
     | Error _ -> ()
     | Ok _ -> fail "a regressed provider turn count mutated the durable claim");
    let inflight =
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:starting
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~turn_count:starting.turn_count
        ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~updated_at:5.0
      |> Result.get_ok
    in
    let resume_plan =
      plan_claim
        ~expected:(Some settled)
        ~client_kind:Codex
        ~runtime_id:"codex.default"
      |> Result.get_ok
    in
    check int "resume ordinal" 2 resume_plan.turn_count;
    check bool
      "resume settlement"
      true
      (resume_plan.previous_settlement
       = Some { session_id = "session-1"; turn_id = "turn-1" });
    check bool
      "resume surface requirement"
      true
      (resume_plan.required_tool_surface_sha256 = Some empty_surface);
    let changed_client_plan =
      plan_claim
        ~expected:(Some settled)
        ~client_kind:Claude_code
        ~runtime_id:"claude-code.default"
      |> Result.get_ok
    in
    check int "cross-client failover starts at turn one" 1 changed_client_plan.turn_count;
    check bool "cross-client failover never resumes old session" true
      (Option.is_none changed_client_plan.previous_settlement);
    check bool "cross-client failover has no stale tool-surface requirement" true
      (Option.is_none changed_client_plan.required_tool_surface_sha256);
    let changed_runtime_plan =
      plan_claim
        ~expected:(Some settled)
        ~client_kind:Codex
        ~runtime_id:"codex.fallback"
      |> Result.get_ok
    in
    check int "cross-runtime failover starts at turn one" 1 changed_runtime_plan.turn_count;
    check bool "cross-runtime failover never resumes old session" true
      (Option.is_none changed_runtime_plan.previous_settlement);
    match load ~base_path ~keeper_name |> Result.map_error read_error_to_string with
    | Error detail -> fail detail
    | Ok None -> fail "durable session disappeared"
    | Ok (Some loaded) ->
      check bool "exact read-back" true (loaded = settled);
      check bool "client kind" true (loaded.client_kind = Codex);
      check int "completed turns" 1 loaded.turn_count;
      (match loaded.phase with
       | Settled { session_id; turn_id } ->
         check string "session" "session-1" session_id;
         check string "turn" "turn-1" turn_id
       | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
         fail "terminal turn was not settled"))
;;

let test_duplicate_claim_and_cas_are_fail_closed () =
  with_workspace "masc-official-client-store-cas-" (fun base_path ->
    let keeper_name = "cas" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    (match
       claim
         ~base_path
         ~keeper_name
         ~expected:(Some claimed)
         ~client_kind:Codex
         ~owner_epoch
         ~runtime_id:"codex.default"
         ~tool_surface_sha256:empty_surface
         ~updated_at:2.0
     with
     | Error _ -> ()
     | Ok _ -> fail "incomplete claim admitted duplicate execution");
    let active =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"session-cas"
        ~updated_at:3.0
      |> Result.get_ok
    in
    (match
       mark_turn_starting
         ~base_path
         ~keeper_name
         ~expected:claimed
         ~session_id:"session-cas"
         ~updated_at:4.0
     with
     | Error _ -> ()
     | Ok _ -> fail "stale expected state bypassed compare-and-swap");
    match load ~base_path ~keeper_name |> Result.map_error read_error_to_string with
    | Ok (Some loaded) -> check bool "active preserved" true (loaded = active)
    | Error detail -> fail detail
    | Ok None -> fail "CAS failure removed durable state")
;;

(* A deployment that adds a tool or edits a descriptor moves the surface
   digest. Before this, a settled session then refused every turn with
   "tool surface changed before session resume", and had no way out: a
   [Settled] session was never replaced. Live fleet went 99.0% -> 71.4% on one
   such deploy (#27992). *)
let test_moved_tool_surface_starts_fresh () =
  with_workspace "masc-official-client-store-surface-" (fun base_path ->
    let keeper_name = "surface" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    let active =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"session-1"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"session-1"
        ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~turn_count:inflight.turn_count
        ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~updated_at:5.0
      |> Result.get_ok
    in
    let plan =
      plan_claim
        ~expected:(Some settled)
        ~client_kind:Codex
        ~runtime_id:"codex.default"
      |> Result.get_ok
    in
    (* Control: an unchanged surface still resumes, so the case below cannot
       pass by making every plan fresh. *)
    let same = reconcile_tool_surface plan ~tool_surface_sha256:empty_surface in
    check int "unchanged surface resumes" 2 same.turn_count;
    check bool
      "unchanged surface keeps the settlement"
      true
      (same.previous_settlement <> None);
    let moved_surface =
      tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_full []
    in
    let moved = reconcile_tool_surface plan ~tool_surface_sha256:moved_surface in
    check int "moved surface starts at ordinal 1" 1 moved.turn_count;
    check bool
      "moved surface drops the settlement"
      true
      (moved.previous_settlement = None);
    check bool
      "moved surface requires nothing"
      true
      (Option.is_none moved.required_tool_surface_sha256);
    (* And the claim itself goes through rather than erroring. *)
    match
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some settled)
        ~client_kind:Codex
        ~owner_epoch
        ~runtime_id:"codex.default"
        ~tool_surface_sha256:moved_surface
        ~updated_at:6.0
    with
    | Ok _ -> ()
    | Error detail -> fail ("claim after a moved surface must succeed: " ^ detail))
;;

let test_terminal_identity_switch_starts_fresh () =
  with_workspace "masc-official-client-store-switch-" (fun base_path ->
    let keeper_name = "switch" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    let active =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"codex-session"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"codex-session"
        ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:starting
        ~session_id:"codex-session"
        ~turn_id:"codex-turn"
        ~turn_count:starting.turn_count
        ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"codex-session"
        ~turn_id:"codex-turn"
        ~updated_at:5.0
      |> Result.get_ok
    in
    let switched =
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some settled)
        ~client_kind:Claude_code
        ~owner_epoch
        ~runtime_id:"claude-code.sonnet"
        ~tool_surface_sha256:(Agent_core_sha256.digest_string "claude tools")
        ~updated_at:7.0
      |> Result.get_ok
    in
    check bool "new client" true (switched.client_kind = Claude_code);
    check string "new runtime" "claude-code.sonnet" switched.runtime_id;
    check int "fresh ordinal" 1 switched.turn_count;
    match switched.phase with
    | Start { previous_settlement = None; _ } -> ()
    | Start { previous_settlement = Some _; _ }
    | Ready | Active _ | Turn_inflight _ | Recovery_required _ | Settled _ ->
      fail "terminal client switch inherited the old external session")
;;

let forgotten_label = function
  | Same_client session_ids -> "same:" ^ String.concat "," session_ids
  | Other_client { client_kind; runtime_id; session_ids } ->
    Printf.sprintf "other:%s:%s:%s"
      (Keeper_semantic_execution.official_client_kind_to_string client_kind)
      runtime_id (String.concat "," session_ids)
;;

(* [forgotten_sessions] on the store's own transitions, not on hand-built phases:
   a resume keeps the settled thread, a moved surface drops it at the claim,
   a revert names it again, a transient release drops the thread the run
   had opened, and a record of another runtime says whose thread it was. *)
let test_forgotten_sessions_follows_the_store_transitions () =
  with_workspace "masc-official-client-store-forgotten-" (fun base_path ->
    let keeper_name = "forgotten" in
    let forgotten before after = forgotten_label (forgotten_sessions ~before:(Some before) ~after) in
    let claimed =
      claim_new ~base_path ~keeper_name ~client_kind:Codex ~runtime_id:"codex.default"
        ~owner_epoch ~at:1.0
    in
    let active =
      mark_active ~base_path ~keeper_name ~expected:claimed ~session_id:"thread-1"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id:"thread-1"
        ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id:"thread-1"
        ~turn_id:"turn-1" ~turn_count:starting.turn_count ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle ~base_path ~keeper_name ~expected:inflight ~session_id:"thread-1"
        ~turn_id:"turn-1" ~updated_at:5.0
      |> Result.get_ok
    in
    check string "no earlier record" "same:" (forgotten_label (forgotten_sessions ~before:None ~after:claimed));
    check string "settling the same thread" "same:" (forgotten inflight settled);
    let resumed =
      claim ~base_path ~keeper_name ~expected:(Some settled) ~client_kind:Codex ~owner_epoch
        ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:6.0
      |> Result.get_ok
    in
    check string "resume keeps the settled thread" "same:" (forgotten settled resumed);
    let restored =
      revert_claim ~base_path ~keeper_name ~expected:resumed ~restore:settled ~reverted_at:7.0
      |> Result.get_ok
    in
    let moved_surface =
      tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_full []
    in
    let moved =
      claim ~base_path ~keeper_name ~expected:(Some restored) ~client_kind:Codex ~owner_epoch
        ~runtime_id:"codex.default" ~tool_surface_sha256:moved_surface ~updated_at:8.0
      |> Result.get_ok
    in
    check string "moved surface drops the settled thread" "same:thread-1" (forgotten restored moved);
    let reverted =
      revert_claim ~base_path ~keeper_name ~expected:moved ~restore:restored ~reverted_at:9.0
      |> Result.get_ok
    in
    check string "a revert names it again" "same:" (forgotten restored reverted);
    let moved =
      claim ~base_path ~keeper_name ~expected:(Some reverted) ~client_kind:Codex ~owner_epoch
        ~runtime_id:"codex.default" ~tool_surface_sha256:moved_surface ~updated_at:10.0
      |> Result.get_ok
    in
    let opened =
      mark_active ~base_path ~keeper_name ~expected:moved ~session_id:"thread-2"
        ~updated_at:11.0
      |> Result.get_ok
    in
    let released =
      release_transient ~base_path ~keeper_name ~expected:opened ~failure:Pre_dispatch_failed
        ~released_at:12.0
      |> Result.get_ok
    in
    check string "release drops the opened thread" "same:thread-2" (forgotten opened released);
    check string "the run's first record still names the settled one" "same:thread-1"
      (forgotten reverted released);
    let switched =
      claim ~base_path ~keeper_name ~expected:(Some released) ~client_kind:Claude_code
        ~owner_epoch ~runtime_id:"claude-code.sonnet"
        ~tool_surface_sha256:(Agent_core_sha256.digest_string "claude tools")
        ~updated_at:13.0
      |> Result.get_ok
    in
    check string "another runtime's thread" "other:codex:codex.default:thread-1"
      (forgotten settled switched))
;;

let test_restart_recovery_and_transient_release () =
  List.iter (fun failure ->
  with_workspace "masc-official-client-store-restart-" (fun base_path ->
    let keeper_name = "restart" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Antigravity
        ~runtime_id:"antigravity.gemini"
        ~owner_epoch
        ~at:1.0
    in
    (match
       reconcile_process_restart
         ~base_path
         ~keeper_name
         ~expected:claimed
         ~current_owner_epoch:owner_epoch
         ~required_at:2.0
     with
     | Error Claim_held_by_current_epoch -> ()
     | Error (Restart_recovery_unrecorded detail) ->
       fail ("same process epoch was refused as an unrecorded recovery: " ^ detail)
     | Ok _ -> fail "same process epoch was classified as a restart");
    let recovery =
      reconcile_process_restart
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~current_owner_epoch:next_owner_epoch
        ~required_at:3.0
      |> Result.get_ok
    in
    (match recovery.phase with
     | Recovery_required required ->
       check bool "restart class" true (required.failure = Process_restarted);
       check string "claim epoch" owner_epoch required.owner_epoch
     | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
       fail "old process claim did not enter recovery");
    let reclaimed =
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some recovery)
        ~client_kind:Antigravity
        ~owner_epoch:next_owner_epoch
        ~runtime_id:"antigravity.gemini"
        ~tool_surface_sha256:empty_surface
        ~updated_at:4.0
      |> Result.get_ok
    in
    check int "recovery claim reuses failed turn ordinal" 1 reclaimed.turn_count;
    let released =
      release_transient
        ~base_path
        ~keeper_name
        ~expected:reclaimed
        ~failure
        ~released_at:5.0
      |> Result.get_ok
    in
    check int "transient does not count" 0 released.turn_count;
    (match released.phase with
     | Ready -> ()
     | Start _ | Active _ | Turn_inflight _ | Recovery_required _ | Settled _ ->
       fail "transient failure did not release the claim");
    match released.last_transient_release with
    | Some record ->
      check bool "transient evidence" true (record.failure = failure);
      check string "release epoch" next_owner_epoch record.owner_epoch
    | None -> fail "transient release evidence was not persisted"))
    [Pre_dispatch_failed; Spawn_resources_busy]
;;

(* #28072: each spawn outlook names its own failure, and only a shortage that
   passes is released for another try. *)
let test_spawn_refusal_failures () =
  let failed error = Process_eio.Spawn_failed { executable = "cli"; error } in
  List.iter
    (fun (label, refusal, expected) ->
      check bool label true (failure_of_spawn_refusal refusal = expected))
    [ "argv over the limit", failed Unix.E2BIG, Recovery Spawn_refused_same_input
    ; "descriptor table full", failed Unix.EMFILE, Transient Spawn_resources_busy
    ; ( "child setup failed"
      , Process_eio.Child_setup_failed { executable = "cli"; detail = "execve: Text file busy" }
      , Recovery Spawn_failed_cause_unknown )
    ]
;;

(* #28072: the child's execve errno arrived only as text (the 2026-08-10
   E2BIG ran 237 times this way). It is recorded as a recovery that carries
   the child's text. *)
let test_cause_unknown_spawn_is_recorded () =
  with_workspace "masc-official-client-store-cause-unknown-spawn-" (fun base_path ->
    let keeper_name = "cause-unknown-spawn" in
    let claimed =
      claim_new ~base_path ~keeper_name ~client_kind:Codex ~runtime_id:"codex.default"
        ~owner_epoch ~at:1.0
    in
    match
      require_recovery ~base_path ~keeper_name ~expected:claimed
        ~failure:Spawn_failed_cause_unknown
        ~detail:"child for \"cli\" could not start: execve: Argument list too long"
        ~required_at:2.0
    with
    | Error detail -> failf "the recovery was not recorded: %s" detail
    | Ok { phase = Ready | Start _ | Active _ | Turn_inflight _ | Settled _; _ } ->
      fail "the recovery did not leave the session in Recovery_required"
    | Ok { phase = Recovery_required _; _ } ->
      (* The durable record decodes with the same typed failure. *)
      (match load ~base_path ~keeper_name with
       | Ok (Some { phase = Recovery_required stored; _ }) ->
         check bool "the stored failure is the unknown cause" true
           (stored.failure = Spawn_failed_cause_unknown)
       | Ok None
       | Ok (Some { phase = Ready | Start _ | Active _ | Turn_inflight _ | Settled _; _ })
       | Error _ -> fail "the recorded recovery did not read back"))
;;

let test_a_restart_ends_one_recorded_recovery () =
  with_workspace "masc-official-client-store-resolution-" (fun base_path ->
    let keeper_name = "resolution" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Claude_code
        ~runtime_id:"claude-code.default"
        ~owner_epoch
        ~at:1.0
    in
    let recovery =
      require_recovery
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~failure:Protocol_failed
        ~detail:"ambiguous client protocol failure"
        ~required_at:2.0
      |> Result.get_ok
    in
    let recovery_id =
      match recovery.phase with
      | Recovery_required required -> required.recovery_id
      | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
        fail "ambiguous failure did not require recovery"
    in
    let restart expected =
      restart_fresh ~base_path ~keeper_name ~expected ~resolved_by:"size-retry"
        ~resolved_at:4.0
    in
    check bool "an open claim waits for no recovery" true
      (Result.is_error (restart claimed));
    let restarted = restart recovery |> Result.get_ok in
    check int "restart drops incomplete turn" 0 restarted.turn_count;
    (match restarted.phase with
     | Ready -> ()
     | Settled _ | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
       fail "fresh restart did not return the binding to Ready");
    check bool "the restart is what the store holds" true
      (load ~base_path ~keeper_name = Ok (Some restarted));
    check bool "a recovery that has ended does not restart again" true
      (Result.is_error (restart recovery));
    match restarted.last_recovery_resolution with
    | Some record ->
      check string "durable actor" "size-retry" record.resolved_by;
      check string "recovery fence" recovery_id record.recovery_id
    | None -> fail "recovery resolution evidence was not persisted")
;;

(* A Gate continuation whose resume was refused as full cannot continue: the
   continuation may only resume that session, and resending the resume meets
   the same refusal. The record ends it and frees the Keeper for a new
   session. *)
let test_vendor_session_full_ends_the_continuation_and_frees_the_session () =
  with_workspace "masc-official-client-store-full-" (fun base_path ->
    let keeper_name = "full" in
    let runtime_id = "claude-code.default" in
    let claimed =
      claim_new ~base_path ~keeper_name ~client_kind:Claude_code ~runtime_id
        ~owner_epoch ~at:1.0
    in
    let active =
      mark_active ~base_path ~keeper_name ~expected:claimed ~session_id:"session-1"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting ~base_path ~keeper_name ~expected:active
        ~session_id:"session-1" ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started ~base_path ~keeper_name ~expected:starting
        ~session_id:"session-1" ~turn_id:"turn-1" ~turn_count:starting.turn_count
        ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle ~base_path ~keeper_name ~expected:inflight ~session_id:"session-1"
        ~turn_id:"turn-1" ~updated_at:5.0
      |> Result.get_ok
    in
    let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
      { client_kind = Claude_code; runtime_id; session_id = "session-1"
      ; turn_id = "turn-1"; tool_surface_sha256 = empty_surface
      ; frame = Keeper_repetition_snapshot.empty }
    in
    check bool "the Gate session admits its continuation before the refusal" true
      (validate_continuation ~checkpoint ~expected:(Some settled)
         ~client_kind:Claude_code ~runtime_id ~tool_surface_sha256:empty_surface
       = Ok ());
    let resumed_claim =
      claim ~base_path ~keeper_name ~expected:(Some settled) ~client_kind:Claude_code
        ~owner_epoch ~runtime_id ~tool_surface_sha256:empty_surface ~updated_at:6.0
      |> Result.get_ok
    in
    ignore
      (require_recovery ~base_path ~keeper_name ~expected:resumed_claim
         ~failure:(Vendor_session_full No_activity_observed)
         ~detail:"the resumed session is full"
         ~required_at:7.0
       |> Result.get_ok
       : t);
    let reloaded =
      match load ~base_path ~keeper_name with
      | Ok (Some state) -> state
      | Ok None | Error _ -> fail "the full-session record did not load back"
    in
    (match reloaded.phase with
     | Recovery_required { failure = Vendor_session_full No_activity_observed; _ } -> ()
     | Recovery_required _ | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
       fail "the full-session record did not keep its failure");
    check bool "the record ends this Gate" true
      (Option.is_some
         (Keeper_direct_gate_continuation.session_full_cause ~checkpoint
            ~approval_id:"approval-1" (Some reloaded)));
    check bool "another Gate's full session is not blamed on this one" true
      (Option.is_none
         (Keeper_direct_gate_continuation.session_full_cause
            ~checkpoint:{ checkpoint with turn_id = "turn-0" }
            ~approval_id:"approval-2" (Some reloaded)));
    check bool "the continuation is refused once its session is full" true
      (Result.is_error
         (validate_continuation ~checkpoint ~expected:(Some reloaded)
            ~client_kind:Claude_code ~runtime_id ~tool_surface_sha256:empty_surface));
    let plan =
      plan_claim ~expected:(Some reloaded) ~client_kind:Claude_code ~runtime_id
      |> Result.get_ok
    in
    check bool "the next ordinary turn starts a new session" true
      (Option.is_none plan.previous_settlement);
    check int "the new session restarts the ordinal" 1 plan.turn_count;
    let fresh =
      claim ~base_path ~keeper_name ~expected:(Some reloaded) ~client_kind:Claude_code
        ~owner_epoch ~runtime_id ~tool_surface_sha256:empty_surface ~updated_at:9.0
      |> Result.get_ok
    in
    match fresh.phase with
    | Start { previous_settlement = None; _ } -> ()
    | Start _ | Ready | Active _ | Turn_inflight _ | Recovery_required _ | Settled _ ->
      fail "the claim after a full session was not a fresh start")
;;

let test_a_claim_after_a_recovery_opens_a_new_session () =
  with_workspace "masc-official-client-store-retry-" (fun base_path ->
    let keeper_name = "retry" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    let active =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"session-1"
        ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"session-1"
        ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:starting
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~turn_count:starting.turn_count
        ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"session-1"
        ~turn_id:"turn-1"
        ~updated_at:5.0
      |> Result.get_ok
    in
    let resumed_claim =
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some settled)
        ~client_kind:Codex
        ~owner_epoch
        ~runtime_id:"codex.default"
        ~tool_surface_sha256:empty_surface
        ~updated_at:6.0
      |> Result.get_ok
    in
    let recovery =
      require_recovery
        ~base_path
        ~keeper_name
        ~expected:resumed_claim
        ~failure:Protocol_failed
        ~detail:"resume transport ended before the next turn started"
        ~required_at:7.0
      |> Result.get_ok
    in
    (match recovery.phase with
     | Recovery_required required ->
       check bool
         "the record keeps the turn the session had settled"
         true
         (required.previous_settlement
          = Some { session_id = "session-1"; turn_id = "turn-1" })
     | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
       fail "resumed claim did not enter recovery");
    let automatic_plan =
      plan_claim
        ~expected:(Some recovery)
        ~client_kind:Codex
        ~runtime_id:"codex.default"
      |> Result.get_ok
    in
    check int "automatic recovery restarts ordinal" 1 automatic_plan.turn_count;
    check bool
      "automatic recovery drops surface requirement"
      true
      (Option.is_none automatic_plan.required_tool_surface_sha256);
    check
      bool
      "automatic recovery does not resume an ambiguous provider conversation"
      true
      (Option.is_none automatic_plan.previous_settlement))
;;

(* The sibling restart case starts at turn_count = 1, where [turn_count - 1] and
   a true reset are the same number, so it cannot see the ordinal carry across a
   discarded conversation. This one reaches turn_count = 2 first and then runs
   the next turn far enough to reach [mark_turn_started], which is where the
   carried ordinal becomes a failure: a restart opens a fresh provider
   conversation, that conversation reports ordinal 1, and the regression guard
   rejects any observed count below the durable one. *)
let test_restart_fresh_lets_the_next_fresh_turn_start () =
  with_workspace "masc-official-client-store-restart-ordinal-" (fun base_path ->
    let keeper_name = "restart-ordinal" in
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~owner_epoch
        ~at:1.0
    in
    let settled =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~session_id:"session-1"
        ~updated_at:2.0
      |> Result.get_ok
      |> fun active ->
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"session-1"
        ~updated_at:3.0
      |> Result.get_ok
      |> fun starting ->
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:starting
        ~session_id:"session-1"
        ~turn_id:"session-1:ordinal:1"
        ~turn_count:1
        ~updated_at:4.0
      |> Result.get_ok
      |> fun inflight ->
      settle
        ~base_path
        ~keeper_name
        ~expected:inflight
        ~session_id:"session-1"
        ~turn_id:"session-1:ordinal:1"
        ~updated_at:5.0
      |> Result.get_ok
    in
    let second_claim =
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some settled)
        ~client_kind:Codex
        ~owner_epoch
        ~runtime_id:"codex.default"
        ~tool_surface_sha256:empty_surface
        ~updated_at:6.0
      |> Result.get_ok
    in
    check int "second claim is ordinal two" 2 second_claim.turn_count;
    let recovery =
      require_recovery
        ~base_path
        ~keeper_name
        ~expected:second_claim
        ~failure:Protocol_failed
        ~detail:"second turn ended ambiguously"
        ~required_at:7.0
      |> Result.get_ok
    in
    let restarted =
      restart_fresh
        ~base_path
        ~keeper_name
        ~expected:recovery
        ~resolved_by:"size-retry"
        ~resolved_at:8.0
      |> Result.get_ok
    in
    check int "restart resets the ordinal" 0 restarted.turn_count;
    (match restarted.phase with
     | Ready -> ()
     | Settled _ | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
       fail "fresh restart did not return the binding to Ready");
    let next_claim =
      claim
        ~base_path
        ~keeper_name
        ~expected:(Some restarted)
        ~client_kind:Codex
        ~owner_epoch
        ~runtime_id:"codex.default"
        ~tool_surface_sha256:empty_surface
        ~updated_at:9.0
      |> Result.get_ok
    in
    check int "claim after restart asks for ordinal one" 1 next_claim.turn_count;
    (match next_claim.phase with
     | Start { previous_settlement = None; _ } -> ()
     | Start { previous_settlement = Some _; _ } ->
       fail "restart carried a settlement into the next claim"
     | Ready | Active _ | Turn_inflight _ | Recovery_required _ | Settled _ ->
       fail "claim after restart did not open a turn");
    let starting =
      mark_active
        ~base_path
        ~keeper_name
        ~expected:next_claim
        ~session_id:"session-2"
        ~updated_at:10.0
      |> Result.get_ok
      |> fun active ->
      mark_turn_starting
        ~base_path
        ~keeper_name
        ~expected:active
        ~session_id:"session-2"
        ~updated_at:11.0
      |> Result.get_ok
    in
    match
      mark_turn_started
        ~base_path
        ~keeper_name
        ~expected:starting
        ~session_id:"session-2"
        ~turn_id:"session-2:ordinal:1"
        ~turn_count:1
        ~updated_at:12.0
    with
    | Ok inflight ->
      check int "fresh conversation ordinal is accepted" 1 inflight.turn_count
    | Error detail ->
      fail ("a fresh conversation after restart was rejected: " ^ detail))
;;

(* The next claim supersedes a refused input like any other recovery, and reads
   which refusal it superseded. *)
let test_a_claim_supersedes_a_refused_input () =
  with_workspace "masc-official-client-store-input-rejected-" (fun base_path ->
    let keeper_name = "input-rejected" in
    check string
      "effect-fenced wire label"
      "input_rejected_effect_fenced"
      (recovery_failure_to_string (Input_rejected Effect_fenced));
    check string
      "floor wire label"
      "input_rejected_bootstrap_floor_exceeded"
      (recovery_failure_to_string (Input_rejected Bootstrap_floor_exceeded));
    let claimed =
      claim_new
        ~base_path
        ~keeper_name
        ~client_kind:Claude_code
        ~runtime_id:"claude_code.claude-sonnet-5"
        ~owner_epoch
        ~at:1.0
    in
    let recovery =
      require_recovery
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~failure:(Input_rejected Effect_fenced)
        ~detail:
          "Claude Code context window exceeded (response_emitted=true): \
           terminal subtype=success api_status=400: Prompt is too long"
        ~required_at:2.0
      |> Result.get_ok
    in
    (* The durable write already encodes the new failure; loading it back
       proves the decoder admits the same label the encoder produced. *)
    (match load ~base_path ~keeper_name with
     | Ok (Some { phase = Recovery_required required; _ }) ->
       check bool
         "durable failure decodes as the same typed rejection"
         true
         (required.failure = Input_rejected Effect_fenced)
     | Ok None | Ok (Some { phase = Ready | Start _ | Active _ | Turn_inflight _ | Settled _; _ })
     | Error _ ->
       fail "input-rejected recovery did not survive the durable round-trip");
    (* Same runtime: the next turn starts fresh, so no effect of the refused
       turn can run twice. *)
    check bool "superseded_input_rejection identifies Effect_fenced" true
      (superseded_input_rejection
         ~expected:(Some recovery)
         ~client_kind:Claude_code
         ~runtime_id:"claude_code.claude-sonnet-5"
       = Superseding_effect_fenced);
    (match plan_claim ~expected:(Some recovery) ~client_kind:Claude_code ~runtime_id:"claude_code.claude-sonnet-5" with
     | Ok plan ->
       check int "auto-superseded claim opens at ordinal one" 1 plan.turn_count;
       check bool "auto-superseded claim drops prior settlement" true
         (Option.is_none plan.previous_settlement);
       check bool "auto-superseded claim drops prior tool surface pin" true
         (Option.is_none plan.required_tool_surface_sha256)
     | Error error ->
       fail ("same-runtime claim refused auto-supersede on next turn: " ^ claim_error_to_string error));
    (* A different runtime is an operator-driven change and still starts fresh. *)
    (match
       plan_claim
         ~expected:(Some recovery)
         ~client_kind:Claude_code
         ~runtime_id:"claude_code.claude-opus-5-5"
     with
     | Ok _ -> ()
     | Error detail -> fail ("cross-runtime claim was refused: " ^ claim_error_to_string detail));
    (* Contrast: a generic provider rejection keeps the automatic supersede. *)
    let other =
      claim_new
        ~base_path
        ~keeper_name:"generic-rejected"
        ~client_kind:Claude_code
        ~runtime_id:"claude_code.claude-sonnet-5"
        ~owner_epoch
        ~at:1.0
    in
    let generic =
      require_recovery
        ~base_path
        ~keeper_name:"generic-rejected"
        ~expected:other
        ~failure:Provider_rejected
        ~detail:"subscription required"
        ~required_at:2.0
      |> Result.get_ok
    in
    (match
       plan_claim
         ~expected:(Some generic)
         ~client_kind:Claude_code
         ~runtime_id:"claude_code.claude-sonnet-5"
     with
     | Ok _ -> ()
     | Error detail -> fail ("generic rejection lost its automatic supersede: " ^ claim_error_to_string detail));
    (* A restart clears the refusal, so the next claim supersedes none. *)
    let restarted =
      restart_fresh
        ~base_path
        ~keeper_name
        ~expected:recovery
        ~resolved_by:"size-retry"
        ~resolved_at:3.0
      |> Result.get_ok
    in
    check bool "no refusal is left to supersede" true
      (superseded_input_rejection
         ~expected:(Some restarted)
         ~client_kind:Claude_code
         ~runtime_id:"claude_code.claude-sonnet-5"
       = Not_superseding_input_rejection);
    match
      plan_claim
        ~expected:(Some restarted)
        ~client_kind:Claude_code
        ~runtime_id:"claude_code.claude-sonnet-5"
    with
    | Ok plan -> check int "restarted session claims ordinal one" 1 plan.turn_count
    | Error detail -> fail ("restarted session was refused: " ^ claim_error_to_string detail))
;;

let test_other_claim_refusals_remain_configuration_errors () =
  with_workspace "masc-official-client-claim-categories-" (fun base_path ->
    let claimed = claim_new ~base_path ~keeper_name:"claim-categories"
        ~client_kind:Codex ~runtime_id:"codex.default" ~owner_epoch ~at:1. in
    let check_refusal expected result =
      match result with
      | Ok _ -> fail "invalid claim was accepted"
      | Error error ->
        check bool "exact typed refusal category" true (error = expected);
        (match core_error_of_claim_error error with
         | Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail }) ->
           check string "existing claim field" "official_client_session.claim" field;
           check string "canonical refusal detail" (claim_error_to_string error) detail
         | _ -> fail "a claim refusal was not a configuration error") in
    check_refusal Invalid_runtime_id
      (plan_claim ~expected:None ~client_kind:Codex ~runtime_id:"  ");
    List.iter (fun (expected, binding) ->
        check_refusal expected
          (plan_claim ~expected:(Some binding) ~client_kind:Codex
             ~runtime_id:"codex.default"))
      [ Start_incomplete, claimed
      ; Active_unsettled,
        { claimed with phase = Active
            { owner_epoch; session_id = "session"; previous_settlement = None } }
      ; Turn_already_inflight,
        { claimed with phase = Turn_inflight
            { owner_epoch; session_id = "session"; turn_id = Some "turn";
              previous_settlement = None } }
      ; Turn_count_exhausted,
        { claimed with phase = Ready; turn_count = Int.max_int }
      ])
;;

let write_file path content =
  let output = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr output)
    (fun () -> output_string output content)
;;

(* A fresh claim replaces every recorded recovery of its own identity. Those
   the vendor refused for size are the ones whose next run starts its retained
   results by address (RFC retained-results-carrier-shrinks-to-an-address
   5.5). *)
let test_superseded_size_refusal_reads_the_recorded_failure () =
  with_workspace "masc-official-client-store-size-refusal-" (fun base_path ->
    let runtime_id = "claude_code.claude-sonnet-5" in
    let recorded keeper_name failure =
      let claimed =
        claim_new ~base_path ~keeper_name ~client_kind:Claude_code ~runtime_id
          ~owner_epoch ~at:1.0
      in
      require_recovery ~base_path ~keeper_name ~expected:claimed ~failure
        ~detail:"fixture refusal" ~required_at:2.0
      |> Result.get_ok
    in
    let reads_size_refusal expected =
      superseded_size_refusal ~expected ~client_kind:Claude_code ~runtime_id
      = Supersedes_size_refusal
    in
    List.iteri
      (fun index failure ->
        check bool (recovery_failure_to_string failure ^ " is a size refusal") true
          (reads_size_refusal
             (Some (recorded (Printf.sprintf "size-refusal-%d" index) failure))))
      [ Input_rejected Effect_fenced
      ; Input_rejected Bootstrap_floor_exceeded
      ; Vendor_session_full No_activity_observed
      ; Vendor_session_full Activity_observed
      ];
    List.iteri
      (fun index failure ->
        check bool (recovery_failure_to_string failure ^ " is no size refusal") false
          (reads_size_refusal
             (Some (recorded (Printf.sprintf "other-refusal-%d" index) failure))))
      (* Every other failure a recovery can record. *)
      [ Spawn_refused_same_input
      ; Spawn_failed_cause_unknown
      ; Transport_interrupted
      ; Protocol_failed
      ; Provider_rejected
      ; Host_hook_failed
      ; State_persistence_failed
      ; Process_restarted
      ];
    check bool "no record is no size refusal" false (reads_size_refusal None);
    let open_claim =
      claim_new ~base_path ~keeper_name:"size-refusal-open-claim" ~client_kind:Claude_code
        ~runtime_id ~owner_epoch ~at:1.0
    in
    check bool "an open claim is no size refusal" false (reads_size_refusal (Some open_claim));
    let fenced = recorded "size-refusal-other-identity" (Input_rejected Effect_fenced) in
    check bool "another runtime's size refusal is not this run's" true
      (superseded_size_refusal ~expected:(Some fenced) ~client_kind:Claude_code
         ~runtime_id:"claude_code.claude-opus-5"
       = Supersedes_no_size_refusal);
    check bool "another client's size refusal is not this run's" true
      (superseded_size_refusal ~expected:(Some fenced) ~client_kind:Codex ~runtime_id
       = Supersedes_no_size_refusal))
;;

(* The server stopped, or ended, while the run that followed a size refusal was
   still going. Its receipts are unread, so the next run is still one that
   follows the refusal; before this the binding forgot it and the next run sent
   every receipt whole again (2026-12-30: 14, 34 and 41 MB on three restarts). *)
let test_a_size_refusal_stands_until_a_turn_settles () =
  List.iteri
    (fun index (label, resolve) ->
      with_workspace "masc-official-client-store-refusal-stands-" (fun base_path ->
        let keeper_name = Printf.sprintf "refusal-stands-%d" index in
        let runtime_id = "claude_code.claude-sonnet-5" in
        let claim_on expected ~owner_epoch ~at =
          claim ~base_path ~keeper_name ~expected:(Some expected) ~client_kind:Claude_code
            ~owner_epoch ~runtime_id ~tool_surface_sha256:empty_surface ~updated_at:at
          |> Result.get_ok
        in
        let follows_refusal expected =
          superseded_size_refusal ~expected:(Some expected) ~client_kind:Claude_code ~runtime_id
          = Supersedes_size_refusal
        in
        let says name expected binding =
          check bool (label ^ ": " ^ name) expected (follows_refusal binding)
        in
        let stop expected ~at =
          release_transient ~base_path ~keeper_name ~expected ~failure:Owner_stopped_turn
            ~released_at:at
          |> Result.get_ok
        in
        let refused = resolve ~base_path ~keeper_name ~runtime_id in
        says "the run after the refusal follows it" true refused;
        let first = claim_on refused ~owner_epoch ~at:4.0 in
        let stopped = stop first ~at:5.0 in
        says "the stop of that run leaves it standing" true stopped;
        let second = claim_on stopped ~owner_epoch ~at:6.0 in
        let restarted =
          reconcile_process_restart ~base_path ~keeper_name ~expected:second
            ~current_owner_epoch:next_owner_epoch ~required_at:7.0
          |> Result.get_ok
        in
        says "so does a process that ended during the next one" true restarted;
        let third = claim_on restarted ~owner_epoch:next_owner_epoch ~at:8.0 in
        check bool (label ^ ": another runtime does not follow it") true
          (superseded_size_refusal ~expected:(Some (stop third ~at:9.0))
             ~client_kind:Claude_code ~runtime_id:"claude_code.claude-opus-5"
           = Supersedes_no_size_refusal);
        let reloaded =
          match load ~base_path ~keeper_name with
          | Ok (Some binding) -> binding
          | Ok None | Error _ -> fail "the stopped binding did not load back"
        in
        says "the store holds it" true reloaded;
        let fourth = claim_on reloaded ~owner_epoch:next_owner_epoch ~at:10.0 in
        let active =
          mark_active ~base_path ~keeper_name ~expected:fourth ~session_id:"session-1"
            ~updated_at:11.0
          |> Result.get_ok
        in
        let starting =
          mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id:"session-1"
            ~updated_at:12.0
          |> Result.get_ok
        in
        let inflight =
          mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id:"session-1"
            ~turn_id:"turn-1" ~turn_count:starting.turn_count ~updated_at:13.0
          |> Result.get_ok
        in
        let settled =
          settle ~base_path ~keeper_name ~expected:inflight ~session_id:"session-1"
            ~turn_id:"turn-1" ~updated_at:14.0
          |> Result.get_ok
        in
        says "a settled turn ends it" false settled;
        let after = claim_on settled ~owner_epoch:next_owner_epoch ~at:15.0 in
        check bool (label ^ ": the claim after it carries no refusal") true
          (Option.is_none after.last_recovery_resolution);
        let recovery =
          require_recovery ~base_path ~keeper_name ~expected:after ~failure:Process_restarted
            ~detail:"fixture restart" ~required_at:16.0
          |> Result.get_ok
        in
        says "a later restart does not bring it back" false recovery))
    (let refuse failure ~base_path ~keeper_name ~runtime_id =
       let claimed =
         claim_new ~base_path ~keeper_name ~client_kind:Claude_code ~runtime_id ~owner_epoch
           ~at:1.0
       in
       require_recovery ~base_path ~keeper_name ~expected:claimed ~failure
         ~detail:"fixture refusal" ~required_at:2.0
       |> Result.get_ok
     in
     [ "refused before any effect and restarted smaller"
     , (fun ~base_path ~keeper_name ~runtime_id ->
         restart_fresh ~base_path ~keeper_name
           ~expected:
             (refuse (Input_rejected Bootstrap_floor_exceeded) ~base_path ~keeper_name ~runtime_id)
           ~resolved_by:"size-retry" ~resolved_at:3.0
         |> Result.get_ok)
     ; "refused after an effect", refuse (Input_rejected Effect_fenced)
     ])
;;

let test_input_rejection_codec_keeps_exact_wire_domain () =
  with_workspace "masc-official-client-rejection-codec-" (fun base_path ->
    let keeper_name = "rejection-codec" in
    let runtime_id = "codex.default" in
    let claimed = claim_new ~base_path ~keeper_name ~client_kind:Codex
        ~runtime_id ~owner_epoch ~at:1. in
    let recovery = require_recovery ~base_path ~keeper_name ~expected:claimed
        ~failure:(Input_rejected Bootstrap_floor_exceeded)
        ~detail:"fixture bootstrap floor rejection" ~required_at:2. |> Result.get_ok in
    let recovery_id = match recovery.phase with
      | Recovery_required required -> required.recovery_id
      | _ -> fail "fixture recovery was not stored" in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let original = Yojson.Safe.from_file state_path in
    let write_failure wire =
      let json = match original with
        | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
            if String.equal key "phase" then
              match value with
              | `Assoc phase -> key, `Assoc
                  (("failure", `String wire) :: List.remove_assoc "failure" phase)
              | _ -> fail "fixture phase is not an object"
            else key, value) fields)
        | _ -> fail "fixture store is not an object" in
      write_file state_path (Yojson.Safe.to_string json) in
    List.iter (fun reason ->
        write_failure (recovery_failure_to_string (Input_rejected reason));
        let loaded = load ~base_path ~keeper_name |> Result.get_ok in
        (match loaded with
         | Some { runtime_id = stored_runtime; phase = Recovery_required required; _ } ->
           check string "wire retains runtime" runtime_id stored_runtime;
           check string "wire retains recovery ID" recovery_id required.recovery_id;
           check bool "wire retains typed reason" true (required.failure = Input_rejected reason)
         | _ -> fail "loaded input rejection lost Recovery_required phase");
        let expected_superseded =
          match reason with
          | Effect_fenced -> Superseding_effect_fenced
          | Bootstrap_floor_exceeded -> Superseding_bootstrap_floor_exceeded
        in
        check bool "superseded_input_rejection preserves typed reason" true
          (superseded_input_rejection ~expected:loaded ~client_kind:Codex ~runtime_id
           = expected_superseded);
        match plan_claim ~expected:loaded ~client_kind:Codex ~runtime_id with
        | Ok plan ->
          check int "loaded input rejection auto-supersedes to ordinal one" 1 plan.turn_count
        | Error error -> fail (claim_error_to_string error))
      [Bootstrap_floor_exceeded; Effect_fenced];
    List.iter (fun wire ->
        write_failure wire;
        match load ~base_path ~keeper_name with
        | Error _ -> ()
        | Ok _ -> fail "unknown input-rejection wire was accepted")
      ["input_rejected"; "input_rejected_"; "input_rejected_other";
       "input_rejected_effect_fenced_extra"])

;;

let test_ambiguous_json_is_rejected () =
  with_workspace "masc-official-client-store-json-" (fun base_path ->
    let keeper_name = "ambiguous-json" in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let (_ : string) = Keeper_fs.ensure_dir (Filename.dirname state_path) in
    write_file
      state_path
      {|{"client_kind":"codex","last_recovery_resolution":null,"last_transient_release":null,"phase":{"kind":"settled","session_id":"session-1","turn_id":"turn-1"},"runtime_id":"codex.default","runtime_id":"codex.other","schema":"masc.keeper.official-client-session.v2","tool_surface_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","turn_count":1,"updated_at":1.0}|};
    match load ~base_path ~keeper_name with
    | Error _ -> ()
    | Ok _ -> fail "duplicate JSON keys were accepted")
;;

let fixture_tool ?(parameters = []) ~name ~description () =
  Agent_core.Tool.create
    ~name
    ~description
    ~parameters
    (fun _ -> Ok { Agent_core.Types.content = "fixture"; content_blocks = None; _meta = None })
;;

(* A per-Keeper session outlives the turn that opened a Gate. A queued
   operation running meanwhile settles that same session on a later turn, and
   admitting the continuation on the session alone accepted that state -- the
   resumed work was then appended after turns it never saw. *)
let test_a_continuation_is_admitted_only_for_the_turn_it_left () =
  with_workspace "masc-official-client-store-continuation-" (fun base_path ->
    let keeper_name = "continuation" in
    let claimed =
      claim_new ~base_path ~keeper_name ~client_kind:Codex
        ~runtime_id:"codex.default" ~owner_epoch ~at:1.0
    in
    let active =
      mark_active ~base_path ~keeper_name ~expected:claimed
        ~session_id:"session-1" ~updated_at:2.0
      |> Result.get_ok
    in
    let starting =
      mark_turn_starting ~base_path ~keeper_name ~expected:active
        ~session_id:"session-1" ~updated_at:3.0
      |> Result.get_ok
    in
    let inflight =
      mark_turn_started ~base_path ~keeper_name ~expected:starting
        ~session_id:"session-1" ~turn_id:"turn-1"
        ~turn_count:starting.turn_count ~updated_at:4.0
      |> Result.get_ok
    in
    let settled =
      settle ~base_path ~keeper_name ~expected:inflight
        ~session_id:"session-1" ~turn_id:"turn-1" ~updated_at:5.0
      |> Result.get_ok
    in
    let checkpoint turn_id : Keeper_semantic_execution.official_client_checkpoint =
      { client_kind = Codex
      ; runtime_id = "codex.default"
      ; session_id = "session-1"
      ; turn_id
      ; tool_surface_sha256 = empty_surface
      ; frame = Keeper_repetition_snapshot.empty
      }
    in
    let admit turn_id =
      validate_continuation ~checkpoint:(checkpoint turn_id) ~expected:(Some settled)
        ~client_kind:Codex ~runtime_id:"codex.default"
        ~tool_surface_sha256:empty_surface
    in
    check bool "the turn it left resumes" true (admit "turn-1" = Ok ());
    check bool "the same session settled on a later turn does not" true
      (Result.is_error (admit "turn-2"));
    let captured = checkpoint "turn-1" in
    let complete expected = validate_completed_continuation ~checkpoint:captured ~expected in
    check bool "original settlement cannot prove delivery" true
      (Result.is_error (complete (Some settled)));
    let resumed = claim ~base_path ~keeper_name ~expected:(Some settled)
      ~client_kind:Codex ~runtime_id:"codex.default" ~owner_epoch:next_owner_epoch
      ~tool_surface_sha256:empty_surface ~updated_at:6.0 |> Result.get_ok in
    let resumed = mark_active ~base_path ~keeper_name ~expected:resumed
      ~session_id:"session-1" ~updated_at:7.0 |> Result.get_ok in
    let resumed = mark_turn_starting ~base_path ~keeper_name ~expected:resumed
      ~session_id:"session-1" ~updated_at:8.0 |> Result.get_ok in
    let resumed = mark_turn_started ~base_path ~keeper_name ~expected:resumed
      ~session_id:"session-1" ~turn_id:"turn-2" ~turn_count:resumed.turn_count
      ~updated_at:9.0 |> Result.get_ok in
    check bool "inflight continuation cannot prove settlement" true
      (Result.is_error (complete (Some resumed)));
    let resumed = settle ~base_path ~keeper_name ~expected:resumed
      ~session_id:"session-1" ~turn_id:"turn-2" ~updated_at:10.0 |> Result.get_ok in
    check bool "later settled turn completes admitted continuation" true
      (complete (Some resumed) = Ok ());
    check bool "later settlement is not a fresh admission" true
      (Result.is_error (validate_continuation ~checkpoint:captured ~expected:(Some resumed)
        ~client_kind:Codex ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface));
    List.iter (fun (label, changed) ->
      check bool label true (Result.is_error (complete (Some changed))))
      [ "changed session cannot complete", {resumed with phase=Settled {session_id="another-session"; turn_id="turn-2"}}
      ; "changed runtime cannot complete", {resumed with runtime_id="another.runtime"}
      ; "changed client cannot complete", {resumed with client_kind=Claude_code}
      ; "changed tools cannot complete",
          {resumed with tool_surface_sha256=Agent_core_sha256.digest_string "changed tools"} ];
    check bool "missing binding cannot complete" true (Result.is_error (complete None)))
;;

let test_tool_surface_fingerprint_is_canonical () =
  let alpha = fixture_tool ~name:"alpha" ~description:"first" () in
  let beta = fixture_tool ~name:"beta" ~description:"second" () in
  let changed = fixture_tool ~name:"alpha" ~description:"changed" () in
  let first : Agent_core.Types.tool_param =
    { name = "first"; description = "first"; param_type = String; required = true }
  in
  let second : Agent_core.Types.tool_param =
    { name = "second"; description = "second"; param_type = Integer; required = true }
  in
  let ordered =
    fixture_tool
      ~parameters:[ first; second ]
      ~name:"ordered"
      ~description:"same"
      ()
  in
  let reordered =
    fixture_tool
      ~parameters:[ second; first ]
      ~name:"ordered"
      ~description:"same"
      ()
  in
  check bool
    "tool order"
    true
    (Agent_core_sha256.equal
       (tool_surface_sha256
          ~native_posture:Runtime_native_tools.Native_none
          [ alpha; beta ])
       (tool_surface_sha256
          ~native_posture:Runtime_native_tools.Native_none
          [ beta; alpha ]));
  check bool
    "parameter order"
    true
    (Agent_core_sha256.equal
       (tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none [ ordered ])
       (tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none [ reordered ]));
  check bool
    "description participates"
    true
    (not
       (Agent_core_sha256.equal
          (tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none [ alpha ])
          (tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none [ changed ])));
  check bool "changing the selected account starts a new vendor session" true
    (not (Agent_core_sha256.equal
      (tool_surface_sha256 ~account_home:"/tmp/one"
         ~native_posture:Runtime_native_tools.Native_none [ alpha ])
      (tool_surface_sha256 ~account_home:"/tmp/two"
         ~native_posture:Runtime_native_tools.Native_none [ alpha ])));
  let inherited_home value =
    Masc_test_deps.with_process_env "CLAUDE_CONFIG_DIR" (Some value) (fun () ->
      (Runtime_official_account.resolve_home ~client:Claude_code ~declaration:None
        |> Result.to_option))
  in
  let first = inherited_home "relative-claude-one" in
  let second = inherited_home "relative-claude-two" in
  check bool "changing the inherited CLI home starts a new vendor session" true
    (not (Agent_core_sha256.equal
      (tool_surface_sha256 ?account_home:first
         ~native_posture:Runtime_native_tools.Native_none [ alpha ])
      (tool_surface_sha256 ?account_home:second
         ~native_posture:Runtime_native_tools.Native_none [ alpha ])))
;;

let test_cooperative_resume_preserves_thread_after_newer_steering () =
  let module Semantic = Keeper_semantic_execution in
  let module Cooperative = Keeper_direct_checkpoint_continuation in
  let operation_id = match Keeper_chat_operation.Operation_id.of_string "cooperative-original" with
    | Ok id -> id | Error detail -> fail detail in
  let seed = match Semantic.create ~id:(Keeper_execution_scope_id.direct_operation operation_id)
      ~input:(`String "original request with completed effects") ~sources:[] ~now:1. with
    | Ok value -> value | Error error -> fail (Semantic.error_to_string error) in
  let observed : Semantic.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.original"; session_id = "thread-original";
      turn_id = "old-turn"; tool_surface_sha256 = empty_surface; frame = seed.frame } in
  let latest : t = { client_kind = Codex; runtime_id = observed.runtime_id;
    phase = Settled { session_id = observed.session_id; turn_id = "steering-turn" };
    turn_count = 2; tool_surface_sha256 = empty_surface;
    last_recovery_resolution = None; last_transient_release = None; context_frontier = None;
    updated_at = 2. } in
  let resumed = match Cooperative.For_testing.prepare_official_resume ~observed ~expected:(Some latest) with
    | Ok resumed -> resumed | Error detail -> fail detail in
  check string "resume includes newer steering in the same thread" "steering-turn" resumed.turn_id;
  check bool "original effect scope remains intact" true
    (Keeper_repetition_snapshot.equal observed.frame resumed.frame);
  let reject expected = match Cooperative.For_testing.prepare_official_resume ~observed ~expected with
    | Error _ -> () | Ok _ -> fail "cooperative continuation admitted unrelated authority" in
  reject None;
  reject (Some {latest with phase = Settled {session_id="replacement-thread";turn_id="steering-turn"}});
  reject (Some {latest with tool_surface_sha256=Agent_core_sha256.digest_string "changed tools"});
  reject (Some {latest with runtime_id="codex.other"});
  check bool "resume instruction contains no original input replay" false
    (String_util.contains_substring (match Cooperative.official_resume_message ~operation_id with
       | Ok message -> message | Error detail -> fail detail)
       "original request with completed effects")
;;

let test_operator_interrupt_preserves_older_cooperative_turn () =
  with_workspace "masc-official-operator-continuation-" (fun base_path ->
    let keeper_name = "operator-continuation" in
    let claimed =
      claim_new ~base_path ~keeper_name ~client_kind:Codex
        ~runtime_id:"codex.default" ~owner_epoch ~at:1.0 in
    let active = mark_active ~base_path ~keeper_name ~expected:claimed
      ~session_id:"session-1" ~updated_at:2.0 |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id:"session-1" ~updated_at:3.0 |> Result.get_ok in
    let inflight = mark_turn_started ~base_path ~keeper_name ~expected:starting
      ~session_id:"session-1" ~turn_id:"original-turn"
      ~turn_count:starting.turn_count ~updated_at:4.0 |> Result.get_ok in
    let settled = settle ~base_path ~keeper_name ~expected:inflight
      ~session_id:"session-1" ~turn_id:"original-turn" ~updated_at:5.0
      |> Result.get_ok in
    let observed : Keeper_semantic_execution.official_client_checkpoint =
      { client_kind = Codex; runtime_id = "codex.default";
        session_id = "session-1"; turn_id = "original-turn";
        tool_surface_sha256 = empty_surface;
        frame = Keeper_repetition_snapshot.empty } in
    let newer = claim ~base_path ~keeper_name ~expected:(Some settled)
      ~client_kind:Codex ~runtime_id:"codex.default" ~owner_epoch:next_owner_epoch
      ~tool_surface_sha256:empty_surface ~updated_at:6.0 |> Result.get_ok in
    let newer = mark_active ~base_path ~keeper_name ~expected:newer
      ~session_id:"session-1" ~updated_at:7.0 |> Result.get_ok in
    let newer = mark_turn_starting ~base_path ~keeper_name ~expected:newer
      ~session_id:"session-1" ~updated_at:8.0 |> Result.get_ok in
    let newer = mark_turn_started ~base_path ~keeper_name ~expected:newer
      ~session_id:"session-1" ~turn_id:"interrupted-turn"
      ~turn_count:newer.turn_count ~updated_at:9.0 |> Result.get_ok in
    check bool "operator signal is an owner stop" true
      (Keeper_owner_signals.is_owner_cancel_reason
         Keeper_registry_types.Operator_interrupt);
    (* Shutdown's stop must stay the process layer's reason, or the stopped
       turn's children wait out the TERM grace again (#49684). *)
    check bool "the shutdown stop ends turn children without the TERM grace" true
      (match Keeper_owner_signals.Stop_active_child with
       | Posix_spawn_process_mgr.Stop_without_grace -> true
       | _ -> false);
    let backtrace = Printexc.get_callstack 0 in
    check bool "combined operator signal stays an owner stop" true
      (Keeper_owner_signals.is_owner_cancel_reason
         (Eio.Exn.Multiple
            [ (Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt, backtrace)
            ; (Stdlib.Fun.Finally_raised Keeper_registry_types.Operator_interrupt,
               backtrace) ]));
    check bool "unrelated cancellation is ambiguous" false
      (Keeper_owner_signals.is_owner_cancel_reason (Failure "transport lost"));
    check bool "operator plus real error stays ambiguous" false
      (Keeper_owner_signals.is_owner_cancel_reason
         (Eio.Exn.Multiple
            [ (Keeper_registry_types.Operator_interrupt, backtrace)
            ; (Failure "transport lost", backtrace) ]));
    let restored = release_transient ~base_path ~keeper_name ~expected:newer
      ~failure:Owner_stopped_turn ~released_at:10.0 |> Result.get_ok in
    check bool "cancelled steering restores the older settlement" true
      (restored.phase = settled.phase);
    let resumed =
      Keeper_direct_checkpoint_continuation.For_testing.prepare_official_resume
        ~observed ~expected:(Some restored) |> Result.get_ok in
    check string "older turn remains resumable" "original-turn" resumed.turn_id)
;;

let test_context_frontier_is_acknowledged_only_by_settlement () =
  with_workspace "masc-context-frontier-" (fun base_path ->
    let keeper_name = "frontier" in
    let snapshot_sha256 = String.make 64 'a' in
    let frontier = {message_count=3;
      delivery=Canonical_source_guard {snapshot_sha256};
      acknowledged_turn=Some {session_id="fabricated";turn_id="fabricated"};
      held_context=[]} in
    let claimed = claim_with_context_frontier ~context_frontier:(Some frontier)
      ~base_path ~keeper_name ~expected:None ~client_kind:Codex ~owner_epoch
      ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:1.
      |> Result.get_ok in
    let observed binding = match binding.context_frontier with
      | Some value -> value | None -> fail "missing frontier" in
    check bool "claim clears caller-supplied acknowledgement" true
      ((observed claimed).acknowledged_turn = None);
    check bool "intent survives reopen without acknowledgement" true
      (load ~base_path ~keeper_name = Ok (Some claimed));
    let active = mark_active ~base_path ~keeper_name ~expected:claimed
      ~session_id:"session" ~updated_at:2. |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id:"session" ~updated_at:3. |> Result.get_ok in
    let started = mark_turn_started ~base_path ~keeper_name ~expected:starting
      ~session_id:"session" ~turn_id:"turn" ~turn_count:starting.turn_count ~updated_at:4. |> Result.get_ok in
    check bool "inflight does not claim acknowledged context" true
      ((observed started).acknowledged_turn = None);
    let settled = settle ~base_path ~keeper_name ~expected:started
      ~session_id:"session" ~turn_id:"turn" ~updated_at:5. |> Result.get_ok in
    check bool "terminal settlement records exact vendor identity" true
      ((observed settled).acknowledged_turn = Some {session_id="session";turn_id="turn"});
    check bool "unchanged canonical context is admitted" true
      (validate_unchanged_context ~expected:(Some settled) ~snapshot_sha256 = Ok ());
    check bool "changed canonical context is a typed rejection" true
      (validate_unchanged_context ~expected:(Some settled) ~snapshot_sha256:(String.make 64 'b') = Error Canonical_context_changed);
    check bool "inflight intent is never accepted as prior context proof" true
      (validate_unchanged_context ~expected:(Some started) ~snapshot_sha256 = Error Context_frontier_missing);
    check bool "acknowledged frontier survives reopen" true
      (load ~base_path ~keeper_name = Ok (Some settled));
    let undelivered_recall =
      { context = Context_block Prompt_block_id.Memory_os_recall
      ; sha256 = String.make 64 'c' } in
    let guarded = claim_with_context_frontier
      ~context_frontier:(Some {frontier with
        acknowledged_turn=None; held_context=[undelivered_recall]})
      ~base_path ~keeper_name ~expected:(Some settled) ~client_kind:Codex ~owner_epoch
      ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:6.
      |> Result.get_ok in
    let released = release_transient ~base_path ~keeper_name ~expected:guarded
      ~failure:Spawn_resources_busy ~released_at:7. |> Result.get_ok in
    check bool "transient spawn failure preserves verified unchanged source"
      true (validate_unchanged_context ~expected:(Some released)
        ~snapshot_sha256 = Ok ());
    let resumable_plan =
      plan_claim ~expected:(Some released) ~client_kind:Codex ~runtime_id:"codex.default"
      |> Result.get_ok in
    check bool "control: the released session is a resume" true
      (resumable_plan.previous_settlement <> None);
    check bool "failed dispatch does not certify its unsent Recall" true
      (held_context_for_resume resumable_plan ~expected:(Some released) = []);
    let unchanged = reconcile_context resumable_plan ~expected:(Some released)
        ~snapshot_sha256 in
    check bool "unchanged source keeps resuming" true (unchanged.previous_settlement <> None);
    let changed = reconcile_context resumable_plan ~expected:(Some released)
        ~snapshot_sha256:(String.make 64 'b') in
    check bool "changed source drops the settlement" true (changed.previous_settlement = None);
    check int "changed source starts at ordinal 1" 1 changed.turn_count;
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let unbound_json = match Yojson.Safe.from_file state_path with
      | `Assoc fields -> `Assoc (List.remove_assoc "context_frontier" fields)
      | _ -> fail "binding encoding is not an object" in
    Yojson.Safe.to_file state_path unbound_json;
    match load ~base_path ~keeper_name |> Result.map_error read_error_to_string with
    | Ok (Some binding) ->
      check bool "absent optional proof preserves session without fabricating acknowledgement" true
        (binding.context_frontier = None && binding.phase = released.phase);
      (* Nothing shows what this session settled against, so it is not
         resumed; a fresh session starts instead of refusing every cycle. *)
      (match claim_with_context_frontier
          ~context_frontier:(Some {frontier with acknowledged_turn=None})
          ~base_path ~keeper_name ~expected:(Some binding) ~client_kind:Codex ~owner_epoch
          ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:9. with
       | Ok {phase=Start {previous_settlement=None; _}; turn_count=1; _} -> ()
       | Ok _ -> fail "a session with no acknowledged frontier was resumed"
       | Error detail -> fail ("a session with no acknowledged frontier was refused: " ^ detail))
    | Ok None -> fail "existing vendor session disappeared with optional proof"
    | Error detail -> fail detail)
;;

let test_context_frontier_wire_keeps_digest_authority_with_the_guard () =
  with_workspace "masc-frontier-wire-" (fun base_path ->
    let snapshot_sha256 = String.make 64 'a' in
    List.iter (fun (keeper_name, delivery) ->
      let frontier = { message_count=2; delivery; acknowledged_turn=None; held_context=[] } in
      let claim ~expected ~at =
        claim_with_context_frontier ~context_frontier:(Some frontier) ~base_path
          ~keeper_name ~expected ~client_kind:Codex ~owner_epoch
          ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:at in
      let claimed = claim ~expected:None ~at:1. |> Result.get_ok in
      let active = mark_active ~base_path ~keeper_name ~expected:claimed
        ~session_id:"session" ~updated_at:2. |> Result.get_ok in
      let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
        ~session_id:"session" ~updated_at:3. |> Result.get_ok in
      let started = mark_turn_started ~base_path ~keeper_name ~expected:starting
        ~session_id:"session" ~turn_id:"turn" ~turn_count:starting.turn_count
        ~updated_at:4. |> Result.get_ok in
      let settled = settle ~base_path ~keeper_name ~expected:started
        ~session_id:"session" ~turn_id:"turn" ~updated_at:5. |> Result.get_ok in
      check bool "typed frontier and exact acknowledgement survive persisted reread" true
        (load ~base_path ~keeper_name = Ok (Some settled));
      let expected_proof = match delivery with
        | Canonical_source_guard _ -> Ok ()
        | Prepared_start_context | Held_by_vendor_session -> Error Context_frontier_missing in
      check bool "only guarded provenance proves unchanged canonical source" true
        (validate_unchanged_context ~expected:(Some settled) ~snapshot_sha256 = expected_proof);
      let state_path = path ~base_path ~keeper_name |> Result.get_ok in
      let binding_fields, frontier_fields = match Yojson.Safe.from_file state_path with
        | `Assoc fields ->
          (match List.assoc "context_frontier" fields with
           | `Assoc frontier_fields -> fields, frontier_fields
           | _ -> fail "frontier is not an object")
        | _ -> fail "binding is not an object" in
      let expected_digest = match delivery with
        | Canonical_source_guard {snapshot_sha256} -> Some (`String snapshot_sha256)
        | Prepared_start_context | Held_by_vendor_session -> None in
      check bool "wire stores a whole-history digest only for the guard" true
        (List.assoc_opt "snapshot_sha256" frontier_fields = expected_digest);
      let common = List.remove_assoc "delivery"
          (List.remove_assoc "snapshot_sha256" frontier_fields) in
      let original = `Assoc binding_fields in
      let malformed =
        [ "prepared digest", ["delivery", `String "prepared_start_context";
                               "snapshot_sha256", `String snapshot_sha256]
        ; "held digest", ["delivery", `String "held_by_vendor_session";
                           "snapshot_sha256", `String snapshot_sha256]
        ; "guard without digest", ["delivery", `String "canonical_source_guard"]
        ; "guard invalid digest", ["delivery", `String "canonical_source_guard";
                                    "snapshot_sha256", `String "invalid"]
        ; "guard null digest", ["delivery", `String "canonical_source_guard";
                                 "snapshot_sha256", `Null]
        ; "guard duplicate digest", ["delivery", `String "canonical_source_guard";
             "snapshot_sha256", `String snapshot_sha256;
             "snapshot_sha256", `String snapshot_sha256]
        ; "unknown delivery", ["delivery", `String "unknown"] ] in
      List.iter (fun (label, fields) ->
        let changed = `Assoc (("context_frontier", `Assoc (fields @ common)) ::
          List.remove_assoc "context_frontier" binding_fields) in
        Yojson.Safe.to_file state_path changed;
        check bool ("strict wire refuses " ^ label) true
          (Result.is_error (load ~base_path ~keeper_name))) malformed;
      Yojson.Safe.to_file state_path original;
      check bool "stale owner cannot overwrite the settled frontier" true
        (Result.is_error (mark_active ~base_path ~keeper_name ~expected:claimed
          ~session_id:"session" ~updated_at:6.));
      check bool "failed CAS preserves the exact persisted settlement" true
        (load ~base_path ~keeper_name = Ok (Some settled));
      match claim ~expected:(Some settled) ~at:7. |> Result.get_ok with
      | {phase=Start {previous_settlement=Some {session_id="session"; turn_id="turn"}; _}; _} -> ()
      | _ -> fail "persisted frontier did not resume its acknowledged session")
      [ "prepared", Prepared_start_context
      ; "guarded", Canonical_source_guard {snapshot_sha256}
      ; "held", Held_by_vendor_session ])
;;

(* A changed canonical source (a new system prompt at boot) used to refuse
   every later claim, so the keeper failed each cycle forever. The claim now
   starts a fresh vendor session; an unchanged source still resumes. *)
(* What a resumed vendor session holds is read only from a frontier its
   settlement acknowledged, survives a reopen, and a settlement that says the
   session holds nothing (a compacted conversation) empties it. *)
let test_held_context_is_read_only_from_the_acknowledged_frontier () =
  with_workspace "masc-held-context-" (fun base_path ->
    let keeper_name = "held" in
    let held = [ { context = Context_block Prompt_block_id.Memory_os_recall;
                   sha256 = String.make 64 'd' };
                 { context = Context_section (Keeper_context_layers.Layer Keeper_context_layers.Wiki);
                   sha256 = String.make 64 'f' };
                 { context = Context_section (Keeper_context_layers.Unattributed Keeper_context_layers.World_frame);
                   sha256 = String.make 64 'c' };
                 { context = Librarian_working_state; sha256 = String.make 64 'e' } ] in
    let frontier = Some { message_count = 1;
      delivery = Held_by_vendor_session; acknowledged_turn = None; held_context = held } in
    let settle_turn ~expected ~turn_id ~at ~settle =
      let claimed = claim_with_context_frontier ~context_frontier:frontier ~base_path
        ~keeper_name ~expected ~client_kind:Claude_code ~owner_epoch
        ~runtime_id:"claude.default" ~tool_surface_sha256:empty_surface ~updated_at:at
        |> Result.get_ok in
      let active = mark_active ~base_path ~keeper_name ~expected:claimed
        ~session_id:"session" ~updated_at:(at +. 1.) |> Result.get_ok in
      let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
        ~session_id:"session" ~updated_at:(at +. 2.) |> Result.get_ok in
      let started = mark_turn_started ~base_path ~keeper_name ~expected:starting
        ~session_id:"session" ~turn_id ~turn_count:starting.turn_count
        ~updated_at:(at +. 3.) |> Result.get_ok in
      claimed, settle ~expected:started ~turn_id ~updated_at:(at +. 4.) |> Result.get_ok in
    let plain ~expected ~turn_id ~updated_at =
      settle ~base_path ~keeper_name ~expected ~session_id:"session" ~turn_id ~updated_at in
    let plan binding =
      plan_claim ~expected:(Some binding) ~client_kind:Claude_code
        ~runtime_id:"claude.default" |> Result.get_ok in
    let _, settled = settle_turn ~expected:None ~turn_id:"turn-1" ~at:1. ~settle:plain in
    check bool "the acknowledged frontier names what the session holds" true
      (held_context_for_resume (plan settled) ~expected:(Some settled) = held);
    check bool "held context survives reopen" true
      (load ~base_path ~keeper_name = Ok (Some settled));
    let claimed, compacted = settle_turn ~expected:(Some settled) ~turn_id:"turn-2" ~at:10.
      ~settle:(fun ~expected ~turn_id ~updated_at ->
        settle_holding ~held_context:[] ~base_path ~keeper_name ~expected
          ~session_id:"session" ~turn_id ~updated_at) in
    check bool "a frontier no settlement acknowledged shows nothing held" true
      (held_context_for_resume (plan settled) ~expected:(Some claimed) = []);
    check bool "a compacted session holds nothing" true
      (held_context_for_resume (plan compacted) ~expected:(Some compacted) = []))

(* The rows of a World State section are held one by one, each named by its own
   digest (#45131). They survive reopen; a row named by a digest other than the
   one it is held under is refused. *)
let test_held_section_rows_are_named_by_their_own_digest () =
  with_workspace "masc-held-rows-" (fun base_path ->
    let section = Keeper_context_layers.Layer Keeper_context_layers.Own_recent_actions in
    let row ~name ~sha256 =
      { context = Context_section_row { section; row_sha256 = name }; sha256 }
    in
    let frontier held = Some { message_count = 1;
      delivery = Held_by_vendor_session; acknowledged_turn = None; held_context = held } in
    let claim ~keeper_name held =
      claim_with_context_frontier ~context_frontier:(frontier held) ~base_path ~keeper_name
        ~expected:None ~client_kind:Claude_code ~owner_epoch ~runtime_id:"claude.default"
        ~tool_surface_sha256:empty_surface ~updated_at:1.
    in
    let one = String.make 64 '1' and two = String.make 64 '2' in
    let held =
      [ { context = Context_section section; sha256 = String.make 64 'c' }
      ; row ~name:one ~sha256:one
      ; row ~name:two ~sha256:two ]
    in
    let claimed = claim ~keeper_name:"held-rows" held |> Result.get_ok in
    check bool "held rows survive reopen" true
      (load ~base_path ~keeper_name:"held-rows" = Ok (Some claimed));
    check bool "a row named by another digest is refused" true
      (Result.is_error (claim ~keeper_name:"misnamed-row" [ row ~name:one ~sha256:two ])))

(* The facts of the memory block are held by id, each under its row's digest. *)
let test_held_memory_facts_are_named_by_id () =
  with_workspace "masc-held-facts-" (fun base_path ->
    let fact memory_id digit =
      { context = Context_memory_row { memory_id }; sha256 = String.make 64 digit }
    in
    let claim ~keeper_name held_context =
      claim_with_context_frontier
        ~context_frontier:
          (Some { message_count = 1; delivery = Held_by_vendor_session
                ; acknowledged_turn = None; held_context })
        ~base_path ~keeper_name ~expected:None ~client_kind:Claude_code ~owner_epoch
        ~runtime_id:"claude.default" ~tool_surface_sha256:empty_surface ~updated_at:1.
    in
    let claimed =
      claim ~keeper_name:"held-facts" [ fact "fact-a" '1'; fact "fact-b" '1' ] |> Result.get_ok
    in
    check bool "held facts survive reopen" true
      (load ~base_path ~keeper_name:"held-facts" = Ok (Some claimed));
    check bool "one fact is not held under two rows" true
      (Result.is_error (claim ~keeper_name:"held-twice" [ fact "fact-a" '1'; fact "fact-a" '2' ])))

(* A frontier that names no held context does not load: it is not read as
   "nothing held". *)
let test_frontier_without_held_context_does_not_load () =
  with_workspace "masc-held-context-required-" (fun base_path ->
    let keeper_name = "held-required" in
    let frontier = Some { message_count = 1;
      delivery = Held_by_vendor_session; acknowledged_turn = None; held_context = [] } in
    let _claimed = claim_with_context_frontier ~context_frontier:frontier ~base_path
      ~keeper_name ~expected:None ~client_kind:Claude_code ~owner_epoch
      ~runtime_id:"claude.default" ~tool_surface_sha256:empty_surface ~updated_at:1.
      |> Result.get_ok in
    check bool "the written binding loads" true
      (Result.is_ok (load ~base_path ~keeper_name));
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let stripped =
      match Yojson.Safe.from_file state_path with
      | `Assoc fields ->
        `Assoc
          (List.map
             (fun (name, value) ->
                match name, value with
                | "context_frontier", `Assoc frontier_fields ->
                  ( name
                  , `Assoc
                      (List.filter
                         (fun (field, _) -> not (String.equal field "held_context"))
                         frontier_fields) )
                | _ -> name, value)
             fields)
      | _ -> fail "session binding is not an object"
    in
    Yojson.Safe.to_file state_path stripped;
    check bool "a frontier without held context is refused" true
      (Result.is_error (load ~base_path ~keeper_name)))

(* A binding that holds a section no context layer names does not load, and
   the deploy preflight counts it as refused: this store refuses boot, so such
   a binding stops the install instead of failing its keeper's turns later. *)
let test_a_held_section_no_layer_names_refuses_load_and_preflight () =
  with_workspace "masc-held-unnamed-" (fun base_path ->
    let keeper_name = "unnamed" in
    let wiki = Keeper_context_layers.Layer Keeper_context_layers.Wiki in
    let frontier = Some { message_count = 1; delivery = Held_by_vendor_session;
      acknowledged_turn = None;
      held_context = [ { context = Context_section wiki; sha256 = String.make 64 'f' } ] } in
    let _claimed = claim_with_context_frontier ~context_frontier:frontier ~base_path
      ~keeper_name ~expected:None ~client_kind:Claude_code ~owner_epoch
      ~runtime_id:"claude.default" ~tool_surface_sha256:empty_surface ~updated_at:1.
      |> Result.get_ok in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    let original = Yojson.Safe.from_file state_path in
    let rec held_section_named name = function
      | `Assoc fields ->
        `Assoc (List.map (fun (field, value) -> match field, value with
          | "section", `String section
            when String.equal section (Keeper_context_layers.source_name wiki) ->
            field, `String name
          | _ -> field, held_section_named name value) fields)
      | `List items -> `List (List.map (held_section_named name) items)
      | json -> json in
    let preflight () =
      match Keeper_durable_store.preflight_scan Keeper_durable_store.Id.Official_client_session with
      | None -> fail "the official-client session store has no preflight scan"
      | Some scan -> Keeper_durable_store.run scan ~base_path |> Result.get_ok in
    Yojson.Safe.to_file state_path
      (held_section_named (Keeper_context_layers.source_name wiki) original);
    check bool "the rewritten binding with its own section name still loads" true
      (Result.is_ok (load ~base_path ~keeper_name));
    check int "the preflight refuses nothing while every held section is named" 0
      (preflight ()).Keeper_durable_store.refused;
    Yojson.Safe.to_file state_path (held_section_named "no_layer_has_this_name" original);
    check bool "a held section no layer names does not load" true
      (match load ~base_path ~keeper_name with
       | Error (Not_current _) -> true
       | Ok _ | Error (Invalid_path _ | Unreadable _ | Invalid_json _) -> false);
    check bool "this store refuses boot" true
      (match Keeper_durable_store.reader Keeper_durable_store.Id.Official_client_session with
       | Keeper_durable_store.Refuse_boot _ -> true
       | Keeper_durable_store.Degrade_typed _ | Keeper_durable_store.Preflight_only _ -> false);
    let report = preflight () in
    (* [claim_with_context_frontier] writes both primary [session.json] and a
       retained copy under [runtimes/]; rewriting [session.json] leaves the
       retained copy readable while refusing the primary. *)
    check (pair int int) "the preflight counts both bindings and refuses the corrupted primary" (2, 1)
      (report.Keeper_durable_store.rows, report.Keeper_durable_store.refused);
    let rdir = Filename.concat (Filename.dirname state_path) "runtimes" in
    let retained_name =
      match Sys.readdir rdir |> Array.to_list with
      | [ name ] when Filename.check_suffix name ".json" -> name
      | _ -> fail "expected single retained binding copy under runtimes/"
    in
    let retained_copy = Filename.concat rdir retained_name in
    let valid_original =
      held_section_named (Keeper_context_layers.source_name wiki) original
    in
    let corrupted_copy = held_section_named "no_layer_has_this_name" original in
    Yojson.Safe.to_file state_path valid_original;
    Yojson.Safe.to_file retained_copy corrupted_copy;
    let retained_only_report = preflight () in
    check (pair int int) "corrupting only the retained copy still refuses it" (2, 1)
      (retained_only_report.Keeper_durable_store.rows,
       retained_only_report.Keeper_durable_store.refused);
    Yojson.Safe.to_file state_path corrupted_copy;
    let both_corrupted_report = preflight () in
    check (pair int int) "corrupting both primary and retained refuses both" (2, 2)
      (both_corrupted_report.Keeper_durable_store.rows,
       both_corrupted_report.Keeper_durable_store.refused))

let test_changed_canonical_source_claims_a_fresh_session () =
  with_workspace "masc-context-fresh-" (fun base_path ->
    let keeper_name = "fresh" in
    let guard snapshot_sha256 = Some {message_count=3;
      delivery=Canonical_source_guard {snapshot_sha256}; acknowledged_turn=None; held_context=[]} in
    let claim ~expected ~sha ~at = claim_with_context_frontier ~context_frontier:(guard sha)
      ~base_path ~keeper_name ~expected ~client_kind:Codex ~owner_epoch
      ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:at in
    let claimed = claim ~expected:None ~sha:(String.make 64 'a') ~at:1. |> Result.get_ok in
    let active = mark_active ~base_path ~keeper_name ~expected:claimed
      ~session_id:"session" ~updated_at:2. |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id:"session" ~updated_at:3. |> Result.get_ok in
    let started = mark_turn_started ~base_path ~keeper_name ~expected:starting
      ~session_id:"session" ~turn_id:"turn" ~turn_count:starting.turn_count ~updated_at:4. |> Result.get_ok in
    let settled = settle ~base_path ~keeper_name ~expected:started
      ~session_id:"session" ~turn_id:"turn" ~updated_at:5. |> Result.get_ok in
    match claim ~expected:(Some settled) ~sha:(String.make 64 'b') ~at:6. with
    | Ok {phase=Start {previous_settlement=None; _}; turn_count=1; _} -> ()
    | Ok _ -> fail "changed source claimed a resume of the old vendor session"
    | Error detail -> fail ("changed source was refused: " ^ detail))

let test_unchanged_canonical_source_still_resumes () =
  with_workspace "masc-context-resume-" (fun base_path ->
    let keeper_name = "resume" in
    let guard = Some {message_count=3;
      delivery=Canonical_source_guard {snapshot_sha256=String.make 64 'a'};
      acknowledged_turn=None; held_context=[]} in
    let claim ~expected ~at = claim_with_context_frontier ~context_frontier:guard
      ~base_path ~keeper_name ~expected ~client_kind:Codex ~owner_epoch
      ~runtime_id:"codex.default" ~tool_surface_sha256:empty_surface ~updated_at:at in
    let claimed = claim ~expected:None ~at:1. |> Result.get_ok in
    let active = mark_active ~base_path ~keeper_name ~expected:claimed
      ~session_id:"session" ~updated_at:2. |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id:"session" ~updated_at:3. |> Result.get_ok in
    let started = mark_turn_started ~base_path ~keeper_name ~expected:starting
      ~session_id:"session" ~turn_id:"turn" ~turn_count:starting.turn_count ~updated_at:4. |> Result.get_ok in
    let settled = settle ~base_path ~keeper_name ~expected:started
      ~session_id:"session" ~turn_id:"turn" ~updated_at:5. |> Result.get_ok in
    match claim ~expected:(Some settled) ~at:6. with
    | Ok {phase=Start {previous_settlement=Some {session_id="session"; _}; _}; _} -> ()
    | Ok _ -> fail "unchanged source did not resume the vendor session"
    | Error detail -> fail ("unchanged source was refused: " ^ detail))

(* A restart gives the conversation up, so its frontier acknowledges nothing. *)
let test_restart_fresh_leaves_the_frontier_unacknowledged () =
  with_workspace "masc-restart-guarded-" (fun base_path ->
    let keeper_name = "restart-guarded" in
    let session_id = "conversation-1" in
    let context_frontier = Some { message_count = 2;
      delivery = Canonical_source_guard {snapshot_sha256=String.make 64 'c'};
      acknowledged_turn = None; held_context = [] } in
    let claim ~expected ~updated_at =
      claim_with_context_frontier ~context_frontier ~base_path ~keeper_name ~expected
        ~client_kind:Antigravity ~owner_epoch ~runtime_id:"antigravity.default"
        ~tool_surface_sha256:empty_surface ~updated_at |> Result.get_ok in
    let active = mark_active ~base_path ~keeper_name
      ~expected:(claim ~expected:None ~updated_at:1.) ~session_id ~updated_at:2. |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id ~updated_at:3. |> Result.get_ok in
    let started = mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id
      ~turn_id:"turn-1" ~turn_count:starting.turn_count ~updated_at:4. |> Result.get_ok in
    let settled = settle ~base_path ~keeper_name ~expected:started ~session_id
      ~turn_id:"turn-1" ~updated_at:5. |> Result.get_ok in
    let recovery = require_recovery ~base_path ~keeper_name
      ~expected:(claim ~expected:(Some settled) ~updated_at:6.) ~failure:Transport_interrupted
      ~detail:"transport closed mid-turn" ~required_at:7. |> Result.get_ok in
    let restarted = restart_fresh ~base_path ~keeper_name ~expected:recovery
      ~resolved_by:"size-retry" ~resolved_at:8. |> Result.get_ok in
    check bool "restart is ready" true (restarted.phase = Ready);
    match restarted.context_frontier with
    | Some { acknowledged_turn = None; _ } -> ()
    | Some { acknowledged_turn = Some _; _ } -> fail "restart acknowledged a settlement"
    | None -> fail "restart dropped the frontier")
;;

(* A frontier the vendor session holds is not this claim's to re-certify, so
   releasing the claim returns it as the claim wrote it. *)
let test_release_leaves_a_vendor_held_frontier_alone () =
  with_workspace "masc-release-held-" (fun base_path ->
    let keeper_name = "release-held" in
    let session_id = "conversation-1" in
    let context_frontier = Some { message_count = 2; delivery = Held_by_vendor_session;
      acknowledged_turn = None; held_context = [] } in
    let claim ~expected ~updated_at =
      claim_with_context_frontier ~context_frontier ~base_path ~keeper_name ~expected
        ~client_kind:Codex ~owner_epoch ~runtime_id:"codex.default"
        ~tool_surface_sha256:empty_surface ~updated_at |> Result.get_ok in
    let active = mark_active ~base_path ~keeper_name
      ~expected:(claim ~expected:None ~updated_at:1.) ~session_id ~updated_at:2. |> Result.get_ok in
    let starting = mark_turn_starting ~base_path ~keeper_name ~expected:active
      ~session_id ~updated_at:3. |> Result.get_ok in
    let started = mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id
      ~turn_id:"turn-1" ~turn_count:starting.turn_count ~updated_at:4. |> Result.get_ok in
    let settled = settle ~base_path ~keeper_name ~expected:started ~session_id
      ~turn_id:"turn-1" ~updated_at:5. |> Result.get_ok in
    let resumed = claim ~expected:(Some settled) ~updated_at:6. in
    let released = release_transient ~base_path ~keeper_name ~expected:resumed
      ~failure:Pre_dispatch_failed ~released_at:7. |> Result.get_ok in
    check bool "the settled conversation is back" true
      (released.phase = Settled { session_id; turn_id = "turn-1" });
    check bool "its frontier is the claim's" true
      (released.context_frontier = resumed.context_frontier))
;;

let test_typed_read_preserves_lookup_and_content_failures () =
  with_workspace "masc-session-read-causes-" (fun base_path ->
    let keeper_name = "read-causes" in
    let state_path = path ~base_path ~keeper_name |> Result.get_ok in
    check bool "verified absence is optional state" true
      (load ~base_path ~keeper_name = Ok None);
    let directory = Filename.dirname state_path in
    Fs_compat.mkdir_p (Filename.dirname directory);
    let retained = "a file cannot be a session directory" in
    write_file directory retained;
    (match load ~base_path ~keeper_name with
     | Error (Unreadable failure) ->
       check string "the failed lookup retains its path" state_path failure.path
     | Error (Invalid_path _ | Invalid_json _ | Not_current _)
     | Ok _ -> fail "a non-directory parent did not remain an I/O failure");
    check string "lookup does not change the obstruction" retained
      (Fs_compat.load_file directory);
    Unix.unlink directory;
    Fs_compat.mkdir_p directory;
    let malformed = "{invalid-session" in
    write_file state_path malformed;
    (match load ~base_path ~keeper_name with
     | Error (Invalid_json failure) ->
       check string "the parse failure retains its path" state_path failure.path
     | Error (Invalid_path _ | Unreadable _ | Not_current _)
     | Ok _ -> fail "readable malformed JSON lost its parse failure");
    check string "the malformed bytes are untouched" malformed (Fs_compat.load_file state_path);
    let rejected = "{}" in
    write_file state_path rejected;
    (match load ~base_path ~keeper_name with
     | Error (Not_current failure) ->
       check string "the schema failure retains its path" state_path failure.path
     | Error (Invalid_path _ | Unreadable _ | Invalid_json _)
     | Ok _ -> fail "parsed rejected content lost its schema failure");
    check string "the rejected object is untouched" rejected (Fs_compat.load_file state_path))
;;

let binding_decodes_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:".decode_binding" (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

let test_a_binding_is_decoded_on_the_pool () =
  with_workspace "masc-binding-pool-" (fun base_path ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests
    @@ fun () ->
    let keeper_name = "pool-keeper" in
    let claimed =
      claim
        ~base_path
        ~keeper_name
        ~expected:None
        ~client_kind:Claude_code
        ~owner_epoch
        ~runtime_id:"claude-sub"
        ~tool_surface_sha256:empty_surface
        ~updated_at:1.
      |> Result.get_ok
    in
    let before = binding_decodes_on_the_pool () in
    (match load ~base_path ~keeper_name with
     | Ok (Some loaded) -> check bool "the claim reads back" true (loaded = claimed)
     | Ok None -> fail "the claim is missing"
     | Error error -> fail (read_error_to_string error));
    check int "one load is one decode on the pool" 1
      (binding_decodes_on_the_pool () - before))
;;

let test_per_runtime_session_retention_survives_runtime_switch () =
  with_workspace "masc-runtime-retention-" (fun base_path ->
    let keeper_name = "switch-keeper" in
    let run_settled ~expected ~client_kind ~runtime_id ~session_id ~turn_id ~at =
      let claimed =
        claim
          ~base_path
          ~keeper_name
          ~expected
          ~client_kind
          ~owner_epoch
          ~runtime_id
          ~tool_surface_sha256:empty_surface
          ~updated_at:at
        |> Result.get_ok
      in
      let active =
        mark_active
          ~base_path
          ~keeper_name
          ~expected:claimed
          ~session_id
          ~updated_at:(at +. 1.)
        |> Result.get_ok
      in
      let starting =
        mark_turn_starting
          ~base_path
          ~keeper_name
          ~expected:active
          ~session_id
          ~updated_at:(at +. 2.)
        |> Result.get_ok
      in
      let started =
        mark_turn_started
          ~base_path
          ~keeper_name
          ~expected:starting
          ~session_id
          ~turn_id
          ~turn_count:starting.turn_count
          ~updated_at:(at +. 3.)
        |> Result.get_ok
      in
      settle
        ~base_path
        ~keeper_name
        ~expected:started
        ~session_id
        ~turn_id
        ~updated_at:(at +. 4.)
      |> Result.get_ok
    in
    let codex_settled =
      run_settled
        ~expected:None
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~session_id:"thread-codex-1"
        ~turn_id:"turn-c1"
        ~at:10.
    in
    let initial_claude =
      load_reconciled_for_runtime
        ~base_path
        ~keeper_name
        ~client_kind:Claude_code
        ~runtime_id:"claude.default"
        ~current_owner_epoch:owner_epoch
        ~required_at:20.
      |> Result.get_ok
    in
    check bool "new runtime starts fresh without wiping Codex" true (initial_claude = None);
    let claude_settled =
      run_settled
        ~expected:initial_claude
        ~client_kind:Claude_code
        ~runtime_id:"claude.default"
        ~session_id:"sess-claude-1"
        ~turn_id:"turn-cl1"
        ~at:30.
    in
    let retained = retained_bindings ~base_path ~keeper_name |> Result.get_ok in
    check int "both runtimes retained" 2 (List.length retained);
    let restored_codex =
      load_reconciled_for_runtime
        ~base_path
        ~keeper_name
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~current_owner_epoch:owner_epoch
        ~required_at:40.
      |> Result.get_ok
    in
    check
      bool
      "switching back to Codex restores its retained settlement"
      true
      (restored_codex = Some codex_settled);
    let plan =
      plan_claim ~expected:restored_codex ~client_kind:Codex ~runtime_id:"codex.default"
      |> Result.get_ok
    in
    check
      bool
      "Codex resumes thread-codex-1 rather than starting fresh"
      true
      (plan.previous_settlement = Some { session_id = "thread-codex-1"; turn_id = "turn-c1" });
    let codex_resumed =
      run_settled
        ~expected:restored_codex
        ~client_kind:Codex
        ~runtime_id:"codex.default"
        ~session_id:"thread-codex-1"
        ~turn_id:"turn-c2"
        ~at:50.
    in
    check
      bool
      "Claude_code binding remained retained while Codex resumed"
      true
      (load_for_runtime
         ~base_path
         ~keeper_name
         ~client_kind:Claude_code
         ~runtime_id:"claude.default"
       = Ok (Some claude_settled));
    check
      bool
      "Codex retained binding updated to turn-c2"
      true
      (load_for_runtime
         ~base_path
         ~keeper_name
         ~client_kind:Codex
         ~runtime_id:"codex.default"
       = Ok (Some codex_resumed));
    let cleared =
      clear_then ~base_path ~keeper_name (fun () -> Ok "ok")
    in
    check bool "clear succeeded" true (Result.is_ok cleared);
    check
      bool
      "clear removes retained bindings as well"
      true
      (retained_bindings ~base_path ~keeper_name = Ok []))
;;

(* A saved session that no stored binding names is removed for good, so every
   binding of the client counts: the retained ones of its other runtimes, and
   the claim of a turn that has not settled. *)
let test_named_sessions_are_those_of_every_binding () =
  with_workspace "masc-named-sessions-" (fun base_path ->
    let keeper_name = "named-sessions" in
    let named client_kind =
      named_sessions ~base_path ~keeper_name ~client_kind
      |> Result.map_error read_error_to_string
    in
    let claimed = claim_new ~base_path ~keeper_name ~owner_epoch in
    let settled claimed ~session_id ~at =
      let turn_id = "turn-of-" ^ session_id in
      let active =
        mark_active ~base_path ~keeper_name ~expected:claimed ~session_id ~updated_at:at
        |> Result.get_ok
      in
      let starting =
        mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id ~updated_at:at
        |> Result.get_ok
      in
      let started =
        mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id ~turn_id
          ~turn_count:starting.turn_count ~updated_at:at
        |> Result.get_ok
      in
      settle ~base_path ~keeper_name ~expected:started ~session_id ~turn_id ~updated_at:at
      |> Result.get_ok
    in
    check (result (list string) string) "no binding names none" (Ok []) (named Acp);
    let _muse =
      settled ~session_id:"muse-1" ~at:2.
        (claimed ~client_kind:Acp ~runtime_id:"muse.one" ~at:1.)
    in
    let _codex =
      settled ~session_id:"thread-1" ~at:4.
        (claimed ~client_kind:Codex ~runtime_id:"codex.default" ~at:3.)
    in
    let other = claimed ~client_kind:Acp ~runtime_id:"muse.two" ~at:5. in
    let retained =
      Filename.concat (Filename.dirname (Result.get_ok (path ~base_path ~keeper_name))) "runtimes"
    in
    let at_the_claim =
      Sys.readdir retained
      |> Array.to_list
      |> List.map (fun name ->
        let file = Filename.concat retained name in
        file, Fs_compat.load_file file)
    in
    let _open =
      mark_active ~base_path ~keeper_name ~expected:other ~session_id:"muse-2" ~updated_at:6.
      |> Result.get_ok
    in
    check (result (list string) string) "both runtimes of the client" (Ok [ "muse-1"; "muse-2" ])
      (named Acp);
    check (result (list string) string) "another client's own" (Ok [ "thread-1" ]) (named Codex);
    (* As after a stop between the write of the record and the write of its
       retained copy. *)
    List.iter (fun (file, content) -> write_file file content) at_the_claim;
    check (result (list string) string) "the record counts when its retained copy is older"
      (Ok [ "muse-1"; "muse-2" ]) (named Acp);
    let broken = Filename.concat retained "missing.json" in
    Unix.symlink (broken ^ ".target") broken;
    Fun.protect ~finally:(fun () -> Unix.unlink broken) (fun () ->
      match named_sessions ~base_path ~keeper_name ~client_kind:Acp with
      | Error (Unreadable { path; _ }) -> check string "the unreadable copy" broken path
      | Error error -> fail (read_error_to_string error)
      | Ok _ -> fail "a partial list could discard a session");
    check (result (list string) string) "all readable copies count again"
      (Ok [ "muse-1"; "muse-2" ]) (named Acp);
    write_file (Filename.concat retained "unreadable.json") "{}";
    check bool "which sessions are named is unknown while a binding cannot be read" true
      (Result.is_error (named Acp)))
;;

let () =
  run
    "official client session store"
    [ ( "durable owner"
      , [ test_case "typed read preserves lookup and content failures" `Quick
            test_typed_read_preserves_lookup_and_content_failures
        ; test_case "context frontier acknowledgement" `Quick test_context_frontier_is_acknowledged_only_by_settlement
        ; test_case "context frontier wire keeps digest authority with the guard" `Quick
            test_context_frontier_wire_keeps_digest_authority_with_the_guard
        ; test_case "held context from the acknowledged frontier" `Quick
            test_held_context_is_read_only_from_the_acknowledged_frontier
        ; test_case "held section rows are named by their own digest" `Quick
            test_held_section_rows_are_named_by_their_own_digest
        ; test_case "held memory facts are named by id" `Quick
            test_held_memory_facts_are_named_by_id
        ; test_case "frontier without held context does not load" `Quick
            test_frontier_without_held_context_does_not_load
        ; test_case "a held section no layer names refuses load and preflight" `Quick
            test_a_held_section_no_layer_names_refuses_load_and_preflight
        ; test_case "restart fresh leaves the frontier unacknowledged" `Quick
            test_restart_fresh_leaves_the_frontier_unacknowledged
        ; test_case "a release leaves a vendor-held frontier alone" `Quick
            test_release_leaves_a_vendor_held_frontier_alone
        ; test_case "changed canonical source claims a fresh session" `Quick
            test_changed_canonical_source_claims_a_fresh_session
        ; test_case "unchanged canonical source still resumes" `Quick
            test_unchanged_canonical_source_still_resumes
        ; test_case "clear missing state without creating store" `Quick
            test_clear_missing_state_does_not_create_store
        ; test_case "clear removes stale epoch claim" `Quick
            test_clear_removes_stale_epoch_claim
        ; test_case "clear removes an undecodable binding" `Quick
            test_clear_then_removes_an_undecodable_binding
        ; test_case "clear result survives lock-release failure" `Quick
            test_clear_then_preserves_callback_result_after_release_failure
        ; test_case "clear fences claim through paired mutation" `Quick
            test_clear_then_fences_new_claim_until_callback_finishes
        ; test_case "roundtrip and settlement" `Quick test_roundtrip_and_settlement
        ; test_case
            "duplicate claim and CAS fail closed"
            `Quick
            test_duplicate_claim_and_cas_are_fail_closed
        ; test_case
            "moved tool surface starts fresh"
            `Quick
            test_moved_tool_surface_starts_fresh
        ; test_case
            "terminal identity switch starts fresh"
            `Quick
            test_terminal_identity_switch_starts_fresh
        ; test_case "forgotten sessions follows the store transitions" `Quick
            test_forgotten_sessions_follows_the_store_transitions
        ; test_case
            "restart recovery and transient release"
            `Quick
            test_restart_recovery_and_transient_release
        ; test_case "spawn refusal failures" `Quick test_spawn_refusal_failures
        ; test_case "a spawn whose cause is unknown is recorded" `Quick
            test_cause_unknown_spawn_is_recorded
        ; test_case "a restart ends one recorded recovery" `Quick
            test_a_restart_ends_one_recorded_recovery
        ; test_case "vendor session full ends the continuation and frees the session" `Quick
            test_vendor_session_full_ends_the_continuation_and_frees_the_session
        ; test_case "a claim after a recovery opens a new session" `Quick
            test_a_claim_after_a_recovery_opens_a_new_session
        ; test_case
            "restart fresh lets the next fresh turn start"
            `Quick
            test_restart_fresh_lets_the_next_fresh_turn_start
        ; test_case "a claim supersedes a refused input" `Quick
            test_a_claim_supersedes_a_refused_input
        ; test_case "other claim refusals remain configuration errors" `Quick
            test_other_claim_refusals_remain_configuration_errors
        ; test_case "input rejection codec preserves exact wire domain" `Quick
            test_input_rejection_codec_keeps_exact_wire_domain
        ; test_case "a superseded size refusal is read from the recorded failure" `Quick
            test_superseded_size_refusal_reads_the_recorded_failure
        ; test_case "a size refusal stands until a turn settles" `Quick
            test_a_size_refusal_stands_until_a_turn_settles
        ; test_case "cooperative continuation preserves its thread after steering" `Quick
            test_cooperative_resume_preserves_thread_after_newer_steering
        ; test_case "operator interruption preserves an older cooperative turn" `Quick
            test_operator_interrupt_preserves_older_cooperative_turn
        ; test_case "a continuation is admitted only for the turn it left" `Quick
            test_a_continuation_is_admitted_only_for_the_turn_it_left
        ; test_case "ambiguous JSON rejected" `Quick test_ambiguous_json_is_rejected
        ; test_case
            "tool surface fingerprint canonical"
            `Quick
            test_tool_surface_fingerprint_is_canonical
        ; test_case
            "context message schema participates in resume digest"
            `Quick
            test_context_message_schema_is_part_of_the_resume_digest
        ; test_case "a binding is decoded on the pool" `Quick
            test_a_binding_is_decoded_on_the_pool
        ; test_case
            "per-runtime session retention survives runtime switch"
            `Quick
            test_per_runtime_session_retention_survives_runtime_switch
        ; test_case "named sessions are those of every binding" `Quick
            test_named_sessions_are_those_of_every_binding
        ] )
    ]
;;
