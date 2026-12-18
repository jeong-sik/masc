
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

val branch_step :
  ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) event -> ('a1, 'a2, 'a3) phase
  option
