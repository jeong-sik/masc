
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
