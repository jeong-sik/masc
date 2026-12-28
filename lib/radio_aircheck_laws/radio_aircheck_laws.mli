
val negb : bool -> bool



module Nat :
 sig
 end

val window : int

val in_full : bool -> bool -> bool -> bool

val complete : bool -> bool -> bool -> bool -> bool

val own_voice : bool -> bool -> bool -> bool -> bool -> bool

type bounds =
| Incomplete
| Reversed
| Recorded of int * int

val interval : int option -> int option -> bounds

val inside : int -> int option -> int -> bool

val retained : bool -> int -> int -> bool

val linked : int -> int list -> bool

val feedback : bool -> bool -> bool -> bool

type access =
| Elsewhere
| Forbidden
| Still_live
| Not_completed
| Shared
| Personal

val read_report :
  bool -> bool -> bool -> bool -> bool -> bool -> bool -> bool -> access

val offer_report : bool -> bool -> bool -> bool -> bool

type edit =
| No_line
| Unchanged
| Conflict
| Save

val edit_note : bool -> bool -> int -> int -> edit

type coverage = { covered_to : int; unlogged : int; gap_start : int;
                  longest : int }

val blank : int -> coverage

val advance : coverage -> int -> int -> coverage

val finish_at : int -> int -> int option -> int

val music_during : int -> int -> int -> int -> bool

val restart_at_cut : bool -> bool -> bool -> bool

val continuous : bool -> int option -> int -> bool

val presenter_start : bool -> bool -> bool -> bool -> bool -> bool

type offering =
| No_offer
| Offer_only
| With_lines

val cover_page : bool -> bool -> bool -> bool -> bool -> offering

val came_back : int -> int option -> bool

val sounded : bool -> bool -> bool -> bool -> bool -> bool

val set_aside : bool -> bool -> bool -> bool -> bool -> int -> int -> bool

val replayable : bool -> bool -> bool -> bool -> bool -> bool -> bool

val introduces : bool -> bool -> bool -> bool -> bool

type ('a, 'b) replay_item =
| Speech of 'a
| Music of 'b

val has_speech : ('a1, 'a2) replay_item list -> bool

val episode :
  ('a1, 'a2) replay_item list -> ('a1, 'a2) replay_item list

val release_sound : bool -> bool -> bool -> bool
