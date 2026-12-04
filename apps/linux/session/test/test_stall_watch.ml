open Masc_desktop_session

let reading =
  Alcotest.testable
    (fun ppf -> function
      | Stall_watch.Running -> Format.pp_print_string ppf "Running"
      | Stalled quiet -> Format.fprintf ppf "Stalled %.1f" quiet
      | Recovered length -> Format.fprintf ppf "Recovered %.1f" length)
    ( = )

(* A monotonic time this many seconds after an origin. *)
let at seconds = Mtime.of_uint64_ns (Int64.of_float (seconds *. 1e9))

let one_stall () =
  let t = Stall_watch.create ~now:(at 0.) ~limit_ms:2000 in
  Stall_watch.beat t ~now:(at 1.);
  Alcotest.check reading "beating" Running (Stall_watch.check t ~now:(at 2.5));
  Alcotest.check reading "past the limit" (Stalled 3.) (Stall_watch.check t ~now:(at 4.));
  Alcotest.check reading "said once" Running (Stall_watch.check t ~now:(at 9.));
  Stall_watch.beat t ~now:(at 10.);
  Alcotest.check reading "a beat ends it" (Recovered 9.) (Stall_watch.check t ~now:(at 10.1));
  Alcotest.check reading "running again" Running (Stall_watch.check t ~now:(at 10.2))

(* A beat read after [now] is no quiet time, and a closing window's
   silence is not a stall. *)
let beat_after_now_and_stop () =
  let t = Stall_watch.create ~now:(at 0.) ~limit_ms:2000 in
  Stall_watch.beat t ~now:(at 5.);
  Alcotest.check reading "a later beat" Running (Stall_watch.check t ~now:(at 4.9));
  Stall_watch.stop t;
  Alcotest.check reading "stopped" Running (Stall_watch.check t ~now:(at 60.))

let () =
  Alcotest.run "stall_watch"
    [
      ( "watch",
        [
          Alcotest.test_case "one stall" `Quick one_stall;
          Alcotest.test_case "a beat after now, and stop" `Quick beat_after_now_and_stop;
        ] );
    ]
