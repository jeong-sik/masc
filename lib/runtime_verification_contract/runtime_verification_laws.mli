
val negb : bool -> bool

val eqb : bool -> bool -> bool

type answer =
| Passed
| Empty
| Unidentified
| No_call
| Unconsumed

type claim =
| Answered of answer
| Interrupted
| Before_call

val judge : bool -> bool -> bool -> bool -> answer

val returned : answer -> bool

val same_answer : answer -> answer -> bool

val agrees : claim -> bool -> bool -> bool -> bool -> bool
