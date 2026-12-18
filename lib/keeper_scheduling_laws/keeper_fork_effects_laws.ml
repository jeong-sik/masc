
type receipt =
| Confirmed
| Not_applied
| Unknown_receipt

type 'e journal = ('e * receipt) list

type ('d, 'p, 'e) outcome =
| Answered of 'd * 'e journal
| Handed_back of 'e journal
| Failed of 'p * 'e journal
| Cancelled of 'e journal
| Interrupted of 'p * 'e journal

type ('d, 'p, 'e) phase =
| Awaiting_snapshot
| Waiting
| Running of 'e journal
| Acting of 'e journal * 'e
| Draining of 'e journal * 'e
| Stopping of 'e journal
| Ready of ('d, 'p, 'e) outcome
| Joined of ('d, 'p, 'e) outcome

type ('d, 'p, 'e) event =
| Seal_accepted
| Seal_refused of 'p
| Start
| Intend_granted of 'e
| Intend_refused of 'e
| Settle of receipt
| Return of 'd
| Hand_back
| Fail of 'p
| Stop
| Stopped
| Recover of 'p
| Join_accepted
| Join_failed of 'p

(** val branch_step :
    ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) event -> ('a1, 'a2, 'a3) phase
    option **)

let branch_step s a =
  match s with
  | Awaiting_snapshot ->
    (match a with
     | Seal_accepted -> Some Waiting
     | Seal_refused p -> Some (Ready (Failed (p, [])))
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready (Cancelled []))
     | Stopped -> None
     | Recover _ -> Some Awaiting_snapshot
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Waiting ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> Some (Running [])
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready (Cancelled []))
     | Stopped -> None
     | Recover _ -> Some Waiting
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Running j ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted e -> Some (Acting (j, e))
     | Intend_refused _ -> Some (Running j)
     | Settle _ -> None
     | Return d -> Some (Ready (Answered (d, j)))
     | Hand_back -> Some (Ready (Handed_back j))
     | Fail p -> Some (Ready (Failed (p, j)))
     | Stop -> Some (Stopping j)
     | Stopped -> None
     | Recover p ->
       (match j with
        | [] -> Some Waiting
        | _ :: _ -> Some (Ready (Interrupted (p, j))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Acting (j, e) ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle r -> Some (Running (Stdlib.List.append j ((e, r) :: [])))
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Draining (j, e))
     | Stopped -> None
     | Recover p ->
       Some (Ready (Interrupted (p,
         (Stdlib.List.append j ((e, Unknown_receipt) :: [])))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Draining (j, e) ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle r ->
       Some (Ready (Cancelled (Stdlib.List.append j ((e, r) :: []))))
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Draining (j, e))
     | Stopped -> None
     | Recover _ ->
       Some (Ready (Cancelled
         (Stdlib.List.append j ((e, Unknown_receipt) :: []))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Stopping j ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Stopping j)
     | Stopped -> Some (Ready (Cancelled j))
     | Recover _ -> Some (Ready (Cancelled j))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Ready o ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready o)
     | Stopped -> None
     | Recover _ -> Some (Ready o)
     | Join_accepted -> Some (Joined o)
     | Join_failed _ -> Some (Ready o))
  | Joined o ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Joined o)
     | Stopped -> None
     | Recover _ -> Some (Joined o)
     | Join_accepted -> None
     | Join_failed _ -> None)
