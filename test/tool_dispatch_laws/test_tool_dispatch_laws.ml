open Alcotest
open Tool_dispatch_laws

let outcome_to_string = function
  | Outcome_handled -> "Outcome_handled"
  | Outcome_no_handler -> "Outcome_no_handler"

let surface_to_string = function
  | Surface_mcp -> "Surface_mcp"
  | Surface_keeper -> "Surface_keeper"
  | Surface_internal -> "Surface_internal"

let outcome_t =
  testable (fun ppf x -> Format.pp_print_string ppf (outcome_to_string x)) ( = )

let surface_t =
  testable (fun ppf x -> Format.pp_print_string ppf (surface_to_string x)) ( = )

let test_enumerations () =
  check int "all_dispatch_outcomes length" 2 (List.length all_dispatch_outcomes);
  check (list outcome_t) "all_dispatch_outcomes order"
    [ Outcome_handled; Outcome_no_handler ]
    all_dispatch_outcomes;
  check int "all_tool_surfaces length" 3 (List.length all_tool_surfaces);
  check (list surface_t) "all_tool_surfaces order"
    [ Surface_mcp; Surface_keeper; Surface_internal ]
    all_tool_surfaces;
  let samples = sample_pre_hook_decisions 42 "denied" in
  check int "sample_pre_hook_decisions length" 3 (List.length samples);
  check bool "contains Hook_pass" true (List.mem Hook_pass samples);
  check bool "contains Hook_proceed" true (List.mem (Hook_proceed 42) samples);
  check bool "contains Hook_reject" true (List.mem (Hook_reject "denied") samples)

let test_outcome_of_option () =
  check outcome_t "Some int" Outcome_handled (outcome_of_option (Some 1));
  check outcome_t "Some string" Outcome_handled (outcome_of_option (Some "err"));
  check outcome_t "None" Outcome_no_handler (outcome_of_option None);
  let produced = [ outcome_of_option (Some ()); outcome_of_option None ] in
  List.iter
    (fun arm ->
      check bool
        (Printf.sprintf "%s reachable" (outcome_to_string arm))
        true
        (List.mem arm produced))
    all_dispatch_outcomes

let test_classify_tool_surface_truth_table () =
  check surface_t "(true, true) -> mcp priority"
    Surface_mcp (classify_tool_surface true true);
  check surface_t "(true, false) -> mcp"
    Surface_mcp (classify_tool_surface true false);
  check surface_t "(false, true) -> keeper"
    Surface_keeper (classify_tool_surface false true);
  check surface_t "(false, false) -> internal"
    Surface_internal (classify_tool_surface false false)

type hook_op =
  | Op_pass
  | Op_proceed_add of int
  | Op_proceed_mul of int
  | Op_reject of string

let ref_chain hooks a0 =
  let rec go acc count = function
    | [] -> (None, acc, count)
    | op :: rest ->
      let count' = count + 1 in
      (match op with
       | Op_pass -> go acc count' rest
       | Op_proceed_add d -> go (acc + d) count' rest
       | Op_proceed_mul m -> go (acc * m) count' rest
       | Op_reject e -> (Some e, acc, count'))
  in
  go a0 0 hooks

let test_pre_hook_chain_exhaustive_81 () =
  let choices idx =
    [ Op_pass
    ; (if idx mod 2 = 0 then Op_proceed_add (10 + idx) else Op_proceed_mul 2)
    ; Op_reject (Printf.sprintf "rej_%d" idx)
    ]
  in
  let total = ref 0 in
  List.iter (fun h0 ->
    List.iter (fun h1 ->
      List.iter (fun h2 ->
        List.iter (fun h3 ->
          incr total;
          let hooks = [ h0; h1; h2; h3 ] in
          let calls = ref 0 in
          let eval op arg =
            incr calls;
            match op with
            | Op_pass -> Hook_pass
            | Op_proceed_add d -> Hook_proceed (arg + d)
            | Op_proceed_mul m -> Hook_proceed (arg * m)
            | Op_reject e -> Hook_reject e
          in
          let init_arg = 3 in
          let actual = run_pre_hook_chain eval init_arg hooks in
          let exp_err, exp_arg, exp_calls = ref_chain hooks init_arg in
          check (pair (option string) int) "chain result matches reference"
            (exp_err, exp_arg) actual;
          check int "short-circuit stops calling suffix hooks" exp_calls !calls;
          (* Composition law over split at index 2 *)
          let eval_pure op arg =
            match op with
            | Op_pass -> Hook_pass
            | Op_proceed_add d -> Hook_proceed (arg + d)
            | Op_proceed_mul m -> Hook_proceed (arg * m)
            | Op_reject e -> Hook_reject e
          in
          let p1 = [ h0; h1 ] in
          let p2 = [ h2; h3 ] in
          let composed =
            match run_pre_hook_chain eval_pure init_arg p1 with
            | (Some _, _) as stopped -> stopped
            | (None, mid) -> run_pre_hook_chain eval_pure mid p2
          in
          check (pair (option string) int) "app composition law" composed actual)
          (choices 3))
        (choices 2))
      (choices 1))
    (choices 0);
  check int "checked all 3^4 = 81 4-hook chains" 81 !total

let test_execute_dispatch_core_matrix () =
  let eval op arg =
    match op with
    | Op_pass -> Hook_pass
    | Op_proceed_add d -> Hook_proceed (arg + d)
    | Op_proceed_mul m -> Hook_proceed (arg * m)
    | Op_reject e -> Hook_reject e
  in
  let chains =
    [ ("empty", [])
    ; ("all_pass", [ Op_pass; Op_pass ])
    ; ("coerce", [ Op_proceed_add 5; Op_proceed_mul 3 ])
    ; ("reject_first", [ Op_reject "early"; Op_proceed_add 99 ])
    ; ("coerce_then_reject", [ Op_proceed_add 5; Op_reject "late"; Op_proceed_mul 7 ])
    ]
  in
  List.iter
    (fun (label, hooks) ->
      let pre_err, pre_arg, _ = ref_chain hooks 2 in
      (* Case 1: handler = None *)
      let r_none, out_none = execute_dispatch_core eval hooks 2 None in
      (match pre_err with
       | Some err ->
         check (option string) (label ^ "/none res") (Some err) r_none;
         check outcome_t (label ^ "/none outcome") Outcome_handled out_none
       | None ->
         check (option string) (label ^ "/none res") None r_none;
         check outcome_t (label ^ "/none outcome") Outcome_no_handler out_none);
      (* Case 2: handler = Some f (tracks invocation count) *)
      let handler_calls = ref 0 in
      let seen_arg = ref (-1) in
      let handler a =
        incr handler_calls;
        seen_arg := a;
        Printf.sprintf "ok:%d" a
      in
      let r_some, out_some = execute_dispatch_core eval hooks 2 (Some handler) in
      (match pre_err with
       | Some err ->
         check int (label ^ "/reject skips handler") 0 !handler_calls;
         check (option string) (label ^ "/some res") (Some err) r_some;
         check outcome_t (label ^ "/some outcome") Outcome_handled out_some
       | None ->
         check int (label ^ "/pass runs handler once") 1 !handler_calls;
         check int (label ^ "/handler receives coerced arg") pre_arg !seen_arg;
         check (option string) (label ^ "/some res")
           (Some (Printf.sprintf "ok:%d" pre_arg)) r_some;
         check outcome_t (label ^ "/some outcome") Outcome_handled out_some))
    chains

let test_response_stop_execution_partition () =
  check int "all response stop classes" 12 (List.length all_response_stop_classes);
  check int "response stop classes are distinct" 12
    (List.length (List.sort_uniq compare all_response_stop_classes));
  List.iter
    (fun stop ->
       check bool "only Stop_tool_use executes"
         (stop = Stop_tool_use)
         (tool_execution_admitted stop))
    all_response_stop_classes

let () =
  run "Tool_dispatch_laws"
    [ ( "extracted-laws"
      , [ test_case "enumerations" `Quick test_enumerations
        ; test_case "outcome_of_option" `Quick test_outcome_of_option
        ; test_case "classify_tool_surface_truth_table" `Quick
            test_classify_tool_surface_truth_table
        ; test_case "pre_hook_chain_exhaustive_81" `Quick
            test_pre_hook_chain_exhaustive_81
        ; test_case "execute_dispatch_core_matrix" `Quick
            test_execute_dispatch_core_matrix
        ; test_case "response_stop_execution_partition" `Quick
            test_response_stop_execution_partition
        ] )
    ]
