let test_silent_outcomes () =
  let calls = ref 0 in
  Telemetry_observe.observe_silent ~kind:"test" (fun () -> incr calls);
  Telemetry_observe.observe_silent ~kind:"test" (fun () -> incr calls; failwith "silent failure");
  Alcotest.(check int) "both callbacks ran" 2 !calls;
  let cancel = Eio.Cancel.Cancelled (Failure "cancel silent operation") in
  Alcotest.check_raises "cancellation escapes" cancel
    (fun () -> Telemetry_observe.observe_silent ~kind:"test" (fun () -> raise cancel))

let () =
  Alcotest.run "telemetry_observe"
    [ "outcomes", [ Alcotest.test_case "silent" `Quick test_silent_outcomes ] ]
