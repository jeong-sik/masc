
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

val twice : int -> int -> int

val hard_limit : int -> int -> int

type 'reason verdict =
| Quiet
| Wake
| Refuse of int * 'reason

val growing : int -> int -> int -> bool

val classify : int -> int -> int -> int -> (unit -> 'a1 option) -> 'a1 verdict

module Routing :
 sig
  type ('workspace, 'dir, 'table) registry =
    'workspace -> ('dir * 'table) option

  val select :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a4) registry -> ('a4 -> 'a3 -> bool)
    -> 'a1 -> 'a2 -> 'a3 -> 'a4 option
 end

module Publication :
 sig
  type ('a, 'e) completion =
  | Returned of 'a
  | Threw of 'e

  val finish :
    ('a2 -> 'a2 -> 'a2) -> ('a1, 'a2) completion -> (unit, 'a2) completion ->
    ('a1, 'a2) completion

  type 'receipt boundary =
  | Not_written
  | Saved of 'receipt
  | Dispatched

  val publish : 'a1 boundary -> 'a1 boundary * 'a1 option
 end

module Notices :
 sig
  type 'failure decision =
  | Log
  | Defer of 'failure list

  val remember : ('a1 -> bool) -> 'a1 list -> 'a1 -> 'a1 decision

  type 'failure delivery =
  | Complete
  | Single of 'failure
  | Multiple of 'failure list

  val deliver : 'a1 list -> 'a1 delivery
 end

module Binding :
 sig
  val pick : ('a1 * 'a2) option -> (unit -> 'a1) -> 'a1 * 'a2 option

  val stable :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2 option) ->
    ('a1 * 'a2 option) -> bool
 end

module Revision :
 sig
  type 'a edit =
  | Preserve of 'a
  | Replace of (int -> 'a)

  type 'a action =
  | Unchanged of 'a
  | Save of 'a
  | Exhausted

  val plan : int -> int -> 'a1 edit -> 'a1 action
 end

module Retirement :
 sig
  type ('store, 'item) receipt = { location : 'store; revision : int;
                                   notice : 'item }

  val location : ('a1, 'a2) receipt -> 'a1

  val revision : ('a1, 'a2) receipt -> int

  val notice : ('a1, 'a2) receipt -> 'a2

  val capture : 'a1 -> int -> 'a2 list -> ('a1, 'a2) receipt list

  val acknowledged :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> int -> ('a1, 'a2)
    receipt list -> 'a2 -> bool

  val remaining :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> int -> ('a1, 'a2)
    receipt list -> 'a2 list -> 'a2 list

  val edit :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> int -> ('a1, 'a2)
    receipt list -> 'a2 list -> 'a3 -> (int -> 'a2 list -> 'a3) -> 'a3
    Revision.edit * int
 end

module Payload :
 sig
  val plus : int -> int -> int -> int

  val join : int -> int option -> int option -> int option

  val bytes : int option -> int

  val retained : int -> int option -> bool
 end

module Crossing :
 sig
  val revisit : int -> int -> int -> bool

  val confirm :
    int -> int -> int -> (unit -> (int * 'a1) option) -> 'a1 option
 end

module Replacement :
 sig
  type stage =
  | Preparing
  | Replacing
  | Refused
  | Installed of int

  type observation =
  | Enter
  | Before_rename
  | Renamed of int

  val step : stage -> observation -> stage

  type evidence =
  | Pre
  | Unknown
  | Post of int

  val classify : stage -> evidence

  val publication : stage -> int Publication.boundary
 end
