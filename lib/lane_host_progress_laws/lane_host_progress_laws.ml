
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

(** val advance : state -> event -> state **)

let advance s = function
| Request ->
  (match s with
   | Quiet -> Requested
   | Requested -> Requested
   | Walking (_, dirty) -> Walking (true, dirty)
   | Batching _ -> Batching true
   | Finishing _ -> Finishing true
   | Retired -> Retired)
| Begin_walk batch ->
  (match s with
   | Quiet -> s
   | Requested -> if batch then Batching false else Walking (false, false)
   | Walking (_, _) -> s
   | Batching _ -> s
   | Finishing _ -> s
   | Retired -> s)
| Accepted ->
  (match s with
   | Quiet -> s
   | Requested -> s
   | Walking (again, _) -> Walking (again, true)
   | Batching _ -> s
   | Finishing _ -> s
   | Retired -> s)
| Walk_ended ->
  (match s with
   | Quiet -> s
   | Requested -> s
   | Walking (again, _) -> Finishing again
   | Batching again -> if again then Requested else Quiet
   | Finishing _ -> s
   | Retired -> s)
| Retire -> Retired

type decision =
| Wait
| Act
| Start
| Publish of state

(** val take : state -> bool -> decision **)

let take s queued =
  match s with
  | Quiet -> if queued then Act else Wait
  | Requested -> if queued then Act else Start
  | Walking (again, dirty) ->
    if dirty then Publish (Walking (again, false)) else Wait
  | Batching _ -> Wait
  | Finishing again -> Publish (if again then Requested else Quiet)
  | Retired -> Wait

(** val refresh_dependents : state -> bool **)

let refresh_dependents = function
| Quiet -> true
| Requested -> false
| Walking (_, _) -> false
| Batching _ -> false
| Finishing _ -> false
| Retired -> false
