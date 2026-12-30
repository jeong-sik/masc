open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let make_fake_entry id =
  { id; turn_mutex = Eio.Mutex.create (); alive = true; closed = false }
;;

let close_fake_entry (e : fake_pool_entry) =
  e.alive <- false;
  e.closed <- true
;;

(* Regression for P1: cancelling a fiber inside a pooled turn must evict the
   entry (whose Eio.Mutex.t is now poisoned) so the next turn acquires a fresh
   entry and succeeds, while a waiter blocked on the poisoned mutex gets a
   typed error and cancelling a waiter leaves an active holder untouched. *)
let test_cancelled_turn_evicts_entry_and_recovers () =
  let module Pool = Keeper_acp_pool in
  let key : Keeper_acp_pool.key =
    { keeper_name = "alice"
    ; runtime_id = "antigravity_acp.gemini_4_neon_high"
    ; tool_surface_sha256 = Agent_core_sha256.digest_string "sha-v1"
    ; process_config_sha256 = Agent_core_sha256.digest_string "cfg-v1"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice"
    ; dangerously_skip_permissions = false
    }
  in
  Eio_main.run (fun _env ->
    let pool = Pool.create () in
    let entry_1 = make_fake_entry 1 in
    let installed =
      Pool.install_for_keeper
        pool
        ~key
        ~fresh:entry_1
        ~is_alive:(fun e -> e.alive)
        ~close:close_fake_entry
    in
    check int "initial entry installed" 1 installed.id;
    let holder_entered, resolve_holder_entered = Eio.Promise.create () in
    let never, _ = Eio.Promise.create () in
    let holder_cancelled = ref false in
    let waiter_result = ref None in
    Eio.Switch.run (fun parent_sw ->
      let cancel_trigger, resolve_cancel_trigger = Eio.Promise.create () in
      Eio.Fiber.fork ~sw:parent_sw (fun () ->
        Eio.Promise.await holder_entered;
        (* Waiter blocks on entry_1.turn_mutex while holder is inside. *)
        let res =
          Keeper_acp_runtime.For_testing.run_serialized_turn
            ~mutex:entry_1.turn_mutex
            ~on_holder_exception:(fun _exn ->
              Pool.evict_if_same pool ~key ~target:entry_1 ~close:close_fake_entry)
            (fun () -> Ok "unexpected")
        in
        waiter_result := Some res);
      Eio.Fiber.fork ~sw:parent_sw (fun () ->
        Eio.Promise.await holder_entered;
        Eio.Fiber.yield ();
        Eio.Promise.resolve resolve_cancel_trigger ());
      try
        Eio.Switch.run (fun turn_sw ->
          Eio.Fiber.fork ~sw:turn_sw (fun () ->
            Eio.Promise.await cancel_trigger;
            Eio.Switch.fail turn_sw Exit);
          ignore
            (Keeper_acp_runtime.For_testing.run_serialized_turn
               ~mutex:entry_1.turn_mutex
               ~on_holder_exception:(fun _exn ->
                 Pool.evict_if_same pool ~key ~target:entry_1 ~close:close_fake_entry)
               (fun () ->
                 Eio.Promise.resolve resolve_holder_entered ();
                 Eio.Promise.await never;
                 Ok "unreachable")))
      with
      | Exit -> holder_cancelled := true);
    check bool "holder cancel propagated" true !holder_cancelled;
    check bool "cancelled holder entry closed" true entry_1.closed;
    check bool "cancelled holder entry evicted from pool" true
      (Option.is_none (Pool.find_opt pool key));
    let expected_closed_error =
      Keeper_acp_runtime.For_testing.acp_error_to_core_error Runtime_acp_error.Client_closed
      |> Agent_core.Error.to_string
    in
    (match !waiter_result with
     | Some (Error err) ->
       check string "waiter gets Client_closed error instead of Poisoned"
         expected_closed_error
         (Agent_core.Error.to_string err)
     | Some (Ok v) -> failf "waiter unexpectedly succeeded: %s" v
     | None -> fail "waiter did not complete");
    (* Next turn installs fresh entry_2 and succeeds cleanly. *)
    let entry_2 = make_fake_entry 2 in
    let next_installed =
      Pool.install_for_keeper
        pool
        ~key
        ~fresh:entry_2
        ~is_alive:(fun e -> e.alive)
        ~close:close_fake_entry
    in
    check int "fresh replacement installed" 2 next_installed.id;
    let recovered =
      Keeper_acp_runtime.For_testing.run_serialized_turn
        ~mutex:entry_2.turn_mutex
        ~on_holder_exception:(fun _exn ->
          Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
        (fun () -> Ok "recovered")
    in
    (match recovered with
     | Ok msg -> check string "next turn succeeds on fresh entry" "recovered" msg
     | Error err -> failf "next turn failed: %s" (Agent_core.Error.to_string err));
    (* Cancelling a waiter BEFORE acquiring turn_mutex must NOT evict the active holder. *)
    let holder2_entered, resolve_holder2_entered = Eio.Promise.create () in
    let release_holder2, resolve_release_holder2 = Eio.Promise.create () in
    let waiter2_cancelled = ref false in
    let holder2_result = ref None in
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw (fun () ->
        holder2_result :=
          Some
            (Keeper_acp_runtime.For_testing.run_serialized_turn
               ~mutex:entry_2.turn_mutex
               ~on_holder_exception:(fun _exn ->
                 Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
               (fun () ->
                 Eio.Promise.resolve resolve_holder2_entered ();
                 Eio.Promise.await release_holder2;
                 Ok "holder-ok")));
      Eio.Promise.await holder2_entered;
      (try
         Eio.Switch.run (fun waiter_sw ->
           Eio.Fiber.fork ~sw:waiter_sw (fun () ->
             Eio.Fiber.yield ();
             Eio.Switch.fail waiter_sw Exit);
           ignore
             (Keeper_acp_runtime.For_testing.run_serialized_turn
                ~mutex:entry_2.turn_mutex
                ~on_holder_exception:(fun _exn ->
                  Pool.evict_if_same pool ~key ~target:entry_2 ~close:close_fake_entry)
                (fun () -> Ok "never-acquired")))
       with
       | Exit -> waiter2_cancelled := true);
      Eio.Promise.resolve resolve_release_holder2 ());
    check bool "waiter cancel propagated" true !waiter2_cancelled;
    check bool "active holder entry NOT closed by waiter cancel" false entry_2.closed;
    check bool "active holder entry remains pooled" true
      (Option.is_some (Pool.find_opt pool key));
    (match !holder2_result with
     | Some (Ok msg) -> check string "holder completed cleanly" "holder-ok" msg
     | _ -> fail "expected active holder to complete cleanly"))
;;

(* Regression for P2: switching runtime_id, tool_surface_sha256, cwd, or
   dangerously_skip_permissions for a Keeper must evict and close its prior
   pooled entry while keeping other Keepers' entries untouched. *)
let test_pool_key_switch_evicts_superseded_keeper_entry () =
  let module Pool = Keeper_acp_pool in
  let pool = Pool.create () in
  let alice_base : Keeper_acp_pool.key =
    { keeper_name = "alice"
    ; runtime_id = "antigravity_acp.gemini_4_neon_high"
    ; tool_surface_sha256 = Agent_core_sha256.digest_string "sha-1"
    ; process_config_sha256 = Agent_core_sha256.digest_string "cfg-1"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-a"
    ; dangerously_skip_permissions = false
    }
  in
  let bob_key : Keeper_acp_pool.key =
    { keeper_name = "bob"
    ; runtime_id = "kimi_acp.k3_1_pro"
    ; tool_surface_sha256 = Agent_core_sha256.digest_string "sha-bob"
    ; process_config_sha256 = Agent_core_sha256.digest_string "cfg-bob"
    ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/bob"
    ; dangerously_skip_permissions = false
    }
  in
  let alice_1 = make_fake_entry 1 in
  let bob_1 = make_fake_entry 100 in
  ignore
    (Pool.install_for_keeper
       pool
       ~key:alice_base
       ~fresh:alice_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  ignore
    (Pool.install_for_keeper
       pool
       ~key:bob_key
       ~fresh:bob_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  check int "two keepers pooled" 2 (Pool.count pool);
  (* Switch runtime_id, tool_surface_sha256, cwd, and permission posture in turn. *)
  let moved_tools = Agent_core_sha256.digest_string "sha-2" in
  let switches =
    [ "runtime_id", { alice_base with runtime_id = "kimi_acp.k3_1_pro" }, make_fake_entry 2
    ; ( "tool_surface_sha256"
      , { alice_base with runtime_id = "kimi_acp.k3_1_pro"; tool_surface_sha256 = moved_tools }
      , make_fake_entry 3 )
    ; ( "cwd"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = moved_tools
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        }
      , make_fake_entry 4 )
    ; ( "dangerously_skip_permissions"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = moved_tools
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        ; dangerously_skip_permissions = true
        }
      , make_fake_entry 5 )
    ; ( "process_config_sha256"
      , { alice_base with
          runtime_id = "kimi_acp.k3_1_pro"
        ; tool_surface_sha256 = moved_tools
        ; process_config_sha256 = Agent_core_sha256.digest_string "cfg-2"
        ; cwd = Keeper_acp_pool.Keeper_folder "/tmp/alice-b"
        ; dangerously_skip_permissions = true
        }
      , make_fake_entry 6 )
    ]
  in
  let prev = ref alice_1 in
  let last_key = ref alice_base in
  List.iter
    (fun (label, next_key, next_entry) ->
       let installed =
         Pool.install_for_keeper
           pool
           ~key:next_key
           ~fresh:next_entry
           ~is_alive:(fun e -> e.alive)
           ~close:close_fake_entry
       in
       check int (label ^ " installed new entry") next_entry.id installed.id;
       check bool (label ^ " closed superseded entry") true !prev.closed;
       check bool (label ^ " removed old key") true
         (Option.is_none (Pool.find_opt pool !last_key));
       check int (label ^ " pool stays bounded at 1 per keeper") 2 (Pool.count pool);
       check bool (label ^ " bob untouched") false bob_1.closed;
       prev := next_entry;
       last_key := next_key)
    switches;
  (* Concurrent duplicate install for the same live key closes the loser. *)
  let duplicate_loser = make_fake_entry 6 in
  let winner =
    Pool.install_for_keeper
      pool
      ~key:!last_key
      ~fresh:duplicate_loser
      ~is_alive:(fun e -> e.alive)
      ~close:close_fake_entry
  in
  check int "duplicate keeps existing live winner" !prev.id winner.id;
  check bool "duplicate loser closed" true duplicate_loser.closed;
  (* Stale evict_if_same cannot evict the newer replacement. *)
  Pool.evict_if_same pool ~key:!last_key ~target:alice_1 ~close:close_fake_entry;
  check bool "stale evict_if_same did not remove current entry" true
    (Option.is_some (Pool.find_opt pool !last_key));
  (* evict_keeper removes only alice, keeping bob alive. *)
  Pool.evict_keeper pool ~keeper_name:"alice" ~close:close_fake_entry;
  check bool "evict_keeper closed alice" true !prev.closed;
  check int "only bob remains" 1 (Pool.count pool);
  check bool "bob still alive" false bob_1.closed;
  (* evict_idle evicts old idle entries while preserving busy or fresh entries. *)
  let carol_key = { bob_key with keeper_name = "carol" } in
  let carol_1 = make_fake_entry 200 in
  ignore
    (Pool.install_for_keeper
       pool
       ~key:carol_key
       ~fresh:carol_1
       ~is_alive:(fun e -> e.alive)
       ~close:close_fake_entry);
  Pool.evict_idle
    pool
    ~now:5000.0
    ~idle_ttl_s:1800.0
    ~last_used_at:(fun e -> if e.id = 100 then 1000.0 else 4500.0)
    ~is_busy:(fun e -> e.id = 100)
    ~close:close_fake_entry;
  check bool "busy old entry bob is NOT evicted by evict_idle" false bob_1.closed;
  check bool "fresh idle entry carol is NOT evicted by evict_idle" false carol_1.closed;
  Pool.evict_idle
    pool
    ~now:5000.0
    ~idle_ttl_s:1800.0
    ~last_used_at:(fun e -> if e.id = 100 then 1000.0 else 4500.0)
    ~is_busy:(fun _ -> false)
    ~close:close_fake_entry;
  check bool "idle old entry bob IS evicted by evict_idle" true bob_1.closed;
  check bool "fresh idle entry carol remains pooled" false carol_1.closed;
  (* evict_all drains all remaining entries. *)
  Pool.evict_all pool ~close:close_fake_entry;
  check bool "evict_all closed carol" true carol_1.closed;
  check int "pool empty after evict_all" 0 (Pool.count pool)
;;

let test_pool_drain_finishes_after_client_close_failure () =
  let module Pool = Keeper_acp_pool in
  let drain evict =
    let pool = Pool.create () in
    let keepers = [ "alice"; "bob"; "carol" ] in
    List.iter (fun keeper_name ->
      let key : Pool.key =
        { keeper_name; runtime_id = "acp"
        ; tool_surface_sha256 = Agent_core_sha256.digest_string "tools"
        ; process_config_sha256 = Agent_core_sha256.digest_string "config"
        ; cwd = Pool.Isolated_per_spawn
        ; dangerously_skip_permissions = false }
      in
      ignore (Pool.install_for_keeper pool ~key ~fresh:keeper_name
                ~is_alive:(fun _ -> true) ~close:ignore)) keepers;
    let first_error = Failure "first ACP close" in
    let origin = Printexc.get_callstack 1 in
    let attempted = ref [] and owners_stopped = ref [] in
    let close name =
      Pool.close_owned_client
        ~close_client:(fun () ->
          let first = !attempted = [] in
          attempted := name :: !attempted;
          if first then Printexc.raise_with_backtrace first_error origin
          else failwith "later ACP close")
        ~stop_owner:(fun () ->
          owners_stopped := name :: !owners_stopped;
          failwith "owner stop")
    in
    (match evict pool ~close with
     | () -> fail "pool drain swallowed the client failure"
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       check bool "first client error reaches the caller" true (exn == first_error);
       check bool "first close retains its original stack location" true
         (Printexc.raw_backtrace_length backtrace > 0
          && Printexc.get_raw_backtrace_slot backtrace 0 = Printexc.get_raw_backtrace_slot origin 0));
    check (list string) "each detached client had one close attempt" keepers
      (List.sort String.compare !attempted);
    check (list string) "each failing client signalled its owner" !attempted !owners_stopped;
    check int "drained pool" 0 (Pool.count pool)
  in
  let was_recording = Printexc.backtrace_status () in
  Fun.protect ~finally:(fun () -> Printexc.record_backtrace was_recording) (fun () ->
    Printexc.record_backtrace true;
    drain Pool.evict_all;
    drain (fun pool ~close ->
      Pool.evict_idle pool ~now:2. ~idle_ttl_s:1. ~last_used_at:(fun _ -> 0.)
        ~is_busy:(fun _ -> false) ~close))
;;

let read_file_text path =
  In_channel.with_open_text path In_channel.input_all
;;

(* A Gate can stop a prompt either side of its last occupancy report. The next
   prompt compares counts only within the vendor session it actually resumes. *)
let test_acp_session_owns_its_context () =
  let module Session = Keeper_acp_session in
  let info session_id replayed_context_used : Runtime_acp_protocol.session_info =
    { session_id; replayed_context_used; current_mode_id = None; available_modes = []
    ; current_model_id = None; reported_model_id = None
    ; available_models = []; config_options = []
    ; antigravity_tier = None; replayed_context_size = None }
  in
  let prior session = Session.prior_context_used (Session.baseline session) in
  let clears session outcome =
    Session.settlement_clears_held ~keeper_name:"session-test"
      ~session_id:(Session.info session).session_id
      (Session.compaction_reading ~baseline_at_start:(Session.baseline session) outcome)
  in
  let open Runtime_acp_protocol in let open Runtime_acp_connection in let open Runtime_acp_client in
  let slot = Session.create () in
  let old =
    match Session.start slot ~close:(fun _ -> fail "empty slot closed a session")
            ~open_session:(fun () -> Ok (info "old" None)) with
    | Ok session -> session
    | Error () -> fail "fresh setup failed"
  in
  Session.completed old (Some 8829);
  let fell session =
    For_testing.occupancy_fell ~prior_context_used:(prior session) [8939]
  in
  check bool "count before the stop would miss the compaction" false (fell old);
  Session.stopped old (Some 70944);
  check (option int) "stopped prompt retains the reported count" (Some 70944) (prior old);
  check bool "the stopped prompt supplies the comparison count" true (fell old);
  List.iter (fun (outcome, expected) ->
    check bool "settlement clears uncertain or compacted context" expected (clears old outcome))
    [ Some No_compaction_observed, false; Some Compacted, true; None, true
    ; Some (Compaction_unknown Kimi_application_unconfirmed), true
    ; Some (Compaction_unknown (Kimi_session_record_unreadable Runtime_kimi_session_log.Home_unavailable)), true ];
  Session.stopped old None;
  Session.observe_latest old (Some {held_tokens = 70944; window_tokens = None});
  Session.completed old None;
  check (option int) "an old frame cannot restore a lost count" None (prior old);
  check bool "a kept session that lost the count clears held context" true
    (clears old (Some No_compaction_observed));
  Session.completed old (Some 8939);
  Session.completed old None;
  check (option int) "a completed prompt retains the latest known count" (Some 8939) (prior old);
  Session.observe_latest old (Some {held_tokens = 9400; window_tokens = None});
  check (option int) "late occupancy refreshes a completed prompt" (Some 9400) (prior old);
  let closed = ref [] in
  let close id =
    check bool "old session detaches before close" true (Option.is_none (Session.current slot));
    closed := id :: !closed
  in
  let reject_start () =
    let failed = Session.start slot ~close ~open_session:(fun () -> Error "refused") in
    check bool "setup refusal reaches the caller" true (failed = Error "refused");
    check bool "failed replacement leaves no open session" true (Option.is_none (Session.current slot))
  in
  let resume id replayed =
    Session.close_current slot ~close;
    Session.resume slot (info id replayed)
  in
  reject_start ();
  check (list string) "the previous vendor session closed once" ["old"] !closed;
  Session.completed old (Some 1);
  Session.observe_metadata ~driver:Antigravity old (Mode_updated "old-mode");
  let reported : Runtime_acp_protocol.config_option =
    { id = "model"; name = "Model"; category = Some "model"; current_value = "replacement";
      available_values = ["replacement"; "previous"] } in
  Session.observe_metadata ~driver:Antigravity old (Config_options_updated [reported]);
  check (option string) "the next turn sees the new active selection" (Some "replacement")
    (Session.info old).current_model_id;
  check (option string) "the report follows the same session" (Some "replacement")
    (Session.info old).reported_model_id;
  List.iter (fun replayed ->
    let restored = resume "old" replayed in
    check (option int) "same ID recovers the count at detach" (Some 9400) (prior restored);
    check bool "first prompt can still detect a fall" true (fell restored);
    check (option string) "resumed catalog comes from the vendor" None
      (Session.info restored).current_mode_id)
    [ None; Some 0; Some (-1) ];
  check (option string) "late metadata updates its original handle" (Some "old-mode")
    (Session.info old).current_mode_id;
  let replayed = resume "old" (Some 173) in
  check (option int) "positive replay supersedes the detached count" (Some 173) (prior replayed);
  Session.stopped replayed None;
  Session.observe_latest replayed (Some {held_tokens = 173; window_tokens = None});
  reject_start ();
  let lost = resume "old" None in
  check bool "same ID retains uncertainty after its Gate stop" true (clears lost (Some No_compaction_observed));
  let other = resume "replacement" None in
  check bool "another ID starts without the previous Gate uncertainty" false
    (clears other (Some No_compaction_observed));
  Session.completed other (Some 212);
  let returning = resume "old" None in
  check (option int) "another ID cannot supply the comparison count" None (prior returning);
  Session.completed returning (Some 840);
  reject_start ();
  let fresh =
    match Session.start slot ~close ~open_session:(fun () -> Ok (info "old" None)) with
    | Ok session -> session
    | Error () -> fail "fresh setup failed after a rejection"
  in
  check (option int) "a successful new session discards even a matching detached count" None
    (prior fresh);
  check (option int) "a later resume sees the new session's baseline" None
    (prior (resume "old" None))
;;

(* code-reviewer-father, 11-27: turn 3910 settled with no count, Kimi Code
   then counted 681,551 of a 1,048,576 window, and turn 3911 resumed the same
   session up to 842,748 against the lane's 400,000. *)
let test_a_late_count_rolls_the_session_over_before_it_resumes () =
  let input_limit =
    Result.get_ok
      (Llm_provider.Input_budget.of_agent_window
         ~model_id:"acp-test"
         ~max_context_tokens:400_000)
  in
  let before_resume latest =
    Keeper_acp_runtime.For_testing.rollover_before_resume
      ~threshold:None
      ~input_limit
      latest
  in
  let counted held_tokens =
    Some { Runtime_acp_connection.held_tokens; window_tokens = Some 1_048_576 }
  in
  let rollover_t = option (pair int int) in
  check rollover_t "the late count past 80% of the lane's limit ends the session"
    (Some (681_551, 400_000))
    (before_resume (counted 681_551));
  check rollover_t "a late count below it resumes the session" None
    (before_resume (counted 319_999));
  check rollover_t "no count resumes the session" None (before_resume None)
;;

let test_acp_80_pct_rollover_marker_and_overflow_classification () =
  let limit tokens =
    Result.get_ok
      (Llm_provider.Input_budget.of_agent_window
         ~model_id:"acp-test"
         ~max_context_tokens:tokens)
  in
  let rollover ~context_used ~context_size tokens =
    Keeper_acp_runtime.For_testing.rollover_of_usage
      ~context_used
      ~context_size
      ~input_limit:(limit tokens)
      ~threshold:None
  in
  let rollover_t = option (pair int int) in
  check rollover_t "below 80% of the declared limit keeps the session" None
    (rollover ~context_used:(Some 200_000) ~context_size:None 262_144);
  check rollover_t "80% of the declared limit by the agent's count ends the session"
    (Some (210_000, 262_144))
    (rollover ~context_used:(Some 210_000) ~context_size:None 262_144);
  check rollover_t "a smaller reported window governs" (Some (80_000, 100_000))
    (rollover ~context_used:(Some 80_000) ~context_size:(Some 100_000) 262_144);
  check rollover_t "a smaller declared limit caps a larger agent window"
    (Some (320_000, 400_000))
    (rollover ~context_used:(Some 320_000) ~context_size:(Some 1_048_576) 400_000);
  check rollover_t "below 80% of the declared cap keeps the session" None
    (rollover ~context_used:(Some 319_999) ~context_size:(Some 1_048_576) 400_000);
  check rollover_t "an unreported count never ends the session" None
    (rollover ~context_used:None ~context_size:(Some 100_000) 262_144);
  check int "a non-positive reported window leaves the declared limit"
    400_000
    (Keeper_acp_runtime.For_testing.effective_context_limit_tokens
       ~context_size:(Some 0) ~input_limit:(limit 400_000));
  check bool "an undeclared limit does not resolve" true
    (Result.is_error
       (Llm_provider.Input_budget.of_agent_window ~model_id:"acp-test" ~max_context_tokens:0));
  let counted =
    Masc.Keeper_compaction.Provider_counted_window
      { used_tokens = 320_000; limit_tokens = 400_000 }
  in
  check string "a counted-window trigger keeps both counts"
    {|{"kind":"provider_counted_window","limit_tokens":400000,"used_tokens":320000}|}
    (Yojson.Safe.to_string (Masc.Keeper_compaction.trigger_to_json counted));
  (* A resumed session is refused (nothing sent), the fresh retry under the
     placeholder cap [max_int / 2] is refused too: the durable trigger must
     carry the bytes that fresh start sent, never the placeholder cap. *)
  let trigger =
    Keeper_acp_runtime.For_testing.overflow_trigger ~input_limit:(limit 400_000)
  in
  let trigger_t =
    testable
      (fun ppf t -> Format.pp_print_string ppf (Yojson.Safe.to_string (Masc.Keeper_compaction.trigger_to_json t)))
      ( = )
  in
  check trigger_t "a refused resume is the provider's overflow at the declared limit"
    (Masc.Keeper_compaction.Provider_context_overflow { provider_limit_tokens = Some 400_000 })
    (trigger ~previous_capacity:max_int ~refused_sent_bytes:None ~capacity:(max_int / 2));
  check trigger_t "an uncapped start refused by the agent is the provider's overflow"
    (Masc.Keeper_compaction.Provider_context_overflow { provider_limit_tokens = Some 400_000 })
    (trigger ~previous_capacity:max_int ~refused_sent_bytes:(Some 1_800_000) ~capacity:900_000);
  check trigger_t "after a refused resume, the fresh start records the bytes it sent"
    (Masc.Keeper_compaction.Explicit_hard_limit
       { capacity_bytes = 900_000; observed_bytes = 1_800_000 })
    (trigger ~previous_capacity:(max_int / 2) ~refused_sent_bytes:(Some 1_800_000)
       ~capacity:900_000);
  (* Durable rollover marker roundtrip under <masc_root>/runtime/acp-rollover/
     (classified by Server_tool_blob_scope so the sweep of tool results is never blocked). *)
  let base_path = Filename.temp_dir "acp-rollover-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Keeper_acp_runtime.For_testing.record_rollover_marker
      ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1";
    check bool "exact rollover marker matches" true
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1");
    check bool "different session_id does not match" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-2");
    check bool "different runtime_id does not match" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"agy.m1" ~session_id:"sess-1");
    (match
       Tool_blob_maintenance.unclassified_entries
         ~base_path
         Server_tool_blob_scope.scope
     with
     | Ok entries ->
       check (list string) "armed rollover marker leaves zero unclassified entries in blob scope"
         []
         (List.map Tool_blob_maintenance.unclassified_entry_to_string entries)
     | Error err ->
       failf "unclassified_entries failed: %s"
         (Tool_blob_maintenance.error_to_string err));
    Keeper_acp_runtime.For_testing.clear_rollover_marker ~base_path ~keeper_id:"k1";
    check bool "cleared marker no longer matches" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1");
    (* evict_keeper_for_workspace also clears armed rollover marker on teardown *)
    Keeper_acp_runtime.For_testing.record_rollover_marker
      ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1";
    Keeper_acp_host.evict_keeper_for_workspace ~base_path ~keeper_name:"k1";
    check bool "evict_keeper_for_workspace clears armed rollover marker" false
      (Keeper_acp_runtime.For_testing.rollover_marker_matches
         ~base_path ~keeper_id:"k1" ~runtime_id:"vibe_acp.m1" ~session_id:"sess-1"));
  (* Atom-boundary-safe split_older_for_rollover: never splits Assistant(tool_use)+Tool(tool_result)
     and never counts/evicts existing compaction anchors or System/Pinned messages. *)
  let open Agent_core.Types in
  let conv_msg role content : message =
    { origin = Agent_core.Llm_provider.Types.Conversation
    ; role; content; name = None; tool_call_id = None; metadata = []
    }
  in
  let existing_anchor_msg =
    { (conv_msg User [ Text "preserve existing anchor" ]) with
      origin = Agent_core.Llm_provider.Types.Outside_context
    ; metadata = Runtime_model_input_tail_window.compaction_anchor_metadata
    }
  in
  check bool "fixture message is recognized as compaction anchor" true
    (Runtime_model_input_tail_window.is_compaction_anchor existing_anchor_msg);
  (* 4 conversation atoms total:
     atom 0: User "u0"
     atom 1: Assistant(tool_use "call-1") + Tool(tool_result "call-1")
     atom 2: User "u2"
     atom 3: Assistant "a3"
     With 4 atoms, keep_recent = max 2 (4/4) = 2, evict_atoms = 2 -> atoms 0 and 1.
     Crucially atom 1's Assistant(tool_use) AND Tool(tool_result) must BOTH be evicted
     together (never split!), and existing_anchor_msg must NOT be evicted or counted. *)
  let tool_use_msg =
    conv_msg Assistant
      [ ToolUse { id = "call-1"; name = "masc_probe_ping"; input = `Assoc [] } ]
  in
  let tool_result_msg =
    { (conv_msg Tool
         [ ToolResult
             { tool_use_id = "call-1"
             ; content = "pong"
             ; outcome = Tool_succeeded
             ; json = None
             ; content_blocks = None
             }
         ])
      with
      tool_call_id = Some "call-1"
    }
  in
  let rollover_input =
    [ existing_anchor_msg
    ; conv_msg User [ Text "u0" ]
    ; tool_use_msg
    ; tool_result_msg
    ; conv_msg User [ Text "u2" ]
    ; conv_msg Assistant [ Text "a3" ]
    ]
  in
  let rollover_messages, evicted_atoms =
    Keeper_acp_runtime.For_testing.split_older_for_rollover rollover_input
  in
  check int "the rollover evicts atoms 0 and 1" 2 evicted_atoms;
  let rollover_atoms = Keeper_compaction_atom.atoms_of_messages rollover_messages in
  (* Compaction archives atoms only, so the anchor stays out of every
     eviction when the split keeps it in the list and it counts as no atom. *)
  check bool "the existing compaction anchor stays in the rollover list" true
    (List.exists Runtime_model_input_tail_window.is_compaction_anchor rollover_messages);
  check int "the existing compaction anchor counts as no atom" 4 (Array.length rollover_atoms);
  let evicted =
    rollover_atoms
    |> Array.to_list
    |> List.filteri (fun index _ -> index < evicted_atoms)
    |> List.concat_map (fun (atom : Keeper_compaction_atom.atom) -> atom.messages)
  in
  let has_tool_use =
    List.exists
      (fun (m : message) ->
         List.exists (function ToolUse { id = "call-1"; _ } -> true | _ -> false) m.content)
      evicted
  in
  let has_tool_result =
    List.exists
      (fun (m : message) ->
         List.exists (function ToolResult { tool_use_id = "call-1"; _ } -> true | _ -> false) m.content)
      evicted
  in
  check bool "Assistant(tool_use) and Tool(tool_result) are never split across rollover boundary"
    true (has_tool_use = has_tool_result && has_tool_use);
  check int "evicted prefix contains exactly atom 0 (User) + atom 1 (Assistant+Tool) = 3 messages"
    3 (List.length evicted);
  let overflow_err =
    Runtime_acp_error.rpc_error
      ~method_name:"session/prompt"
      ~code:(-32000)
      ~message:"maximum context window reached"
      ~data:(Some (Yojson.Safe.from_string {|{"error":{"code":"context_length_exceeded","n_ctx":128000}}|}))
  in
  (match Keeper_acp_runtime.For_testing.acp_error_to_core_error overflow_err with
   | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { limit = Some 128000; _ }) -> ()
   | other ->
     failf "expected Api ContextOverflow with limit=128000, got %s"
       (Agent_core.Error.to_string other));
  (match Keeper_acp_runtime.For_testing.session_failure_of_acp_error overflow_err with
   | Recovery (Input_rejected Bootstrap_floor_exceeded) -> ()
   | other ->
     failf "expected Input_rejected Bootstrap_floor_exceeded, got %s"
       (session_failure_name other));
  let plain_err =
    Runtime_acp_error.rpc_error
      ~method_name:"session/prompt" ~code:(-32602) ~message:"invalid params" ~data:None
  in
  (match Keeper_acp_runtime.For_testing.session_failure_of_acp_error plain_err with
   | Recovery Provider_rejected -> ()
   | other ->
     failf "expected Provider_rejected for ordinary RPC error, got %s"
       (session_failure_name other))
;;

let test_vibe_310_config_options_and_permission_hardening () =
  let cfg_json =
    `Assoc
      [ ( "configOptions"
        , `List
            [ `Assoc
                [ "id", `String "model"
                ; "category", `String "model"
                ; "currentValue", `String "mistral-medium-3.5"
                ; ( "options"
                  , `List
                      [ `Assoc
                          [ "group", `String "Mistral"
                          ; ( "options"
                            , `List
                                [ `Assoc [ "value", `String "mistral-medium-3.5"; "name", `String "Mistral Medium 3.5" ]
                                ; `Assoc [ "value", `String "mistral-large-latest"; "name", `String "Mistral Large" ]
                                ] )
                          ]
                      ] )
                ]
            ; `Assoc
                [ "id", `String "thinking"
                ; "category", `String "thought_level"
                ; "currentValue", `String "off"
                ; ( "options"
                  , `List
                      [ `Assoc [ "value", `String "off"; "name", `String "Off" ]
                      ; `Assoc [ "value", `String "high"; "name", `String "High" ]
                      ] )
                ]
            ] )
      ]
  in
  let opts = Runtime_acp_protocol.parse_config_options cfg_json in
  check int "parsed two configOptions" 2 (List.length opts);
  let model_opt = List.nth opts 0 in
  let effort_opt = List.nth opts 1 in
  check (list string) "grouped model available_values parsed"
    [ "mistral-medium-3.5"; "mistral-large-latest" ]
    model_opt.available_values;
  check (list string) "flat effort available_values parsed"
    [ "off"; "high" ]
    effort_opt.available_values;
  let resolve_model = Runtime_acp_session.resolve_model_option_value in
  let resolve_effort = Runtime_acp_session.resolve_effort_option_value in
  check (option string) "Keep_cli_default model selection is skipped" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:Runtime_acp_driver.keep_cli_default
       ~option:model_opt);
  check (option string) "retired devstral-2 is skipped when unsupported" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_driver.model_selection_of_string "devstral-2")
       ~option:model_opt);
  check (option string) "already-current Vibe 3.1.0 model skips redundant RPC" None
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_driver.model_selection_of_string "mistral-medium-3.5")
       ~option:model_opt);
  check (option string) "supported Vibe 3.1.0 model switch resolves" (Some "mistral-large-latest")
    (resolve_model
       ~driver:Mistral_vibe
       ~requested:(Runtime_acp_driver.model_selection_of_string "mistral-large-latest")
       ~option:model_opt);
  let dup_none_opt = { effort_opt with available_values = [ "none"; "off" ]; current_value = "off" } in
  check (option string) "duplicate None_ spellings preserve current_value without redundant RPC" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:dup_none_opt);
  check (option string) "None_ effort skips redundant RPC when currentValue is already off" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:effort_opt);
  let effort_opt_high = { effort_opt with current_value = "high" } in
  check (option string) "None_ effort maps to off when switching from high" (Some "off")
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:effort_opt_high);
  check (option string) "Ultra effort clamps downward to high on Vibe [off; high]" (Some "high")
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.Ultra
       ~option:effort_opt);
  check (option string) "Medium effort does NOT silently upgrade to high or turn off on Vibe [off; high]" None
    (resolve_effort
       ~driver:Mistral_vibe
       ~requested:Llm_provider.Reasoning_effort.Medium
       ~option:effort_opt);
  let low_high_opt : Runtime_acp_protocol.config_option =
    { id = "thought_level"
    ; name = "Thought"
    ; category = Some "thought_level"
    ; current_value = "high"
    ; available_values = [ "low"; "high" ]
    }
  in
  check (option string) "Medium clamps downward to nearest positive <= requested (low)" (Some "low")
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.Medium
       ~option:low_high_opt);
  check (option string) "None_ does NOT upgrade to low when off/none is absent" None
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.None_
       ~option:low_high_opt);
  let med_high_opt = { low_high_opt with available_values = [ "medium"; "high" ] } in
  check (option string) "Low does NOT silently upgrade to medium" None
    (resolve_effort
       ~driver:Antigravity
       ~requested:Llm_provider.Reasoning_effort.Low
       ~option:med_high_opt);
  (* Permission hardening: no Allow_always fallback, no fetch under Native_read, positive kind allowlist *)
  let only_always_and_reject =
    [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
    ; `Assoc [ "optionId", `String "opt_reject"; "kind", `String "reject_once" ]
    ]
  in
  check (option string) "allow:true NEVER falls back to allow_always" None
    (Runtime_acp_permission.choose_permission_option ~allow:true only_always_and_reject);
  check (option string) "allow:false chooses reject_once" (Some "opt_reject")
    (Runtime_acp_permission.choose_permission_option ~allow:false only_always_and_reject);
  let read_and_mcp =
    Runtime_acp_permission.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ]; read_roots = [] }
  in
  let allow = allows_titled_call in
  check bool "fetch is DENIED under Allow_read_and_masc_mcp (egress/SSRF boundary)" false
    (allow ~driver:Mistral_vibe ~policy:read_and_mcp ~title:"fetch_url" ~kind:(Some Tool_fetch));
  check bool "unknown native tool kind is DENIED even with masc prefix" false
    (allow ~driver:Kimi_code ~policy:read_and_mcp ~title:"mcp__masc__masc_probe_ping"
       ~kind:(Some (Tool_unknown "browser_eval")));
  (* A negative counter cannot serve as a zero measurement *)
  let neg_usage =
    `Assoc
      [ "usage", `Assoc [ "inputTokens", `Int (-50); "outputTokens", `Int (-10); "totalTokens", `Int (-60) ] ]
    |> parse_prompt_usage
  in
  check (option int) "negative input omitted" None neg_usage.input_tokens;
  check (option int) "negative output omitted" None neg_usage.output_tokens;
  (* #47538: a cache count the result leaves out stays unreported. *)
  check (option int) "absent cachedReadTokens stays unreported" None
    neg_usage.cached_read_tokens;
  check (option int) "absent cachedWriteTokens stays unreported" None
    neg_usage.cached_write_tokens
;;

let pid_alive pid = Sys.command (Printf.sprintf "kill -0 %d 2>/dev/null" pid) = 0

let test_initialize_refusal_precedes_close () =
  let tmp = Filename.temp_dir "acp-refusal-" "" in
  let pid_file = Filename.concat tmp "peer.pid" in
  let peer = {|
import json, os, sys
request = json.loads(sys.stdin.readline())
assert request["method"] == "initialize"
with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))
error = {"code": 429, "message": "busy", "data": {"retryAfter": 10}}
print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
sys.stdin.read()
|} in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
      let config =
        { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"; args = [ "-c"; peer; pid_file ] }
      in
      Eio.Switch.run (fun sw ->
        let count = ref 0 in
        let on_initialize_error = function
          | Runtime_acp_error.Rpc_error { method_name = "initialize"; code = 429; _ } ->
            incr count;
            check bool "initialize peer still alive" true
              (pid_alive (int_of_string (read_file_text pid_file)))
          | error -> fail (Runtime_acp_error.error_to_string error)
        in
        let start = Runtime_acp_client.start ~on_initialize_error ~sw ~proc_mgr ~clock in
        (match start ~config:{ config with cli_path = "" } () with
         | Error (Runtime_acp_error.Invalid_config _) -> ()
         | _ -> fail "empty path passed preparation");
        check int "local refusal reports no answer" 0 !count;
        (match start ~config () with
         | Error (Runtime_acp_error.Rpc_error { code = 429; _ }) -> ()
         | Error error -> fail (Runtime_acp_error.error_to_string error)
         | Ok _ -> fail "accepted a refused handshake");
        check int "one report per refusal" 1 !count;
        check bool "returned after reaping" false
          (pid_alive (int_of_string (read_file_text pid_file)));
        let exception Observer_failed in
        (match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config
                 ~on_initialize_error:(fun _ -> raise Observer_failed) () with
         | exception Observer_failed -> ()
         | _ -> fail "lost the observer exception");
        check bool "reaped despite observer failure" false
          (pid_alive (int_of_string (read_file_text pid_file))))))
;;

let test_initialize_requires_a_supported_version () =
  let tmp = Filename.temp_dir "acp-version-" "" in
  let pid_file = Filename.concat tmp "peer.pid" in
  let peer = {|
import json, os, sys
request = json.loads(sys.stdin.readline())
assert request["method"] == "initialize" and request["params"]["protocolVersion"] == 1
with open(sys.argv[2], "w") as pid_file:
    pid_file.write(str(os.getpid()))
print('{"jsonrpc":"2.0","id":' + json.dumps(request["id"]) + ',"result":' + sys.argv[1] + '}', flush=True)
sys.stdin.read()
|} in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
      List.iter (fun response ->
        Eio.Switch.run (fun sw ->
          let config =
            { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
              cli_path = "python3"; args = [ "-c"; peer; response; pid_file ] }
          in
          (match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config () with
           | Error (Runtime_acp_error.Protocol_error { stage = "initialize"; _ }) -> ()
           | Error err -> failf "unexpected start error: %s" (Runtime_acp_error.error_to_string err)
           | Ok client ->
             Runtime_acp_connection.close client;
             failf "accepted incompatible initialize result %s" response);
          let pid = int_of_string (read_file_text pid_file) in
          check bool "start reaped the incompatible peer" false (pid_alive pid)))
        [ {|{"protocolVersion":2,"agentCapabilities":{"loadSession":true}}|}
        ; {|{"agentCapabilities":{}}|}
        ; {|{"protocolVersion":"1"}|}
        ; {|{"protocolVersion":null}|}
        ; {|{"protocolVersion":1,"protocolVersion":2}|}
        ; {|null|}
        ]))
;;

let closed = function
  | Runtime_acp_host_folders.Closed -> true
  | Runtime_acp_host_folders.Child_not_reaped | Runtime_acp_host_folders.Host_folders_left _ -> false
;;

let test_mock_acp_child_pgid_reap_session_perm_and_pid_tagged_dir () =
  let tmp = Filename.temp_dir "acp-e2e-" "" in
  let grandchild_pid_file = Filename.concat tmp "grandchild.pid" in
  let parent_pid_file = Filename.concat tmp "parent.pid" in
  let gemini_dir_file = Filename.concat tmp "gemini_dir.txt" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.txt" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, subprocess, sys

gdir = ""
for i, a in enumerate(sys.argv):
    if a == "--gemini-dir" and i + 1 < len(sys.argv):
        gdir = sys.argv[i + 1]
with open(%S, "w") as f:
    f.write(gdir)
with open(%S, "w") as f:
    f.write(str(os.getppid()))

grandchild = subprocess.Popen(["sleep", "60"])
with open(%S, "w") as f:
    f.write(str(grandchild.pid))

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

perm_outcomes = {}
pending_prompt_id = None

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": "sess-1",
                "configOptions": []
            }})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # Send valid permission request AND spoofed wrong-sessionId permission request
            send({"jsonrpc": "2.0", "id": 9001, "method": "session/request_permission", "params": {
                "sessionId": "sess-1",
                "toolCall": {"title": "mcp(masc/masc_probe_ping)", "kind": "mcp"},
                "options": [
                    {"optionId": "allow_once_id", "kind": "allow_once"},
                    {"optionId": "reject_once_id", "kind": "reject_once"}
                ]
            }})
            send({"jsonrpc": "2.0", "id": 9002, "method": "session/request_permission", "params": {
                "sessionId": "sess-spoofed",
                "toolCall": {"title": "mcp(masc/masc_probe_ping)", "kind": "mcp"},
                "options": [
                    {"optionId": "allow_once_id", "kind": "allow_once"},
                    {"optionId": "reject_once_id", "kind": "reject_once"}
                ]
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-1",
                "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ok-from-mock"}}
            }})
    else:
        rid = msg.get("id")
        if rid in (9001, 9002):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 2 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "usage": {"inputTokens": 100, "outputTokens": 20, "totalTokens": 120}
                }})
                pending_prompt_id = None
|}
      gemini_dir_file
      parent_pid_file
      grandchild_pid_file
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        let gdir = String.trim (read_file_text gemini_dir_file) in
        let parent_pid = String.trim (read_file_text parent_pid_file) in
        check (option int) "the startup sweep reads whose --gemini-dir it is (#239 interlock)"
          (int_of_string_opt parent_pid)
          (Runtime_process_folder.owner (Filename.basename (Filename.dirname gdir)));
        check bool "--gemini-dir exists while client is alive" true (Sys.file_exists gdir);
        let session =
          match Runtime_acp_session.new_session client ~cwd:tmp () with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
        in
        let policy =
          Runtime_acp_permission.Allow_masc_mcp_only
            { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ] }
        in
        let prompt_res =
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "hello" ]
              ~permission_policy:policy
              ()
          with
          | Ok r -> r
          | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
        in
        check string "prompt text received" "ok-from-mock" prompt_res.text;
        let open Yojson.Safe.Util in
        let perms = Yojson.Safe.from_file perm_log_file in
        check (option string) "matching sessionId permission allowed with allow_once"
          (Some "allow_once_id")
          (perms |> member "9001" |> member "optionId" |> to_string_option);
        check (option string) "mismatched sessionId permission denied with reject_once"
          (Some "reject_once_id")
          (perms |> member "9002" |> member "optionId" |> to_string_option);
        let gpid = int_of_string (String.trim (read_file_text grandchild_pid_file)) in
        check bool "grandchild alive before close" true (pid_alive gpid);
        check bool "the close reaps the child and removes its --gemini-dir" true
          (closed (Runtime_acp_connection.close_awaiting_reap client));
        check bool "a second close finds the child reaped" true
          (closed (Runtime_acp_connection.close_awaiting_reap client));
        (* Wait briefly for OS reaping of grandchild process group *)
        let rec wait_dead attempts =
          if not (pid_alive gpid) || attempts <= 0
          then ()
          else (
            Eio.Time.sleep clock 0.05;
            wait_dead (attempts - 1))
        in
        wait_dead 40;
        check bool "PGID reaping killed grandchild on close" false (pid_alive gpid);
        check bool "PID-tagged --gemini-dir cleaned up on close" false (Sys.file_exists gdir))))
;;

(* An ACP agent that answers [initialize] and nothing else. With
   [ignore_term] it outlives SIGTERM and the end of its stdin, so only the
   process manager's SIGKILL ends it. *)
let write_initialize_only_agent ~ignore_term path =
  let body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, signal, sys, time

if %s:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if msg.get("method") == "initialize":
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg.get("id"), "result": {
            "protocolVersion": 1, "agentCapabilities": {}}}) + "\n")
        sys.stdout.flush()

if %s:
    time.sleep(60)
|}
      (if ignore_term then "True" else "False")
      (if ignore_term then "True" else "False")
  in
  Out_channel.with_open_text path (fun oc -> output_string oc body)
;;

let start_mock_host ~sw ~proc_mgr ~clock ~tmp ~script ?remove_with_host ~keeper_name () =
  let cfg =
    { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
      cli_path = "python3"
    ; args = [ script ]
    }
  in
  match
    Runtime_acp_client.start
      ~sw
      ~proc_mgr
      ~clock
      ~config:cfg
      ?remove_with_host
      ~on_host_event:(Keeper_acp_runtime.For_testing.observe_host ~keeper_name)
      ()
  with
  | Ok client -> client
  | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_error.error_to_string err)
;;

(* Longer than the client's reap wait (its 5s reap grace plus one second),
   so the process manager's SIGKILL comes after the wait gives up. *)
let grace_past_the_reap_wait = 8.0

(* A host closed by anyone but the Keeper's eviction, as a turn error or a
   rollover closes it, still reaches the Keeper's eviction: a child that
   outlived the close's wait is reported under the Keeper's name until it
   is reaped. *)
let test_an_unreaped_host_is_reported_under_its_keeper_name () =
  let tmp = Filename.temp_dir "acp-unreaped-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:true script;
  let keeper_name = "acp-unreaped-host" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr
          ~clock
          ~grace_seconds:grace_past_the_reap_wait
          ()
      in
      Eio.Switch.run (fun sw ->
        let client = start_mock_host ~sw ~proc_mgr ~clock ~tmp ~script ~keeper_name () in
        Keeper_acp_host.kill_abandoned_client Exit client;
        check bool "the close gives up on a child that ignores SIGTERM" true
          (match Runtime_acp_connection.close_awaiting_reap client with
           | Runtime_acp_host_folders.Child_not_reaped -> true
           | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> false);
        check bool "the Keeper's eviction finds a host that has not ended" true
          (match Keeper_acp_host.evict_keeper ~keeper_name with
           | Runtime_acp_host_folders.Child_not_reaped -> true
           | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> false);
        check bool "the SIGKILL after the grace lets a later close see it reaped" true
          (closed (Runtime_acp_connection.close_awaiting_reap client));
        check bool "the Keeper's eviction then finds every host ended" true
          (closed (Keeper_acp_host.evict_keeper ~keeper_name)))))
;;

(* Server shutdown abandons a turn. A pooled host lives in the server's
   switch, so only the turn's holder can tell it why the turn ended: the host
   is killed, and its close reaps it instead of waiting out the TERM grace. *)
let test_a_host_of_an_abandoned_turn_ends_without_the_grace () =
  let tmp = Filename.temp_dir "acp-abandoned-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:true script;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr
          ~clock
          ~grace_seconds:grace_past_the_reap_wait
          ()
      in
      Eio.Switch.run (fun sw ->
        let client =
          start_mock_host ~sw ~proc_mgr ~clock ~tmp ~script ~keeper_name:"acp-abandoned-host" ()
        in
        let entered, resolve_entered = Eio.Promise.create () in
        let never, _ = Eio.Promise.create () in
        let ended = ref None in
        (match
           Eio.Switch.run (fun turn_sw ->
             Eio.Fiber.fork ~sw:turn_sw (fun () ->
               Eio.Promise.await entered;
               Eio.Switch.fail turn_sw Keeper_owner_signals.Stop_active_child);
             Keeper_acp_runtime.For_testing.run_serialized_turn
               ~mutex:(Eio.Mutex.create ())
               ~on_holder_exception:(fun exn ->
                 Keeper_acp_host.kill_abandoned_client exn client;
                 ended := Some (Runtime_acp_connection.close_awaiting_reap client))
               (fun () ->
                 Eio.Promise.resolve resolve_entered ();
                 Eio.Promise.await never))
         with
         | exception Keeper_owner_signals.Stop_active_child -> ()
         | Ok () | Error _ -> fail "the abandoned turn returned");
        check bool "the close reaps a child that ignores SIGTERM" true
          (Option.fold ~none:false ~some:closed !ended))))
;;

(* A folder made for a host that its removal leaves is part of how the host
   ended, for its close and for the Keeper's eviction, once. *)
let test_a_host_folder_left_is_reported_under_its_keeper_name () =
  if Unix.geteuid () = 0
  then (
    prerr_endline
      "skipped: root removes a folder whose mode is 0o500, so no removal is left";
    skip ());
  let tmp = Filename.temp_dir "acp-folder-left-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:false script;
  let host_folder = Filename.concat tmp "host-folder" in
  let locked = Filename.concat host_folder "locked" in
  Unix.mkdir host_folder 0o700;
  Unix.mkdir locked 0o700;
  Out_channel.with_open_bin (Filename.concat locked "kept") (fun oc -> output_string oc "kept");
  Unix.chmod locked 0o500;
  let keeper_name = "acp-host-folder-left" in
  let left_host_folder = function
    | Runtime_acp_host_folders.Host_folders_left ({ path; detail = _ }, []) -> String.equal path host_folder
    | Runtime_acp_host_folders.Host_folders_left (_, _ :: _)
    | Runtime_acp_host_folders.Closed
    | Runtime_acp_host_folders.Child_not_reaped -> false
  in
  Fun.protect
    ~finally:(fun () ->
      Unix.chmod locked 0o700;
      Fs_compat.remove_tree tmp)
    (fun () ->
       Eio_main.run (fun env ->
         let clock = Eio.Stdenv.clock env in
         let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
         Eio.Switch.run (fun sw ->
           let client =
             start_mock_host
               ~sw
               ~proc_mgr
               ~clock
               ~tmp
               ~script
               ~remove_with_host:[ host_folder ]
               ~keeper_name
               ()
           in
           check bool "the close names the folder that stayed" true
             (left_host_folder (Runtime_acp_connection.close_awaiting_reap client));
           check bool "the Keeper's eviction names it too" true
             (left_host_folder (Keeper_acp_host.evict_keeper ~keeper_name));
           check bool "a second eviction has nothing more to report" true
             (closed (Keeper_acp_host.evict_keeper ~keeper_name));
           check bool "the folder is where its removal left it" true
             (Sys.file_exists (Filename.concat locked "kept")))))
;;

(* A folder one host of a name left is kept while another host of that
   name still runs, and the eviction after that host ends names it. *)
let test_a_folder_left_waits_for_the_running_host () =
  let keeper_name = "acp-folder-left-while-running" in
  let observe = Keeper_acp_runtime.For_testing.observe_host ~keeper_name in
  let left = { Runtime_acp_host_folders.path = "/host-folder"; detail = "kept" } in
  Eio_main.run (fun _env ->
    observe Runtime_acp_host_folders.Host_began;
    observe Runtime_acp_host_folders.Host_began;
    observe (Runtime_acp_host_folders.Host_ended (Error (left, [])));
    check bool "the eviction finds a host still running" true
      (match Keeper_acp_host.evict_keeper ~keeper_name with
       | Runtime_acp_host_folders.Child_not_reaped -> true
       | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> false);
    observe (Runtime_acp_host_folders.Host_ended (Ok ()));
    check bool "once it ends, the eviction names the folder the other left" true
      (match Keeper_acp_host.evict_keeper ~keeper_name with
       | Runtime_acp_host_folders.Host_folders_left ({ path; detail = _ }, []) ->
         String.equal path left.path
       | Runtime_acp_host_folders.Host_folders_left (_, _ :: _)
       | Runtime_acp_host_folders.Closed
       | Runtime_acp_host_folders.Child_not_reaped -> false);
    check bool "a later eviction has nothing to report" true
      (closed (Keeper_acp_host.evict_keeper ~keeper_name)))
;;

let with_environment bindings f =
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (name, value) ->
           match value with
           | Some value -> Unix.putenv name value
           | None -> Unix.unsetenv name)
        previous)
    f
;;

(* A removal that raises an exception that is not a file system error still
   ends the host: the close and the Keeper's eviction name the folder with
   the exception as its detail, and the exception fails the host's switch
   after the reap is resolved. A test executable's [Fs_compat] refuses to
   remove a path under [HOME] with [Test_isolation_breach], which is such
   an exception. *)
let test_a_removal_that_raises_still_ends_the_host () =
  let tmp = Filename.temp_dir "acp-removal-raises-" "" in
  let script = Filename.concat tmp "mock_acp.py" in
  write_initialize_only_agent ~ignore_term:false script;
  let home = Filename.concat tmp "home" in
  let host_folder = Filename.concat home "host-folder" in
  Unix.mkdir home 0o700;
  Unix.mkdir host_folder 0o700;
  let keeper_name = "acp-removal-raises" in
  let breach_left = function
    | Runtime_acp_host_folders.Host_folders_left ({ path; detail }, []) ->
      String.equal path host_folder
      && String_util.contains_substring detail "remove_tree blocked under HOME"
    | Runtime_acp_host_folders.Host_folders_left (_, _ :: _)
    | Runtime_acp_host_folders.Closed
    | Runtime_acp_host_folders.Child_not_reaped -> false
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let outcome = ref None in
      (match
         Eio.Switch.run (fun sw ->
           let client =
             start_mock_host
               ~sw
               ~proc_mgr
               ~clock
               ~tmp
               ~script
               ~remove_with_host:[ host_folder ]
               ~keeper_name
               ()
           in
           outcome
           := Some
                (with_environment
                   [ "HOME", home; "MASC_TEST_ALLOW_HOME_BASE_PATH", "" ]
                   (fun () -> Runtime_acp_connection.close_awaiting_reap client)))
       with
       | () -> fail "the removal's exception did not fail the host's switch"
       | exception Fs_compat.Test_isolation_breach _ -> ());
      check bool "the close names the folder, with the exception as its detail" true
        (Option.fold ~none:false ~some:breach_left !outcome);
      check bool "the Keeper's eviction names it too" true
        (breach_left (Keeper_acp_host.evict_keeper ~keeper_name));
      check bool "the folder stays" true (Sys.file_exists host_folder)))
;;

(* An agent that restores a long session sends nothing until it answers
   [session/new]. The mock answers [initialize] at once and [session/new]
   after a silence; the client waits for the answer instead of failing on the
   quiet. *)
let test_slow_session_new_is_not_failed () =
  let tmp = Filename.temp_dir "acp-admission-" "" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let script_body =
    {|#!/usr/bin/env python3
import json, sys, time

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            time.sleep(1)
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": "sess-1",
                "configOptions": []
            }})
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        (match Runtime_acp_session.new_session client ~cwd:tmp () with
         | Ok session -> check string "the late answer is the session" "sess-1" session.session_id
         | Error err ->
           failf "a slow session/new must not fail: %s" (Runtime_acp_error.error_to_string err));
        Runtime_acp_connection.close client)))
;;

(* A Keeper stop must end a start whose agent never answers [initialize]:
   with no admission deadline, nothing else ends that wait. The mock writes its
   pid and then reads stdin without answering. Once it is up, the stop is
   resolved; the start returns [Client_closed] and the agent process is gone. *)
let test_stop_ends_a_silent_initialize () =
  let tmp = Filename.temp_dir "acp-silent-init-" "" in
  let mock_script = Filename.concat tmp "mock_acp.py" in
  let pid_file = Filename.concat tmp "agent.pid" in
  let script_body =
    {|#!/usr/bin/env python3
import os, sys

with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))

for line in sys.stdin:
    pass
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script; pid_file ]
        }
      in
      Eio.Switch.run (fun sw ->
        let stop, resolve_stop = Eio.Promise.create () in
        let rec await_pid_file tries =
          if Sys.file_exists pid_file && In_channel.with_open_text pid_file In_channel.input_all <> ""
          then ()
          else if tries = 0
          then failf "the mock agent never wrote %s" pid_file
          else (
            Eio.Time.sleep clock 0.05;
            await_pid_file (tries - 1))
        in
        let result =
          Eio.Fiber.pair
            (fun () ->
              Keeper_acp_runtime.For_testing.start_unless_stopped ~stop (fun () ->
                Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ()))
            (fun () ->
              await_pid_file 200;
              Eio.Promise.resolve resolve_stop ())
          |> fst
        in
        (match result with
         | Error Runtime_acp_error.Client_closed -> ()
         | Error err ->
           failf "a stopped start must end as Client_closed, got %s"
             (Runtime_acp_error.error_to_string err)
         | Ok _ -> fail "a start whose agent never answered initialize returned a client");
        let pid =
          int_of_string (String.trim (In_channel.with_open_text pid_file In_channel.input_all))
        in
        match Unix.kill pid 0 with
        | () -> failf "the silent agent (pid %d) is still running after the stop" pid
        | exception Unix.Unix_error (Unix.ESRCH, _, _) -> ())))
;;

let test_acp_overflow_shrink_handoff_and_vibe_operator_login () =
  (* 1. Shrink retry with force_fresh_retry=true (previous_settlement=None) loads
        compacted handoff anchor and compacts at most ONCE across shrink retries. *)
  check bool "force_fresh_retry alone enables prefer_handoff" true
    (Keeper_acp_runtime.For_testing.prefer_handoff_for_start
       ~planned_fresh_rollover:false ~force_fresh_retry:true);
  check bool "normal cold start does not prefer_handoff" false
    (Keeper_acp_runtime.For_testing.prefer_handoff_for_start
       ~planned_fresh_rollover:false ~force_fresh_retry:false);
  let base_path = Filename.temp_dir "acp-shrink-handoff-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let mk_msg role text : Agent_core.Types.message =
      { origin = Agent_core.Llm_provider.Types.Conversation
      ; role
      ; content = [ Agent_core.Types.Text text ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    in
    let initial_messages =
      [ mk_msg Agent_core.Types.User "turn-1 build auth middleware"
      ; mk_msg Agent_core.Types.Assistant "turn-1 done"
      ; mk_msg Agent_core.Types.User "turn-2 add rate limiter"
      ; mk_msg Agent_core.Types.Assistant "turn-2 done"
      ; mk_msg Agent_core.Types.User "turn-3 harden SQLite WAL"
      ; mk_msg Agent_core.Types.Assistant "turn-3 done"
      ; mk_msg Agent_core.Types.User "turn-4 current prompt"
      ; mk_msg Agent_core.Types.Assistant "turn-4 partial"
      ]
    in
    let already_compacted = ref false in
    for attempt = 1 to 3 do
      Keeper_acp_runtime.For_testing.compact_once_for_overflow
        ~already_compacted
        ~keepers_dir
        ~keeper_id:"k-shrink"
        ~input_limit:
          (Result.get_ok
             (Llm_provider.Input_budget.of_agent_window
                ~model_id:"acp-test"
                ~max_context_tokens:25_000))
        ~previous_capacity:(if attempt = 1 then max_int else 100_000 / attempt)
        ~refused_sent_bytes:(Some (100_000 / attempt))
        ~capacity:(50_000 / attempt)
        ~initial_messages
    done;
    let stats =
      Masc.Keeper_compaction.inspect_stats ~keepers_dir ~keeper_id:"k-shrink"
      |> Result.get_ok
    in
    check int "overflow shrink emits exactly 1 compaction epoch across 3 retries"
      1 stats.epoch_count;
    let anchor = Option.get stats.latest_anchor in
    let start ~prefer_handoff =
      Keeper_acp_start_list.load
        ~keepers_dir ~keeper_id:"k-shrink" ~prefer_handoff
        ~history_front:Keeper_turn_history.starts_whole ~initial:initial_messages
        initial_messages
      |> Keeper_acp_start_list.messages
    in
    let hydrated_retry = start ~prefer_handoff:true in
    let contains_sub ~needle haystack =
      let nlen = String.length needle in
      let hlen = String.length haystack in
      let rec loop i =
        if i + nlen > hlen then false
        else if String.sub haystack i nlen = needle then true
        else loop (i + 1)
      in
      nlen = 0 || loop 0
    in
    let has_anchor_msg msgs =
      List.exists
        (fun (m : Agent_core.Types.message) ->
           let text =
             Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json m)
           in
           contains_sub ~needle:anchor.active_intent text
           && m.metadata <> [])
        msgs
    in
    check bool "prefer_handoff:true loads compacted anchor even with existing conversation messages"
      true (has_anchor_msg hydrated_retry);
    let hydrated_normal = start ~prefer_handoff:false in
    check bool "prefer_handoff:false does not inject anchor over existing messages"
      false (has_anchor_msg hydrated_normal);

    (* 2. Mistral Vibe operator login prep & finish succeed with Receipt.Unselected
          (never failing on Client.publish because Vibe uses host OS keyring). *)
    let () =
      Eio_main.run (fun _env ->
        ignore
          (Runtime_account_access.publish_host_tool
             ~base_path
             ~config_dir:(Some (Filename.concat base_path "config"))
           : (unit, string * string list) result))
    in
    let runtime_root = Filename.concat base_path "runtime-root" in
    let home =
      match
        Runtime_setup_login_client.prepare
          ~account_request:Runtime_account_access.Operator_call
          ~browser:Runtime_setup_login_client.host_browser
          ~runtime_root
          ~account_id:"vibe-op-login-1"
          ~client:Runtime_setup_login_client.Mistral_vibe
          ~account:Runtime_setup_login_client.Host_store
      with
      | Ok h -> h
      | Error detail -> failf "Mistral_vibe prepare failed: %s" detail
    in
    let owner = Server_setup_account_login.Operator { actor = "admin" } in
    (match
       Server_setup_account_login.For_testing.initial_account_for_login
         owner
         Runtime_setup_login_client.Mistral_vibe
         ~base_path
         ~integration_id:"vibe_acp"
         ~cli_path:"vibe-acp"
         home
     with
     | Ok Runtime_setup_login_receipt.Keyring_host -> ()
     | Ok (Published _ | Linked | Unselected) -> fail "expected Keyring_host for Mistral_vibe operator initial account"
     | Error err -> failf "Mistral_vibe operator initial account failed: %s" err);
    (match
       Server_setup_account_login.For_testing.finish_login
         owner
         ~client:Runtime_setup_login_client.Mistral_vibe
         ~base_path
         ~integration_id:"vibe_acp"
         ~cli_path:"vibe-acp"
         ~login_id:"vibe-op-login-1"
         home
     with
     | Ok Runtime_setup_login_receipt.Keyring_host -> ()
     | Ok (Published _ | Linked | Unselected) -> fail "expected Keyring_host for Mistral_vibe operator finish_login"
     | Error err -> failf "Mistral_vibe operator finish_login failed: %s" err))
;;

let suites =
  [ ( "pool_lifecycle"
    , [ test_case "cancelled turn evicts poisoned entry & recovers" `Quick
            test_cancelled_turn_evicts_entry_and_recovers
      ; test_case "key switch, evict_idle & evict_all lifecycle" `Quick
            test_pool_key_switch_evicts_superseded_keeper_entry
      ; test_case "draining attempts every close and signals each ACP owner" `Quick
            test_pool_drain_finishes_after_client_close_failure
      ; test_case "mock ACP child PGID reap, sessionId perm check & PID-tagged gemini dir" `Quick
            test_mock_acp_child_pgid_reap_session_perm_and_pid_tagged_dir
      ; test_case "an unreaped host is reported under its Keeper name" `Slow
            test_an_unreaped_host_is_reported_under_its_keeper_name
      ; test_case "a host of an abandoned turn ends without the grace" `Quick
            test_a_host_of_an_abandoned_turn_ends_without_the_grace
      ; test_case "a host folder left is reported under its Keeper name" `Quick
            test_a_host_folder_left_is_reported_under_its_keeper_name
      ; test_case "a removal that raises still ends the host" `Quick
            test_a_removal_that_raises_still_ends_the_host
      ; test_case "a folder left waits for the running host" `Quick
            test_a_folder_left_waits_for_the_running_host
      ; test_case "a slow session/new is not failed" `Quick
            test_slow_session_new_is_not_failed
      ; test_case "initialize refusal precedes cleanup" `Quick
            test_initialize_refusal_precedes_close
      ; test_case "initialize requires a supported protocol version" `Quick
            test_initialize_requires_a_supported_version
      ; test_case "a stop ends a start whose agent never answers initialize" `Quick
            test_stop_ends_a_silent_initialize
      ] )
  ; ( "rollover_and_vibe310"
    , [ test_case "80% hysteresis rollover, durable marker & ContextOverflow classification" `Quick
            test_acp_80_pct_rollover_marker_and_overflow_classification
      ; test_case "ACP sessions own their occupancy and Gate continuation" `Quick
            test_acp_session_owns_its_context
      ; test_case "a late count rolls the session over before it resumes" `Quick
            test_a_late_count_rolls_the_session_over_before_it_resumes
      ; test_case "Vibe 3.1.0 configOptions clamping & permission hardening" `Quick
            test_vibe_310_config_options_and_permission_hardening
      ; test_case "ACP overflow shrink handoff single-epoch & Vibe operator login prep/finish" `Quick
            test_acp_overflow_shrink_handoff_and_vibe_operator_login
      ] )
  ]
