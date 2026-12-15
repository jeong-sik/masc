module Store = Keeper_fork_store
module Queue = Keeper_event_queue
module Channel = Keeper_continuation_channel

let ( let* ) = Result.bind

let channel (input : Keeper_fork.input) =
  match input.source with
  | Thought { channel = Some json; _ } -> Channel.of_yojson json
  | Thought { channel = None; _ } -> Ok (Channel.unrouted "private fork")
  | Panel _ | Panel_delivery _ -> Ok (Channel.unrouted "radio invitation")
;;

let stimulus (row : Store.row) ~receipt =
  match Store.receipt row, row.settled with
  | Some expected, Some (_, arrived_at) when String.equal expected receipt ->
    let* fk_channel = channel row.input in
    let completion : Queue.fork_completion =
      { fk_id = row.id; fk_receipt = receipt; fk_channel }
    in
    Ok Queue.{ post_id = fork_completion_post_id completion
             ; urgency = Immediate; arrived_at; payload = Fork_completed completion }
  | (Some _ | None), _ -> Error "fork result has no matching settlement"
;;

let read ~base_path ~keeper ~trace ~post_id (c : Queue.fork_completion) =
  let* runner =
    Keeper_fork_workspace.find ~base_path |> Option.to_result ~none:"fork supervisor unavailable"
  in
  let store = Keeper_fork_runner.store runner in
  let* found =
    Eio_guard.run_in_systhread ~label:"fork-pocket" (fun () ->
      Store.get store ~keeper ~id:c.fk_id)
    |> Result.map_error Store.describe
  in
  let* row = Option.to_result ~none:"fork not found for this Keeper" found in
  let* expected = stimulus row ~receipt:c.fk_receipt in
  if not (String.equal trace row.input.trace)
  then Error "fork belongs to another Keeper trace"
  else if not (String.equal post_id expected.post_id && expected.payload = Fork_completed c)
  then Error "fork receipt or destination changed"
  else
    match row.settled, Keeper_fork_laws.settled row.phase with
    | Some (sequence, _), Some result ->
      let basis = Keeper_execution_basis.capture ~base_path ~keeper_name:keeper in
      Ok (Keeper_fork.pocket row.input ~sequence ~basis result)
    | None, _ | Some _, None -> Error "unsettled fork"
;;
