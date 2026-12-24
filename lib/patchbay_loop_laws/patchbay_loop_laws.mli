
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val firstn : int -> 'a1 list -> 'a1 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type owner_kind =
| OK_Keeper
| OK_Group
| OK_Addon
| OK_Fusion
| OK_Walk
| OK_Other

type out_kind =
| OP_All
| OP_Turn_closed
| OP_All_idle
| OP_Action_completed
| OP_Addon_output
| OP_Fusion_settled
| OP_Fusion_degraded
| OP_Walk_end
| OP_Other

type filter_kind =
| FL_None
| FL_Addon_output_ref
| FL_Fusion_run_ref
| FL_Walk_result_ref
| FL_Other

type heard =
| H_Nothing
| H_Turn_end
| H_All_idle
| H_Turn_end_and_all_idle
| H_Action_end
| H_Addon_work_end
| H_Fusion_end
| H_Walk_end

val hears : owner_kind -> out_kind -> filter_kind -> heard

type in_kind =
| IP_Keeper_inbox
| IP_Group
| IP_Addon_act
| IP_Addon_refresh
| IP_Fusion_deliberate
| IP_Walk_run

type wake_kind =
| WK_Now
| WK_At_tick
| WK_Carry

type started =
| S_Nothing
| S_Turn
| S_Action
| S_Refresh
| S_Deliberation
| S_Walk

val starts : in_kind -> wake_kind -> started

type work =
| W_Turn
| W_Action
| W_Refresh
| W_Deliberation
| W_Walk

val follows : work -> heard -> bool -> bool

val asks : work -> started -> bool

val leaves_out : heard -> bool -> bool -> bool

val continues : work -> heard -> bool -> started -> bool -> bool -> bool

val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val add_new :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list * 'a1 list

val closure :
  ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 list) -> 'a1 list -> 'a1 list -> 'a1
  list -> 'a1 list

val reached_from :
  ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 list) -> 'a1 list -> 'a1 -> 'a1 list

val hold : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> (unit -> 'a1 list) -> bool

module Recipients :
 sig
  type 'u authority =
  | Operator
  | Owned of 'u
  | Shared

  type standing =
  | Active
  | Inactive
  | Unread_owner

  type 'u receiver =
  | Open
  | Person of 'u
  | Disabled
  | Unread

  type withhold =
  | Operator_patch_required
  | Owner_mismatch
  | Patch_owner_inactive

  type verdict =
  | Allow of bool
  | Await
  | Withhold of withhold

  val admission :
    ('a1 -> 'a1 -> bool) -> ('a1 -> standing) -> 'a1 authority -> (unit ->
    'a1 receiver) -> verdict

  val admitted : verdict -> bool

  val awaits : verdict -> bool

  val eligible : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1 list

  val targets :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 list -> bool) -> 'a1 list -> 'a1
    list

  type receipt =
  | Receipt_found
  | Receipt_absent
  | Receipt_unread

  val survey : ('a1 -> receipt) -> 'a1 list -> 'a1 list * bool

  val remaining : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

  val assign :
    ('a1 -> 'a1 -> bool) -> ('a1 -> receipt) -> int -> 'a1 list -> (unit ->
    'a1 list) -> 'a1 list option

  val enough : int -> int -> int -> bool

  type gap =
  | Delivery_history
  | Membership
  | Sending_group

  type 'a allocation =
  | Assigned of 'a list
  | Insufficient
  | Wait of gap

  val absent : ('a1 -> receipt) -> 'a1 -> bool

  val replaces : ('a1 -> receipt) -> 'a1 list -> 'a1 list -> bool

  val allocate :
    ('a1 -> 'a1 -> bool) -> ('a1 -> receipt) -> int -> 'a1 list -> 'a1 list
    -> 'a1 list -> (unit -> 'a1 list) -> 'a1 allocation
 end

module Tick :
 sig
  type row =
  | First_start
  | Cable_row of bool
  | Other_row

  val opens_on_a_persons_runtime : row -> bool

  type 'w writer =
  | Scheduler_writes of 'w
  | Cable_writes
  | Owner_not_read
  | Reply_needs_a_waking_cable
  | Reply_has_no_row

  val writer_of : 'a2 option -> bool -> 'a1 Recipients.receiver -> 'a2 writer

  type 'e origin =
  | Scheduled of bool
  | Carried of 'e
  | Unrelated

  val of_schedule : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 origin -> bool
 end

module Source :
 sig
  type policy =
  | Keep_every_refusal
  | Keep_retryable

  type 'a report =
  | Clear
  | Retry of 'a
  | Final of 'a

  type 'a decision =
  | Advance
  | Keep of 'a
  | Stopping of 'a

  val combine : 'a1 report -> 'a1 report -> 'a1 report

  val after : policy -> (unit -> bool) -> 'a1 report -> 'a1 decision
 end

module Cable :
 sig
  type origin =
  | Heard
  | Possible
  | Silent

  type gate =
  | Gate_opens
  | Gate_shuts
  | Gate_unread

  type condition =
  | Matches
  | Needs_links
  | Filtered

  type decision =
  | Pass
  | Skip
  | Shut
  | Check_source
  | Check_gate
  | Check_links

  val hearing : bool -> (unit -> bool) -> origin

  val route : origin -> condition -> (unit -> gate) -> decision

  val restrict : decision -> (unit -> bool) -> decision

  val both : gate -> gate -> gate

  val invert : gate -> gate

  val direct : bool -> (unit -> bool) -> (unit -> bool) -> bool
 end

module Roles :
 sig
  val free : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool

  val capacity :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> int -> int -> 'a1 list -> bool

  type 'k roster =
  | Absent
  | Listed
  | Pending of 'k list
  | Unlisted

  val hidden : 'a1 roster -> 'a1 list -> 'a1 list

  val possible : 'a1 roster -> (unit -> bool) -> bool

  val reserve :
    ('a2 -> 'a2 -> bool) -> 'a2 -> ('a2 * 'a1) option -> 'a1 option

  val idle :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 option -> 'a1 roster -> 'a1 list ->
    Cable.gate

  type member_status =
  | Member_idle
  | Member_busy
  | Member_stopped

  val resting : member_status -> bool

  val working : member_status -> bool

  val all_idle :
    'a1 roster -> member_status list -> member_status list -> Cable.gate

  val end_asks : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool -> bool

  type 'k target =
  | Named of 'k
  | Restricted of 'k
  | Unresolved
  | By_rank

  val owner :
    'a1 option -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> bool ->
    'a1 target

  val viable : ('a1 -> bool) -> bool -> 'a1 target -> bool
 end

module Declaration :
 sig
  type 'd file =
  | Found
  | Missing
  | Unread of 'd

  type 'd decision =
  | Enqueue of 'd option
  | Absent
  | Retry of 'd

  val classify : 'a1 file -> (unit -> 'a1 option) -> 'a1 decision

  val absent : 'a1 decision -> bool
 end

module Joint :
 sig
  type 'g test =
  | Fixed of bool
  | Atom of 'g
  | Invert of 'g test
  | Both of 'g test * 'g test

  type 'g claims = { yes : 'g list; no : 'g list }

  val yes : 'a1 claims -> 'a1 list

  val no : 'a1 claims -> 'a1 list

  val empty : 'a1 claims

  val add : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list

  val require :
    ('a1 -> 'a1 -> bool) -> 'a1 test -> bool -> 'a1 claims -> 'a1 claims

  val separate : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool

  val fits :
    ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 claims -> int -> 'a1 option
    -> int -> bool

  val coherent : ('a1 -> 'a1 -> bool) -> 'a1 claims -> bool

  val explore :
    ('a1 -> 'a1 -> bool) -> ('a1 claims -> bool) -> 'a1 test -> 'a1 claims ->
    (bool -> 'a1 claims -> bool) -> bool

  val permits :
    ('a1 -> 'a1 -> bool) -> ('a1 claims -> bool) -> 'a1 test -> bool

  val essential :
    ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 claims -> 'a1 -> 'a2 list ->
    'a2 option

  val deficit : ('a1 -> bool) -> int -> int -> 'a1 list -> int
 end
