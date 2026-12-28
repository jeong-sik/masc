
val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val only : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

type refusal =
| Another_host
| Packed
| Not_json
| Another_site

val at_the_door :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool -> refusal option

val to_change :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool -> refusal option

val trusts_address : bool -> bool -> int -> int -> bool

val recent : int -> int -> int list -> int list

val one_more : int -> int -> int list -> int list option

val asks_again : int -> int -> int -> int list -> int list option

type seat =
| Welcome
| Enough
| Full

val seat_for : ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 -> 'a1 list -> seat

val subscribe :
  ('a1 -> 'a1 -> bool) -> bool -> int -> int -> 'a1 -> 'a1 list -> seat

val room : int -> 'a1 list -> 'a1 list

val waits : int -> 'a1 list -> 'a1 -> 'a1 list

val span : int -> int -> (int * int) option

val newest : int -> int

val within : int -> int -> int -> (int * int) option

val part : int -> int option -> int option -> (int * int) option

val piece_end : int -> int -> int -> int

type count =
| Unspecified
| Malformed
| Negative
| Given of int

type discovery =
| No_search
| Bad_limit
| Search_for of int

val page_size : int -> int -> count -> int option

val discover : int -> int -> bool -> count -> discovery

val link_order : bool -> 'a1 option -> 'a1 option -> 'a1 list

type ('song, 'link, 'word) wish =
| Our_song of 'song
| Linked of 'link
| Typed of 'word

val wished :
  'a1 option -> 'a2 list -> 'a3 option -> ('a1, 'a2, 'a3) wish option

val is_for_now : int option -> int -> bool

val may_read : bool -> bool -> bool

val next_script : int -> int -> int option

val picture_age : int -> int -> int -> int -> int option
