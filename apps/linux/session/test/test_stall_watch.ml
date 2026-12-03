open Masc_desktop_session

let reading =
  Alcotest.testable
    (fun ppf -> function
      | Stall_watch.Running -> Format.pp_print_string ppf "Running"
      | Stalled quiet -> Format.fprintf ppf "Stalled %.1f" quiet
      | Recovered length -> Format.fprintf ppf "Recovered %.1f" length)
    ( = )

let one_stall () =
  let t = Stall_watch.create ~now:0. ~limit_s:2. in
  Stall_watch.beat t ~now:1.;
  Alcotest.check reading "beating" Running (Stall_watch.check t ~now:2.5);
  Alcotest.check reading "past the limit" (Stalled 3.) (Stall_watch.check t ~now:4.);
  Alcotest.check reading "said once" Running (Stall_watch.check t ~now:9.);
  Stall_watch.beat t ~now:10.;
  Alcotest.check reading "a beat ends it" (Recovered 9.) (Stall_watch.check t ~now:10.1);
  Alcotest.check reading "running again" Running (Stall_watch.check t ~now:10.2)

let () = Alcotest.run "stall_watch" [ ("watch", [ Alcotest.test_case "one stall" `Quick one_stall ]) ]
