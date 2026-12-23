
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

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
| Withdrawn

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
     | Asked_again -> None
     | Withdrawn -> Some Failed_before_effect)
  | Running ->
    (match e with
     | Dispatch_recorded -> None
     | Dispatch_record_failed -> None
     | Package_answered status -> Some (state_of_package status)
     | Result_not_kept -> Some Outcome_unknown
     | Owner_gone -> Some Outcome_unknown
     | Asked_again -> None
     | Withdrawn -> None)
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

(** val may_have_started : state -> bool -> bool **)

let may_have_started s asked =
  match s with
  | Queued -> false
  | Running -> true
  | Confirmed -> true
  | Failed_before_effect -> asked
  | Outcome_unknown -> true

(** val waits_in_a_queue : state -> bool **)

let waits_in_a_queue = function
| Queued -> true
| Running -> false
| Confirmed -> false
| Failed_before_effect -> false
| Outcome_unknown -> false

type 'worker installation =
| Unread
| Not_declared
| Switched_off
| Without_worker
| With_worker of 'worker

type wait =
| Until_declarations_are_read
| Until_a_worker_attaches
| Until_its_turn

type ending =
| Declaration_missing
| Declaration_off
| Start_not_recorded

type ('receipt, 'worker) due_act =
| Over of 'receipt
| Wait of wait
| Give_to of 'worker
| Give_up of ending

(** val began : ('a1 -> state) -> ('a1 -> bool) -> 'a1 -> bool **)

let began state_of asked r =
  may_have_started (state_of r) (asked r)

(** val in_a_queue : ('a1 -> state) -> 'a1 -> bool **)

let in_a_queue state_of r =
  waits_in_a_queue (state_of r)

(** val due_act_of :
    ('a1 -> state) -> ('a1 -> bool) -> ('a2 -> 'a1 -> bool) -> 'a1 list ->
    'a2 installation -> ('a1, 'a2) due_act **)

let due_act_of state_of asked is_of kept now =
  match find (began state_of asked) kept with
  | Some r -> Over r
  | None ->
    if existsb (in_a_queue state_of) kept
    then Wait Until_its_turn
    else (match now with
          | Unread -> Wait Until_declarations_are_read
          | Not_declared -> Give_up Declaration_missing
          | Switched_off -> Give_up Declaration_off
          | Without_worker -> Wait Until_a_worker_attaches
          | With_worker its ->
            if existsb (is_of its) kept
            then Give_up Start_not_recorded
            else Give_to its)
