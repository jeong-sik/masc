open Alcotest
module Flow = Masc_tui_ui.Memory_flow

let test_missing_change () =
  let tick rev at_unix : Flow.revision_tick = { rev; at_unix; added = 1; removed = 0 } in
  let state revisions : Flow.input =
    { revisions; from_unix = None; to_unix = None; total_now = List.length revisions
    ; is_world = false; window = Window_revs { from_rev = 1; to_rev = 3 } }
  in
  let count mode rows = (Flow.build ~now_unix:400. ~mode (state rows)).observed_count in
  let first = tick 1 100. and broken = tick 2 1e18 and third = tick 3 300. in
  check int "single dated point cannot claim today's balance" 0
    (count Net_total [first; broken]);
  check int "unplaced intermediate change" 0 (count Net_total [first; broken; third]);
  check int "dated changes stay observable" 2 (count Flow_io [first; broken; third]);
  check int "complete trajectory" 3 (count Net_total [first; tick 2 200.; third])
;;

let () =
  run "memory_flow_observations"
    ["net", [test_case "unplaced changes" `Quick test_missing_change]]
;;
