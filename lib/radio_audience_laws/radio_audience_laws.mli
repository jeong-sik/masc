
val negb : bool -> bool

val length : 'a1 list -> int

module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'state tab = { tb_key : string; tb_heard : int; tb_state : 'state }

val own : string -> 'a1 tab -> bool

val still_here : int -> int -> 'a1 tab list -> 'a1 tab list

val without : string -> 'a1 tab list -> 'a1 tab list

val full : int -> string -> 'a1 tab list -> bool

val heard : string -> int -> 'a1 -> 'a1 tab

val takes :
  int -> string -> int -> 'a1 option -> 'a1 tab list -> 'a1 tab list option

val counted : ('a1 -> bool) -> 'a1 tab list -> int

val begins : int -> int -> int -> int

val ends : int -> int -> int -> int

val within : int -> int -> int -> int -> int

val lowest : int option -> int -> int

val highest : int option -> int -> int

val added : int option -> int -> int

val counts_from : int -> int -> int option -> int

val due : int -> int -> bool

type ('limits, 'query) access =
| Counting_off
| Invalid_values of string
| Unknown_channel of 'query
| Show of 'limits * 'query

val report :
  'a1 option -> (unit -> ('a2, string) result) -> ('a2 -> bool) -> ('a1, 'a2)
  access

val includes : string option -> string -> bool

val first_hour : int -> int -> int -> int

val complete : int -> int -> int -> bool

val newest :
  (int -> 'a1 list -> bool) -> int -> 'a1 list -> (int * 'a1 list) option

val page : (int -> 'a1 list -> bool) -> 'a1 list -> int * 'a1 list
