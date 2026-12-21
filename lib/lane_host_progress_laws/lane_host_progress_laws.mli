
type state =
| Quiet
| Requested
| Walking of bool * bool
| Finishing of bool
| Retired

type event =
| Request
| Accepted
| Walk_ended
| Retire

val advance : state -> event -> state

type decision =
| Wait
| Act
| Start of state
| Publish of state

val take : state -> bool -> decision
