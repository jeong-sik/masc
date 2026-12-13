
module Nat :
 sig
 end

type change = { revision : int; placed : bool; added : int; removed : int }

val before_count : int -> int -> change -> int option

val collect :
  int -> int -> int -> change list -> int list -> (int * int list) option

val reconstruct : int -> int -> change list -> (int * int list) option
