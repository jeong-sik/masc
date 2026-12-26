
val negb : bool -> bool



module Nat :
 sig
 end

type state =
| Pending
| Played
| Replied
| Dismissed

type request = { rq_channel : string; rq_song : string option;
                 rq_state : state; rq_reply : string option;
                 rq_coming : bool; rq_prepared : bool; rq_created : int;
                 rq_place : int }

val undecided : state -> bool

val pending : request -> bool

val recent : int option -> request -> bool

val unanswered : int option -> request -> bool

val holds_airtime : int option -> request -> bool

val has_room : int -> int -> bool

type refusal =
| Elsewhere
| Another_song
| Taken

val other_song : string option -> string option -> bool

val free : request -> bool

val refuses : string -> string option -> request -> refusal option

type settlement =
| Answered_in_words
| Turned_down

val outcome : settlement -> state

val settles : settlement -> request -> state option

val answered_by : string -> request -> bool

val aired : bool -> string -> request -> state option

val carries : string -> string -> bool -> request -> bool

val on_its_way : request -> bool

val fresh : int option -> request -> bool

val older : request -> request -> bool

val before : int option -> request -> request -> bool

type claim =
| Check_play
| Say of settlement

type resolution =
| Unchanged
| Not_played
| Already_handled
| Save of settlement

val claimed : claim -> state

val same_state : state -> state -> bool

val respond : claim -> request -> resolution
