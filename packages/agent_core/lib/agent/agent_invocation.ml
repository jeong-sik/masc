module Law = Agent_lifecycle_laws.Invocation

module Slot = Agent_lifecycle_laws.Slot

(* A failed CAS means the decision belonged to a different observation.
   A refusal can be linearized at the read without writing anything. *)
let rec change cell command =
  let prior = Atomic.get cell in
  let next, accepted = Slot.change ( == ) prior command in
  if not accepted then false
  else if Atomic.compare_and_set cell prior next then true
  else change cell command
;;

let key : Agent_types.invocation Eio.Fiber.key = Eio.Fiber.create_key ()
let calling () = Eio.Fiber.get key

let with_scope (agent : Agent_types.t) ~busy f =
  let token : Agent_types.invocation = {
    worker_run = Atomic.make None; handoffs = Atomic.make Tool_set.empty
  } in
  let isolated run =
    match calling () with
    | None -> run ()
    | Some _ -> Execution_context.without_parent_run run
  in
  if not (change agent.invocation (Enter token)) then
    isolated (fun () -> Eio.Fiber.without_binding key busy)
  else
    Fun.protect
      ~finally:(fun () -> ignore (change agent.invocation (Leave token)))
      (fun () ->
        (* Validation can return before a trace opens. Only this owner can
           retire the preceding snapshot. The pending input is independent. *)
        Eio.Mutex.use_rw ~protect:true agent.mu (fun () ->
          agent.lifecycle <- None;
          Atomic.set agent.completed_trace None);
        isolated (fun () ->
          Eio.Fiber.with_binding key token (fun () ->
            f (fun () -> Atomic.get token.worker_run))))
;;

let install_handoffs (agent : Agent_types.t) targets ~delegate =
  let names = List.map (fun (target : Handoff.handoff_target) -> target.name) targets in
  let check () =
    let conflict name =
      Tool_set.mem name agent.tools || Tool_set.mem name agent.eager_tools ||
      List.exists (fun (tool : Tool.t) -> String.equal name tool.schema.name)
        agent.options.deferred_tools
    in
    let invalid detail =
      Error (Error.Config (Error.InvalidConfig {field="handoff targets"; detail})) in
    match Agent_lifecycle_laws.Handoff.validate String.equal "" conflict names with
    | Available -> Ok ()
    | Empty -> invalid "target name must not be empty"
    | Duplicate name -> invalid (Printf.sprintf "duplicate target name: %s" name)
    | Conflict name ->
      invalid (Printf.sprintf "target name conflicts with an existing tool: %s" name)
  in
  match Atomic.get agent.invocation, check () with
  | _, Error error -> Error error
  | None, Ok () -> Error (Error.Internal "handoff without an active invocation")
  | Some owner, Ok () ->
    (* A caller can keep an old [Agent.tools] value. Its delegate must
       never run on a later invocation or with a closed switch. *)
    let make target =
      Handoff.make_handoff_tool target ~delegate:(fun prompt ->
        match Atomic.get agent.invocation with
        | Some current when current == owner &&
            Agent_lifecycle_laws.Authority.permitted ( == ) Delegate (Some current) (calling ()) ->
          delegate target prompt
        | Some _ | None ->
          Error { message = "handoff invocation has ended"
                ; recoverable = false
                ; error_class = Some Deterministic })
    in
    (* A guidance callback can run while tools are built. Check for new
       extensions under the same lock as [extend_tools] before publishing. *)
    let delegates = Tool_set.of_list (List.map make targets) in
    Eio.Mutex.use_rw ~protect:true agent.mu (fun () ->
      match check () with
      | Error _ as error -> error
      | Ok () -> Atomic.set owner.handoffs delegates; Ok ())
;;

let record_trace (agent : Agent_types.t) id =
  match Atomic.get agent.invocation with
  | Some token -> Atomic.set token.worker_run (Some id)
  | None -> ()
;;

let trace_id (agent : Agent_types.t) =
  let scope =
    Option.map (fun (token : Agent_types.invocation) -> Atomic.get token.worker_run)
      (Atomic.get agent.invocation)
  in
  Law.current_trace scope (fun () ->
    Option.bind (Agent_types.lifecycle_snapshot agent) (fun s -> s.current_run_id))
;;

let report agent action =
  Eio.Cancel.protect (fun () ->
    let now = Unix.gettimeofday () in
    let set = Agent_types.set_lifecycle agent in
    match (action : string Law.action) with
    | Finish -> set ~finished_at:now Completed
    | Continue -> set ~ready_at:now Ready
    | Fail last_error -> set ~finished_at:now ~last_error Failed)
;;

let single_turn agent f =
  let now = Unix.gettimeofday () in
  Agent_types.set_lifecycle agent ~accepted_at:now ~started_at:now Accepted;
  let settle outcome = report agent (fst (Law.settle Single outcome)) in
  match f () with
  | result ->
    settle
      (match result with
       | Ok (`Complete _) -> Answer
       | Ok (`TerminalToolCompleted _) -> Terminal_tool
       | Ok `ToolsExecuted -> Yielded
       | Error detailed ->
         Returned_error (Error.to_string detailed.Provider_failure_attribution.error));
    result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    settle (Raised (Error.to_string (Error.of_raised_exn exn)));
    Printexc.raise_with_backtrace exn backtrace
;;
