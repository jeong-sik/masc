
val negb : bool -> bool

type turn =
| Statement
| First_question
| Follow_up
| Sign_off
| Comment
| Invalid_turn

val intention : bool -> bool -> bool -> bool -> bool -> turn

val suggestion : bool -> bool -> bool -> bool -> turn -> bool

val substitution : bool -> bool -> bool -> bool

val unintroduced : bool -> bool -> bool -> bool

val previous : bool -> bool -> bool -> bool
