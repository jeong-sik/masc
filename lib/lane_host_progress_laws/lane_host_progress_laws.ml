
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

(** val advance : state -> event -> state **)

let advance s = function
| Request ->
  (match s with
   | Quiet -> Requested
   | Requested -> Requested
   | Walking (_, dirty) -> Walking (true, dirty)
   | Finishing _ -> Finishing true
   | Retired -> Retired)
| Accepted ->
  (match s with
   | Quiet -> s
   | Requested -> s
   | Walking (again, _) -> Walking (again, true)
   | Finishing _ -> s
   | Retired -> s)
| Walk_ended ->
  (match s with
   | Quiet -> s
   | Requested -> s
   | Walking (again, _) -> Finishing again
   | Finishing _ -> s
   | Retired -> s)
| Retire -> Retired

type decision =
| Wait
| Act
| Start of state
| Publish of state

(** val take : state -> bool -> decision **)

let take s queued =
  match s with
  | Quiet -> if queued then Act else Wait
  | Requested -> if queued then Act else Start (Walking (false, false))
  | Walking (again, dirty) ->
    if dirty then Publish (Walking (again, false)) else Wait
  | Finishing again -> Publish (if again then Requested else Quiet)
  | Retired -> Wait
