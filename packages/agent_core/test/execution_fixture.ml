(* What the tests of the execution journal and its store share: a store
   directory, a writer that commits the way the product does, and event
   histories written by hand. *)

module Internal = Agent_core__
module Event = Internal.Execution_event
module Journal = Internal.Execution_journal
module Store = Internal.Execution_event_store
module Codec = Internal.Execution_codec_executor
module Runtime = Internal.Execution_runtime
module Tool_contract = Agent_core.Tool_contract

let ok to_string = function
  | Ok value -> value
  | Error error -> failwith (to_string error)
;;

let valid result = ok Fun.id result
let ( let* ) = Result.bind

(* A codec on one worker domain, and a path no store has used yet. The
   directory itself is left for the test to make. *)
let with_store_dir env f =
  Eio.Switch.run (fun sw ->
    let codec =
      Runtime.create ~sw ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1
      |> ok Runtime.create_error_to_string
      |> Codec.of_runtime
    in
    let native_path = Filename.temp_file "agent_core-execution-store-" ".dir" in
    Sys.remove native_path;
    let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
    Fun.protect
      ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
      (fun () -> f codec dir))
;;

(* One epoch under a lease of its own: what a whole writer actor does when it
   never has to reopen. *)
let create_store ~sw ~codec ~dir ?correlation_id () =
  let* lease = Store.acquire_writer_lease ~sw ~dir in
  Store.create ~sw ~codec ~dir ~lease ?correlation_id ()
;;

let open_store ~sw ~codec ~dir =
  let* lease = Store.acquire_writer_lease ~sw ~dir in
  Store.open_existing ~sw ~codec ~dir ~lease
;;

let lease_for_journal ~sw ~dir =
  Store.acquire_writer_lease ~sw ~dir
  |> Result.map_error (fun error -> Journal.Persistence_failure error)
;;

let create_writer ~sw ~codec ~dir =
  let* lease = lease_for_journal ~sw ~dir in
  Journal.create_durable_writer ~sw ~codec ~dir ~lease ()
;;

let open_writer ~sw ~codec ~dir =
  let* lease = lease_for_journal ~sw ~dir in
  Journal.open_durable_writer ~sw ~codec ~dir ~lease
;;

(* Run [f] on the writer of a new journal. *)
let with_writer f =
  Eio_main.run (fun env ->
    with_store_dir env (fun codec dir ->
      Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
      Eio.Switch.run (fun sw ->
        let writer, _initialization =
          create_writer ~sw ~codec ~dir |> ok Journal.error_to_string
        in
        f writer)))
;;

(* One command, one durable batch. *)
module Commit = struct
  let transaction writer transaction =
    let* batch, value = Journal.stage (Journal.begin_durable_batch writer) transaction in
    let* _events = Journal.commit_durable_batch writer batch in
    Ok value
  ;;

  let start_run ?parent_attempt writer ~agent_name =
    transaction writer (Journal.Transaction.start_run ?parent_attempt ~agent_name ())
  ;;

  let open_node writer ~run ~parent ~kind =
    transaction writer (Journal.Transaction.open_node ~run ~parent ~kind ())
  ;;

  let update_node ?causes writer ~node update =
    transaction writer (Journal.Transaction.update_node ?causes ~node update)
  ;;

  let close_node writer ~node terminal =
    transaction writer (Journal.Transaction.close_node ~node terminal)
  ;;

  let begin_tool_attempt writer ~invocation =
    transaction writer (Journal.Transaction.begin_tool_attempt ~invocation ())
  ;;

  let finish_run writer ~run terminal =
    transaction writer (Journal.Transaction.finish_run ~run terminal)
  ;;

  let abort_run ?causes writer ~run terminal =
    transaction writer (Journal.Transaction.abort_run ?causes ~run terminal)
  ;;
end

(* Events written by hand, linked as a journal links them: an event follows the
   last event of its own node, or of its parent when it opens the node. Nothing
   checks the history, so it can also hold what no transaction produces. *)
module History = struct
  type t =
    { correlation_id : Event.Correlation_id.t
    ; mutable events_rev : Event.t list
    }

  type run =
    { run_id : Event.Run_id.t
    ; root : Event.Node_id.t
    }

  let create ?correlation_id () =
    let correlation_id =
      match correlation_id with
      | Some correlation_id -> correlation_id
      | None -> valid (Event.Correlation_id.fresh ())
    in
    { correlation_id; events_rev = [] }
  ;;

  let events history = List.rev history.events_rev

  let node_of event =
    match Event.payload event with
    | Event.Node_opened node -> Event.node_id node
    | Event.Node_updated { node_id; _ } | Event.Node_closed { node_id; _ } -> node_id
  ;;

  let add history ~run ?after payload =
    let parent_event_id =
      Option.map
        (fun node ->
           List.find
             (fun event -> Event.Node_id.equal (node_of event) node)
             history.events_rev
           |> Event.event_id
           |> Event.Event_id.to_string)
        after
    in
    let envelope =
      Agent_core.Event_envelope.make
        ~event_id:(Event.Event_id.to_string (valid (Event.Event_id.fresh ())))
        ~correlation_id:(Event.Correlation_id.to_string history.correlation_id)
        ~run_id:(Event.Run_id.to_string run.run_id)
        ~seq:(List.length history.events_rev + 1)
        ?parent_event_id
        ()
    in
    let event = valid (Event.make ~envelope payload) in
    history.events_rev <- event :: history.events_rev;
    event
  ;;

  let start_run ?parent history ~agent_name =
    let run =
      { run_id = valid (Event.Run_id.fresh ()); root = valid (Event.Node_id.fresh ()) }
    in
    let node =
      Event.make_node
        ~node_id:run.root
        ~run_id:run.run_id
        ~parent_node_id:parent
        ~kind:(Event.Agent_run { agent_name })
      |> valid
    in
    let (_ : Event.t) = add history ~run ?after:parent (Event.Node_opened node) in
    run
  ;;

  let open_node history ~run ~parent ~kind =
    let node_id = valid (Event.Node_id.fresh ()) in
    let node =
      Event.make_node ~node_id ~run_id:run.run_id ~parent_node_id:(Some parent) ~kind
      |> valid
    in
    let (_ : Event.t) = add history ~run ~after:parent (Event.Node_opened node) in
    node_id
  ;;

  let update_node history ~run ~node update =
    add history ~run ~after:node (Event.Node_updated { node_id = node; update })
  ;;

  let close_node history ~run ~node terminal =
    add history ~run ~after:node (Event.Node_closed { node_id = node; terminal })
  ;;

  let replay history =
    List.fold_left
      (fun state event -> Result.bind state (fun state -> Journal.Reducer.apply state event))
      (Ok Journal.Reducer.empty)
      (events history)
  ;;
end
