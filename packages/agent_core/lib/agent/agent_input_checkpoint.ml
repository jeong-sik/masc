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

(* The caller holds [agent.mu]. Neither the message builder nor the sink
   runs for a stale claim. The sink receives the same state we install. *)
let close_wait agent supplied ~purpose ~prepare =
  let claim = Agent_input_request.settle ~current:agent.pending_input supplied in
  match Agent_lifecycle_laws.Input.commit prepare (persist ~purpose agent ~pending_input:None) claim with
  | Refused error -> Error (Input_not_current error)
  | Unwritten error -> Error (Input_checkpoint_failed error)
  | Stored state ->
    agent.state <- state;
    agent.pending_input <- None;
    Ok ()
;;

let consume agent expected =
  match expected with
  | None -> Ok ()
  | Some expected ->
    with_agent_lock agent (fun () ->
      match close_wait agent expected ~purpose:Pipeline ~prepare:(fun _ -> agent.state) with
      | Error (Input_not_current _) | Ok () -> Ok ()
      | Error (Input_checkpoint_failed error) -> Error error)
;;

let respond agent supplied ~message =
  with_agent_lock agent (fun () ->
    close_wait agent supplied ~purpose:Reply ~prepare:(fun owned ->
      { agent.state with messages = Util.snoc agent.state.messages (message owned) }))
;;
