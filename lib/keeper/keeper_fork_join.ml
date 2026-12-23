module Store = Keeper_fork_store
module Queue = Keeper_event_queue
module Channel = Keeper_continuation_channel

let ( let* ) = Result.bind

let channel (input : Keeper_fork.input) =
  match input.source with
  | Thought { channel = Some json; _ } -> Channel.of_yojson json
  | Thought { channel = None; _ } -> Ok (Channel.unrouted "private fork")
  | Dialogue _ -> Error "channel replies join the transcript directly"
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

let made_in (row : Store.row) =
  match row.input.source with
  | Thought { turn; _ } -> [ Ids.Turn_ref.of_string turn ]
  | Panel _ | Panel_delivery _ | Dialogue _ -> []
;;

let pocket row ~keeper ~trace ~post_id ~basis c =
  let* () = validate row ~keeper ~trace ~post_id c in
  match row.settled, Keeper_fork_laws.settled row.phase with
  | Some (sequence, _), Some result ->
    Ok (Keeper_fork.pocket row.input ~sequence ~basis result)
  | None, _ | Some _, None -> Error "unsettled fork"
;;

let same_route (input:Keeper_fork.input) target =
  match input.source, target with
  | Thought {channel=None;_}, None -> Ok true
  | Thought {channel=Some left;_}, Some right ->
    let* l = Channel.of_yojson left in
    let* r = Channel.of_yojson right in
    Ok (Channel.same_route l r)
  | Thought {channel=None;_}, Some _ | Thought {channel=Some _;_}, None
  | (Panel _ | Panel_delivery _ | Dialogue _), _ -> Ok false
;;

let same_audience (a:Keeper_fork.input) (b:Keeper_fork.input) =
  String.equal a.keeper b.keeper && String.equal a.trace b.trace
  && String.equal a.parent b.parent &&
  match b.source with
  | Thought r -> same_route a r.channel = Ok true
  | Panel _ | Panel_delivery _ | Dialogue _ -> false
;;

let previous (row:Store.row) ~position =
  let same_route = same_route row.input in
  let* peer = Store.previous_proposal row ~position ~same_route in
  match peer with
  | None -> Ok None
  | Some peer ->
    match peer.settled, Keeper_fork_laws.settled peer.phase with
    | Some (sequence,_), Some result when Keeper_fork_laws.recallable same_audience
        (fun x y -> Int64.compare x y < 0) row.input peer.input position sequence peer.phase ->
      Ok (Some (fun basis -> Keeper_fork.previous_pocket ~target:row.input peer.input ~sequence ~basis result))
    | _ -> Error (Store.Corrupt "unverified previous proposal")
;;

let prepare (row:Store.row) ~keeper ~trace ~post_id c =
  let* () = validate row ~keeper ~trace ~post_id c in
  let* position,_ = Option.to_result ~none:"unsettled fork" row.settled in
  let prior = match row.input.source with
    | Thought _ -> previous row ~position
    | Panel _ | Panel_delivery _ | Dialogue _ -> Ok None in
  Ok (fun ~basis ->
    let* current = pocket row ~keeper ~trace ~post_id ~basis c in
    (* The current receipt is mandatory. An unavailable prior must neither
       obstruct it nor cause a search for an older, superseded answer. *)
    match prior,current with
    | Ok None,_ -> Ok current
    | Ok (Some render),`Assoc fields ->
      Ok (`Assoc (fields @ ["previous_proposal",render basis]))
    | Error _,`Assoc fields ->
      Ok (`Assoc (fields @ ["previous_proposal_status", `String "unavailable"]))
    | (Ok (Some _) | Error _),_ -> Error "invalid thought settlement")
;;

let restore row ~keeper ~trace ~post_id ~basis c =
  let* project = prepare row ~keeper ~trace ~post_id c in
  project ~basis
;;
