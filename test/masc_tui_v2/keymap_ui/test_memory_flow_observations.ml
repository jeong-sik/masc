open Alcotest
module Flow = Masc_tui_ui.Memory_flow

let test_missing_change () =
  let tick rev at_unix : Flow.revision_tick = { rev; at_unix; added = 1; removed = 0 } in
  let state revisions : Flow.input =
    { revisions; from_unix = None; to_unix = None; end_total = Some (List.length revisions)
    ; is_world = false; window = Window_revs { from_rev = 1; to_rev = 3 } }
  in
  let count mode rows = (Flow.build ~now_unix:400. ~mode (state rows)).observed_count in
  let first = tick 1 100. and broken = tick 2 1e18 and third = tick 3 300. in
  let single = Flow.build ~now_unix:400. ~mode:Net_total (state [first]) in
  (match single.spec.kind with
   | Time_series {window = Rev_span {from_rev; to_rev}; _} ->
     check (pair int int) "a single sample describes its own revision" (1, 1) (from_rev, to_rev)
   | _ -> fail "expected a single revision");
  check int "single dated point cannot claim today's balance" 0
    (count Net_total [first; broken]);
  check int "unplaced intermediate change" 0 (count Net_total [first; broken; third]);
  check int "dated changes stay observable" 2 (count Flow_io [first; broken; third]);
  check int "complete trajectory" 3 (count Net_total [first; tick 2 200.; third]);
  let projected total_now revisions =
    let input = { (state revisions) with end_total = Some total_now } in
    (Flow.build ~now_unix:400. ~mode:Net_total input).observed_count
  in
  let remove at_unix = { (tick 2 at_unix) with added = 0; removed = 1 } in
  check int "clock rollback cannot reverse a withdrawal" 0
    (projected 0 [tick 1 300.; remove 100.]);
  check int "time ties respect revision order" 2 (projected 0 [remove 100.; first]);
  check int "a total cannot predate an addition below zero" 0 (projected 0 [first]);
  check int "a withdrawal cannot overflow the reconstructed count" 0
    (projected Int.max_int [remove 100.])
;;

let test_revision_axis () =
  let tick rev at_unix added removed : Flow.revision_tick = {rev; at_unix; added; removed} in
  let trajectory from_rev to_rev revisions total_now =
    let input : Flow.input =
      { revisions; from_unix = None; to_unix = None; end_total = Some total_now; is_world = false
      ; window = Window_revs { from_rev; to_rev } }
    in
    match (Flow.build ~now_unix:400. ~mode:Net_total input).spec.kind with
    | Time_series {series; _} ->
        Array.to_list series.samples |> List.map (function
          | Masc_tui_ui.Chart.Series.Zero -> 0
          | Value value -> int_of_float value
          | Unread | Absent -> fail "missing balance")
    | _ -> fail "net total must yield a series"
  in
  let first = tick 1 100. 1 0 and last = tick 3 300. 1 0 in
  List.iter (fun at ->
    let second = tick 2 at 0 1 in
    check (list int) "nearby revisions retain their own balances" [1; 0; 1]
      (trajectory 1 3 [second; last; first] 1)) [100.; 101.];
  check (list int) "no change in the middle revision" [1; 1; 2]
    (trajectory 1 3 [first; last] 2);
  check (list int) "revision arithmetic near the machine limit" [1; 1; 2]
    (trajectory (max_int - 2) max_int
       [tick (max_int - 2) 100. 1 0; tick max_int 200. 1 0] 2);
  check (list int) "out-of-window input cannot support a balance" []
    (trajectory 2 3 [first; last] 2)
;;

let test_balance () =
  let module Balance = Memory_balance_laws in
  let tick revision added removed : Balance.change =
    { revision; placed = true; added; removed }
  in
  let result = option (pair int (list int)) in
  check result "all post-change counts in original order" (Some (2, [4; 1; 3]))
    (Balance.reconstruct Int.max_int 3 [tick 3 2 0; tick 2 0 3; tick 1 2 0]);
  check result "an exact maximum is legal" (Some (Int.max_int, [0; Int.max_int]))
    (Balance.reconstruct Int.max_int Int.max_int [tick 2 Int.max_int 0; tick 1 0 Int.max_int]);
  check result "cannot add repeatedly past the limit" None
    (Balance.reconstruct Int.max_int 0 [tick 2 0 Int.max_int; tick 1 0 1])
;;

let () =
  run "memory_flow_observations"
    ["net", [test_case "unplaced changes" `Quick test_missing_change
           ; test_case "revision positions" `Quick test_revision_axis
           ; test_case "bounded balances" `Quick test_balance]]
;;
