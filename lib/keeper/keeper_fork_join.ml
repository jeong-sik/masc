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
             ; urgency = Normal; arrived_at; payload = Fork_completed completion }
  | (Some _ | None), _ -> Error "fork result has no matching settlement"
;;

let validate (row : Store.row) ~keeper ~trace ~post_id (c : Queue.fork_completion) =
  let* expected = stimulus row ~receipt:c.fk_receipt in
  if not (String.equal keeper row.input.keeper && String.equal trace row.input.trace)
  then Error "fork belongs to another Keeper trace"
  else if not (String.equal post_id expected.post_id && expected.payload = Fork_completed c)
  then Error "fork receipt or destination changed"
  else Ok ()
;;

let pocket row ~keeper ~trace ~post_id ~basis c =
  let* () = validate row ~keeper ~trace ~post_id c in
  match row.settled, Keeper_fork_laws.settled row.phase with
  | Some (sequence, _), Some result ->
    Ok (Keeper_fork.pocket row.input ~sequence ~basis result)
  | None, _ | Some _, None -> Error "unsettled fork"
;;
