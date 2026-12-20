
val negb : bool -> bool

val length : 'a1 list -> int

val add : int -> int -> int

val mul : int -> int -> int

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type cause =
| OperatorAnswerUnkeepable
| DecisionUnanswered
| NarrationRequestUnfit
| NarrationAnswerUnkeepable

type ending =
| GoalMet
| GoalMissed
| PartyDown
| StoppedByOperator
| Broken of cause

type state =
| Empty
| Playing of int
| Over of int * ending

type request =
| Open
| Finish of ending
| Play
| Picture

val step : state -> request -> state option

val next : state -> request -> state

val number : state -> int

val next_number : state -> int

type choice =
| Next
| Design
| Stop

val broken : ending -> bool

val opens_next : choice -> ending -> bool

val designs_next : choice -> ending -> bool

val state_opens_next : choice -> state -> bool

type points = { goal : int; success : int; survivor : int }

type tally = { rolls : bool list; standing : bool list; result : ending }

val count : bool list -> int

val met : ending -> bool

val score_counts : points -> bool -> int -> int -> int

val score : points -> tally -> int
