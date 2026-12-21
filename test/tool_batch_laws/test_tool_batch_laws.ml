open Alcotest
open Tool_batch_laws

let conflict left right = String.equal left right

let resource_scopes name =
  match name with
  | "parent" -> Some [ "parent" ]
  | "descendant" -> Some [ "parent"; "descendant"; "other" ]
  | "other" -> Some [ "other" ]
  | "sibling" -> Some [ "sibling" ]
  | "scoped" -> Some [ "scoped" ]
  | "plain" | "serial" | "terminal" -> None
  | _ -> None
;;

let execution_mode_of name = if String.equal name "serial" || String.equal name "terminal" then Serial else Concurrent
let terminal name = String.equal name "terminal"

let assert_limit_member label limits =
  match effective_limit limits with
  | Some chosen -> check bool (label ^ " result is a declared member") true
      (List.mem (Some chosen) limits)
  | None -> fail (label ^ " unexpectedly has no declared limit")
;;

let test_effective_limit () =
  check (option int) "empty" None (effective_limit []);
  check (option int) "all undeclared" None (effective_limit [ None; None ]);
  check (option int) "minimum declared" (Some 2)
    (effective_limit [ None; Some 4; Some 2; None ]);
  check (option int) "minimum is order independent" (Some 1)
    (effective_limit [ Some 2; Some 4; Some 1 ]);
  check (option int) "large declared limits do not recurse by value" (Some max_int)
    (effective_limit [ Some max_int; Some max_int ]);
  assert_limit_member "mixed declarations" [ None; Some 4; Some 2; None ];
  assert_limit_member "duplicate declarations" [ Some 2; Some 2; Some 1 ];
  assert_limit_member "None around a declaration" [ None; Some 7; None ]
;;

let test_scoped_group_dag_and_offsets () =
  let group =
    build_scoped_group conflict
      [ "parent", [ "parent" ]
      ; "descendant", [ "parent"; "descendant"; "other" ]
      ; "other", [ "other" ]
      ; "sibling", [ "sibling" ]
      ]
  in
  match group.nodes with
  | [ parent; descendant; other; sibling ] ->
    check int "parent index" 0 parent.local_index;
    check int "descendant index" 1 descendant.local_index;
    check int "other index" 2 other.local_index;
    check int "sibling index" 3 sibling.local_index;
    check (list int) "root has no predecessor" [] parent.predecessors;
    check (list int) "ancestor predecessor" [ 0 ] descendant.predecessors;
    check (list int) "transitive predecessor" [ 1 ] other.predecessors;
    check (list int) "disjoint root has no predecessor" [] sibling.predecessors;
    check (list int) "wave offsets" [ 0; 1; 2; 0 ]
      (List.map (fun (node : (string, string) scoped_node) -> node.batch_offset) group.nodes);
    check (list (pair int int)) "wave sizes are metadata, not a limit"
      [ 0, 2; 1, 1; 2, 1 ] (compute_batch_sizes group.nodes);
    check (list string) "values retain provider order"
      [ "parent"; "descendant"; "other"; "sibling" ]
      (List.map (fun (node : (string, string) scoped_node) -> node.value) group.nodes)
  | _ -> fail "expected four scoped nodes"
;;

let test_ordered_asymmetric_conflicts () =
  (* Reversing the accumulator must reverse neither the claim arguments
     nor the final order of predecessor indices. *)
  let group = build_scoped_group (fun (left : int) right -> left < right)
      ["first", [4]; "middle", [2]; "empty", []; "last", [1; 5]] in
  match group.nodes with
  | [first; middle; empty; last] ->
    List.iter (fun node -> check (list int) "no earlier smaller claim" [] node.predecessors)
      [first;middle;empty];
    check (list int) "all earlier conflicts in provider order" [0;1] last.predecessors;
    check int "one successor wave" 1 last.batch_offset
  | _ -> fail "ordered graph lost a call"
;;

let test_indexed_graph () =
  let check_plan ~conflict ~publish ~request calls =
    let expected = build_scoped_group conflict calls in
    let indexed = build_indexed_group conflict publish request calls in
    let describe node =
      (node.local_index, node.value, node.node_scopes),
      (node.predecessors, node.batch_offset)
    in
    check (list (pair (triple int string (list int)) (pair (list int) int)))
      "all edges, coordinates and original claims in provider order"
      (List.map describe expected.nodes) (List.map describe indexed.nodes);
    check (list (pair int int)) "wave membership" expected.batch_sizes indexed.batch_sizes
  in
  let calls =
    [ "both", [ 1; 2; 1 ]
    ; "right", [ 2 ]
    ; "overestimate", [ 8 ]
    ; "empty", []
    ; "left", [ 1 ]
    ; "join", [ 2; 1; 2 ]
    ; "after", [ 3; 2; 1 ]
    ]
  in
  let keys n = [ n; n ] in
  check_plan ~conflict:Int.equal ~publish:keys ~request:keys calls;
  let colliding _ = [ 0 ] in
  check_plan ~conflict:Int.equal ~publish:colliding ~request:colliding calls;
  check_plan ~conflict:(fun earlier current -> earlier + 1 = current)
    ~publish:(fun n -> [ n + 1 ]) ~request:keys calls
;;

let test_fan_in () =
  let earlier = [ 3; 1; 4; 2; 6; 5; 7; 8; 9; 10; 11 ] in
  let inputs = List.map (fun n -> n, [ n ]) earlier in
  let keys n = [ n ] in
  let indices = List.mapi (fun i _ -> i) earlier in
  let check_join requested =
    let group = build_indexed_group Int.equal keys keys (inputs @ [ 0, requested ]) in
    match List.rev group.nodes with
    | [] -> fail "join is missing"
    | join :: _ ->
      check (list int) "join waits for each producer once" indices join.predecessors;
      check (list (pair int int)) "join has its own wave"
        [ 0, List.length earlier; 1, 1 ] group.batch_sizes
  in
  check_join earlier;
  check_join (List.rev earlier);
  check_join (0 :: List.rev_append earlier earlier);
  check_join (List.concat_map (fun key -> [ key; 0; key ]) earlier);
  let shared = List.map (fun n -> n, [ 0 ]) earlier in
  let repeated = List.map (fun _ -> 0) earlier in
  let joined = build_indexed_group Int.equal keys keys (shared @ [ 0, repeated ]) in
  match List.rev joined.nodes with
  | join :: _ -> check (list int) "a repeated subscription retains all writers" indices join.predecessors
  | [] -> fail "repeated subscription lost the last call"
;;

let test_resource_plan () =
  let open Resource in
  let model =
    { writes = (fun (access, _, _) -> match access with Read -> false | Write -> true)
    ; occupied = (fun (_, id, _) -> id)
    ; ancestors = (fun (_, _, parents) -> parents)
    ; same = Int.equal
    ; family = Fun.id
    ; slot = (fun access relation id -> Hashtbl.hash (access, relation, id))
    }
  in
  let scoped =
    [ [ Read, 1, [ 0 ] ]
    ; [ Write, 2, [ 0 ] ]
    ; [ Read, 0, [] ]
    ; [ Write, 0, [] ]
    ; [ Read, 1, [ 0; 0 ]; Read, 2, [ 0 ] ]
    ]
  in
  let scopes = Fun.id in
  let mode _ = Serial in
  let calls = List.map Option.some scoped in
  let check_model m =
    let run = plan_resources m scopes mode in
    (match run (Ordinary_calls calls) with
     | Plan_admitted [ Scoped_batch group ] ->
       check (list (list int)) "siblings, parent reader, parent writer, mixed reads"
         [ []; []; [ 1 ]; [ 0; 1; 2 ]; [ 1; 3 ] ]
         (List.map (fun node -> node.predecessors) group.nodes);
       check (list (pair int int)) "one wave per longest chain"
         [ 0, 2; 1, 1; 2, 1; 3, 1 ] group.batch_sizes
     | _ -> fail "lost scoped calls");
    let edges claims expected =
      let calls = List.map Option.some claims in
      let decision = Ordinary_calls calls in
      match run decision with
      | Plan_admitted [ Scoped_batch group ] as plan ->
        check (list (list int)) "complete conflict relation" expected
          (List.map (fun node -> node.predecessors) group.nodes);
        check bool "full plan agrees with the pairwise rule" true
          (plan_admission (Resource.conflict m) scopes mode decision = plan)
      | _ -> fail "expected a single scoped region"
    in
    let read = Read, 0, [] and write = Write, 0, [] in
    edges [ [ read ]; [ write ] ] [ []; [ 0 ] ];
    edges
      [ [ Write, 2, [ 8; 11; 7 ] ]; [ Read, 3, [ 11 ] ]; [ Write, 7, [ 8 ] ] ]
      [ []; []; [ 0 ] ];
    edges [ [ Write, 2, [ 8 ] ]; [ Write, 3, [ 8 ] ]; [ Write, 4, [ 8 ] ] ]
      [ []; []; [] ];
    edges [ [ read; Read, 1, [] ]; [ Read, 2, [ 0 ]; read ] ] [ []; [] ];
    edges [ [ read; Write, 1, [] ]; [ Write, 2, []; Read, 3, [ 1 ] ] ] [ []; [ 0 ] ];
    edges [ [ read; Write, 1, [] ]; [ Write, 2, []; Read, 3, [] ] ] [ []; [] ];
    List.iter (fun last ->
      edges [ [ Write, 1, []; Write, 2, [] ]; [ Write, 1, [] ]; last ]
        [ []; [ 0 ]; [ 0; 1 ] ])
      [ [ Read, 1, []; Read, 2, [] ]; [ Read, 2, []; Read, 1, [] ] ];
    edges [ []; [ read ]; [ Read, 1, [ 0 ]; read ] ] [ []; []; [] ];
    edges [ [ read ]; [ read; write ]; [ read ] ] [ []; [ 0 ]; [ 1 ] ];
    edges [ [ write ]; [ write; read ]; [ write ] ] [ []; [ 0 ]; [ 0; 1 ] ];
    edges [ [ write ]; [ Write, 1, [ 0 ] ]; [ Write, 2, [ 0 ] ] ]
      [ []; [ 0 ]; [ 0 ] ];
    let mixed = calls @ (None :: calls) in
    List.iter (fun admission ->
      let direct = plan_admission (Resource.conflict m) scopes mode admission in
      check bool "preserve barriers, terminal admission and every field"
        true (direct = run admission))
      [ Ordinary_calls mixed; Isolated_terminal (Some []); Refused_mix mixed ]
  in
  check_model model;
  check_model { model with family = (fun id -> id mod 2) };
  check_model { model with family = (fun _ -> 0); slot = (fun _ _ _ -> 0) }
;;

let test_empty_scoped_group_has_no_wave () =
  let group = build_scoped_group conflict [] in
  check int "empty scoped group has no nodes" 0 (List.length group.nodes);
  check (list (pair int int)) "empty scoped group has no synthetic zero-sized wave" []
    (compute_batch_sizes group.nodes)
;;

let test_wave_membership () =
  let sizes offsets =
    List.mapi
      (fun local_index batch_offset ->
         { local_index; value = (); predecessors = []; batch_offset; node_scopes = [] })
      offsets
    |> compute_batch_sizes
  in
  let expected = [ 0, 2; 1, 1; 2, 3; 3, 1 ] in
  let check_sizes = check (list (pair int int)) in
  check_sizes "repeated and adjacent" expected (sizes [ 0; 0; 1; 2; 2; 2; 3 ]);
  check_sizes "independent chain returns to an earlier wave"
    expected (sizes [ 0; 1; 2; 3; 0; 2; 2 ]);
  check_sizes "offsets stay directly addressable across unused slots"
    [ 0, 0; 1, 1; 2, 2; 3, 0; 4, 1 ] (sizes [ 2; 1; 4; 2 ])
;;

let test_execution_batches_and_terminal_admission () =
  let batches = execution_batches conflict resource_scopes execution_mode_of
      [ "scoped"; "plain"; "serial"; "sibling" ] in
  (match batches with
   | [ Scoped_batch _; Concurrent_batch [ "plain" ]; Serial_batch "serial"; Scoped_batch _ ] -> ()
   | _ -> fail "mixed execution batches changed their partition");
  check (list string) "admitted values preserve input"
    [ "scoped"; "plain"; "serial"; "sibling" ]
    (plan_values (create conflict terminal resource_scopes execution_mode_of
       [ "scoped"; "plain"; "serial"; "sibling" ]));
  (match create conflict terminal resource_scopes execution_mode_of [ "terminal" ] with
   | Plan_admitted [ Serial_batch "terminal" ] -> ()
   | _ -> fail "single terminal must be serial");
  check (list string) "terminal with sibling is rejected without reordering"
    [ "terminal"; "plain" ]
    (plan_values (create conflict terminal resource_scopes execution_mode_of [ "terminal"; "plain" ]));
  check (list string) "multiple terminals are rejected without reordering"
    [ "terminal"; "terminal" ]
    (plan_values (create conflict terminal resource_scopes execution_mode_of [ "terminal"; "terminal" ]))
;;

let test_admission_precedes_resource_planning () =
  let unavailable _ = fail "terminal admission reached resource planning" in
  let plan = plan_admission conflict unavailable unavailable in
  (match plan (terminal_admission terminal [ "scoped"; "terminal" ]) with
   | Rejected_terminal_mix [ "scoped"; "terminal" ] -> ()
   | _ -> fail "mixed terminal must be refused in provider order");
  (match plan (terminal_admission terminal [ "terminal" ]) with
   | Plan_admitted [Serial_batch "terminal"] -> ()
   | _ -> fail "terminal isolation was lost");
  let decision = terminal_admission terminal [ "parent"; "descendant"; "sibling" ] in
  let ready = plan_admission conflict resource_scopes execution_mode_of decision in
  match ready with
  | Plan_admitted [Scoped_batch group] ->
    let sizes = Array.of_list group.batch_sizes in
    List.iter (fun node ->
      let offset, size = sizes.(node.batch_offset) in
      check int "offset addresses its exact wave" node.batch_offset offset;
      check int "size matches planned membership" (count_offset offset group.nodes) size)
      group.nodes
  | _ -> fail "admitted calls did not reach resource planning"
;;

let () =
  run "Tool_batch_laws"
    [ "extracted-laws",
      [ test_case "effective_limit" `Quick test_effective_limit
      ; test_case "empty_scoped_group_has_no_wave" `Quick test_empty_scoped_group_has_no_wave
      ; test_case "read and write claims across barriers" `Quick test_resource_plan
      ; test_case "many incoming claims share one join" `Quick test_fan_in
      ; test_case "index candidates preserve exact edges" `Quick test_indexed_graph
      ; test_case "ordered asymmetric conflicts" `Quick test_ordered_asymmetric_conflicts
      ; test_case "scoped_group_dag_and_offsets" `Quick test_scoped_group_dag_and_offsets
      ; test_case "wave membership in provider order" `Quick test_wave_membership
      ; test_case "execution_batches_and_terminal_admission" `Quick
          test_execution_batches_and_terminal_admission
      ; test_case "terminal admission precedes resource planning" `Quick
          test_admission_precedes_resource_planning
      ]
    ]
