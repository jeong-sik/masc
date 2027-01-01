(* The dashboard's own test (dashboard/src/routes/paths.test.ts) builds the
   same routes from the same file. *)

let keeper = "kim lee/1"

let screens =
  Dashboard_link.
    [ "account", Account
    ; "account_slack", Account_slack
    ; "models", Models
    ; "patchbay", Patchbay
    ; "addon", Addon "radio/1"
    ; "inbox", Inbox
    ; "inbox_question", Inbox_item (Questions, "ask-1")
    ; "keeper_question", Keeper_question { keeper; ask_id = " a/b%2F:? " }
    ; "inbox_addon", Inbox_item (Addon_questions, {|["course/1","ask:2"]|})
    ; "inbox_tool_approval", Inbox_item (Tool_approvals, "ap 1")
    ; "inbox_channel_gate", Inbox_item (Channel_gate, "gate-1")
    ; "inbox_goal_confirmation", Inbox_item (Goal_confirmations, "goal-1")
    ; "artifact", Artifact { id = "artifact-1"; revision = None }
    ; "artifact_revision", Artifact { id = "artifact-1"; revision = Some 3 }
    ; "keeper", Keeper keeper
    ; "keeper_connections", Keeper_connections keeper
    ; "keeper_service", Keeper_service { keeper; provider_id = "slack" }
    ; "keeper_gift_windows", Keeper_gift_windows keeper
    ; "keeper_postcard", Keeper_postcard { keeper; memory_id = "memory-1" }
    ]
;;

let test_routes () =
  let expected =
    Yojson.Safe.from_file "fixtures/dashboard-links.json"
    |> Yojson.Safe.Util.to_assoc
    |> List.map (fun (name, route) -> name, Yojson.Safe.Util.to_string route)
  in
  Alcotest.(check (list (pair string string)))
    "every screen has the route the dashboard opens"
    expected
    (List.map (fun (name, screen) -> name, Dashboard_link.route screen) screens)
;;

let test_where_a_link_starts () =
  Alcotest.(check string) "after the base URL" "/dashboard#/models" Dashboard_link.(path Models);
  Alcotest.(check string) "inside the dashboard" "#/models" Dashboard_link.(fragment Models)
;;

let () =
  Alcotest.run
    "dashboard_link"
    [ ( "links"
      , [ Alcotest.test_case "routes" `Quick test_routes
        ; Alcotest.test_case "where a link starts" `Quick test_where_a_link_starts
        ] )
    ]
;;
