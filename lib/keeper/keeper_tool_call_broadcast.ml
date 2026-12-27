let tool_call_event = "keeper_tool_call"

let invocation_fields = function
  | None -> []
  | Some invocation ->
    let schedule = Agent_core.Tool_contract.Invocation.schedule invocation in
    [ "tool_use_id", `String (Agent_core.Tool_contract.Invocation.tool_use_id invocation)
    ; "turn", `Int (Agent_core.Tool_contract.Invocation.turn invocation)
    ; "planned_index", `Int schedule.planned_index
    ; "batch_index", `Int schedule.batch_index
    ; "batch_size", `Int schedule.batch_size
    ; ( "execution_mode"
      , Agent_core.Tool_contract.execution_mode_to_yojson schedule.execution_mode )
    ]
;;

let ended
      ~keeper_name
      ~keeper_turn_id
      ~tool_name
      ~duration_ms
      ~disposition
      ~agent_core_invocation
      ~ts_unix
  =
  Sse_announcement.send ~event:tool_call_event ~keeper_name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (`Assoc
            ([ "type", `String tool_call_event
             ; "name", `String keeper_name
             ; "keeper_turn_id", Json_encode.int_opt keeper_turn_id
             ; "tool_name", `String tool_name
             ; "duration_ms", `Int duration_ms
             ; "disposition", `String (Tool_result.string_of_disposition disposition)
             ; "ts_unix", `Float ts_unix
             ]
             @ invocation_fields agent_core_invocation)))
      (Keeper_event_topic.of_keeper_name keeper_name))
;;
