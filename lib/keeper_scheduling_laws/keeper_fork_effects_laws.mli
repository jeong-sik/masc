
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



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

val outcome_journal : ('a1, 'a2, 'a3) outcome -> 'a3 journal

type 's claim =
| Whole
| Scoped of 's * 's list
| Ordered

val scopes_meet : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

val conflict : ('a1 -> 'a1 -> bool) -> 'a1 claim -> 'a1 claim -> bool

type ('l, 't, 'b) holder =
| Branch_holder of 'b * 'l
| Main_holder of 'l * 't

type ('s, 'l, 't) main_slot_state =
| Main_free
| Main_waiting of 'l * 't * 's claim

type ('s, 'l, 't, 'b) arbiter = { held : (('l, 't, 'b) holder * 's claim) list;
                                  cur : 'l option;
                                  main_slot : ('s, 'l, 't) main_slot_state }

type ('s, 'l, 't, 'b) arbiter_event =
| Branch_asks of 'b * 'l * 's claim
| Main_asks of 'l * 't * 's claim
| Branch_done of 'b * 'l
| Main_done of 'l * 't
| Main_withdraws of 'l * 't
| Lifetime_begins of 'l
| Server_start

type reason =
| Held_elsewhere
| Unknown_scope
| Not_authorized
| Already_waiting

type answer =
| Granted
| Queued
| Refused of reason
| Released
| Main_granted
| Wait_ended
| Recorded

val same_holder :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  ('a1, 'a2, 'a3) holder -> ('a1, 'a2, 'a3) holder -> bool

val without :
  ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a4 -> 'a4 -> bool) ->
  ('a2, 'a3, 'a4) holder -> (('a2, 'a3, 'a4) holder * 'a1 claim) list ->
  (('a2, 'a3, 'a4) holder * 'a1 claim) list

val clashes :
  ('a1 -> 'a1 -> bool) -> 'a1 claim -> (('a2, 'a3, 'a4) holder * 'a1 claim)
  list -> bool

val current : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool

val grant :
  ('a2, 'a3, 'a4) holder -> 'a1 claim -> ('a1, 'a2, 'a3, 'a4) arbiter ->
  ('a1, 'a2, 'a3, 'a4) arbiter

val empty_arbiter : ('a1, 'a2, 'a3, 'a4) arbiter

val wake :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  ('a4 -> 'a4 -> bool) -> (('a2, 'a3, 'a4) holder * 'a1 claim) list -> 'a2
  option -> 'a2 -> 'a3 -> 'a1 claim -> ('a1, 'a2, 'a3, 'a4) arbiter * answer

val arbiter_step :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  ('a4 -> 'a4 -> bool) -> ('a1, 'a2, 'a3, 'a4) arbiter -> ('a1, 'a2, 'a3,
  'a4) arbiter_event -> ('a1, 'a2, 'a3, 'a4) arbiter * answer

type origin =
| Channel
| Not_channel

type target =
| Answer_confirmed
| Answer_unknown
| Hand_to_turn
| Parent_queue

type reply_seen =
| Seen_none
| Seen_unknown
| Seen_confirmed

val stronger : reply_seen -> reply_seen -> reply_seen

val receipt_seen : receipt -> reply_seen

val replies_seen : ('a1 -> bool) -> ('a1 * receipt) list -> reply_seen

val after_join : ('a3 -> bool) -> origin -> ('a1, 'a2, 'a3) outcome -> target
