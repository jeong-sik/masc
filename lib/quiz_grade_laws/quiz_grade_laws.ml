
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type verdict =
| Correct
| Incorrect
| Skipped
| Awaiting_judgment
| Void

type 'id response =
| Chose of 'id list
| Wrote
| Left_out

type 'id key =
| Choices of 'id list
| Points

(** val all_in : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let all_in same these those =
  forallb (fun one -> existsb (same one) those) these

(** val same_choices :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let same_choices same chosen right =
  (&&) (all_in same chosen right) (all_in same right chosen)

type worth =
| Worth of verdict
| No_choices

(** val by_key : ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> worth **)

let by_key same answer right =
  match answer with
  | Chose chosen ->
    (match right with
     | Choices ids ->
       Worth (if same_choices same chosen ids then Correct else Incorrect)
     | Points -> No_choices)
  | Wrote -> Worth Awaiting_judgment
  | Left_out -> Worth Skipped

type judgment =
| Right
| Wrong
| Not_counted

(** val judged : judgment -> verdict **)

let judged = function
| Right -> Correct
| Wrong -> Incorrect
| Not_counted -> Void

type 'request line =
| Asked_for of 'request
| Judged of 'request * judgment
| Could_not of 'request
| Objected

(** val last_judgment : 'a1 line list -> judgment option **)

let rec last_judgment = function
| [] -> None
| l :: older ->
  (match l with
   | Asked_for _ -> last_judgment older
   | Judged (_, how) -> Some how
   | Could_not _ -> last_judgment older
   | Objected -> last_judgment older)

(** val worth_of :
    ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> 'a2 line list -> worth **)

let worth_of same answer right lines =
  match last_judgment lines with
  | Some how -> Worth (judged how)
  | None -> by_key same answer right

type 'request standing =
| Nothing_asked
| Waits_for of 'request
| Failed_for of 'request
| Settled
| Only_objected

(** val standing_of : 'a1 line list -> 'a1 standing **)

let standing_of = function
| [] -> Nothing_asked
| l :: _ ->
  (match l with
   | Asked_for which -> Waits_for which
   | Judged (_, _) -> Settled
   | Could_not which -> Failed_for which
   | Objected -> Only_objected)

type 'request opening =
| Open_it
| While_one_waits of 'request
| Twice

(** val may_open : bool -> 'a1 line list -> 'a1 opening **)

let may_open used lines =
  match standing_of lines with
  | Nothing_asked -> if used then Twice else Open_it
  | Waits_for which -> While_one_waits which
  | Failed_for _ -> if used then Twice else Open_it
  | Settled -> if used then Twice else Open_it
  | Only_objected -> if used then Twice else Open_it

(** val is_waited_for :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 line list -> bool **)

let is_waited_for same which lines =
  match standing_of lines with
  | Nothing_asked -> false
  | Waits_for asked0 -> same asked0 which
  | Failed_for _ -> false
  | Settled -> false
  | Only_objected -> false

(** val wants_a_grade : 'a1 response -> 'a2 line list -> bool **)

let wants_a_grade answer lines =
  match standing_of lines with
  | Nothing_asked ->
    (match answer with
     | Chose _ -> false
     | Wrote -> true
     | Left_out -> false)
  | Waits_for _ -> false
  | Failed_for _ -> true
  | Settled -> false
  | Only_objected -> true

(** val unheard : 'a1 line list -> bool **)

let rec unheard = function
| [] -> false
| l :: older ->
  (match l with
   | Asked_for _ -> unheard older
   | Judged (_, _) -> false
   | Could_not _ -> unheard older
   | Objected -> true)

type asked =
| It_waits
| It_failed

(** val once_asked : bool -> asked **)

let once_asked = function
| true -> It_waits
| false -> It_failed

type 'request objection =
| Take_it
| Not_answered
| After of 'request

(** val object_to : bool -> 'a1 line list -> 'a1 objection **)

let object_to answered lines =
  if answered
  then (match standing_of lines with
        | Nothing_asked -> Take_it
        | Waits_for which -> After which
        | Failed_for _ -> Take_it
        | Settled -> Take_it
        | Only_objected -> Take_it)
  else Not_answered

(** val replaces : worth -> verdict -> bool **)

let replaces before now =
  match before with
  | Worth what ->
    (match what with
     | Correct ->
       (match now with
        | Correct -> false
        | Incorrect -> true
        | Skipped -> true
        | Awaiting_judgment -> true
        | Void -> true)
     | Incorrect ->
       (match now with
        | Correct -> true
        | Incorrect -> false
        | Skipped -> true
        | Awaiting_judgment -> true
        | Void -> true)
     | Skipped ->
       (match now with
        | Correct -> true
        | Incorrect -> true
        | Skipped -> false
        | Awaiting_judgment -> true
        | Void -> true)
     | Awaiting_judgment -> false
     | Void ->
       (match now with
        | Correct -> true
        | Incorrect -> true
        | Skipped -> true
        | Awaiting_judgment -> true
        | Void -> false))
  | No_choices -> false

(** val replaced :
    ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> 'a2 line list -> int **)

let rec replaced same answer right = function
| [] -> 0
| l :: older ->
  (match l with
   | Asked_for _ -> replaced same answer right older
   | Judged (_, how) ->
     if replaces (worth_of same answer right older) (judged how)
     then Stdlib.Int.succ (replaced same answer right older)
     else replaced same answer right older
   | Could_not _ -> replaced same answer right older
   | Objected -> replaced same answer right older)

(** val missed : verdict -> bool **)

let missed = function
| Correct -> false
| Incorrect -> true
| Skipped -> true
| Awaiting_judgment -> false
| Void -> false

(** val graded : verdict -> bool **)

let graded = function
| Correct -> true
| Incorrect -> true
| Skipped -> true
| Awaiting_judgment -> false
| Void -> false

(** val is_a_try : verdict -> bool **)

let is_a_try = function
| Correct -> true
| Incorrect -> true
| Skipped -> true
| Awaiting_judgment -> true
| Void -> false

(** val owed : verdict list -> bool **)

let owed = function
| [] -> false
| latest :: _ -> missed latest

(** val streak : verdict list -> int **)

let rec streak = function
| [] -> 0
| v :: older ->
  (match v with
   | Correct -> Stdlib.Int.succ (streak older)
   | Incorrect -> 0
   | Skipped -> 0
   | Awaiting_judgment -> 0
   | Void -> 0)
