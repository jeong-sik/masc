
val negb : bool -> bool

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
