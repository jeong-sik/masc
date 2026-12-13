
val negb : bool -> bool



module Nat :
 sig
 end

type 'stop notice =
| Offline
| Not_started
| Booting
| Busy
| Retired
| Stopped of 'stop
| Changed
| Mismatch
| Journal_mismatch

type ('stop, 'stamp) observation =
| Unchecked of 'stop notice
| Published of 'stamp

type 'stop assessment = { warning : 'stop notice option; incomplete : bool }

val warn : 'a1 notice -> 'a1 assessment

val decide :
  ('a2 -> 'a2 -> bool) -> ('a2 -> bool) -> ('a1, 'a2) observation -> ('a1,
  'a2) observation -> 'a1 assessment

val checked : ('a1 -> 'a1 -> bool) -> int -> 'a1 -> (int * 'a1) option -> bool

val reconcile : 'a1 assessment -> 'a1 assessment -> bool -> 'a1 assessment

val admission : 'a1 assessment -> bool -> bool -> bool

val covers : ('a1 -> int) -> int -> int -> 'a1 list -> bool

val exact_tail :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 -> (int * 'a1) option -> bool

val with_history : 'a1 assessment -> bool -> 'a1 assessment

val may_fold : ('a1 -> int) -> int -> int -> 'a1 list -> bool -> bool -> bool

type inventory =
| Joined
| Current_only
| Split_store

val inventory_read :
  ('a1 -> 'a1 -> bool) -> (int * 'a1) option -> (int * 'a1) option -> bool ->
  int -> inventory

val inherit_origin : bool -> bool -> bool -> bool

val may_vanish : bool -> bool -> bool -> bool -> bool -> bool

val witnessed : bool -> int option -> 'a1 list -> 'a1 list

val covered_after : int -> int option -> int

module Front :
 sig
  type row =
  | Closes
  | Resets
  | Opens
  | Broken

  type inspection =
  | Pass
  | Reset
  | Reject

  val start : int -> int option -> int

  val reached : int -> int option -> int -> bool

  val spans : int -> int -> int -> bool

  val inspect : int -> bool -> int option -> int -> int -> row -> inspection

  val anchor : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool

  val behind : int -> int -> bool

  type 'id view =
  | Unavailable
  | At of 'id * int * bool

  type reply =
  | Continue
  | Carry

  val resolve :
    ('a1 -> 'a1 -> bool) -> 'a1 view -> 'a1 option -> bool -> reply

  val joins :
    ('a1 -> 'a1 -> bool) -> int -> int -> int -> 'a1 -> 'a1 -> bool -> bool
    -> bool
 end

module Turn :
 sig
  type 'problem location =
  | No_unit
  | Unresolved of 'problem
  | Covered of int

  type ('failure, 'problem, 'summary) observed =
  | No_view of 'failure
  | View of 'problem location * 'summary option

  type ('failure, 'problem) note =
  | Unavailable of 'failure
  | Nothing_read
  | Invalid of 'problem

  val send :
    (('a1, 'a2) note -> 'a4) -> (int -> 'a3 option -> 'a4) -> ('a1, 'a2, 'a3)
    observed -> 'a4

  val working_state :
    ('a1 -> 'a2 option) -> 'a1 option -> 'a2 option option -> 'a2 option
 end

val standalone : int option -> bool -> bool

module Counts :
 sig
  val foreign : int option -> int -> int -> int -> bool

  type plan =
  | Live_only
  | Lower_bound
  | Complete

  val select : ('a1 -> int) -> bool -> bool -> int -> int -> 'a1 list -> plan
 end

module Generation :
 sig
  type span = { first : int; tip : int }

  val first : span -> int

  type entry =
  | Started of int
  | Commit of int
  | Damage

  val next : span -> entry -> span

  val contains : span -> int -> bool
 end

module Counters :
 sig
  type header =
  | Missing
  | Legacy
  | Sealed of bool
  | Duplicate

  type decision =
  | Empty
  | Use
  | Partial
  | Reconstruct
  | Refuse

  val decide : header -> bool -> bool -> decision

  val increment : int -> int -> bool -> int * bool
 end

module Recovery :
 sig
  val possible : int -> int -> bool

  val decide :
    int -> int -> bool -> Counters.header -> bool -> Counters.decision

  val candidate : bool -> bool -> int -> 'a1 list -> 'a1 list -> 'a1 list
 end

module Replay :
 sig
  val keep : bool -> bool -> bool -> bool

  val previous : bool -> 'a1 list -> 'a1 list -> 'a1 list

  type test =
  | Exact
  | At_most
  | Inserts_only

  val compare : bool -> bool -> bool -> test
 end

module LegacyFold :
 sig
  val exits : bool -> bool -> int option -> int -> 'a1 list -> 'a1 list
 end
