open Alcotest

module Recovery = Masc.Keeper_turn_driver_try_provider
module Http = Llm_provider.Http_client

let network kind = Agent_core.Error.Api (Agent_core.Retry.NetworkError {kind; message="fixture"})

let test_lost_connection_reconnects () =
  List.iter (fun kind ->
    let observed = ref [] in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> true)
      ~attempt:(fun () -> Error (network kind), None, "failed")
      ~on_reconnect:(fun value -> observed := value :: !observed)
      ~reconnect:(fun () -> Ok "done", Some "fresh checkpoint", "fresh usage") () in
    check bool "fresh response, checkpoint and usage survive" true
      (result = (Ok "done", Some "fresh checkpoint", "fresh usage"));
    check bool "the exact transport cause is observed" true (!observed = [kind]))
    [Http.Connection_reset; End_of_file; Timeout; Unreachable]
;;

let test_progress_fences_reconnect () =
  let failed = Error (network Http.End_of_file), Some "saved progress", "usage" in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> false)
    ~attempt:(fun () -> failed)
    ~on_reconnect:(fun _ -> fail "progress cannot reconnect")
    ~reconnect:(fun () -> fail "saved tools cannot be replayed") () in
  check bool "failure and its saved progress remain unchanged" true (result == failed)
;;

let test_non_connection_failures_remain () =
  let errors = List.map network
    [Http.Connection_refused; Dns_failure; Tls_error; Local_resource_exhaustion; Unknown]
    @ [Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="fixture"; detail="fixture"})] in
  List.iter (fun error ->
    let failed = Error error, None, () in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> fail "not a lost connection")
      ~attempt:(fun () -> failed)
      ~on_reconnect:(fun _ -> fail "not a lost connection")
      ~reconnect:(fun () -> fail "not a lost connection") () in
    check bool "unrelated failure is returned unchanged" true (result == failed)) errors
;;

(* RFC #52028 §2.3: a connection that never opened was not a reused one the
   peer closed, so a fresh connection is not its remedy even when the
   handshake ended on End_of_file or a reset; the walk moves on instead. *)
let connect_failed kind =
  Agent_core.Error.Api (Agent_core.Retry.Connect_failed {kind; message="fixture"})

let test_connect_failed_does_not_reconnect () =
  List.iter (fun kind ->
    let failed = Error (connect_failed kind), None, () in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> fail "a connection that never opened")
      ~attempt:(fun () -> failed)
      ~on_reconnect:(fun _ -> fail "a connection that never opened")
      ~reconnect:(fun () -> fail "a connection that never opened") () in
    check bool "the connect failure is returned unchanged" true (result == failed))
    [Http.End_of_file; Connection_reset; Tls_error; Connection_refused]
;;

let test_fresh_failure_is_not_replayed () =
  let reconnects = ref 0 in
  let fresh_failure = Error (network Http.Connection_reset), Some "fresh state", "usage" in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> true)
    ~attempt:(fun () -> Error (network Http.End_of_file), None, "old usage")
    ~on_reconnect:(fun _ -> incr reconnects)
    ~reconnect:(fun () -> fresh_failure) () in
  check int "one transport transition, without another loop" 1 !reconnects;
  check bool "the fresh failure and its state survive" true (result == fresh_failure)
;;

let test_progress_during_request_revokes_reconnect () =
  let authorized = ref true in
  let failed = Error (network Http.End_of_file), None, () in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> !authorized)
    ~attempt:(fun () -> authorized := false; failed)
    ~on_reconnect:(fun _ -> fail "stream/checkpoint progress already revoked recovery")
    ~reconnect:(fun () -> fail "the initial permission is no longer current") () in
  check bool "authority is checked after the failed request" true (result == failed)
;;

let () = run "keeper provider connection recovery"
  ["connection recovery", [
    test_case "a lost connection reconnects" `Quick test_lost_connection_reconnects;
    test_case "checkpoint/effect authority fences reconnect" `Quick test_progress_fences_reconnect;
    test_case "unrelated failures remain" `Quick test_non_connection_failures_remain;
    test_case "a connection that never opened does not reconnect" `Quick test_connect_failed_does_not_reconnect;
    test_case "fresh failure returns directly" `Quick test_fresh_failure_is_not_replayed;
    test_case "progress during the request revokes reconnect" `Quick test_progress_during_request_revokes_reconnect;
  ]]
