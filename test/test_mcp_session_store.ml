open Alcotest
module Store = Masc.Mcp_session_store

let session id =
  match Store.find id with
  | Some session -> session
  | None -> failf "session %s is not in the store" id
;;

let test_an_agent_once_named_stays () =
  Store.touch ~id:"owner" ~at:1.0 ();
  Store.touch ~id:"owner" ~agent_name:"alice" ~at:2.0 ();
  Store.touch ~id:"owner" ~agent_name:"mallory" ~at:3.0 ();
  Store.touch ~id:"owner" ~at:4.0 ();
  check (option string) "the first agent keeps the session" (Some "alice")
    (session "owner").agent_name
;;

let test_activity_does_not_go_back () =
  Store.touch ~id:"clock" ~at:20.0 ();
  Store.touch ~id:"clock" ~at:10.0 ();
  check (float 0.0) "the later time stays" 20.0 (session "clock").last_activity
;;

let test_only_idle_sessions_are_dropped () =
  Store.touch ~id:"idle" ~at:100.0 ();
  Store.touch ~id:"at-the-limit" ~at:140.0 ();
  Store.touch ~id:"used" ~at:190.0 ();
  let (_ : int) = Store.drop_idle ~now:200.0 ~max_age_s:60.0 in
  check (list bool) "idle for longer than the limit" [ false; true; true ]
    (List.map
       (fun id -> Option.is_some (Store.find id))
       [ "idle"; "at-the-limit"; "used" ]);
  check int "nothing is left to drop" 0 (Store.drop_idle ~now:200.0 ~max_age_s:60.0)
;;

let test_a_removed_session_is_gone () =
  Store.touch ~id:"removed" ();
  Store.remove "removed";
  check bool "not found" true (Option.is_none (Store.find "removed"))
;;

let () =
  run "MCP session store"
    [ ( "sessions"
      , [ test_case "an agent once named stays" `Quick test_an_agent_once_named_stays
        ; test_case "activity does not go back" `Quick test_activity_does_not_go_back
        ; test_case "only idle sessions are dropped" `Quick
            test_only_idle_sessions_are_dropped
        ; test_case "a removed session is gone" `Quick test_a_removed_session_is_gone
        ] )
    ]
;;
