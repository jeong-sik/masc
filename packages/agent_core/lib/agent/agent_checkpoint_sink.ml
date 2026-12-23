open Agent_types

let _log = Log.create ~module_name:"agent_checkpoint_sink" ()

module Authority = Agent_lifecycle_laws.Authority

let persist_caller_owned sink stage (checkpoint : Checkpoint.t) =
  let timestamp = checkpoint.created_at in
  let turn = checkpoint.turn_count in
  let snapshot = { stage; turn; checkpoint; timestamp } in
  match sink snapshot with
  | Ok () ->
    (* No diagnostic callbacks between an acknowledged write and the
       caller's installation of that exact state. *)
    Ok ()
  | Error detail ->
    let stage_label = checkpoint_stage_to_string stage in
    (try
       Log.error _log "turn checkpoint sink failed"
         [ S ("stage", stage_label); I ("turn", turn); S ("detail", detail) ]
     with exn -> Llm_provider.Reserved_exn.reraise_if_reserved exn);
    Error (Error.Internal
      (Printf.sprintf "checkpoint sink failed at %s: %s" stage_label detail))
;;

let persist_for_state ?(purpose=Authority.Pipeline) agent stage ~pending_input state =
  let checkpoint () =
    Agent_checkpoint.build_checkpoint ~pending_input ~state
      ~tools:agent.tools ~context:agent.context () in
  match Authority.destination ( == ) purpose
          (Atomic.get agent.invocation) (Agent_invocation.calling ())
          agent.checkpoint_sink (Execution_context.agent_scope ()) with
  | Memory -> Ok ()
  | Caller sink -> persist_caller_owned sink stage (checkpoint ())
  | Durable scope ->
    let open Result.Syntax in
    let* fact = Checkpoint_snapshot.create ~stage (checkpoint ())
      |> Result.map_error (fun error ->
        Error.Internal (Checkpoint_snapshot.error_to_string error)) in
    Execution_agent_scope.record_checkpoint scope fact
    |> Result.map_error (fun error ->
      Error.Internal (Execution_agent_scope.error_to_string error))
;;
