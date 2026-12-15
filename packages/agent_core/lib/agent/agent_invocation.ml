module Law = Agent_lifecycle_laws.Invocation

type scope =
  { agent : Agent_types.t
  ; worker_run : string option Atomic.t
  }

let key : scope Eio.Fiber.key = Eio.Fiber.create_key ()

let with_scope agent f =
  let scope = {agent; worker_run=Atomic.make None} in
  (* Validation can return before a trace opens. Retire the prior lifecycle
     here so that its ID cannot be returned by [last_raw_trace_run]. *)
  Eio.Mutex.use_rw ~protect:true agent.mu (fun () -> agent.lifecycle <- None);
  Eio.Fiber.with_binding key scope (fun () -> f (fun () -> Atomic.get scope.worker_run))
;;

let record_trace agent id =
  match Eio.Fiber.get key with
  | Some scope when scope.agent == agent -> Atomic.set scope.worker_run (Some id)
  | Some _ | None -> ()
;;

let trace_id agent =
  let scope =
    match Eio.Fiber.get key with
    | Some scope when scope.agent == agent -> Some (Atomic.get scope.worker_run)
    | Some _ | None -> None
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
