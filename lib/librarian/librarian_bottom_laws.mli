
val negb : bool -> bool

val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type which =
| With_memory
| Alone

type 'fact vote =
| Measured of 'fact
| Bare
| Quiet

type judgment =
| All_inputs
| Every_size
| Bare_left
| Silent_left

type ('key, 'fact) votes = ('key * 'fact vote) list

val matches :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> ('a1 * 'a2) list

val read_vote : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) votes -> 'a2 vote

val learned : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) votes -> ('a1 * 'a2) list

val find_fact : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option

val call_list :
  ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) list -> 'a1 list -> 'a1 list

val has_size : 'a1 vote -> bool

val too_large : ('a1 -> bool) -> 'a1 vote -> bool

val withheld : 'a1 vote -> bool

val silent :
  ('a1 -> 'a1 -> bool) -> bool -> 'a1 list -> ('a1, 'a2) votes -> bool

val judge :
  ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> bool -> 'a1 list -> ('a1, 'a2)
  votes -> judgment

type ('key, 'fact) facts = ('key * 'fact) list

type ('key, 'fact, 'question) record_of =
  ('question * ('key, 'fact) facts) option

type ('key, 'fact, 'question) memory = { with_memory : ('key, 'fact,
                                                       'question) record_of;
                                         alone : ('key, 'fact, 'question)
                                                 record_of }

val empty : ('a1, 'a2, 'a3) memory

val held : ('a1, 'a2, 'a3) memory -> which -> ('a1, 'a2, 'a3) record_of

val put :
  ('a1, 'a2, 'a3) memory -> which -> ('a1, 'a2, 'a3) record_of -> ('a1, 'a2,
  'a3) memory

val known :
  ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3) memory -> which -> 'a3 -> ('a1,
  'a2) facts

val retain : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) facts -> ('a1 * 'a2) -> bool

val learn :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3) memory ->
  which -> 'a3 -> ('a1, 'a2) votes -> ('a1, 'a2, 'a3) memory

type action =
| Ask_again
| Start_alone
| Skip_size
| Stop_sized
| Rest_unsized
| Rest_silent

val choose : which -> bool -> bool -> judgment -> action

val consistent : which -> which -> which -> bool -> bool

val select :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) list -> ('a1 * 'a2) list

val e4 : bool -> bool -> bool -> bool

val decision :
  ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> which -> bool -> bool -> bool ->
  'a1 list -> ('a1, 'a2) votes -> action

type request =
| Unbounded
| Unit_limit of int
| Item_limit of int
| Item_alone

val request_kind : request -> which

val same_request : request -> request -> bool

val within : request -> int -> int -> bool

val readable : int -> int -> bool

val fits : request -> request -> which -> int -> int -> bool

val missing_offer :
  (bool -> bool -> int -> int -> bool -> bool) -> request -> request -> int
  -> int -> bool -> bool

val fill :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a3) -> 'a3 -> ('a1, 'a2) facts -> ('a1 ->
  'a3 option) -> 'a1 -> 'a1 * 'a3

val to_votes : ('a3 -> 'a2 vote) -> ('a1 * 'a3) list -> ('a1 * 'a2 vote) list
