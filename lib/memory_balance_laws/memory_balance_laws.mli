
val negb : bool -> bool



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
