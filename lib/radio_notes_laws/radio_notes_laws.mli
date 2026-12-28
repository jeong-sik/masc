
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

val state_of : bool -> bool -> bool -> bool -> activity -> state

val include_artist : bool -> bool -> bool

val may_quote : bool -> bool -> bool -> bool
