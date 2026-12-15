open Agent_types

(* Use non-poisoning lock/unlock with [Eio.Cancel.protect] around pre-mutation
   persistence and in-memory updates: an exception from [persist] or [message]
   leaves [agent.state] and [agent.pending_input] untouched (so it must not
   permanently poison [agent.mu]), while cancellation cannot split a durable
   checkpoint commit from the subsequent in-memory state transition. *)
let with_agent_lock agent f =
  Eio.Mutex.lock agent.mu;
  Fun.protect
    ~finally:(fun () -> Eio.Mutex.unlock agent.mu)
    (fun () -> Eio.Cancel.protect f)
;;

let persist ?purpose agent ~pending_input state =
  (* The sink can clone the pre-commit continuation. Its caller still
     holds [mu], so the clone must not block trying to acquire it again. *)
  Atomic.set agent.saving_input (Some (fork_state agent));
  Fun.protect
    ~finally:(fun () -> Atomic.set agent.saving_input None)
    (fun () ->
      Agent_checkpoint_sink.persist_for_state
        ?purpose agent After_input_wait_changed ~pending_input state)
;;

let install agent pending =
  with_agent_lock agent (fun () ->
    match persist agent ~pending_input:(Some pending) agent.state with
    | Error _ as error -> error
    | Ok () -> agent.pending_input <- Some pending; Ok ())
;;

module Input = Agent_lifecycle_laws.Input

let claim current supplied = Agent_input_request.settle ~current supplied
let append state message = {state with Types.messages = Util.snoc state.Types.messages message}

let apply agent next =
  agent.state <- next;
  agent.pending_input <- None
;;

let accept agent expected ~message =
  match expected, message with
  | None, None -> Ok ()
  | _ ->
    with_agent_lock agent (fun () ->
      let build () =
        match message with None -> agent.state | Some msg -> append agent.state msg in
      match Input.accept claim expected agent.pending_input (Option.is_some message) build
              (persist agent ~pending_input:None) with
      | Superseded ->
        Error (Error.Internal "input owner changed during turn preparation")
      | Blocked error -> Error error
      | Applied next -> apply agent next; Ok ())
;;

let respond agent supplied ~message =
  with_agent_lock agent (fun () ->
    (* A stale response never reaches the message builder or the sink. *)
    let prepare owned = append agent.state (message owned) in
    let save = persist ~purpose:Agent_lifecycle_laws.Authority.Reply agent ~pending_input:None in
    match Input.commit prepare save (claim agent.pending_input supplied) with
    | Refused error -> Error (Input_not_current error)
    | Unwritten error -> Error (Input_checkpoint_failed error)
    | Stored next -> apply agent next; Ok ())
;;
