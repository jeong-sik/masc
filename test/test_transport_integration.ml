(** Transport Integration Tests

    Verifies cross-layer event flow without starting a full HTTP server:
    1. SSE broadcast → WebSocket sessions (via external subscriber)
    2. Dead external subscribers are dropped on the next broadcast
    3. Transport enum consistency across modules *)

(* ============================================================
   1. WebSocket ← SSE Broadcast Integration
   ============================================================ *)

let test_ws_external_subscriber_receives_broadcast () =
  Eio_main.run (fun _env ->
    (* Simulate what server_mcp_transport_ws does: register as
       external subscriber and capture events *)
    let received = ref [] in
    let sub_id = "integration-test-ws" in
    Masc.Sse.subscribe_external ~id:sub_id
      ~callback:(fun (ev : Masc.Sse.external_event) ->
        received := ev.Masc.Sse.ext_frame :: !received) ();
    Masc.Sse.broadcast (`Assoc [("type", `String "ws_test")]);
    Alcotest.(check int) "ws received 1" 1 (List.length !received);
    let event = List.hd !received in
    Alcotest.(check bool) "contains ws_test data"
      true (try let _ = Str.search_forward
        (Str.regexp_string "ws_test") event 0 in true
            with Not_found -> false);
    Masc.Sse.unsubscribe_external sub_id)

(* Descendant of the #10194 regression test.  That bug was the WS transport
   feeding a whole SSE-formatted string into [Yojson.Safe.from_string], which
   silently returned None in production while unit tests passed because they
   fed pure JSON.  The frame parse is gone — the bus now hands the broadcast
   value over directly — so the wire-format trap it guarded cannot recur.

   What still needs guarding is the property that test was really about: what a
   WS session derives from a *real* [Sse.broadcast] must be the right dashboard
   event.  This fires an actual broadcast and asserts on the derivation, so a
   future change to either side of the bus contract fails here. *)
let test_ws_derives_dashboard_event_from_real_broadcast () =
  Eio_main.run (fun _env ->
    let sub_id = "integration-test-ws-derive" in
    let captured = ref None in
    Masc.Sse.subscribe_external ~id:sub_id
      ~callback:(fun (ev : Masc.Sse.external_event) -> captured := Some ev)
      ();
    Masc.Sse.broadcast
      (`Assoc [
        ("type", `String "execution_snapshot");
        ("payload", `Assoc [("keepers", `Int 4)]);
      ]);
    Masc.Sse.unsubscribe_external sub_id;
    match !captured with
    | None -> Alcotest.fail "callback never fired"
    | Some ev ->
        (* The frame still reaches subscribers that forward it verbatim. *)
        Alcotest.(check bool) "frame is still carried"
          true
          (String.length ev.Masc.Sse.ext_frame > 0);
        match Server_mcp_transport_ws.dashboard_event_of_external ev with
        | None ->
            Alcotest.fail
              "derivation returned None on a real broadcast"
        | Some parsed ->
            Alcotest.(check string) "event_type extracted"
              "execution_snapshot" parsed.event_type;
            Alcotest.(check (option string))
              "execution_snapshot maps to execution slice"
              (Some "execution") parsed.slice;
            Alcotest.(check bool) "delta carries the bus emission time"
              true
              (parsed.broadcast_ts = ev.Masc.Sse.ext_emitted_at))

(* ============================================================
   2. Dead External Subscriber Removal
   ============================================================ *)

let test_dead_subscriber_auto_removed () =
  Eio_main.run (fun _env ->
    let alive = ref true in
    let received = ref 0 in
    let sub_id = "integration-test-dead" in
    Masc.Sse.subscribe_external ~id:sub_id
      ~is_alive:(fun () -> !alive)
      ~callback:(fun _ev -> incr received)
      ();
    (* First broadcast: subscriber is alive *)
    Masc.Sse.broadcast (`Assoc [("n", `Int 1)]);
    Alcotest.(check int) "received while alive" 1 !received;
    (* Kill the subscriber *)
    alive := false;
    (* Second broadcast: subscriber should be auto-removed *)
    Masc.Sse.broadcast (`Assoc [("n", `Int 2)]);
    Alcotest.(check int) "not received after death" 1 !received;
    (* Verify it was removed from registry *)
    let count_before = Masc.Sse.external_subscriber_count () in
    Masc.Sse.unsubscribe_external sub_id; (* no-op if already removed *)
    let count_after = Masc.Sse.external_subscriber_count () in
    Alcotest.(check int) "no change from redundant unsub" count_before count_after)

(* ============================================================
   3. Transport Enum Consistency
   ============================================================ *)

let test_agent_transport_all_variants () =
  let module At = Masc_grpc_transport in
  let all = [At.Http; At.Grpc; At.Ws; At.Local] in
  List.iter (fun t ->
    let s = At.to_string t in
    Alcotest.(check bool) (Printf.sprintf "%s non-empty" s)
      true (String.length s > 0)
  ) all

let () =
  Alcotest.run "Transport Integration" [
    ("ws_sse", [
      Alcotest.test_case "broadcast reaches WS subscriber" `Quick
        test_ws_external_subscriber_receives_broadcast;
      Alcotest.test_case "parse handles real broadcast wire format" `Quick
        test_ws_derives_dashboard_event_from_real_broadcast;
    ]);
    ("auto_cleanup", [
      Alcotest.test_case "dead subscriber auto-removed" `Quick
        test_dead_subscriber_auto_removed;
    ]);
    ("transport_enum", [
      Alcotest.test_case "all agent transport variants" `Quick
        test_agent_transport_all_variants;
    ]);
  ]
