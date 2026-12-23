
type state =
| Queued
| Running
| Confirmed
| Failed_before_effect
| Outcome_unknown

type package_status =
| Package_confirmed
| Package_failed_before_effect
| Package_outcome_unknown

type transfer =
| Not_attempted
| Started
| Completed

(** val worker_status : transfer -> bool -> package_status **)

let worker_status io has_result =
  match io with
  | Not_attempted ->
    if has_result then Package_confirmed else Package_failed_before_effect
  | Started -> Package_outcome_unknown
  | Completed ->
    if has_result then Package_confirmed else Package_outcome_unknown

type event =
| Dispatch_recorded
| Dispatch_record_failed
| Package_answered of package_status
| Result_not_kept
| Owner_gone
| Asked_again

(** val state_of_package : package_status -> state **)

let state_of_package = function
| Package_confirmed -> Confirmed
| Package_failed_before_effect -> Failed_before_effect
| Package_outcome_unknown -> Outcome_unknown

(** val settled : state -> bool **)

let settled = function
| Queued -> false
| Running -> false
| Confirmed -> true
| Failed_before_effect -> true
| Outcome_unknown -> true

(** val next : state -> event -> state option **)

let next s e =
  match s with
  | Queued ->
    (match e with
     | Dispatch_recorded -> Some Running
     | Dispatch_record_failed -> Some Failed_before_effect
     | Package_answered _ -> None
     | Result_not_kept -> None
     | Owner_gone -> Some Failed_before_effect
     | Asked_again -> None)
  | Running ->
    (match e with
     | Dispatch_recorded -> None
     | Dispatch_record_failed -> None
     | Package_answered status -> Some (state_of_package status)
     | Result_not_kept -> Some Outcome_unknown
     | Owner_gone -> Some Outcome_unknown
     | Asked_again -> None)
  | Confirmed -> None
  | Failed_before_effect -> None
  | Outcome_unknown -> None

type admission =
| Take_new
| Return_kept
| Refuse_other_caller
| Refuse_other_input

(** val admission_of : bool -> bool -> bool -> admission **)

let admission_of kept same_caller same_input =
  if kept
  then if same_caller
       then if same_input then Return_kept else Refuse_other_input
       else Refuse_other_caller
  else Take_new
