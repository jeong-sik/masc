let compare_results () =
  let cases = Alcotest.(result (list int) int) in
  let check items stop =
    let called = ref [] in
    let convert item =
      called := item :: !called;
      if item = stop then Error item else Ok (-item) in
    let actual = Masc_result_list.map convert items in
    let failed = List.mem stop items in
    let expected = if failed then Error stop else Ok (List.map Int.neg items) in
    Alcotest.check cases "value" expected actual;
    let visited = if failed then List.take (stop + 1) items else items in
    Alcotest.(check (list int)) "call order" visited (List.rev !called) in
  List.iter (fun items ->
    List.iter (check items) [-1; 0; 1; 2; 3; 4]) [ []; [0]; [0; 1]; [0; 1; 2; 3; 4] ]

let nested_failure () =
  let convert item =
    Masc_result_list.map (fun n -> if n = 2 then Error "inner" else Ok n) [item; item + 1] in
  Alcotest.(check (result (list (list int)) string)) "inner error"
    (Error "inner") (Masc_result_list.map convert [0; 1; 2])

let caller_exception () =
  let exception Interrupted in
  Alcotest.check_raises "propagated" Interrupted (fun () ->
    ignore (Masc_result_list.map (fun x -> if x then raise Interrupted else Ok x) [false; true]))

let validate_in_order () =
  let seen = ref [] in
  let consume x =
    seen := x :: !seen;
    if x < 0 then Error x else Ok x in
  Alcotest.(check (result unit int)) "first refusal" (Error (-1))
    (Masc_result_list.iter consume [ 1; 2; -1; -2 ]);
  Alcotest.(check (list int)) "no write after the failure" [ 1; 2; -1 ] (List.rev !seen);
  Alcotest.(check (result unit int)) "all accepted" (Ok ()) (Masc_result_list.iter consume [ 1; 2 ])

let () =
  Alcotest.run "fallible list traversal"
    [ "map", [
        Alcotest.test_case "ordered prefix through first error" `Quick compare_results;
        Alcotest.test_case "discard values without losing order" `Quick validate_in_order;
        Alcotest.test_case "nested failure" `Quick nested_failure;
        Alcotest.test_case "caller exception" `Quick caller_exception;
      ] ]
