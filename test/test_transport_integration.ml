(** Transport Integration Tests

    Verifies cross-layer event flow without starting a full HTTP server:
    1. Dead external subscribers are dropped on the next broadcast *)

(* ============================================================
   1. Dead External Subscriber Removal
   ============================================================ *)

let test_dead_subscriber_auto_removed () =
  Eio_main.run (fun _env ->
    let alive = ref true in
    let received = ref 0 in
    let sub_id = "integration-test-dead" in
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id:sub_id
      ~is_alive:(fun () -> !alive)
      ~callback:(fun _ev -> incr received)
      ();
    (* First broadcast: subscriber is alive *)
    Masc.Sse.broadcast ~about:Masc.Sse.About.Workspace (`Assoc [("n", `Int 1)]);
    Alcotest.(check int) "received while alive" 1 !received;
    (* Kill the subscriber *)
    alive := false;
    (* Second broadcast: subscriber should be auto-removed *)
    Masc.Sse.broadcast ~about:Masc.Sse.About.Workspace (`Assoc [("n", `Int 2)]);
    Alcotest.(check int) "not received after death" 1 !received;
    (* Verify it was removed from registry *)
    let count_before = Masc.Sse.external_subscriber_count () in
    Masc.Sse.unsubscribe_external sub_id; (* no-op if already removed *)
    let count_after = Masc.Sse.external_subscriber_count () in
    Alcotest.(check int) "no change from redundant unsub" count_before count_after)

let () =
  Alcotest.run "Transport Integration" [
    ("auto_cleanup", [
      Alcotest.test_case "dead subscriber auto-removed" `Quick
        test_dead_subscriber_auto_removed;
    ]);
  ]
