open Masc

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let invocation =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id:""
    ~turn:11
    ~completion:Agent_core.Tool_contract.Continue_after_success
    ~schedule:
      { planned_index = 3
      ; batch_index = 2
      ; batch_size = 4
      ; execution_mode = Agent_core.Tool_contract.Concurrent
      }
;;

(* Every reader of the Keeper's events gets this one, so its fields are a
   closed set: what a tool was given or answered must not join it. *)
let test_an_ended_call_is_named_and_not_quoted () =
  Eio_main.run
  @@ fun _env ->
  let before = Sse.current_id () in
  Keeper_tool_call_broadcast.ended
    ~keeper_name:"alpha"
    ~keeper_turn_id:(Some 2275)
    ~tool_name:"keeper_file_write"
    ~duration_ms:12
    ~disposition:(Tool_result.Deferred ())
    ~agent_core_invocation:(Some invocation)
    ~ts_unix:1.0;
  Alcotest.(check (list json))
    "one event"
    [ `Assoc
        [ "type", `String "keeper_tool_call"
        ; "name", `String "alpha"
        ; "keeper_turn_id", `Int 2275
        ; "tool_name", `String "keeper_file_write"
        ; "duration_ms", `Int 12
        ; "disposition", `String "deferred"
        ; "ts_unix", `Float 1.0
        ; "tool_use_id", `String ""
        ; "turn", `Int 11
        ; "planned_index", `Int 3
        ; "batch_index", `Int 2
        ; "batch_size", `Int 4
        ; "execution_mode", `String "concurrent"
        ]
    ]
    (Sse.get_events_after_for_test before
     |> List.map (fun (delivery : Sse.delivery) -> delivery.payload))
;;

let () =
  Alcotest.run
    "keeper_tool_call_broadcast"
    [ ( "event"
      , [ Alcotest.test_case
            "an ended call is named and not quoted"
            `Quick
            test_an_ended_call_is_named_and_not_quoted
        ] )
    ]
;;
