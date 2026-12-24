open Alcotest
open Runtime_concurrency_laws

let switch_resolution_to_string = function
  | Sr_turn_switch -> "Sr_turn_switch"
  | Sr_root_switch -> "Sr_root_switch"
  | Sr_no_switch -> "Sr_no_switch"

let switch_resolution_t =
  testable
    (fun ppf x -> Format.pp_print_string ppf (switch_resolution_to_string x))
    ( = )

let rec is_nodup = function
  | [] -> true
  | x :: xs -> (not (List.mem x xs)) && is_nodup xs

let test_enumerations () =
  check int "all_switch_resolutions length" 3
    (List.length all_switch_resolutions);
  check (list switch_resolution_t) "all_switch_resolutions order"
    [ Sr_turn_switch; Sr_root_switch; Sr_no_switch ]
    all_switch_resolutions;
  check bool "all_switch_resolutions nodup" true
    (is_nodup all_switch_resolutions)

let test_switch_resolution () =
  check switch_resolution_t "(true, true) -> turn" Sr_turn_switch
    (resolve_switch_source true true);
  check switch_resolution_t "(true, false) -> turn" Sr_turn_switch
    (resolve_switch_source true false);
  check switch_resolution_t "(false, true) -> root" Sr_root_switch
    (resolve_switch_source false true);
  check switch_resolution_t "(false, false) -> none" Sr_no_switch
    (resolve_switch_source false false);

  let calls = ref 0 in
  let read_root () =
    incr calls;
    Some "root"
  in
  check (option string) "Some turn skips root thunk" (Some "turn")
    (resolve_switch_lazy (Some "turn") read_root);
  check int "read_root call count stays 0" 0 !calls;

  check (option string) "None evaluates root thunk" (Some "root")
    (resolve_switch_lazy None read_root);
  check int "read_root call count is 1" 1 !calls;

  let none_calls = ref 0 in
  let read_none () =
    incr none_calls;
    None
  in
  check (option string) "None with absent root returns None" None
    (resolve_switch_lazy None read_none);
  check int "read_none call count is 1" 1 !none_calls

let test_publish_while_current () =
  check (option string) "the current worker publishes" (Some "result")
    (publish_while_current true "result");
  check (option string) "a superseded worker publishes nothing" None
    (publish_while_current false "result")

let () =
  run "Runtime_concurrency_laws"
    [
      ("enumerations", [ test_case "complete and nodup" `Quick test_enumerations ]);
      ("switch", [ test_case "source and lazy fallback" `Quick test_switch_resolution ]);
      ("publication", [ test_case "only while current" `Quick test_publish_while_current ]);
    ]
