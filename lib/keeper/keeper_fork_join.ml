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

let same_audience (a:Keeper_fork.input) (b:Keeper_fork.input) =
  String.equal a.keeper b.keeper && String.equal a.trace b.trace
  && String.equal a.parent b.parent &&
  match a.source,b.source with
  | Thought {channel=None;_}, Thought {channel=None;_} -> true
  | Thought {channel=Some _;_}, Thought {channel=Some _;_} ->
    (match channel a,channel b with
     | Ok left,Ok right -> Channel.same_route left right
     | Error _,_ | _,Error _ -> false)
  | (Thought _ | Panel _ | Panel_delivery _), (Thought _ | Panel _ | Panel_delivery _) -> false
;;

let previous (row:Store.row) ~position ~basis =
  let* family = Store.family row |> Result.map_error Store.describe in
  let latest best (peer:Store.row) =
    match peer.settled with
    | Some (prior, _) when Keeper_fork_laws.recallable same_audience
        (fun x y -> Int64.compare x y < 0) (Fun.const false)
        Private row.input peer.input position prior peer.phase ->
      (match best with
       | Some (seen,_) when seen >= prior -> best
       | Some _ | None -> Some (prior,peer))
    | Some _ | None -> best in
  match List.fold_left latest None family with
  | None -> Ok None
  | Some (sequence,peer) ->
    let* result = Keeper_fork_laws.settled peer.phase
      |> Option.to_result ~none:"missing sibling result" in
    Ok (Some (Keeper_fork.pocket peer.input ~sequence ~basis result))
;;

let restore (row:Store.row) ~keeper ~trace ~post_id ~basis c =
  let* current = pocket row ~keeper ~trace ~post_id ~basis c in
  match row.input.source,row.settled,current with
  | Thought _,Some (position,_),`Assoc fields ->
    let* previous = previous row ~position ~basis in
    (match previous with
     | None -> Ok current
     | Some prior -> Ok (`Assoc (fields @ ["previous_proposal", prior])))
  | (Panel _ | Panel_delivery _),_,_ -> Ok current
  | Thought _,_,_ -> Error "invalid thought settlement"
;;
