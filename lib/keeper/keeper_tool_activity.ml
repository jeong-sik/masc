let emit_tool_exec
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~tool_name
      ~disposition
      ~duration_ms
      ~typed_outcome
      ~provider
      ~keeper_turn_id
      ~agent_core_turn
      ~task_id
      ()
  =
  try
    ignore
      (Activity_graph.emit
         config
         ~actor:(Activity_graph.entity ~kind:"agent" meta.name)
         ~subject:(Activity_graph.entity ~kind:"tool" tool_name)
         ~kind:
           (Activity_event_kind.to_string (Tool_execution Keeper_in_turn_tool_executed))
         ~payload:
           (`Assoc
               (Tool_execution_row.outcome_fields disposition
                @ [ "tool_name", `String tool_name
               ; "duration_ms", `Int duration_ms
               ; ( "typed_outcome"
                 , match typed_outcome with
                   | Some
                       (( Keeper_tool_outcome.Progress
                        | Keeper_tool_outcome.No_progress
                            { reason = Keeper_tool_outcome.No_work_available } ) as
                        outcome) ->
                     Keeper_tool_outcome.to_json outcome
                   (* A reason and a resource are text of the call, and every
                      signed-in reader is given this row. *)
                   | Some
                       ( Keeper_tool_outcome.No_progress
                           { reason = Keeper_tool_outcome.Resource_conflict _ }
                       | Keeper_tool_outcome.Error _ )
                   | None -> `Null )
               ; "provider", `String provider
               ; "keeper_name", `String meta.name
               ; "keeper_turn_id", Json_encode.int_opt keeper_turn_id
               ; "agent_core_turn", `Int agent_core_turn
               ; ( "task_id"
                   (* A Task tool's id is the model's own argument, which can hold
                      any words. *)
                 , Option.bind task_id (fun raw ->
                     Result.to_option (Keeper_id.Task_id.of_string raw))
                   |> Option.map Keeper_id.Task_id.to_string
                   |> Json_encode.string_opt )
               ; "source", `String "keeper_in_turn"
               ]))
         ~tags:[ "tool"; "keeper"; Tool_execution_row.outcome_tag disposition ]
         ()
        : Activity_graph.event)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Keeper_callback_failure.record
      ~masc_root:(Workspace.masc_dir config)
      ~meta
      ~callback:"keeper_tool_activity_emit"
      exn
;;
