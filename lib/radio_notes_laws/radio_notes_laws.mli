
val negb : bool -> bool



module Nat :
 sig
 end

type activity =
| Unlisted
| Waiting
| Settled

type state =
| No_number
| Unreadable
| Not_looked_up
| Looking_up
| No_notes
| Ready

type evidence =
| Unnumbered
| Broken
| Partial of activity
| Complete of bool

val state_of : evidence -> state

val include_artist : bool -> bool -> bool

val may_quote : bool -> bool -> bool -> bool

type pause =
| Retry of int
| Cached of int
| Invalid

val due : int -> pause option -> bool

val progress : bool -> int -> pause option -> activity

val settle : int -> int -> int option -> pause

type 'a finding =
| Collected
| Deferred of 'a
| Malformed of 'a

val together : 'a1 finding -> 'a1 finding -> 'a1 finding
