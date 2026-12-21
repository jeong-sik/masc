
type state =
| Quiet
| Requested
| Walking of bool * bool
| Batching of bool
| Finishing of bool
| Retired

type event =
| Request
| Begin_walk of bool
| Accepted
| Walk_ended
| Retire

val advance : state -> event -> state

type decision =
| Wait
| Act
| Start
| Publish of state

val take : state -> bool -> decision

val refresh_dependents : state -> bool
