(* The native proof workflow runs the browser cases alone with this option. *)
let argv =
  match Sys.argv with
  | [| program; "--browser-screenshot" |] -> [| program; "test"; "browser screenshot" |]
  | argv -> argv
;;

let () =
  Alcotest.run ~argv "keeper_vision_tool"
    (List.concat
       [ Test_keeper_vision_tool_request.suites
       ; Test_keeper_vision_tool_failover.suites
       ; Test_keeper_vision_tool_standing.suites
       ; Test_keeper_vision_tool_eviction.suites
       ; Test_keeper_vision_tool_browser.suites
       ; Test_keeper_vision_tool_native_image.suites
       ])
