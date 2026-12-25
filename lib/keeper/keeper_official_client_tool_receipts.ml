type active =
  { block_index : int
  ; mutable invocation : Agent_core.Tool_contract.Invocation.t option
  }

type t =
  { active : (string, active) Hashtbl.t
  ; notify : Keeper_client_event.t -> unit
  }

let create ~notify = { active = Hashtbl.create 8; notify }

let start t ~call_id ~block_index =
  if Hashtbl.mem t.active call_id
  then failwith "official-client dynamic tool started again before its call ended"
  else Hashtbl.replace t.active call_id { block_index; invocation = None }

let finish t ~call_id =
  if Hashtbl.mem t.active call_id
  then Hashtbl.remove t.active call_id
  else failwith "official-client dynamic tool ended outside its producer block"

let bind t invocation =
  match
    Hashtbl.find_opt t.active (Agent_core.Tool_contract.Invocation.tool_use_id invocation)
  with
  | Some active ->
    (match active.invocation with
     | None -> active.invocation <- Some invocation
     | Some recorded when recorded == invocation -> ()
     | Some _ -> failwith "official-client producer block already owns another invocation")
  | None -> failwith "official-client invocation has no active producer block"

let committed t invocation =
  let tool_call_id = Agent_core.Tool_contract.Invocation.tool_use_id invocation in
  match Hashtbl.find_opt t.active tool_call_id with
  | Some { block_index; invocation = Some recorded } when recorded == invocation ->
    (match Keeper_execution_join.peek ~invocation with
     | Some execution_id ->
       t.notify
         (Keeper_client_event.Tool_result
            { block_index
            ; tool_call_id
            ; execution_id = Ids.Execution_id.of_string execution_id
            })
     | None -> ())
  | Some _ | None -> failwith "official-client receipt has no exact producer invocation"

let hooks t (original : Agent_core.Hooks.hooks) =
  let invoke hook event =
    match hook with
    | Some callback -> callback event
    | None -> Agent_core.Hooks.Continue
  in
  let after hook event =
    (* The log can commit before a later observer is cancelled. Keep receipt
       delivery protected while allowing the original hook to be interrupted. *)
    Eio_guard.protect
      ~finally:(fun () ->
        match event with
        | Agent_core.Hooks.PostToolUse { invocation; _ }
        | Agent_core.Hooks.PostToolUseFailure
            { invocation; stage = Agent_core.Hooks.Validation_before_execution; _ } ->
          committed t invocation
        | Agent_core.Hooks.PostToolUseFailure
            { stage = Agent_core.Hooks.Execution | Agent_core.Hooks.Cancelled_during_execution; _ } -> ()
        | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
        | Agent_core.Hooks.AfterTurn _ | Agent_core.Hooks.AfterRestoredTurn _ | Agent_core.Hooks.PreToolUse _ | Agent_core.Hooks.OnStop _
        | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ -> ())
      (fun () -> invoke hook event)
  in
  { original with
    pre_tool_use = Some (fun event ->
      (match event with
       | Agent_core.Hooks.PreToolUse { invocation; _ } -> bind t invocation
       | Agent_core.Hooks.BeforeTurn _ | Agent_core.Hooks.BeforeTurnParams _
       | Agent_core.Hooks.AfterTurn _ | Agent_core.Hooks.AfterRestoredTurn _ | Agent_core.Hooks.PostToolUse _
       | Agent_core.Hooks.PostToolUseFailure _ | Agent_core.Hooks.OnStop _
       | Agent_core.Hooks.OnError _ | Agent_core.Hooks.OnToolError _ -> ());
      invoke original.pre_tool_use event)
  ; post_tool_use = Some (after original.post_tool_use)
  ; post_tool_use_failure = Some (after original.post_tool_use_failure)
  }

let attach ~notify hooks_of_turn =
  let original = Option.value hooks_of_turn ~default:Agent_core.Hooks.empty in
  match notify with
  | None -> None, original
  | Some notify ->
    let receipts = create ~notify in
    Some receipts, hooks receipts original
;;
