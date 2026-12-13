
val negb : bool -> bool

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

type change = { revision : int; placed : bool; added : int; removed : int }

val before_count : int -> int -> change -> int option

val collect :
  int -> int -> int -> change list -> int list -> (int * int list) option

val reconstruct : int -> int -> change list -> (int * int list) option

module Window :
 sig
  type entry = { number : int; linked : bool; delta : change }

  val number : entry -> int

  val linked : entry -> bool

  val delta : entry -> change

  type state = { head : int; ceiling : int; count : int }

  val head : state -> int

  val ceiling : state -> int

  val count : state -> int

  val back : int -> state -> entry -> state option

  val rewind : int -> state -> entry list -> state option

  val end_total :
    int -> bool -> bool -> state -> entry list -> entry list -> int option
 end

module World :
 sig
  type visibility =
  | Absent
  | Private
  | Active
  | Retired

  type operation =
  | Insert
  | Update
  | Retract
  | Hidden
  | Auxiliary
  | Unresolved

  val contribution :
    operation -> visibility -> visibility -> (int * int) option
 end

module Hour :
 sig
  val next : int -> int -> bool

  type edge = { serial : int; version : int; base_matches : bool;
                unchanged : bool }

  val serial : edge -> int

  val version : edge -> int

  val base_matches : edge -> bool

  val unchanged : edge -> bool

  val follows : int -> int -> edge -> bool

  type attachment =
  | Extend
  | Genesis
  | Cut

  val attach : (int * int) option -> bool -> edge -> attachment

  type observation =
  | Exact
  | Preceding
  | Different of int
  | Missing
  | Invalid

  type plan =
  | Snapshot
  | Apply_tail
  | Inspect_successor
  | From_zero
  | Uncertain

  val choose : bool -> int -> observation -> plan
 end

module Projection :
 sig
  val after_count : int -> int -> change -> int option

  val successor : (int * int) -> Hour.observation -> bool -> Hour.edge -> bool
 end

module Pending :
 sig
  val confirm : int -> int -> change -> int option -> int option
 end

module Stock :
 sig
  type 'k movement = { at_revision : int; dated : bool; losses : 'k list;
                       touches : 'k list; gains : 'k list }

  val at_revision : 'a1 movement -> int

  val dated : 'a1 movement -> bool

  val losses : 'a1 movement -> 'a1 list

  val touches : 'a1 movement -> 'a1 list

  val gains : 'a1 movement -> 'a1 list

  val counts : 'a1 movement -> change

  val reverse : 'a1 movement -> 'a1 movement

  val edit :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 list -> 'a2
    option

  val absent : ('a1 -> 'a2 -> bool) -> 'a1 -> 'a2 -> bool

  val update :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) -> int
    -> ('a2 * int) -> 'a1 movement -> ('a2 * int) option
 end

module Series :
 sig
  type link =
  | Stable
  | Image of bool
  | Indirect

  val extends : link -> bool

  type 'a stream = { supported : bool; all_points : 'a list;
                     witnessed : 'a list }

  val supported : 'a1 stream -> bool

  val all_points : 'a1 stream -> 'a1 list

  val witnessed : 'a1 stream -> 'a1 list

  val start : 'a1 stream

  val dated : link -> 'a1 option -> 'a1 option

  val keep : 'a1 option -> 'a1 list -> 'a1 list

  val push : 'a1 stream -> link -> 'a1 option -> 'a1 stream

  val finish : bool -> 'a1 stream -> 'a1 list
 end

module Direct :
 sig
  type 'k request =
  | Remember of 'k
  | Supersede of 'k * 'k
  | Retract of 'k

  type 'k reason =
  | Replacement of 'k
  | Retraction of bool
  | Support_lost
  | Other

  val names : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list -> bool

  val support : ('a1 * 'a1 reason) -> bool

  val removes :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> ('a1 * 'a1 reason) list ->
    bool

  val consistent :
    ('a1 -> 'a1 -> bool) -> 'a1 request -> 'a1 list -> 'a1 list -> ('a1 * 'a1
    reason) list -> bool
 end

module Support :
 sig
  val available : ('a1 -> bool) -> 'a1 list list -> bool

  val justified :
    ('a1 list -> 'a1 list -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1
    -> 'a1 list list -> 'a1 list -> 'a1 list -> bool
 end

module Detail :
 sig
  type kind =
  | Write
  | Withdrawal

  val infer :
    kind -> 'a1 list -> 'a1 list -> ('a1 * 'a1 Direct.reason) list -> 'a1
    Direct.request option

  val possible :
    ('a1 -> 'a1 -> bool) -> kind -> 'a1 list -> 'a1 list -> ('a1 * 'a1
    Direct.reason) list -> bool

  val prefix : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

  val appended : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool
 end
