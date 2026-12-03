(** Dashboard_cache deadlock regression + stampede + expiry tests.

    These tests run inside [Eio_main.run] so that [Eio.Mutex] and
    [Eio.Condition] are fully operational. *)

open Masc

let execution_test_owner = Server_dashboard_http_execution_surfaces.For_testing.create_owner ()

module Dashboard_projection_cache = Dashboard_projection_cache

let check_json msg expected actual =
  Alcotest.(check string) msg
    (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string actual)

let test_failed_broadcast_does_not_suppress_retry () =
  let before = Sse.current_id () in
  let original_hook = Atomic.get Sse.buffer_commit_test_hook in
  let payload = `Assoc [ "test_nonce", `Int (Random.bits ()) ] in
  let deliveries () =
    Sse.get_events_after_for_test before
    |> List.filter (fun (delivery : Sse.delivery) ->
      Json_util.assoc_member_opt "type" delivery.payload = Some (`String "operator_digest")
      && Json_util.assoc_member_opt "payload" delivery.payload = Some payload)
  in
  Fun.protect ~finally:(fun () -> Atomic.set Sse.buffer_commit_test_hook original_hook)
    (fun () ->
      Atomic.set Sse.buffer_commit_test_hook (Some (fun () -> failwith "injected replay failure"));
      let failed =
        try
          Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload;
          false
        with Failure detail when String.equal detail "injected replay failure" -> true
           | exn -> raise exn
      in
      Alcotest.(check bool) "the replay commit failed" true failed;
      Atomic.set Sse.buffer_commit_test_hook None;
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload;
      Alcotest.(check int) "the same payload is committed by the retry" 1
        (List.length (deliveries ()));
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload;
      Alcotest.(check int) "a committed unchanged payload is still deduplicated" 1
        (List.length (deliveries ())))

let test_reentrant_broadcast_tracks_commit_order () =
  let before = Sse.current_id () in
  let nonce = Random.bits () in
  let first = `Assoc [ "test_nonce", `Int nonce; "value", `String "first" ] in
  let second = `Assoc [ "test_nonce", `Int nonce; "value", `String "second" ] in
  let subscriber = "dashboard-cache-reentrant-" ^ string_of_int nonce in
  let reentered = Atomic.make false in
  Sse.subscribe_external ~id:subscriber ~callback:(fun event ->
    if Json_util.assoc_member_opt "payload" event.Sse.ext_payload = Some first
       && Atomic.compare_and_set reentered false true then
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest second) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external subscriber) (fun () ->
    Server_dashboard_http_execution_surfaces.broadcast_operator_digest first;
    Server_dashboard_http_execution_surfaces.broadcast_operator_digest first;
    let payloads =
      Sse.get_events_after_for_test before
      |> List.filter_map (fun (delivery : Sse.delivery) ->
        match Json_util.assoc_member_opt "type" delivery.payload,
              Json_util.assoc_member_opt "payload" delivery.payload with
        | Some (`String "operator_digest"), Some payload
          when payload = first || payload = second -> Some (Yojson.Safe.to_string payload)
        | _ -> None)
    in
    Alcotest.(check (list string)) "a reentrant newer event is not overwritten"
      (List.map Yojson.Safe.to_string [ first; second; first ]) payloads)

let test_reentrant_unchanged_broadcast_is_deduplicated () =
  let before = Sse.current_id () in
  let nonce = Random.bits () in
  let payload = `Assoc [ "test_nonce", `Int nonce; "value", `String "same" ] in
  let subscriber = "dashboard-cache-echo-" ^ string_of_int nonce in
  let calls = ref 0 in
  Sse.subscribe_external ~id:subscriber ~callback:(fun event ->
    if Json_util.assoc_member_opt "payload" event.Sse.ext_payload = Some payload then begin
      incr calls;
      if !calls < 4 then
        Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload
    end) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external subscriber) (fun () ->
    Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload;
    let count =
      Sse.get_events_after_for_test before
      |> List.filter (fun (delivery : Sse.delivery) ->
        Json_util.assoc_member_opt "payload" delivery.payload = Some payload)
      |> List.length
    in
    Alcotest.(check int) "an echo cannot trigger repeated broadcasts" 1 count;
    Alcotest.(check int) "the subscriber is called once" 1 !calls)

let test_concurrent_failed_broadcast_can_be_retried () =
  let before = Sse.current_id () in
  let original_hook = Atomic.get Sse.buffer_commit_test_hook in
  let payload = `Assoc [ "test_nonce", `Int (Random.bits ()) ] in
  let gate = Stdlib.Mutex.create () and changed = Stdlib.Condition.create () in
  let entered = ref false and second_started = ref false and released = ref false in
  let claimed = Atomic.make false in
  let under_gate f = Stdlib.Mutex.protect gate f in
  let release () = under_gate (fun () -> released := true; Stdlib.Condition.broadcast changed) in
  let wait_for predicate = under_gate (fun () ->
    while not (predicate ()) do Stdlib.Condition.wait changed gate done) in
  Atomic.set Sse.buffer_commit_test_hook (Some (fun () ->
    if Atomic.compare_and_set claimed false true then begin
      under_gate (fun () ->
        entered := true;
        Stdlib.Condition.broadcast changed;
        while not !released do Stdlib.Condition.wait changed gate done);
      failwith "injected concurrent replay failure"
    end));
  let first = Domain.spawn (fun () ->
    try
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload;
      Error "first publication unexpectedly succeeded"
    with
    | Failure detail when String.equal detail "injected concurrent replay failure" -> Ok ()
    | exn -> Error (Printexc.to_string exn))
  in
  let first_joined = ref false in
  let second = ref None in
  Fun.protect ~finally:(fun () ->
    release ();
    if not !first_joined then ignore (Domain.join first);
    Option.iter (fun (domain, joined) -> if not !joined then ignore (Domain.join domain)) !second;
    Atomic.set Sse.buffer_commit_test_hook original_hook)
    (fun () ->
      wait_for (fun () -> !entered);
      let joined = ref false in
      let domain = Domain.spawn (fun () ->
        under_gate (fun () -> second_started := true; Stdlib.Condition.broadcast changed);
        try Server_dashboard_http_execution_surfaces.broadcast_operator_digest payload; Ok ()
        with exn -> Error (Printexc.to_string exn))
      in
      second := Some (domain, joined);
      wait_for (fun () -> !second_started);
      release ();
      let first_result = Domain.join first in
      first_joined := true;
      let second_result = Domain.join domain in
      joined := true;
      Alcotest.(check (result unit string)) "first call reports the injected failure" (Ok ()) first_result;
      Alcotest.(check (result unit string)) "concurrent retry succeeds" (Ok ()) second_result;
      let count =
        Sse.get_events_after_for_test before
        |> List.filter (fun (delivery : Sse.delivery) ->
          Json_util.assoc_member_opt "payload" delivery.payload = Some payload)
        |> List.length
      in
      Alcotest.(check int) "the successful concurrent call reaches replay" 1 count)

let test_disconnect_reentry_preserves_latest_commit ~env () =
  let previous_fs = Fs_compat.get_fs_opt () in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let workspace = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () ->
    Masc_test_deps.cleanup_test_workspace workspace;
    match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
    (fun () ->
  let nonce = string_of_int (Random.bits ()) in
  let probe_session = "dashboard-capacity-probe-" ^ nonce in
  let session = "dashboard-disconnect-reentry-" ^ nonce in
  let auth = Masc_test_deps.make_sse_auth workspace "dashboard-cache-test" in
  let register ?(on_disconnect = ignore) session_id =
    ignore (Session.McpSessionStore.get_or_create ~id:session_id ());
    match Sse.register ~kind:Observer ~on_disconnect ~auth session_id
            ~last_event_id:(Sse.current_id ()) with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Sse.registration_error_to_string error)
  in
  let filler = `Assoc [ "type", `String "dashboard_cache_test_filler" ] in
  let first = `Assoc [ "nonce", `String nonce; "value", `String "first" ] in
  let second = `Assoc [ "nonce", `String nonce; "value", `String "second" ] in
  Fun.protect ~finally:(fun () ->
    Sse.unregister probe_session;
    Sse.unregister session)
    (fun () ->
      (* Discover this process's configured queue capacity without assuming the
         default or changing environment variables after SSE initialization. *)
      register probe_session;
      let sent = ref 0 in
      while Sse.exists probe_session && !sent <= 1024 do
        Sse.broadcast_to Observers filler;
        incr sent
      done;
      Alcotest.(check bool) "the probe queue eventually overflowed" false
        (Sse.exists probe_session);
      let capacity = !sent - 1 in
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest first;
      let disconnected = ref false in
      register ~on_disconnect:(fun _ ->
        disconnected := true;
        Server_dashboard_http_execution_surfaces.broadcast_operator_digest first) session;
      for _ = 1 to capacity do Sse.broadcast_to Observers filler done;
      let before = Sse.current_id () in
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest second;
      Server_dashboard_http_execution_surfaces.broadcast_operator_digest first;
      let payloads =
        Sse.get_events_after_for_test before
        |> List.filter_map (fun (delivery : Sse.delivery) ->
          match Json_util.assoc_member_opt "payload" delivery.payload with
          | Some payload when payload = first || payload = second ->
              Some (Yojson.Safe.to_string payload)
          | _ -> None)
      in
      Alcotest.(check bool) "overflow invoked the disconnect hook" true !disconnected;
      Alcotest.(check (list string)) "the newer nested commit stays the deduplication basis"
        (List.map Yojson.Safe.to_string [ second; first ]) payloads))

let timeout_kind json =
  Yojson.Safe.Util.(member "timeout_kind" json |> to_string)

let test_proactive_refresh_timeout_is_typed_and_rendered_at_boundary () =
  let failure =
    Proactive_refresh.Timed_out
      { label = "operator_snapshot"
      ; phase = Proactive_refresh.Refresh
      ; timeout_s = 24.0
      ; elapsed_s = 33.2
      }
  in
  (match failure with
   | Proactive_refresh.Timed_out { phase = Proactive_refresh.Refresh; _ } -> ()
   | Proactive_refresh.Timed_out { phase = Proactive_refresh.Warm_cache; _ }
   | Proactive_refresh.Raised _ ->
     Alcotest.fail "refresh timeout lost its typed phase");
  Alcotest.(check string)
    "operator boundary rendering"
    "Failure(\"refresh_timeout label=operator_snapshot phase=refresh timeout_s=24.0 \
     elapsed_s=33.2\")"
    (Proactive_refresh.failure_message failure)

let test_proactive_refresh_failure_warn_throttle () =
  let should_warn =
    Proactive_refresh.For_testing.should_warn_refresh_failure
      ~failure_threshold:3
  in
  List.iter
    (fun (count, expected) ->
      Alcotest.(check bool)
        (Printf.sprintf "failure %d warn decision" count)
        expected (should_warn count))
    [
      (1, true);
      (2, false);
      (3, true);
      (4, true);
      (5, false);
      (6, false);
      (7, false);
      (8, true);
    ]

let test_proactive_refresh_failure_can_suppress_first_warn () =
  let should_warn =
    Proactive_refresh.For_testing.should_warn_refresh_failure
      ~warn_first_failure:false
      ~failure_threshold:3
  in
  List.iter
    (fun (count, expected) ->
      Alcotest.(check bool)
        (Printf.sprintf "failure %d warn decision" count)
        expected (should_warn count))
    [
      (1, false);
      (2, false);
      (3, true);
      (4, true);
      (5, false);
      (8, true);
    ]

let latest_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | [] -> -1
  | entry :: _ -> entry.Log.Ring.seq

let test_compute_timeout_not_logged_as_error ~clock () =
  Dashboard_cache.invalidate_all ();
  let before_seq = latest_log_seq () in
  let result =
    Dashboard_cache.get_or_compute_with_timeout "timeout-no-error" ~ttl:0.1
      ~clock ~timeout_sec:0.01 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 0.1;
        `String "never"))
  in
  Alcotest.(check string) "timeout kind" "owner" (timeout_kind result);
  let cache_revalidation_errors =
    Log.Ring.recent ~since_seq:before_seq
      ~min_level:(Log.level_to_int Log.Error)
      ()
    |> List.filter (fun entry ->
      String_util.contains_substring entry.Log.Ring.message
        "cache revalidation failed")
  in
  Alcotest.(check int) "compute timeout does not emit ERROR" 0
    (List.length cache_revalidation_errors)

(* -- 1. Nested get_or_compute must not deadlock ----------------------------- *)

let test_nested_no_deadlock () =
  Dashboard_cache.invalidate_all ();
  let result =
    Dashboard_cache.get_or_compute "outer" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let inner =
        Dashboard_cache.get_or_compute "inner" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
          `String "inner_ok"))
      in
      `Assoc [("inner", inner)]))
  in
  check_json "nested no deadlock"
    (`Assoc [("inner", `String "inner_ok")])
    result

(* -- 2. Triple nesting (mirrors namespace-truth -> execution -> snapshot) --- *)

let test_triple_nesting () =
  Dashboard_cache.invalidate_all ();
  let result =
    Dashboard_cache.get_or_compute "level1" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let l2 =
        Dashboard_cache.get_or_compute "level2" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
          let l3 =
            Dashboard_cache.get_or_compute "level3" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
              `String "deep"))
          in
          `Assoc [("l3", l3)]))
      in
      `Assoc [("l2", l2)]))
  in
  check_json "triple nesting"
    (`Assoc [("l2", `Assoc [("l3", `String "deep")])])
    result

(* -- 3. Cache hit: second call skips compute -------------------------------- *)

let test_cache_hit () =
  Dashboard_cache.invalidate_all ();
  let counter = ref 0 in
  let compute () = incr counter; `Int !counter in
  let v1 = Dashboard_cache.get_or_compute "hit" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute) in
  let v2 = Dashboard_cache.get_or_compute "hit" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute) in
  check_json "same value" v1 v2;
  Alcotest.(check int) "compute once" 1 !counter

let test_peek_returns_cached_value () =
  Dashboard_cache.invalidate_all ();
  let seeded =
    Dashboard_cache.get_or_compute "peek-hit" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        `String "cached"))
  in
  let peeked = Dashboard_cache.peek "peek-hit" in
  Alcotest.(check bool) "peek returns some" true (Option.is_some peeked);
  check_json "peeked value" seeded
    (Option.value ~default:`Null peeked)

let test_get_or_compute_payload () =
  Dashboard_cache.invalidate_all ();
  let counter = ref 0 in
  let compute () = incr counter; `Assoc [ ("count", `Int !counter) ] in
  let p1 = Dashboard_cache.get_or_compute_payload "payload-hit" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute) in
  Alcotest.(check int) "compute once" 1 !counter;
  check_json "payload json" (`Assoc [ ("count", `Int 1) ]) p1.json;
  Alcotest.(check string) "raw json string" "{\"count\":1}" p1.raw_json;
  Alcotest.(check bool) "etag is non-empty" true (String.length p1.etag > 0);
  Alcotest.(check bool) "etag is weak" true (String.starts_with ~prefix:"W/\"" p1.etag);
  let p2 = Dashboard_cache.get_or_compute_payload "payload-hit" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute) in
  Alcotest.(check int) "still computed once" 1 !counter;
  Alcotest.(check string) "same raw_json" p1.raw_json p2.raw_json;
  Alcotest.(check string) "same etag" p1.etag p2.etag

let test_peek_payload () =
  Dashboard_cache.invalidate_all ();
  Alcotest.(check bool) "peek missing is none" true
    (Option.is_none (Dashboard_cache.peek_payload "missing"));
  let p =
    Dashboard_cache.get_or_compute_payload "peek-p" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        `String "cached_payload"))
  in
  match Dashboard_cache.peek_payload "peek-p" with
  | None -> Alcotest.fail "expected peek_payload to return Some"
  | Some peeked ->
    Alcotest.(check string) "peeked raw_json" p.raw_json peeked.raw_json;
    Alcotest.(check string) "peeked etag" p.etag peeked.etag

let test_server_dashboard_cached_surface_payload () =
  let surface = Server_dashboard_http_cache.create_cached_surface (`Assoc []) in
  Server_dashboard_http_cache.mark_cached_surface_success surface (`Assoc [ ("metric", `Int 42) ]);
  let p1 = Server_dashboard_http_cache.cached_surface_payload surface in
  Alcotest.(check bool) "payload has etag" true (String.length p1.etag > 0);
  let p2 = Server_dashboard_http_cache.cached_surface_payload surface in
  Alcotest.(check bool) "memoized payload physically equal" true (p1 == p2);
  Server_dashboard_http_cache.invalidate_cached_surface surface;
  let p3 = Server_dashboard_http_cache.cached_surface_payload surface in
  Alcotest.(check bool) "payload after invalidate is different" true (p1 != p3)

let test_seed_stale_if_missing_refreshes_in_background ~clock () =
  Dashboard_cache.invalidate_all ();
  Dashboard_cache.seed_stale_if_missing "seeded" ~stale_for:30.0
    (`String "fallback");
  let immediate =
    Dashboard_cache.get_or_compute "seeded" ~ttl:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 0.05;
        `String "fresh"))
  in
  check_json "seeded cache returns fallback immediately"
    (`String "fallback") immediate;
  Eio.Time.sleep clock 0.1;
  let refreshed =
    Dashboard_cache.get_or_compute "seeded" ~ttl:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        `String "unexpected_recompute"))
  in
  check_json "background refresh stores fresh value"
    (`String "fresh") refreshed

(* A key that names a generation of its data: the read after a
   write finds the new generation's key empty. Seeded from the previous
   generation, it answers with that page at once (same bytes, same entity
   tag) and fills the new generation in the background. The new compute
   sleeps 50 ms, so a read that waited for it would not see the old page. *)
let test_seed_stale_from_carries_the_previous_page ~clock () =
  Dashboard_cache.invalidate_all ();
  let previous =
    Dashboard_cache.get_or_compute_payload "generation:1" ~ttl:60.0
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "tree at 1"))
  in
  Dashboard_cache.seed_stale_from_if_missing "generation:2" ~from:"generation:1"
    ~stale_for:30.0;
  let immediate =
    Dashboard_cache.get_or_compute_payload "generation:2" ~ttl:60.0
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         Eio.Time.sleep clock 0.05;
         `String "tree at 2"))
  in
  check_json "the new generation answers with the previous page at once"
    (`String "tree at 1") immediate.json;
  Alcotest.(check string) "with the previous page's entity tag" previous.etag immediate.etag;
  Eio.Time.sleep clock 0.1;
  let refreshed =
    Dashboard_cache.get_or_compute "generation:2" ~ttl:60.0
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "unexpected recompute"))
  in
  check_json "the new generation was filled in the background" (`String "tree at 2") refreshed

let test_seed_stale_from_needs_an_empty_key_and_a_source () =
  Dashboard_cache.invalidate_all ();
  let fill key value =
    ignore
      (Dashboard_cache.get_or_compute key ~ttl:60.0
         (Pool_work.cpu ~name:__FUNCTION__ (fun () -> value)))
  in
  fill "seed-source" (`String "source");
  fill "seed-filled" (`String "filled");
  Dashboard_cache.seed_stale_from_if_missing "seed-filled" ~from:"seed-source" ~stale_for:30.0;
  Alcotest.(check (option string)) "a filled key keeps its value" (Some {|"filled"|})
    (Option.map Yojson.Safe.to_string (Dashboard_cache.peek "seed-filled"));
  Dashboard_cache.seed_stale_from_if_missing "seed-empty" ~from:"seed-missing" ~stale_for:30.0;
  Alcotest.(check bool) "no source seeds nothing" true
    (Option.is_none (Dashboard_cache.peek "seed-empty"))

let test_projection_snapshot_cache_reuses_actor_key () =
  Dashboard_cache.invalidate_all ();
  let config = Workspace.default_config "/tmp/projection-cache-workspace" in
  let counter = ref 0 in
  let compute actor_name =
    Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      incr counter;
      `Assoc [("actor", `String actor_name); ("count", `Int !counter)])
  in
  let v1 =
    Dashboard_projection_cache.get_or_compute_snapshot_json
      ~config ~actor:(Some "dashboard") compute
  in
  let v2 =
    Dashboard_projection_cache.get_or_compute_snapshot_json
      ~config ~actor:(Some "dashboard") compute
  in
  check_json "snapshot helper reuses cached actor entry" v1 v2;
  Alcotest.(check int) "snapshot compute once per actor" 1 !counter

let test_projection_digest_cache_separates_actors () =
  Dashboard_cache.invalidate_all ();
  let config = Workspace.default_config "/tmp/projection-cache-workspace-actors" in
  let counter = ref 0 in
  let compute actor_name =
    Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      incr counter;
      `Assoc [("actor", `String actor_name); ("count", `Int !counter)])
  in
  ignore
    (Dashboard_projection_cache.get_or_compute_digest_json
       ~config ~actor:(Some "dashboard") compute);
  ignore
    (Dashboard_projection_cache.get_or_compute_digest_json
       ~config ~actor:(Some "operator") compute);
  Alcotest.(check int) "digest compute once per actor key" 2 !counter

(* -- 4. Invalidate removes entry -------------------------------------------- *)

let test_invalidate () =
  Dashboard_cache.invalidate_all ();
  let counter = ref 0 in
  let compute () = incr counter; `Int !counter in
  ignore (Dashboard_cache.get_or_compute "inv" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute));
  Dashboard_cache.invalidate "inv";
  let v = Dashboard_cache.get_or_compute "inv" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ compute) in
  Alcotest.(check int) "recompute after invalidate" 2 !counter;
  check_json "new value" (`Int 2) v

let test_invalidate_prefix () =
  Dashboard_cache.invalidate_all ();
  let proof_counter = ref 0 in
  let mission_counter = ref 0 in
  ignore
    (Dashboard_cache.get_or_compute "proof:workspace-a:default:one" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr proof_counter;
         `Int !proof_counter)));
  ignore
    (Dashboard_cache.get_or_compute "proof:workspace-a:default:two" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr proof_counter;
         `Int !proof_counter)));
  ignore
    (Dashboard_cache.get_or_compute "mission:workspace-a:default:one" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr mission_counter;
         `Int !mission_counter)));
  Dashboard_cache.invalidate_prefix "proof:workspace-a:default:";
  ignore
    (Dashboard_cache.get_or_compute "proof:workspace-a:default:one" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr proof_counter;
         `Int !proof_counter)));
  ignore
    (Dashboard_cache.get_or_compute "proof:workspace-a:default:two" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr proof_counter;
         `Int !proof_counter)));
  ignore
    (Dashboard_cache.get_or_compute "mission:workspace-a:default:one" ~ttl:5.0
       (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         incr mission_counter;
         `Int !mission_counter)));
  Alcotest.(check int) "proof entries recomputed" 4 !proof_counter;
  Alcotest.(check int) "non-matching prefix preserved" 1 !mission_counter

(* A board write must not leave the 120s projection cache serving the
   previous list: the dashboard refetches on notifications/board and read
   the stale projection until the TTL lapsed (2026-08-22, #board only
   updated after a hard refresh). *)
let test_board_write_invalidates_every_board_projection () =
  Dashboard_cache.invalidate_all ();
  let memory_counter = ref 0 in
  let list_counter = ref 0 in
  let hearths_counter = ref 0 in
  let unrelated_counter = ref 0 in
  let read key counter =
    Dashboard_cache.get_or_compute key ~ttl:120.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      incr counter;
      `Int !counter))
  in
  ignore (read "board:memory:-;-;recent;true;false;50;0;ws;-;true" memory_counter);
  ignore (read "board:list:ws:-:-:true:false:recent:50:0:-:-:true:false" list_counter);
  ignore (read "board:hearths:ws:exclude-system=true:exclude-automation=false" hearths_counter);
  ignore (read "workspace:default" unrelated_counter);
  Server_dashboard_http_core_cache.invalidate_board_projections ();
  ignore (read "board:memory:-;-;recent;true;false;50;0;ws;-;true" memory_counter);
  ignore (read "board:list:ws:-:-:true:false:recent:50:0:-:-:true:false" list_counter);
  ignore (read "board:hearths:ws:exclude-system=true:exclude-automation=false" hearths_counter);
  ignore (read "workspace:default" unrelated_counter);
  Alcotest.(check int) "board memory projection recomputed" 2 !memory_counter;
  Alcotest.(check int) "board list projection recomputed" 2 !list_counter;
  Alcotest.(check int) "board hearths projection recomputed" 2 !hearths_counter;
  Alcotest.(check int) "unrelated projection untouched" 1 !unrelated_counter;
  Dashboard_cache.invalidate_all ()

let test_task_mutation_hook_invalidates_all_execution_variants () =
  Dashboard_cache.invalidate_all ();
  let default_counter = ref 0 in
  let full_counter = ref 0 in
  let unrelated_counter = ref 0 in
  (* Both planning views carry the task backlog. The full key also appears
     in the default route's timeout response. *)
  let base_path = "/task-mutation-planning" in
  let planning_counter = ref 0 in
  let work_planning_counter = ref 0 in
  let planning_key = Server_dashboard_http_core_cache.planning_cache_key ~base_path in
  let work_planning_key = Server_dashboard_http_core_cache.work_planning_cache_key ~base_path in
  Alcotest.(check string) "default planning timeout key" ("planning:" ^ base_path) planning_key;
  let read key counter =
    Dashboard_cache.get_or_compute key ~ttl:120.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      incr counter;
      `Int !counter))
  in
  ignore (read "execution:default:light" default_counter);
  ignore (read "execution:operator::full" full_counter);
  ignore (read "workspace:default" unrelated_counter);
  ignore (read planning_key planning_counter);
  ignore (read work_planning_key work_planning_counter);
  let stale_generation =
    Server_dashboard_http_execution_surfaces.For_testing
    .execution_publication_generation ~owner:execution_test_owner ()
  in
  Alcotest.(check bool)
    "initial execution publication accepted"
    true
    (Server_dashboard_http_execution_surfaces.For_testing
     .publish_execution_success_if_current ~owner:execution_test_owner
       ~generation:stale_generation
       (`Assoc [ "tasks", `List [] ]));
  let previous = Atomic.get Workspace_hooks.on_task_mutation_fn in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.on_task_mutation_fn previous;
      Dashboard_cache.invalidate_all ())
    (fun () ->
      let full_health_invalidations = ref 0 in
      Server_dashboard_http_execution_surfaces.install_task_mutation_cache_invalidation
        ~invalidate_full_health_snapshot:(fun () ->
          incr full_health_invalidations)
        ();
      (Atomic.get Workspace_hooks.on_task_mutation_fn) ();
      Alcotest.(check int)
        "full health invalidated once"
        1
        !full_health_invalidations;
      Alcotest.(check bool)
        "pre-mutation execution publication rejected"
        false
        (Server_dashboard_http_execution_surfaces.For_testing
         .publish_execution_success_if_current ~owner:execution_test_owner
           ~generation:stale_generation
           (`Assoc [ "tasks", `List [ `String "stale" ] ]));
      Alcotest.(check bool)
        "stale publication did not resurrect execution success"
        true
        (Option.is_none
           (Server_dashboard_http_cache.snapshot
              (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner))
             .last_success_unix);
      ignore (read "execution:default:light" default_counter);
      ignore (read "execution:operator::full" full_counter);
      ignore (read "workspace:default" unrelated_counter);
      Alcotest.(check int) "default execution recomputed" 2 !default_counter;
      Alcotest.(check int) "full execution recomputed" 2 !full_counter;
      ignore (read planning_key planning_counter);
      ignore (read work_planning_key work_planning_counter);
      Alcotest.(check int) "unrelated cache preserved" 1 !unrelated_counter;
      Alcotest.(check int) "planning recomputed" 2 !planning_counter;
      Alcotest.(check int) "Work planning recomputed" 2 !work_planning_counter)

let test_task_mutation_wakes_health_before_slow_subscriber ~clock () =
  let previous_hook = Atomic.get Workspace_hooks.on_task_mutation_fn in
  let previous_buffer = Masc.Sse.event_buffer_events_for_test () in
  let subscriber = "task-health-slow-subscriber" in
  let entered, mark_entered = Eio.Promise.create () in
  let release, release_subscriber = Eio.Promise.create () in
  let health_invalidations = ref 0 in
  let generation_before =
    Server_dashboard_http_execution_surfaces.For_testing.execution_publication_generation ~owner:execution_test_owner ()
  in
  let generation_at_health = ref None in
  let observed = ref None in
  Masc.Sse.subscribe_external ~id:subscriber
    ~callback:(fun (event : Masc.Sse.external_event) ->
      if Yojson.Safe.Util.member "type" event.ext_payload = `String "execution_snapshot" then (
        Eio.Promise.resolve mark_entered ();
        Eio.Promise.await release)) ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber;
      Masc.Sse.set_event_buffer_for_test previous_buffer;
      Atomic.set Workspace_hooks.on_task_mutation_fn previous_hook)
    (fun () ->
      Server_dashboard_http_execution_surfaces.install_task_mutation_cache_invalidation
        ~invalidate_full_health_snapshot:(fun () ->
          incr health_invalidations;
          generation_at_health := Some
            (Server_dashboard_http_execution_surfaces.For_testing
             .execution_publication_generation ~owner:execution_test_owner ())) ();
      Eio.Fiber.both
        (fun () -> (Atomic.get Workspace_hooks.on_task_mutation_fn) ())
        (fun () ->
          Fun.protect
            ~finally:(fun () -> Eio.Promise.resolve release_subscriber ())
            (fun () ->
              Eio.Time.with_timeout_exn clock 5.0 (fun () -> Eio.Promise.await entered);
              observed := Some !health_invalidations));
      Alcotest.(check (option int))
        "health was invalidated before subscriber delivery completed" (Some 1) !observed;
      Alcotest.(check (option int))
        "execution generation advanced before health invalidation"
        (Some (generation_before + 1)) !generation_at_health)
;;

(* An announcement is owed only by new bytes. A ready alert that carries
   only identity fields is byte-equal within a generation, so the comparison
   is on the projection body, never on the alert. *)
let test_execution_publication_rises_only_for_new_bytes () =
  let module T = Server_dashboard_http_execution_surfaces.For_testing in
  let owner = T.create_owner () in
  let attempt = T.begin_execution_attempt ~owner () in
  Alcotest.(check bool) "an actual source observation is admitted" true
    (T.publish_execution_attempt_success attempt (`Assoc []));
  let record = T.record_publication ~owner in
  Alcotest.(check (option int)) "the first projection is publication 1" (Some 1) (record {|{"n":1}|});
  Alcotest.(check (option int)) "the same bytes announce nothing" None (record {|{"n":1}|});
  Alcotest.(check (option int)) "new bytes are publication 2" (Some 2) (record {|{"n":2}|});
  Alcotest.(check (option int)) "returning to older bytes is still new" (Some 3) (record {|{"n":1}|})
;;

let test_task_mutation_preserves_health_cancellation () =
  let previous_hook = Atomic.get Workspace_hooks.on_task_mutation_fn in
  let previous_buffer = Masc.Sse.event_buffer_events_for_test () in
  let subscriber = "task-health-cancel-subscriber" in
  let deliveries = ref 0 in
  let generation_before =
    Server_dashboard_http_execution_surfaces.For_testing.execution_publication_generation ~owner:execution_test_owner ()
  in
  Masc.Sse.subscribe_external ~id:subscriber
    ~callback:(fun (event : Masc.Sse.external_event) ->
      if Yojson.Safe.Util.member "type" event.ext_payload = `String "execution_snapshot"
      then incr deliveries) ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber;
      Masc.Sse.set_event_buffer_for_test previous_buffer;
      Atomic.set Workspace_hooks.on_task_mutation_fn previous_hook)
    (fun () ->
      Server_dashboard_http_execution_surfaces.install_task_mutation_cache_invalidation
        ~invalidate_full_health_snapshot:(fun () -> raise (Eio.Cancel.Cancelled Exit)) ();
      (match (Atomic.get Workspace_hooks.on_task_mutation_fn) () with
       | exception Eio.Cancel.Cancelled Exit -> ()
       | exception exn -> raise exn
       | () -> Alcotest.fail "health callback cancellation must propagate");
      Alcotest.(check int) "execution invalidated" (generation_before + 1)
        (Server_dashboard_http_execution_surfaces.For_testing
         .execution_publication_generation ~owner:execution_test_owner ());
      Alcotest.(check int) "execution invalidation delivered before cancellation" 1 !deliveries)
;;

(* -- 5. Stats reports active + computing ------------------------------------ *)

module Execution_http = Server_dashboard_http_execution_surfaces.For_testing

(* Encoding assertions only: observation changes have separate JSON assertions. *)
let execution_cached_representation ~config request =
  match Execution_http.cached_response ~owner:execution_test_owner ~config request with
  | Some (Server_dashboard_http_execution_surfaces.Execution_payload payload) ->
    let body, headers = Dashboard_cache.select_http_representation
        ~accept_encoding:(Httpun.Headers.get request.Httpun.Request.headers "accept-encoding") payload in
    Some (body, payload.etag, headers)
  | Some (Server_dashboard_http_execution_surfaces.Execution_json _) | None -> None

let with_execution_http_fixture f =
  let config = Workspace.default_config "/tmp/execution-http-preparation" in
  let invalidate () = Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner in
  invalidate ();
  Fun.protect ~finally:invalidate (fun () -> f config)

let publish_execution_fixture marker =
  let generation = Execution_http.execution_publication_generation ~owner:execution_test_owner () in
  Alcotest.(check bool) "publish snapshot" true
    (Execution_http.publish_execution_success_if_current ~owner:execution_test_owner ~generation
       (* The execution producer includes this observation even when Candle is
          off. Omitting it makes the fresh-observation gate reject these bytes. *)
       (`Assoc [ "marker", `String marker; "data", `String (String.make 4000 'x');
                 "candle", `Assoc [ "status", `String "off" ] ]))

let execution_request ?(target = "/api/v1/dashboard/execution") encoding =
  Httpun.Request.create
    ~headers:(Httpun.Headers.of_list [ "accept-encoding", encoding ]) `GET target

let test_execution_preparation_reuse_and_scope () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "first";
    let snapshot = Server_dashboard_http_cache.snapshot
        (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner) in
    let preparations = ref 0 in
    let prepare body = incr preparations; Http_response_payload.prepare body in
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ());
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ());
    Alcotest.(check int) "one preparation for repeated refreshes" 1 !preparations;
    Alcotest.(check bool) "selected successful snapshot can reuse its bytes" true
      (Option.is_some (Execution_http.prepared_payload_for_snapshot ~owner:execution_test_owner ~config snapshot));
    let other_workspace = { config with workspace_path = config.workspace_path ^ "/other" } in
    Alcotest.(check bool) "selected bytes stay bound to their workspace" true
      (Option.is_none (Execution_http.prepared_payload_for_snapshot ~owner:execution_test_owner
                        ~config:other_workspace snapshot));
    let read ?target encoding =
      execution_cached_representation ~config (execution_request ?target encoding)
    in
    (match read "gzip", read "identity" with
     | Some (compressed, compressed_tag, headers), Some (body, tag, _) ->
       Alcotest.(check string) "ETag identifies same snapshot" tag compressed_tag;
       Alcotest.(check bool) "compressed response is smaller" true
         (String.length compressed < String.length body);
       Alcotest.(check (option string)) "wire encoding" (Some "gzip")
         (List.assoc_opt "content-encoding" headers)
     | _ -> Alcotest.fail "prepared snapshot not available");
    let scoped_read query =
      read ~target:("/api/v1/dashboard/execution?" ^ query) "gzip"
    in
    List.iter (fun query ->
      Alcotest.(check bool) "scoped request bypasses default bytes" true
        (Option.is_none (scoped_read query)))
      [ "full=true"; "force=true"; "agent=alice" ];
    Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner;
    Alcotest.(check bool) "mutation discards all representations" true
      (Option.is_none (read "gzip")))

let test_execution_preparation_cannot_resurrect_invalidated_snapshot () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "obsolete";
    let snapshot = Server_dashboard_http_cache.snapshot
        (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner) in
    let prepare body =
      Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner;
      Http_response_payload.prepare body
    in
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ());
    Alcotest.(check bool) "cold response cannot reuse bytes invalidated during preparation" true
      (Option.is_none (Execution_http.prepared_payload_for_snapshot ~owner:execution_test_owner ~config snapshot));
    Alcotest.(check bool) "worker result cannot undo mutation" true
      (Option.is_none (execution_cached_representation ~config
                        (execution_request "gzip"))))

let test_execution_observation_cannot_serve_invalidated_snapshot () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "obsolete";
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    let observe ~config json =
      let observed = Dashboard_projection_cache.with_current_keeper_observations ~config json in
      Server_dashboard_http_execution_surfaces.For_testing.invalidate execution_test_owner;
      observed in
    Alcotest.(check bool) "observation cannot return metadata invalidated while it read" true
      (Option.is_none (Execution_http.cached_response ~owner:execution_test_owner ~observe ~config
                        (execution_request "identity"))))

let test_execution_observation_cannot_serve_replaced_snapshot () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "old";
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    let observe ~config json =
      let observed = Dashboard_projection_cache.with_current_keeper_observations ~config json in
      publish_execution_fixture "new";
      observed in
    Alcotest.(check bool) "observation cannot return a source superseded while it read" true
      (Option.is_none (Execution_http.cached_response ~owner:execution_test_owner ~observe ~config
                        (execution_request "identity")));
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    match Execution_http.cached_response ~owner:execution_test_owner ~config (execution_request "identity") with
    | None -> Alcotest.fail "new publication should be readable"
    | Some response ->
      let json = match response with
        | Server_dashboard_http_execution_surfaces.Execution_json json -> json
        | Server_dashboard_http_execution_surfaces.Execution_payload payload -> payload.json in
      Alcotest.(check string) "new source wins" "new"
        Yojson.Safe.Util.(json |> member "marker" |> to_string))

let test_execution_preparation_rejects_replaced_source () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "old";
    let snapshot = Server_dashboard_http_cache.snapshot
        (Server_dashboard_http_execution_surfaces.For_testing.cache execution_test_owner) in
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    (* A new success must hide the old bytes before its own codecs are ready. *)
    publish_execution_fixture "new";
    Alcotest.(check bool) "new source hides old prepared bytes immediately" true
      (Option.is_none (execution_cached_representation ~config
                        (execution_request "gzip")));
    let prepare body =
      publish_execution_fixture "latest";
      Http_response_payload.prepare body
    in
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ());
    Alcotest.(check bool) "superseded worker bytes stay hidden" true
      (Option.is_none (execution_cached_representation ~config
                        (execution_request "identity")));
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    Alcotest.(check bool) "new Ready bytes cannot replace an older selected response" true
      (Option.is_none (Execution_http.prepared_payload_for_snapshot ~owner:execution_test_owner ~config snapshot));
    match execution_cached_representation ~config (execution_request "identity") with
    | None -> Alcotest.fail "latest snapshot was not prepared"
    | Some (body, _, _) ->
      Alcotest.(check string) "newest publication wins" "latest"
        Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "marker" |> to_string))

let test_execution_preparation_failure_releases_owner () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "recoverable";
    let raised =
      try
        ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner
                  ~prepare:(fun _ -> raise Exit) ~config ());
        false
      with Exit -> true
    in
    Alcotest.(check bool) "preparation failure propagates" true raised;
    ignore (Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~config ());
    Alcotest.(check bool) "later request can prepare" true
      (Option.is_some (execution_cached_representation ~config
                        (execution_request "gzip"))))

let test_execution_concurrent_polls_share_preparation () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "shared";
    let preparations = ref 0 in
    let prepare body =
      incr preparations;
      Eio.Fiber.yield ();
      Http_response_payload.prepare body
    in
    let refresh () =
      Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ()
    in
    let first, second = Eio.Fiber.pair refresh refresh in
    Alcotest.(check int) "simultaneous polls prepare once" 1 !preparations;
    check_json "both requests see same snapshot" first second)

let test_execution_preparation_failure_wakes_waiter () =
  with_execution_http_fixture (fun config ->
    publish_execution_fixture "retry";
    let preparations = ref 0 in
    let prepare body =
      incr preparations;
      if !preparations = 1 then (Eio.Fiber.yield (); raise Exit);
      Http_response_payload.prepare body
    in
    let refresh () =
      Execution_http.refresh_execution_default_light_http_body ~owner:execution_test_owner ~prepare ~config ()
    in
    let failed, _ = Eio.Fiber.pair
      (fun () -> try ignore (refresh ()); false with Exit -> true) refresh
    in
    Alcotest.(check bool) "owner failed" true failed;
    Alcotest.(check int) "waiter prepared after failure" 2 !preparations;
    Alcotest.(check bool) "waiter published usable response" true
      (Option.is_some (execution_cached_representation ~config
                        (execution_request "gzip"))))

let test_stats () =
  Dashboard_cache.invalidate_all ();
  ignore (Dashboard_cache.get_or_compute "s1" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Null)));
  ignore (Dashboard_cache.get_or_compute "s2" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Null)));
  let stats = Dashboard_cache.stats () in
  let fresh = Yojson.Safe.Util.(member "ready_fresh" stats |> to_int) in
  Alcotest.(check int) "2 fresh entries" 2 fresh

let test_fresh_versions_stay_within_cache_limit () =
  Dashboard_cache.invalidate_all ();
  let max_entries =
    Yojson.Safe.Util.(member "max_entries" (Dashboard_cache.stats ()) |> to_int)
  in
  for i = 0 to max_entries + 4 do
    ignore
      (Dashboard_cache.get_or_compute
         (Printf.sprintf "goal-version:%04d" i)
         ~ttl:(600.0 +. float_of_int i)
         (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Null)))
  done;
  let entries = Yojson.Safe.Util.(member "entries" (Dashboard_cache.stats ()) |> to_int) in
  Alcotest.(check bool) "fresh versions respect max_entries" true (entries <= max_entries);
  (* Eviction chooses the nearest expiry, and the per-key TTL jitter means
     insertion order does not predict which fresh version expires first. *)
  let evicted =
    List.init (max_entries + 5) (fun i -> Printf.sprintf "goal-version:%04d" i)
    |> List.filter (fun key -> Option.is_none (Dashboard_cache.peek key))
  in
  Alcotest.(check int) "five fresh versions were evicted" 5 (List.length evicted);
  Alcotest.(check bool) "newest fresh version remains" true
    (Option.is_some (Dashboard_cache.peek (Printf.sprintf "goal-version:%04d" (max_entries + 4))))

(* Phase 1 Action 2 — verify the extended stats surface that the
   /api/v1/dashboard/cache-stats endpoint exposes.  This protects:
   - per-entry ttl_remaining_ms and kind strings (UI filters on them)
   - hit_ratio computation when there are both hits and misses
   - bounded entry_details payload (no unbounded growth) *)
let test_stats_detail_surface () =
  Dashboard_cache.invalidate_all ();
  (* Two misses (cold compute), then two hits on same keys. *)
  ignore (Dashboard_cache.get_or_compute "d1" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Int 1)));
  ignore (Dashboard_cache.get_or_compute "d2" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Int 2)));
  ignore (Dashboard_cache.get_or_compute "d1" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Int 99)));
  ignore (Dashboard_cache.get_or_compute "d2" ~ttl:10.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `Int 99)));
  let stats = Dashboard_cache.stats () in
  let open Yojson.Safe.Util in
  let hits = member "hits_total" stats |> to_int in
  let misses = member "misses_total" stats |> to_int in
  Alcotest.(check bool) "hits >= 2" true (hits >= 2);
  Alcotest.(check bool) "misses >= 2" true (misses >= 2);
  let ratio = member "hit_ratio" stats |> to_number in
  Alcotest.(check bool) "ratio in [0,1]" true (ratio >= 0.0 && ratio <= 1.0);
  Alcotest.(check int) "entries_truncated_to surfaced"
    50 (member "entries_truncated_to" stats |> to_int);
  (* entry_details must be a JSON list and each element a JSON object. *)
  let details = member "entry_details" stats |> to_list in
  Alcotest.(check bool) "details non-empty" true (List.length details >= 2);
  List.iter (fun e ->
    let key = member "key" e |> to_string in
    let kind = member "kind" e |> to_string in
    Alcotest.(check bool)
      (Printf.sprintf "kind is fresh|stale|expired|computing for key=%s" key)
      true (List.mem kind ["fresh"; "stale"; "expired"; "computing"])
  ) details
;;

let test_stats_handles_empty_table () =
  (* [invalidate_all] only clears the entry table; hit/miss counters are
     cumulative monotonic (Otel_metric_store convention). So after other tests in
     the same harness, hit_ratio is non-zero — we assert it is still in
     [0,1] and that the entries surface itself is empty.  This is the
     invariant operators actually care about (no NaN, no negative). *)
  Dashboard_cache.invalidate_all ();
  let stats = Dashboard_cache.stats () in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "no entries" 0 (member "entries" stats |> to_int);
  Alcotest.(check bool) "empty details"
    true (member "entry_details" stats |> to_list = []);
  let ratio = member "hit_ratio" stats |> to_number in
  Alcotest.(check bool) "ratio in [0,1] (no NaN, no negative)"
    true (ratio >= 0.0 && ratio <= 1.0)
;;

(* -- 6. Stampede: N fibers, same key -> compute runs once ------------------- *)

let test_stampede () =
  Dashboard_cache.invalidate_all ();
  let compute_count = Atomic.make 0 in
  let slow_compute () =
    Atomic.incr compute_count;
    (* Yield to let other fibers attempt get_or_compute *)
    Eio.Fiber.yield ();
    `String "computed"
  in
  Eio.Fiber.all [
    (fun () -> ignore (Dashboard_cache.get_or_compute "stmp" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ slow_compute)));
    (fun () -> ignore (Dashboard_cache.get_or_compute "stmp" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ slow_compute)));
    (fun () -> ignore (Dashboard_cache.get_or_compute "stmp" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ slow_compute)));
  ];
  Alcotest.(check int) "stampede: compute once" 1 (Atomic.get compute_count)

(* -- 7. Exception during compute: key cleaned up, next call retries --------- *)

let test_exception_recovery () =
  Dashboard_cache.invalidate_all ();
  let raised =
    (try
       ignore
         (Dashboard_cache.get_or_compute "fail" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
            failwith "boom")));
       false
     with Failure _ -> true)
  in
  Alcotest.(check bool) "exception propagated" true raised;
  (* Key should be removed -- next call recomputes *)
  let v =
    Dashboard_cache.get_or_compute "fail" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `String "recovered"))
  in
  check_json "recovered after exception" (`String "recovered") v

(* -- 8. Invalidate_all wakes Computing waiters ------------------------------ *)

let test_invalidate_all_wakes_waiters () =
  Dashboard_cache.invalidate_all ();
  let finished = Atomic.make false in
  Eio.Fiber.both
    (fun () ->
       (* This fiber will block waiting for "blocking" to be computed *)
       let v =
         Dashboard_cache.get_or_compute "blocking" ~ttl:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           (* Signal that compute started, then yield to let waiter attach *)
           Eio.Fiber.yield ();
           `String "first"))
       in
       check_json "first compute" (`String "first") v)
    (fun () ->
       (* Let the first fiber start computing *)
       Eio.Fiber.yield ();
       Eio.Fiber.yield ();
       (* invalidate_all should clear everything *)
       Dashboard_cache.invalidate_all ();
       Atomic.set finished true);
  Alcotest.(check bool) "both fibers finished" true (Atomic.get finished)

(* -- 9. Timeout during stale-while-revalidate preserves stale value -------- *)

(** When [get_or_compute_with_timeout] is called for a stale (but within grace)
    entry and the recomputation times out, the stale value must be preserved in
    the cache.  The caller receives the stale value immediately, and the
    background compute's closed window triggers the restore path.
    A subsequent cache lookup must return the stale value, not timeout-error
    JSON.  (Regression test for review P2 on PR #1314.) *)
let test_stale_preserved_on_timeout ~clock ~sw () =
  Dashboard_cache.invalidate_all ();
  Eio_context.set_switch sw;
  let original = `String "original_data" in
  (* 1. Seed the cache with a short-lived entry (TTL 0.1s, stale grace 0.3s) *)
  let v0 =
    Dashboard_cache.get_or_compute "stale_timeout" ~ttl:0.1 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> original))
  in
  check_json "seed" original v0;
  (* 2. Wait for expiry but stay within stale grace *)
  Eio.Time.sleep clock 0.15;
  (* 3. Call with timeout shorter than compute time — compute will time out.
     The function should return the stale value immediately. *)
  let result =
    Dashboard_cache.get_or_compute_with_timeout "stale_timeout" ~ttl:0.1
      ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        (* Simulate slow computation that exceeds timeout *)
        Eio.Time.sleep clock 1.0;
        `String "never_reached"))
  in
  check_json "stale value returned on timeout" original result;
  (* 4. Let the background fiber finish (it will timeout + restore stale) *)
  Eio.Fiber.yield ();
  Eio.Time.sleep clock 0.1;
  (* 5. Subsequent lookup: must get stale data or recompute, NOT timeout JSON *)
  let after =
    Dashboard_cache.get_or_compute "stale_timeout" ~ttl:0.1 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `String "fresh_recompute"))
  in
  let is_timeout_error = Dashboard_cache.is_timeout_envelope after in
  Alcotest.(check bool) "no timeout error cached" false is_timeout_error

(* -- 10. Expired stale falls back to last-good on timeout ------------------- *)

let test_expired_stale_restored_on_timeout ~clock () =
  Dashboard_cache.invalidate_all ();
  let original = `String "expired_but_last_good" in
  let seeded =
    Dashboard_cache.get_or_compute "expired_stale_timeout" ~ttl:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      original))
  in
  check_json "seed expired-stale value" original seeded;
  Eio.Time.sleep clock 0.25;
  let result =
    Dashboard_cache.get_or_compute_with_timeout "expired_stale_timeout" ~ttl:0.05
      ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 1.0;
        `String "never_reached"))
  in
  check_json "expired stale restored on timeout" original result;
  let after =
    Dashboard_cache.get_or_compute "expired_stale_timeout" ~ttl:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `String "fresh_after_restore"))
  in
  let is_timeout_error = Dashboard_cache.is_timeout_envelope after in
  Alcotest.(check bool) "expired stale restore avoids timeout poison" false
    is_timeout_error

(* -- 11. Timeout with no stale data returns error JSON (not cached) -------- *)

(** When there is no stale data (first compute for a key), timeout should
    return error JSON to the caller but NOT cache it — subsequent calls
    should trigger a fresh recompute. *)
let test_timeout_no_stale_returns_error ~clock () =
  Dashboard_cache.invalidate_all ();
  let result =
    Dashboard_cache.get_or_compute_with_timeout "no_stale_timeout" ~ttl:1.0
      ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 1.0;
        `String "never_reached"))
  in
  (* Should get timeout error JSON *)
  let is_timeout_error = Dashboard_cache.is_timeout_envelope result in
  Alcotest.(check bool) "timeout error returned" true is_timeout_error;
  (* Next call should recompute, not return cached error *)
  let v2 =
    Dashboard_cache.get_or_compute "no_stale_timeout" ~ttl:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `String "recovered"))
  in
  check_json "recompute after timeout" (`String "recovered") v2

(* -- 12. Repeated no-stale timeouts open a fail-fast circuit --------------- *)

(** A hot dashboard key with no stale fallback should not keep spending the
    full caller timeout on every request.  After repeated owner timeouts, the
    key fails fast without caching timeout JSON into the normal cache table. *)
let test_repeated_no_stale_timeout_opens_circuit ~clock () =
  Dashboard_cache.invalidate_all ();
  let computes = Atomic.make 0 in
  let slow_compute () =
    Atomic.incr computes;
    Eio.Time.sleep clock 1.0;
    `String "never_reached"
  in
  for _ = 1 to 3 do
    let result =
      Dashboard_cache.get_or_compute_with_timeout "circuit_timeout" ~ttl:1.0
        ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ slow_compute)
    in
    Alcotest.(check string) "owner timeout kind" "owner"
      (timeout_kind result)
  done;
  let fail_fast =
    Dashboard_cache.get_or_compute_with_timeout "circuit_timeout" ~ttl:1.0
      ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ slow_compute)
  in
  Alcotest.(check string) "circuit timeout kind" "circuit_open"
    (timeout_kind fail_fast);
  Alcotest.(check int) "circuit avoids fourth compute" 3
    (Atomic.get computes);
  Dashboard_cache.invalidate "circuit_timeout";
  let recovered =
    Dashboard_cache.get_or_compute_with_timeout "circuit_timeout" ~ttl:1.0
      ~clock ~timeout_sec:0.5 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Atomic.incr computes;
        `String "recovered"))
  in
  check_json "invalidate clears timeout circuit" (`String "recovered")
    recovered;
  Alcotest.(check int) "compute allowed after invalidate" 4
    (Atomic.get computes)

(* -- 13. Waiter timeout returns fast error without poisoning cache --------- *)

(** When another fiber already owns the compute slot, waiters should honor the
    caller's timeout budget instead of waiting for the global 130s eviction.
    The timeout response must not poison the cache; once the owner finishes,
    subsequent reads should observe the completed value. *)
let test_waiter_timeout_returns_error_not_cached ~clock () =
  Dashboard_cache.invalidate_all ();
  let owner_finished, resolve_owner_finished = Eio.Promise.create () in
  let waiter_result = ref `Null in
  Eio.Switch.run @@ fun sw ->
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Dashboard_cache.get_or_compute_with_timeout "waiter_timeout" ~ttl:1.0
         ~clock ~timeout_sec:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           Eio.Time.sleep clock 0.4;
           `String "owner_done")));
    Eio.Promise.resolve resolve_owner_finished ());
  Eio.Time.sleep clock 0.05;
  waiter_result :=
    Dashboard_cache.get_or_compute_with_timeout "waiter_timeout" ~ttl:1.0
      ~clock ~timeout_sec:0.15 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        `String "waiter_should_not_compute"));
  Eio.Promise.await owner_finished;
  let timeout_kind =
    Yojson.Safe.Util.(member "timeout_kind" !waiter_result |> to_string)
  in
  Alcotest.(check string) "waiter timeout is classified" "waiter" timeout_kind;
  let final =
    Dashboard_cache.get_or_compute "waiter_timeout" ~ttl:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `String "unexpected_recompute"))
  in
  check_json "owner result survives waiter timeout" (`String "owner_done") final

(* -- 14. A seed does not outlive the compute it was waiting for ------------- *)

(* #29980. A seed says the key is warming, which is true only until a compute
   ends. The Tools page seeds its key on every read, so a seed that comes back
   after a failed compute answers "warming, no tools" for as long as every
   compute keeps failing. These reads go through the payload API because the
   origin is what the Tools page turns into pending, ready or error. *)

let await_no_computing_slot ~clock =
  Eio.Time.with_timeout_exn clock 2. (fun () ->
    let rec loop () =
      if Yojson.Safe.Util.(Dashboard_cache.stats () |> member "computing" |> to_int) > 0
      then (Eio.Time.sleep clock 0.01; loop ())
    in
    loop ())

let check_origin msg expected (payload : Dashboard_cache.cached_payload) =
  let name = function
    | Dashboard_cache.Seeded -> "seeded"
    | Computed -> "computed"
    | Timeout -> "timeout"
  in
  Alcotest.(check string) msg (name expected) (name payload.origin)

let test_seed_gives_way_to_a_background_timeout ~clock () =
  Dashboard_cache.invalidate_all ();
  let key = "seed-background-timeout" in
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  let read () =
    Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60. ~clock
      ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 1.0;
        `String "never_reached"))
  in
  check_origin "the first read answers with the seed" Dashboard_cache.Seeded (read ());
  await_no_computing_slot ~clock;
  let after = read () in
  check_origin "the read after the timed-out refresh reports the timeout"
    Dashboard_cache.Timeout after;
  Alcotest.(check string) "with the refresh's own timeout" "owner" (timeout_kind after.json);
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  check_origin "a seed planted after the timeout does not replace it"
    Dashboard_cache.Timeout (read ())

let test_expired_seed_reports_an_inline_timeout ~clock () =
  Dashboard_cache.invalidate_all ();
  let key = "seed-inline-timeout" in
  (* Past its grace at once, so the read computes inline with the seed as the
     slot's only fallback. *)
  Dashboard_cache.seed_stale_if_missing key ~stale_for:0. (`String "warming");
  let answer =
    Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60. ~clock
      ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Eio.Time.sleep clock 1.0;
        `String "never_reached"))
  in
  check_origin "the read whose compute timed out reports the timeout"
    Dashboard_cache.Timeout answer;
  check_json "and the slot keeps the timeout, not the seed"
    answer.json (Option.get (Dashboard_cache.peek key))

let test_seed_gives_way_to_a_background_failure ~clock () =
  Dashboard_cache.invalidate_all ();
  let key = "seed-background-failure" in
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  let read work =
    Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60. ~clock
      ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ work)
  in
  let unreadable () = failwith "tools unreadable" in
  check_origin "the first read answers with the seed" Dashboard_cache.Seeded
    (read unreadable);
  await_no_computing_slot ~clock;
  (match read unreadable with
   | payload ->
     Alcotest.failf "the failed refresh was answered as %s" payload.raw_json
   | exception Failure message ->
     Alcotest.(check string) "the next reader gets the failure" "tools unreadable" message);
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  (match read unreadable with
   | payload ->
     Alcotest.failf "a seed planted after the failure answered as %s" payload.raw_json
   | exception Failure _ -> ());
  let recovered = read (fun () -> `String "tools") in
  check_origin "a compute that succeeds answers with its value"
    Dashboard_cache.Computed recovered;
  check_json "the computed tools" (`String "tools") recovered.json

(* -- 15. A compute's own exception is not its runner giving up ------------- *)

(* #52277. The cache read a closed window, and a cancelled runner, from the
   exception that reached it, and a compute can raise either exception itself.
   A claimed compute that did was read as its runner giving up: the claim was
   released, the owner looked the key up again and computed again, until its
   window closed or, with no window, forever. The window now answers with a
   value, and a runner gave up only when its own fiber was cancelled. So what a
   compute raises, [Cancelled] included, is its failure: the read ends with it,
   and a failure is no timeout, so it does not open the key's circuit. The pool
   runs the compute on a worker fiber of its own, as a server does. *)
let test_a_compute_that_raises_cancelled_fails_the_read ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let computes = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    let read () =
      Dashboard_cache.get_or_compute_with_timeout "raises-cancelled" ~ttl:1.0
        ~clock ~timeout_sec:5.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
          Atomic.incr computes;
          raise (Eio.Cancel.Cancelled Exit)))
    in
    (* One read past the three timeouts that open a key's circuit. *)
    for attempt = 1 to 4 do
      (match read () with
       | json ->
         Alcotest.failf "a compute that raised was answered as %s"
           (Yojson.Safe.to_string json)
       | exception Eio.Cancel.Cancelled Exit -> ());
      Alcotest.(check int) "each read runs its compute once" attempt
        (Atomic.get computes)
    done)

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Unix.rmdir dir) (fun () -> f dir)

let test_runtime_git_cache_returns_stale_and_refreshes ~clock () =
  let module Runtime = Server_dashboard_http_runtime_info in
  Runtime.clear_git_rev_parse_short_cache_for_tests ();
  with_temp_dir "runtime-git-cache" (fun dir ->
      Runtime.seed_git_rev_parse_short_cache_for_tests dir (Some "old")
        ~refreshed_at:(Time_compat.now () -. 120.0);
      let probes = Atomic.make 0 in
      Runtime.set_git_rev_parse_short_probe_hook_for_tests (fun _ ->
          Atomic.incr probes;
          Eio.Time.sleep clock 0.05;
          Some "new");
      Fun.protect
        ~finally:(fun () ->
          Runtime.clear_git_rev_parse_short_probe_hook_for_tests ();
          Runtime.clear_git_rev_parse_short_cache_for_tests ())
        (fun () ->
          Alcotest.(check (option string))
            "expired cache returns stale immediately"
            (Some "old") (Runtime.git_rev_parse_short dir);
          Eio.Time.sleep clock 0.15;
          Alcotest.(check (option string))
            "background refresh stores fresh value"
            (Some "new") (Runtime.git_rev_parse_short dir);
          Alcotest.(check int) "single background probe" 1
            (Atomic.get probes)))

let test_runtime_git_cache_stale_worker_domain_does_not_touch_root_switch ~sw () =
  let module Runtime = Server_dashboard_http_runtime_info in
  Runtime.clear_git_rev_parse_short_cache_for_tests ();
  with_temp_dir "runtime-git-cache-domain" (fun dir ->
      Runtime.seed_git_rev_parse_short_cache_for_tests dir (Some "old")
        ~refreshed_at:(Time_compat.now () -. 120.0);
      let probes = Atomic.make 0 in
      Runtime.set_git_rev_parse_short_probe_hook_for_tests (fun _ ->
          Atomic.incr probes;
          Some "new");
      Fun.protect
        ~finally:(fun () ->
          Runtime.clear_git_rev_parse_short_probe_hook_for_tests ();
          Runtime.clear_git_rev_parse_short_cache_for_tests ())
        (fun () ->
          Eio_context.set_switch sw;
          let worker =
            Domain.spawn (fun () -> Runtime.git_rev_parse_short dir)
          in
          Alcotest.(check (option string))
            "worker-domain stale hit returns cached value"
            (Some "old") (Domain.join worker);
          Alcotest.(check int)
            "worker-domain refresh is not forked through root switch"
            0 (Atomic.get probes)))

let test_runtime_git_upstream_cache_returns_stale_and_refreshes ~clock () =
  let module Runtime = Server_dashboard_http_runtime_info in
  let old_status =
    { Runtime.branch = Some "main"
    ; upstream_ref = Some "origin/main"
    ; upstream_head_commit = Some "old"
    ; ahead_count = Some 0
    ; behind_count = Some 1
    }
  in
  let new_status = { old_status with upstream_head_commit = Some "new"; behind_count = Some 0 } in
  let check_status label expected actual =
    match expected, actual with
    | None, None -> ()
    | Some expected, Some actual ->
      Alcotest.(check (option string))
        (label ^ " branch")
        expected.Runtime.branch
        actual.Runtime.branch;
      Alcotest.(check (option string))
        (label ^ " upstream ref")
        expected.upstream_ref
        actual.upstream_ref;
      Alcotest.(check (option string))
        (label ^ " upstream head")
        expected.upstream_head_commit
        actual.upstream_head_commit;
      Alcotest.(check (option int))
        (label ^ " ahead")
        expected.ahead_count
        actual.ahead_count;
      Alcotest.(check (option int))
        (label ^ " behind")
        expected.behind_count
        actual.behind_count
    | _ -> Alcotest.failf "%s status mismatch" label
  in
  Runtime.clear_git_upstream_status_cache_for_tests ();
  with_temp_dir "runtime-git-upstream-cache" (fun dir ->
      Runtime.seed_git_upstream_status_cache_for_tests dir (Some old_status)
        ~refreshed_at:(Time_compat.now () -. 120.0);
      let probes = Atomic.make 0 in
      Runtime.set_git_upstream_status_probe_hook_for_tests (fun _ ->
          Atomic.incr probes;
          Eio.Time.sleep clock 0.05;
          Some new_status);
      Fun.protect
        ~finally:(fun () ->
          Runtime.clear_git_upstream_status_probe_hook_for_tests ();
          Runtime.clear_git_upstream_status_cache_for_tests ())
        (fun () ->
          check_status
            "expired cache returns stale immediately"
            (Some old_status)
            (Runtime.git_upstream_status dir);
          Eio.Time.sleep clock 0.15;
          check_status
            "background refresh stores fresh value"
            (Some new_status)
            (Runtime.git_upstream_status dir);
          Alcotest.(check int) "single background probe" 1
            (Atomic.get probes)))

let test_runtime_git_probe_argv_disables_optional_locks () =
  let module Runtime = Server_dashboard_http_runtime_info in
  Alcotest.(check (list string))
    "runtime git probe argv uses no-optional-locks"
    [ "git"; "-C"; "/tmp/demo"; "--no-optional-locks"; "rev-parse"; "--short"; "HEAD" ]
    (Runtime.git_rev_parse_short_probe_argv "/tmp/demo")

let test_runtime_git_probes_skip_when_command_is_unavailable () =
  let module Runtime = Server_dashboard_http_runtime_info in
  let getenv = function
    | "PATH" -> Some ""
    | _ -> None
  in
  Alcotest.(check bool)
    "empty deployment PATH has no Git probe capability"
    false
    (Runtime.git_probe_command_available ~getenv ())

(* The compute must leave the caller's domain.

   HTTP connections are fibers on one domain, and a pure compute never yields,
   so a dashboard read run inline stops every sibling fiber for its duration.
   The fix routes it through the executor pool; this test asserts the routing
   actually happened by observing which domain [compute] ran on.

   The no-pool leg is the control, and it must observe the caller's own domain.
   Without it, "compute ran on some domain" passes whether or not the offload
   took effect — the assertion would hold on the unfixed code too. *)
let test_compute_leaves_caller_domain ~clock ~sw ~dm () =
  let caller_domain = (Domain.self () :> int) in
  let observed = ref None in
  let compute () =
    observed := Some (Domain.self () :> int);
    `String "value"
  in
  let run_on key =
    observed := None;
    ignore
      (Dashboard_cache.get_or_compute_with_timeout key ~ttl:60.0 ~clock
         ~timeout_sec:30.0 (Pool_work.cpu ~name:__FUNCTION__ compute));
    !observed
  in
  Executor_pool_ref.For_testing.with_pool_option None (fun () ->
    Alcotest.(check (option int))
      "control: with no pool installed the compute stays on the caller domain"
      (Some caller_domain)
      (run_on "rfc0372-phase5-control"));
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    match run_on "rfc0372-phase5-offloaded" with
    | None -> Alcotest.fail "compute did not run"
    | Some d ->
      Alcotest.(check bool)
        (Printf.sprintf
           "compute must run off the caller domain (caller=%d, compute=%d)"
           caller_domain d)
        true
        (d <> caller_domain))

let test_nested_shared_pool_submission_does_not_starve ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let pool = Domain_pool.create ~sw ~domain_count:1 dm in
  let previous_domain_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_domain_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some previous -> Domain_pool_ref.set previous)
    (fun () ->
      Domain_pool_ref.set pool;
      Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool)
      @@ fun () ->
      let result =
        Dashboard_cache.get_or_compute_with_timeout
          "nested-shared-executor-pool"
          ~ttl:60.0
          ~clock
          ~timeout_sec:0.2
          (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> `String "ok")))
      in
      check_json "nested shared-pool submit completes" (`String "ok") result)

let check_payload_consistent (payload : Dashboard_cache.cached_payload) =
  check_json "bytes decode to the published AST" payload.json
    (Yojson.Safe.from_string payload.raw_json);
  let digest = Digest.to_hex (Digest.string payload.raw_json) in
  Alcotest.(check string) "ETag describes the published bytes"
    ("W/\"" ^ String.sub digest 0 12 ^ "\"") payload.etag

let test_json_cache_materialization_and_invalidation ~clock () =
  Dashboard_cache.invalidate_all ();
  Executor_pool_ref.For_testing.with_pool_option None (fun () ->
    Eio.Switch.run @@ fun sw ->
    let key = "json-materialization" in
    let original = `Assoc ["text", `String "한글 JSON"] in
    let preparations = Atomic.make 0 in
    let pause_materialization = Atomic.make false in
    let entered, enter = Eio.Promise.create () in
    let release, release_u = Eio.Promise.create () in
    let first, first_u = Eio.Promise.create () in
    let second, second_u = Eio.Promise.create () in
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload ->
        Atomic.incr preparations;
        if Atomic.get pause_materialization && payload.Dashboard_cache.json = original then (
          if not (Eio.Promise.is_resolved entered) then Eio.Promise.resolve enter ();
          Eio.Promise.await release))
      (fun () ->
        let value = Dashboard_cache.get_or_compute key ~ttl:60. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> original)) in
        check_json "JSON fill retains the AST" original value;
        ignore (Dashboard_cache.get_or_compute_with_timeout key ~ttl:60. ~clock
          ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "JSON hit recomputed")));
        Alcotest.(check int) "JSON fill and hit perform no serialization" 0
          (Atomic.get preparations);
        Alcotest.(check bool) "payload peek does not force bytes" true
          (Option.is_none (Dashboard_cache.peek_payload key));
        let read () = Dashboard_cache.get_or_compute_payload key ~ttl:60.
          (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "payload reader recomputed JSON")) in
        Atomic.set pause_materialization true;
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve first_u (read ()));
        Eio.Time.with_timeout_exn clock 2. (fun () -> Eio.Promise.await entered);
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve second_u (read ()));
        check_json "JSON remains readable during materialization" original
          (Option.get (Dashboard_cache.peek key));
        Alcotest.(check bool) "unfinished bytes are not published" true
          (Option.is_none (Dashboard_cache.peek_payload key));
        Dashboard_cache.invalidate key;
        let replacement = `String "replacement" in
        ignore (Dashboard_cache.get_or_compute key ~ttl:60. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> replacement)));
        Eio.Promise.resolve release_u ();
        let a, b = Eio.Time.with_timeout_exn clock 2. (fun () ->
          Eio.Promise.await first, Eio.Promise.await second) in
        check_payload_consistent a;
        Alcotest.(check bool) "concurrent readers share the same payload" true (a == b);
        Alcotest.(check int) "one materialization, no replacement serialization" 1
          (Atomic.get preparations);
        check_json "detached materialization cannot restore invalidated AST" replacement
          (Option.get (Dashboard_cache.peek key));
        Alcotest.(check bool) "detached bytes cannot replace new entry" true
          (Option.is_none (Dashboard_cache.peek_payload key)) ))

let test_json_cache_nested_materialization ~clock ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "json-nested-materialization" in
  ignore (Dashboard_cache.get_or_compute key ~ttl:60. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "shared")));
  Eio.Time.with_timeout_exn clock 2. (fun () ->
    Eio.Switch.run @@ fun sw ->
    let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
    Executor_pool_ref.For_testing.with_pool pool (fun () ->
      let occupied, occupied_u = Eio.Promise.create () in
      let consult, consult_u = Eio.Promise.create () in
      let nested, nested_u = Eio.Promise.create () in
      let queued, queued_u = Eio.Promise.create () in
      let read () = Dashboard_cache.get_or_compute_payload key ~ttl:60.
        (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "shared AST recomputed")) in
      Eio.Fiber.fork ~sw (fun () ->
        let payload = Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
          Eio.Promise.resolve occupied_u ();
          Eio.Promise.await consult;
          read ()) in
        Eio.Promise.resolve nested_u payload);
      Eio.Promise.await occupied;
      (* fork runs the child immediately until its first suspension. The
         unbounded fresh-hit path reaches worker submission without yielding. *)
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve queued_u (read ()));
      Alcotest.(check bool) "outer reader waits for occupied worker" false
        (Eio.Promise.is_resolved queued);
      Eio.Promise.resolve consult_u ();
      let a = Eio.Promise.await nested in
      let b = Eio.Promise.await queued in
      Alcotest.(check bool) "nested worker and queued reader share bytes" true (a == b);
      check_payload_consistent a))

let test_json_materialization_timeout_and_cancel ~clock ~sw ~dm () =
  let run () = List.iter (fun cancel_caller ->
    Dashboard_cache.invalidate_all ();
    let key = "json-materialization-cancel" in
    let value = `String "preserved" in
    ignore (Dashboard_cache.get_or_compute key ~ttl:60. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> value)));
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload -> if payload.Dashboard_cache.json = value then Eio.Time.sleep clock 1.)
      (fun () ->
        let read () = Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60.
          ~clock ~timeout_sec:(if cancel_caller then 2. else 0.01)
          (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "materialization recomputed AST")) in
        if cancel_caller then (
          match Eio.Time.with_timeout clock 0.01 (fun () -> Ok (read ())) with
          | Error `Timeout -> ()
          | Ok _ -> Alcotest.fail "materialization ignored caller cancellation")
        else Alcotest.(check bool) "materialization observes request timeout" true
          (Dashboard_cache.is_timeout_envelope (read ()).json));
    check_json "interrupted materialization preserves AST" value
      (Option.get (Dashboard_cache.peek key));
    Alcotest.(check bool) "interrupted await publishes no bytes" true
      (Option.is_none (Dashboard_cache.peek_payload key));
    let recovered = Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60.
      ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "retry recomputed AST")) in
    check_json "later reader retries materialization" value recovered.json;
    check_payload_consistent recovered) [false; true]
  in
  Executor_pool_ref.For_testing.with_pool_option None run;
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool run

let test_json_materialization_from_native_domains ~clock () =
  Dashboard_cache.invalidate_all ();
  let key = "json-native-materialization" in
  ignore (Dashboard_cache.get_or_compute key ~ttl:60. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "native")));
  let mu = Mutex.create () and ready = Condition.create () in
  let arrived = ref 0 and finished = ref 0 in
  Dashboard_cache.For_testing.with_default_clock clock (fun () ->
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun _ ->
        Mutex.lock mu;
        incr arrived;
        Condition.broadcast ready;
        while !arrived < 2 && !finished = 0 do Condition.wait ready mu done;
        Mutex.unlock mu)
      (fun () ->
        let read () =
          Fun.protect ~finally:(fun () ->
            Mutex.lock mu;
            incr finished;
            Condition.broadcast ready;
            Mutex.unlock mu)
          (fun () ->
            try Ok (Dashboard_cache.get_or_compute_payload key ~ttl:60.
              (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "native reader recomputed AST")))
            with exn -> Error exn)
        in
        let a = Domain.spawn read in
        let b = Domain.spawn read in
        let pa = Domain.join a and pb = Domain.join b in
        match pa, pb with
        | Ok pa, Ok pb ->
            Alcotest.(check bool) "native domain readers converge on one payload" true
              (pa == pb);
            Alcotest.(check bool) "payload peek shares native winner" true
              (Option.get (Dashboard_cache.peek_payload key) == pa);
            check_payload_consistent pa
        | Error exn, _ | _, Error exn -> raise exn))

let test_json_then_compressed_execution_read ~clock () =
  let key = "task-view-followed-by-full-execution" in
  let value = `String (String.make 8192 'a') in
  let _json = Dashboard_cache.get_or_compute_with_timeout ~payload_preparation:Http_encodings
      key ~ttl:60. ~clock ~timeout_sec:3. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> value)) in
  Alcotest.(check bool) "task read did not encode the full observation" true
    (Option.is_none (Dashboard_cache.peek_payload key));
  let read_full () = Dashboard_cache.get_or_compute_payload_with_timeout ~preparation:Http_encodings
      key ~ttl:60. ~clock ~timeout_sec:3.
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "recomputed the same observation")) in
  let first = read_full () in
  List.iter (fun encoding ->
    let body, headers = Dashboard_cache.select_http_representation ~accept_encoding:(Some encoding) first in
    Alcotest.(check (option string)) "content encoding" (Some encoding) (List.assoc_opt "content-encoding" headers);
    Alcotest.(check bool) "compressed body" true (String.length body < String.length first.raw_json))
    ["gzip"; "zstd"];
  Alcotest.(check bool) "reused the prepared payload" true (first == read_full ())

let test_payload_prepared_before_publication ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "prepared-first-fill" in
  let caller = (Domain.self () :> int) in
  let observed = Atomic.make None in
  let preparations = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload ->
        Atomic.incr preparations;
        Atomic.set observed (Some (Domain.self () :> int));
        check_payload_consistent payload;
        let encoded = match payload.encoded with
          | Some encoded -> encoded
          | None -> Alcotest.fail "HTTP codecs were not prepared on the worker" in
        Alcotest.(check bool) "identity representation shares serialized bytes" true
          (encoded.identity == payload.raw_json);
        List.iter (fun encoding ->
          let body, headers = Dashboard_cache.select_http_representation
            ~accept_encoding:(Some encoding) payload in
          Alcotest.(check (option string)) "compressed representation ready before publication"
            (Some encoding) (List.assoc_opt "content-encoding" headers);
          Alcotest.(check bool) "compression reduces the published representation" true
            (String.length body < String.length payload.raw_json)) [ "gzip"; "zstd" ];
        Alcotest.(check bool) "AST is not published ahead of bytes" true
          (Option.is_none (Dashboard_cache.peek key)))
      (fun () ->
        let first = Dashboard_cache.get_or_compute_payload_with_timeout key
          ~preparation:Dashboard_cache.Http_encodings
          ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String (String.make 8192 'a'))) in
        Alcotest.(check bool) "serialization and hash complete on worker" true
          (Option.fold ~none:false ~some:((<>) caller) (Atomic.get observed));
        Executor_pool_ref.For_testing.with_pool_option None (fun () ->
          let hit = Dashboard_cache.get_or_compute_payload key ~ttl:60.
            ~preparation:Dashboard_cache.Http_encodings
            (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "hit recomputed")) in
          let peeked = Option.get (Dashboard_cache.peek_payload key) in
          Alcotest.(check bool) "hit reuses prepared bytes without a pool" true
            (first.raw_json == hit.raw_json && hit.raw_json == peeked.raw_json);
          List.iter (fun accept_encoding ->
            let first_body, _ = Dashboard_cache.select_http_representation ~accept_encoding first in
            let hit_body, _ = Dashboard_cache.select_http_representation ~accept_encoding hit in
            Alcotest.(check bool) "cache hits reuse each codec without a worker" true
              (first_body == hit_body)) [ None; Some "gzip"; Some "zstd" ];
          Alcotest.(check int) "one preparation across fill, hit and peek" 1
            (Atomic.get preparations))))

let test_seed_payload_is_prepared_before_publication ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "prepared-seed" in
  let caller = (Domain.self () :> int) in
  let observed = Atomic.make None in
  let preparations = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun _ ->
        Atomic.incr preparations;
        Atomic.set observed (Some (Domain.self () :> int));
        Alcotest.(check bool) "seed is unpublished until its bytes are ready" true
          (Option.is_none (Dashboard_cache.peek key)))
      (fun () ->
        Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "seed");
        Alcotest.(check (option int)) "small seed prepares without a worker queue"
          (Some caller) (Atomic.get observed);
        check_json "AST peek retains seed" (`String "seed")
          (Option.get (Dashboard_cache.peek key));
        let payload = Option.get (Dashboard_cache.peek_payload key) in
        check_payload_consistent payload;
        Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "ignored");
        Alcotest.(check int) "peek and existing-slot seed attempt do not serialize" 1
          (Atomic.get preparations));
    Dashboard_cache.invalidate key;
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload ->
        if payload.Dashboard_cache.json = `String "seed" then
          ignore (Dashboard_cache.get_or_compute_payload_with_timeout key
            ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "real-fill"))))
      (fun () ->
        Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "seed"));
    check_json "real fill arriving during seed preparation wins"
      (`String "real-fill") (Option.get (Dashboard_cache.peek key)))

let test_payload_swr_publishes_prepared_bytes ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "prepared-swr" in
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "old");
  let old = Option.get (Dashboard_cache.peek_payload key) in
  let prepared, prepared_u = Eio.Promise.create () in
  let release, release_u = Eio.Promise.create () in
  let caller = (Domain.self () :> int) in
  let preparations = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload ->
        Atomic.incr preparations;
        Eio.Promise.resolve prepared_u (payload, (Domain.self () :> int));
        Eio.Promise.await release)
      (fun () ->
        Fun.protect ~finally:(fun () ->
          if not (Eio.Promise.is_resolved release) then Eio.Promise.resolve release_u ())
        (fun () ->
          let immediate = Dashboard_cache.get_or_compute_payload_with_timeout key
            ~preparation:Dashboard_cache.Http_encodings
            ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "new")) in
          Alcotest.(check bool) "SWR returns existing bytes immediately" true
            (immediate.raw_json == old.raw_json);
          let next, domain = Eio.Time.with_timeout_exn clock 2.
            (fun () -> Eio.Promise.await prepared) in
          Alcotest.(check bool) "SWR serialization occurs on worker" true (domain <> caller);
          check_json "prepared result remains unpublished while owner is paused"
            old.json (Option.get (Dashboard_cache.peek key));
          Eio.Promise.resolve release_u ();
          let rec await_publication () =
            match Dashboard_cache.peek_payload key with
            | Some current when current.json = next.json -> current
            | _ -> Eio.Fiber.yield (); await_publication ()
          in
          let current = Eio.Time.with_timeout_exn clock 2. await_publication in
          check_payload_consistent current;
          Alcotest.(check bool) "SWR publishes all prepared representations atomically" true
            (Option.is_some current.encoded && current.encoded == next.encoded);
          Alcotest.(check bool) "publication retains worker-prepared byte identity" true
            (next.raw_json == current.raw_json);
          Alcotest.(check int) "first read after SWR does not prepare again" 1
            (Atomic.get preparations))))

let test_worker_seed_refresh_survives_reader_switch ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "worker-seeded-swr" in
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  let seeded = Option.get (Dashboard_cache.peek_payload key) in
  let root_domain = (Domain.self () :> int) in
  let started, started_u = Eio.Promise.create () in
  let release, release_u = Eio.Promise.create () in
  let prepared, prepared_u = Eio.Promise.create () in
  let calls = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun payload -> Eio.Promise.resolve prepared_u payload)
      (fun () ->
        Fun.protect
          ~finally:(fun () ->
            if not (Eio.Promise.is_resolved release) then Eio.Promise.resolve release_u ())
          (fun () ->
            let stale = Eio.Time.with_timeout_exn clock 2. (fun () ->
              Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
                (* The only worker is occupied by the reader while fork
                   registration is dispatched. Waiting for the refresh itself
                   here would deadlock; attaching it to reader_sw would lose
                   its independent lifetime. *)
                Eio.Switch.run (fun reader_sw ->
                  Eio_context.with_turn_switch reader_sw (fun () ->
                    Dashboard_cache.get_or_compute_payload_with_timeout key
                      ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                        Atomic.incr calls;
                        Eio.Promise.resolve started_u (Domain.self () :> int);
                        Eio.Promise.await release;
                        `String "ready")))))) in
            Alcotest.(check bool) "worker returns warming bytes before refresh finishes" true
              (stale.raw_json == seeded.raw_json);
            let compute_domain = Eio.Time.with_timeout_exn clock 2.
              (fun () -> Eio.Promise.await started) in
            Alcotest.(check bool) "refresh computation remains off the root domain" true
              (compute_domain <> root_domain);
            let concurrent = Dashboard_cache.get_or_compute_payload_with_timeout key
              ~ttl:60. ~clock ~timeout_sec:2.
              (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "in-flight refresh was duplicated")) in
            Alcotest.(check bool) "other readers retain the same stale bytes" true
              (concurrent.raw_json == seeded.raw_json);
            Eio.Promise.resolve release_u ();
            let ready = Eio.Time.with_timeout_exn clock 2.
              (fun () -> Eio.Promise.await prepared) in
            let rec await_publication () =
              match Dashboard_cache.peek_payload key with
              | Some current when current.json = `String "ready" -> current
              | _ -> Eio.Fiber.yield (); await_publication ()
            in
            let published = Eio.Time.with_timeout_exn clock 2. await_publication in
            Alcotest.(check bool) "worker refresh publishes its prepared bytes" true
              (published.raw_json == ready.raw_json);
            Alcotest.(check int) "one refresh after the worker reader exits" 1
              (Atomic.get calls);
            check_payload_consistent published)))

let test_registered_refresh_survives_reader_cancellation ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "registered-swr-reader-cancel" in
  Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
  let registered, registered_u = Eio.Promise.create () in
  let acknowledge, acknowledge_u = Eio.Promise.create () in
  let cancel_reader, cancel_reader_u = Eio.Promise.create () in
  let reader_done, reader_done_u = Eio.Promise.create () in
  let compute_started, compute_started_u = Eio.Promise.create () in
  let release_compute, release_compute_u = Eio.Promise.create () in
  let calls = Atomic.make 0 in
  let registrations = Atomic.make 0 in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  let await promise = Eio.Time.with_timeout_exn clock 2.
      (fun () -> Eio.Promise.await promise) in
  let release promise resolver =
    if not (Eio.Promise.is_resolved promise) then Eio.Promise.resolve resolver ()
  in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Dashboard_cache.For_testing.with_refresh_registered_hook
      (fun () ->
        if Atomic.fetch_and_add registrations 1 = 0 then (
          Eio.Promise.resolve registered_u ();
          Eio.Promise.await acknowledge))
      (fun () ->
        Fun.protect
          ~finally:(fun () ->
            release cancel_reader cancel_reader_u;
            release acknowledge acknowledge_u;
            release release_compute release_compute_u)
          (fun () ->
            Eio.Fiber.fork ~sw (fun () ->
              Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
                Eio.Fiber.first
                  (fun () ->
                    ignore (Dashboard_cache.get_or_compute_payload_with_timeout key
                      ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                        Atomic.incr calls;
                        Eio.Promise.resolve compute_started_u ();
                        Eio.Promise.await release_compute;
                        `String "ready"))))
                  (fun () -> Eio.Promise.await cancel_reader));
              Eio.Promise.resolve reader_done_u ());
            (* The root has forked the refresh, but its acknowledgement is
               deliberately held. Cancel the worker's actual cache call here,
               not just the main fiber awaiting an executor result. *)
            await registered;
            Eio.Promise.resolve cancel_reader_u ();
            await reader_done;
            await compute_started;
            Alcotest.(check int) "reader cancellation preserves registered Computing slot" 1
              Yojson.Safe.Util.(Dashboard_cache.stats () |> member "computing" |> to_int);
            let stale = Dashboard_cache.get_or_compute_payload_with_timeout key
              ~ttl:60. ~clock ~timeout_sec:2.
              (Pool_work.cpu ~name:__FUNCTION__ (fun () -> Alcotest.fail "cancelled reader started a duplicate refresh")) in
            check_json "other readers still receive warming while refresh runs"
              (`String "warming") stale.json;
            Alcotest.(check int) "no duplicate root registration" 1
              (Atomic.get registrations);
            Eio.Promise.resolve acknowledge_u ();
            Eio.Promise.resolve release_compute_u ();
            let rec await_publication () =
              match Dashboard_cache.peek_payload key with
              | Some payload when payload.json = `String "ready" -> payload
              | _ -> Eio.Fiber.yield (); await_publication ()
            in
            let published = Eio.Time.with_timeout_exn clock 2. await_publication in
            check_payload_consistent published;
            Alcotest.(check int) "original refresh publishes after reader cancellation" 1
              (Atomic.get calls))))

let test_payload_preparation_replacement_token ~clock () =
  Executor_pool_ref.For_testing.with_pool_option None (fun () ->
    List.iter (fun fail_preparation ->
      Dashboard_cache.invalidate_all ();
      let key = "prepared-replacement" in
      let replacement = `String "replacement" in
      let result =
        try
          Ok (Dashboard_cache.For_testing.with_payload_prepared_hook
            (fun payload ->
              if payload.Dashboard_cache.json = `String "old-owner" then (
                Dashboard_cache.invalidate key;
                Dashboard_cache.seed_stale_if_missing key ~stale_for:60. replacement;
                if fail_preparation then failwith "preparation failed"))
            (fun () -> Dashboard_cache.get_or_compute_payload_with_timeout key
              ~ttl:60. ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "old-owner"))))
        with Failure message -> Error message
      in
      (match result, fail_preparation with
       | Ok payload, false -> check_payload_consistent payload
       | Error message, true -> Alcotest.(check string) "error propagated"
           "preparation failed" message
       | _ -> Alcotest.fail "unexpected preparation result");
      check_json "old owner publication or cleanup cannot replace new slot"
        replacement (Option.get (Dashboard_cache.peek key))) [false; true])

let test_payload_preparation_timeout_and_cancel ~clock ~sw ~dm () =
  let run_cases () =
    List.iter (fun cancel_caller ->
      Dashboard_cache.invalidate_all ();
      let key = "prepared-timeout" in
      let prepare payload =
        if not (Dashboard_cache.is_timeout_envelope payload.Dashboard_cache.json)
        then Eio.Time.sleep clock 1.
      in
      Dashboard_cache.For_testing.with_payload_prepared_hook prepare (fun () ->
        let call () = Dashboard_cache.get_or_compute_payload_with_timeout key
          ~ttl:60. ~clock ~timeout_sec:(if cancel_caller then 2. else 0.01)
          (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "not-published")) in
        if cancel_caller then (
          let result = Eio.Time.with_timeout clock 0.01 (fun () -> Ok (call ())) in
          match result with
          | Error `Timeout -> ()
          | Ok _ -> Alcotest.fail "caller cancellation did not interrupt preparation")
        else (
          let result = call () in
          Alcotest.(check bool) "preparation shares compute timeout" true
            (Dashboard_cache.is_timeout_envelope result.json)));
      Alcotest.(check bool) "interrupted preparation publishes no AST" true
        (Option.is_none (Dashboard_cache.peek key));
      let recovered = Dashboard_cache.get_or_compute_payload key ~ttl:60.
        (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "recovered")) in
      check_json "cancelled owner releases its slot" (`String "recovered") recovered.json;
      check_payload_consistent recovered) [false; true]
  in
  Executor_pool_ref.For_testing.with_pool_option None run_cases;
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool run_cases

let test_seed_payload_returns_while_worker_is_occupied ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let key = "prepared-seed-busy-pool" in
  let started, started_u = Eio.Promise.create () in
  let release, release_u = Eio.Promise.create () in
  let finished, finished_u = Eio.Promise.create () in
  let pool = Eio.Executor_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool pool (fun () ->
    Eio.Fiber.fork ~sw (fun () ->
      Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
        Eio.Promise.resolve started_u ();
        Eio.Promise.await release);
      Eio.Promise.resolve finished_u ());
    Eio.Time.with_timeout_exn clock 2. (fun () -> Eio.Promise.await started);
    Fun.protect
      ~finally:(fun () ->
        Eio.Promise.resolve release_u ();
        Eio.Time.with_timeout_exn clock 2. (fun () ->
          Eio.Promise.await finished;
          Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () -> ())))
      (fun () ->
        Eio.Time.with_timeout_exn clock 0.5 (fun () ->
          Dashboard_cache.seed_stale_if_missing key ~stale_for:60. (`String "warming");
          let seeded = Option.get (Dashboard_cache.peek_payload key) in
          let result = Dashboard_cache.get_or_compute_payload_with_timeout key ~ttl:60.
            ~clock ~timeout_sec:2. (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "refreshed")) in
          check_json "warming response returns before worker capacity is released"
            (`String "warming") result.json;
          Alcotest.(check bool) "warming response reuses already prepared bytes" true
            (seeded.raw_json == result.raw_json);
          Alcotest.(check bool) "worker is still occupied when response returns" false
            (Eio.Promise.is_resolved release);
          check_payload_consistent result)))

let test_payload_preparation_timeout_retains_stale_bytes ~clock () =
  Dashboard_cache.invalidate_all ();
  Executor_pool_ref.For_testing.with_pool_option None (fun () ->
    let key = "prepared-stale-timeout" in
    let old = Dashboard_cache.get_or_compute_payload key ~ttl:(-1.)
      ~preparation:Dashboard_cache.Http_encodings
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "last-good")) in
    Alcotest.(check bool) "last-good payload includes prepared HTTP representations" true
      (Option.is_some old.encoded);
    let result = Dashboard_cache.For_testing.with_payload_prepared_hook
      (fun _ -> Eio.Time.sleep clock 1.)
      (fun () -> Dashboard_cache.get_or_compute_payload_with_timeout key
        ~preparation:Dashboard_cache.Http_encodings
        ~ttl:60. ~clock ~timeout_sec:0.01 (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "too-late"))) in
    Alcotest.(check bool) "preparation timeout returns last-good byte identity" true
      (old.raw_json == result.raw_json);
    Alcotest.(check bool) "preparation timeout returns last-good encoding identity" true
      (old.encoded == result.encoded);
    check_json "preparation timeout restores last-good AST" old.json result.json;
    let restored = Option.get (Dashboard_cache.peek_payload key) in
    Alcotest.(check bool) "restored stale entry keeps bytes and tag together" true
      (old.raw_json == restored.raw_json && old.etag == restored.etag);
    Alcotest.(check bool) "restored stale entry retains prepared encoding identity" true
      (old.encoded == restored.encoded);
    check_payload_consistent restored)

let test_nested_dashboard_cache_compute_does_not_starve ~clock ~sw ~dm () =
  Dashboard_cache.invalidate_all ();
  let pool = Domain_pool.create ~sw ~domain_count:1 dm in
  Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool)
  @@ fun () ->
  let result =
    Dashboard_cache.get_or_compute_with_timeout
      "nested-dashboard-cache-outer"
      ~ttl:60.0
      ~clock
      ~timeout_sec:0.2
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         Dashboard_cache.get_or_compute_with_timeout
           "nested-dashboard-cache-inner"
           ~ttl:60.0
           ~clock
           ~timeout_sec:0.05
           (Pool_work.cpu ~name:__FUNCTION__ (fun () -> `String "ok"))))
  in
  check_json "nested dashboard cache compute completes" (`String "ok") result

(* -- The timeout envelope has one producer and one recognizer -------------- *)

(** Every timeout path returns the same envelope and the recognizer that sits
    beside the producer accepts all of them, so no reader has to match the
    [error] string itself.

    The literal pins the value clients route on
    ([dashboard/src/api/core.ts:725] branches on
    [errorCode = "computation_timeout"]), so changing
    {!Dashboard_cache.timeout_error_code} fails here rather than at a client
    that quietly stops recognizing timeouts.

    The control is a computed payload that carries its own [error] field: it
    must stay unrecognized, or the check would swallow real data. *)
let test_timeout_envelope_recognizer ~clock () =
  Alcotest.(check string) "wire value clients route on" "computation_timeout"
    Dashboard_cache.timeout_error_code;
  Dashboard_cache.invalidate_all ();
  let slow () =
    Eio.Time.sleep clock 1.0;
    `String "never_reached"
  in
  let timed_out () =
    let payload = Dashboard_cache.get_or_compute_payload_with_timeout
      "envelope_paths" ~ttl:1.0 ~clock ~timeout_sec:0.05 (Pool_work.cpu ~name:__FUNCTION__ slow) in
    Alcotest.(check bool) "timeout and circuit envelopes carry timeout provenance" true
      (payload.origin = Dashboard_cache.Timeout);
    payload.json
  in
  let owner = timed_out () in
  Alcotest.(check string) "owner kind" "owner" (timeout_kind owner);
  Alcotest.(check bool) "owner envelope recognized" true
    (Dashboard_cache.is_timeout_envelope owner);
  for _ = 1 to 2 do
    ignore (timed_out () : Yojson.Safe.t)
  done;
  let circuit = timed_out () in
  Alcotest.(check string) "circuit kind" "circuit_open" (timeout_kind circuit);
  Alcotest.(check bool) "circuit envelope recognized" true
    (Dashboard_cache.is_timeout_envelope circuit);
  Dashboard_cache.invalidate_all ();
  let computed =
    Dashboard_cache.get_or_compute_payload "envelope_control" ~ttl:1.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      `Assoc [ ("error", `String "not_a_timeout"); ("rows", `List []) ]))
  in
  Alcotest.(check bool) "computed error fields do not change producer provenance" true
    (computed.origin = Dashboard_cache.Computed);
  Alcotest.(check bool) "computed payload is not an envelope" false
    (Dashboard_cache.is_timeout_envelope computed.json)

(* -- Harness ---------------------------------------------------------------- *)

let () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio_guard.enable ();
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let open Alcotest in
  run ~and_exit:false "Dashboard_cache"
    [
      ( "deadlock",
        [
          test_case "nested get_or_compute" `Quick test_nested_no_deadlock;
          test_case "triple nesting" `Quick test_triple_nesting;
        ] );
      ( "offload",
        [
          test_case "compute leaves the caller domain" `Quick
            (test_compute_leaves_caller_domain ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "JSON materialization shares bytes and respects invalidation" `Quick
            (test_json_cache_materialization_and_invalidation ~clock);
          test_case "JSON materialization cannot deadlock an occupied worker" `Quick
            (test_json_cache_nested_materialization ~clock
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "JSON materialization survives timeout and cancellation" `Quick
            (test_json_materialization_timeout_and_cancel ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "JSON materialization supports native domain callers" `Quick
            (test_json_materialization_from_native_domains ~clock);
          test_case "a task view followed by full execution negotiates compressed bytes" `Quick
            (test_json_then_compressed_execution_read ~clock);
          test_case "payload prepared on worker before publication" `Quick
            (test_payload_prepared_before_publication ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "seed payload is prepared before publication" `Quick
            (test_seed_payload_is_prepared_before_publication ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "SWR publishes prepared payload bytes" `Quick
            (test_payload_swr_publishes_prepared_bytes ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "worker seeded SWR survives reader switch with one worker" `Quick
            (test_worker_seed_refresh_survives_reader_switch ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "registered SWR survives reader cancellation before acknowledgement" `Quick
            (test_registered_refresh_survives_reader_cancellation ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "prepared result respects replacement token" `Quick
            (test_payload_preparation_replacement_token ~clock);
          test_case "payload preparation timeout and cancellation release slot" `Quick
            (test_payload_preparation_timeout_and_cancel ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "seed response returns while worker is occupied" `Quick
            (test_seed_payload_returns_while_worker_is_occupied ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "payload preparation timeout retains stale bytes" `Quick
            (test_payload_preparation_timeout_retains_stale_bytes ~clock);
          test_case "nested shared-pool submit does not starve" `Quick
            (test_nested_shared_pool_submission_does_not_starve ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "nested dashboard cache compute does not starve" `Quick
            (test_nested_dashboard_cache_compute_does_not_starve ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
        ] );
      ( "correctness",
        [
          test_case "cache hit" `Quick test_cache_hit;
          test_case "seed stale if missing refreshes in background" `Quick
            (test_seed_stale_if_missing_refreshes_in_background ~clock);
          test_case "seed stale from carries the previous page" `Quick
            (test_seed_stale_from_carries_the_previous_page ~clock);
          test_case "seed stale from needs an empty key and a source" `Quick
            test_seed_stale_from_needs_an_empty_key_and_a_source;
          test_case "peek returns cached value" `Quick
            test_peek_returns_cached_value;
          test_case "get_or_compute_payload returns payload with raw_json and etag" `Quick
            test_get_or_compute_payload;
          test_case "peek_payload returns cached payload" `Quick
            test_peek_payload;
          test_case "cached_surface_payload memoizes and invalidates" `Quick
            test_server_dashboard_cached_surface_payload;
          test_case "projection snapshot helper reuses actor cache" `Quick
            test_projection_snapshot_cache_reuses_actor_key;
          test_case "projection digest helper separates actors" `Quick
            test_projection_digest_cache_separates_actors;
          test_case "invalidate" `Quick test_invalidate;
          test_case "invalidate_prefix" `Quick test_invalidate_prefix;
          test_case "board write invalidates every board projection" `Quick
            test_board_write_invalidates_every_board_projection;
          test_case "task mutation invalidates every execution variant and planning" `Quick
            test_task_mutation_hook_invalidates_all_execution_variants;
          test_case "task mutation wakes health before a slow subscriber" `Quick
            (test_task_mutation_wakes_health_before_slow_subscriber ~clock);
          test_case "task mutation preserves health cancellation" `Quick
            test_task_mutation_preserves_health_cancellation;
          test_case "execution publication rises only for new bytes" `Quick
            test_execution_publication_rises_only_for_new_bytes;
          test_case "failed SSE commit does not suppress a retry" `Quick
            test_failed_broadcast_does_not_suppress_retry;
          test_case "reentrant SSE publication preserves commit order" `Quick
            test_reentrant_broadcast_tracks_commit_order;
          test_case "reentrant unchanged SSE publication is deduplicated" `Quick
            test_reentrant_unchanged_broadcast_is_deduplicated;
          test_case "concurrent failed SSE publication can be retried" `Quick
            test_concurrent_failed_broadcast_can_be_retried;
          test_case "disconnect reentry preserves latest SSE commit" `Quick
            (test_disconnect_reentry_preserves_latest_commit ~env);
          test_case "execution preparation reuse and request scope" `Quick
            test_execution_preparation_reuse_and_scope;
          test_case "execution preparation cannot undo invalidation" `Quick
            test_execution_preparation_cannot_resurrect_invalidated_snapshot;
          test_case "execution observation cannot undo invalidation" `Quick
            test_execution_observation_cannot_serve_invalidated_snapshot;
          test_case "execution observation rejects replaced source" `Quick
            test_execution_observation_cannot_serve_replaced_snapshot;
          test_case "execution preparation rejects replaced source" `Quick
            test_execution_preparation_rejects_replaced_source;
          test_case "execution preparation failure releases owner" `Quick
            test_execution_preparation_failure_releases_owner;
          test_case "stats" `Quick test_stats;
          test_case "fresh version keys remain bounded" `Quick
            test_fresh_versions_stay_within_cache_limit;
          test_case "stats detail surface" `Quick test_stats_detail_surface;
          test_case "stats empty table" `Quick test_stats_handles_empty_table;
          test_case "exception recovery" `Quick test_exception_recovery;
          test_case "invalidate_all wakes waiters" `Quick
            test_invalidate_all_wakes_waiters;
        ] );
      ( "concurrency",
        [
          test_case "stampede protection" `Quick test_stampede;
          test_case "concurrent execution polls share preparation" `Quick
            test_execution_concurrent_polls_share_preparation;
          test_case "failed execution preparation wakes waiter" `Quick
            test_execution_preparation_failure_wakes_waiter;
          test_case "runtime git cache stale-first refresh" `Quick
            (test_runtime_git_cache_returns_stale_and_refreshes ~clock);
          test_case "runtime git cache worker-domain stale hit" `Quick
            (test_runtime_git_cache_stale_worker_domain_does_not_touch_root_switch
               ~sw);
          test_case "runtime git upstream cache stale-first refresh" `Quick
            (test_runtime_git_upstream_cache_returns_stale_and_refreshes ~clock);
          test_case "runtime git probe disables optional locks" `Quick
            test_runtime_git_probe_argv_disables_optional_locks;
          test_case "runtime git probes skip an unavailable command" `Quick
            test_runtime_git_probes_skip_when_command_is_unavailable;
        ] );
      ( "timeout",
        [
          test_case "proactive refresh timeout is typed" `Quick
            test_proactive_refresh_timeout_is_typed_and_rendered_at_boundary;
          test_case "proactive refresh failure WARN throttle" `Quick
            test_proactive_refresh_failure_warn_throttle;
          test_case "proactive refresh can suppress first WARN" `Quick
            test_proactive_refresh_failure_can_suppress_first_warn;
          test_case "compute timeout is not logged as error" `Quick
            (test_compute_timeout_not_logged_as_error ~clock);
          test_case "stale preserved on timeout" `Quick
            (fun () ->
               Eio.Switch.run @@ fun sw ->
               test_stale_preserved_on_timeout ~clock ~sw ());
          test_case "expired stale restored on timeout" `Quick
            (test_expired_stale_restored_on_timeout ~clock);
          test_case "no-stale timeout returns error, not cached" `Quick
            (test_timeout_no_stale_returns_error ~clock);
          test_case "repeated no-stale timeout opens circuit" `Quick
            (test_repeated_no_stale_timeout_opens_circuit ~clock);
          test_case "waiter timeout returns error, not cached" `Quick
            (test_waiter_timeout_returns_error_not_cached ~clock);
          test_case "a seed gives way to a background timeout" `Quick
            (test_seed_gives_way_to_a_background_timeout ~clock);
          test_case "an expired seed reports an inline timeout" `Quick
            (test_expired_seed_reports_an_inline_timeout ~clock);
          test_case "a seed gives way to a background failure" `Quick
            (test_seed_gives_way_to_a_background_failure ~clock);
          test_case "a compute that raises Cancelled fails the read" `Quick
            (test_a_compute_that_raises_cancelled_fails_the_read ~clock ~sw
               ~dm:(Eio.Stdenv.domain_mgr env));
          test_case "timeout envelope producer and recognizer agree" `Quick
            (test_timeout_envelope_recognizer ~clock);
        ] );
    ]
