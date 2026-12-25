
type review =
| Person_only
| Judge_first

type lane =
| Workspace_lane
| External_service_lane

type operation =
| Scoped of review
| Plain of lane

type mode =
| Manual
| Auto_judge
| Always_allow

type decider =
| A_person
| The_judge
| A_standing_rule

type 'person answer =
| Answered_by_person of 'person
| Answered_by_judge

(** val asked_as : bool -> review **)

let asked_as = function
| true -> Judge_first
| false -> Person_only

(** val mode_lets_judge_review : mode option -> bool **)

let mode_lets_judge_review = function
| Some m ->
  (match m with
   | Manual -> false
   | Auto_judge -> true
   | Always_allow -> true)
| None -> false

(** val judge_mode : mode option -> bool **)

let judge_mode = function
| Some m ->
  (match m with
   | Manual -> false
   | Auto_judge -> true
   | Always_allow -> false)
| None -> false

(** val judge_takes : mode option -> mode option -> operation -> bool **)

let judge_takes workspace external0 = function
| Scoped asked ->
  (match asked with
   | Person_only -> false
   | Judge_first -> mode_lets_judge_review workspace)
| Plain under ->
  (match under with
   | Workspace_lane -> judge_mode workspace
   | External_service_lane ->
     (&&) (judge_mode workspace) (judge_mode external0))

(** val modes_decide : operation -> bool **)

let modes_decide = function
| Scoped _ -> false
| Plain _ -> true

(** val answer_of :
    review -> decider -> 'a1 option -> bool -> 'a1 answer option **)

let answer_of asked by_whom named = function
| true -> None
| false ->
  (match named with
   | Some who ->
     (match by_whom with
      | A_person ->
        (match asked with
         | Person_only -> Some (Answered_by_person who)
         | Judge_first -> Some (Answered_by_person who))
      | The_judge ->
        (match asked with
         | Person_only -> None
         | Judge_first -> Some Answered_by_judge)
      | A_standing_rule ->
        (match asked with
         | Person_only -> None
         | Judge_first -> None))
   | None ->
     (match by_whom with
      | A_person ->
        (match asked with
         | Person_only -> None
         | Judge_first -> None)
      | The_judge ->
        (match asked with
         | Person_only -> None
         | Judge_first -> None)
      | A_standing_rule ->
        (match asked with
         | Person_only -> None
         | Judge_first -> None)))

(** val still_answers : review -> 'a1 answer -> bool **)

let still_answers now = function
| Answered_by_person _ ->
  (match now with
   | Person_only -> true
   | Judge_first -> true)
| Answered_by_judge ->
  (match now with
   | Person_only -> false
   | Judge_first -> true)

(** val same_answer :
    ('a1 -> 'a1 -> bool) -> 'a1 answer -> 'a1 answer -> bool **)

let same_answer same a b =
  match a with
  | Answered_by_person x ->
    (match b with
     | Answered_by_person y -> same x y
     | Answered_by_judge -> false)
  | Answered_by_judge ->
    (match b with
     | Answered_by_person _ -> false
     | Answered_by_judge -> true)

(** val may_spend :
    ('a1 -> 'a1 -> bool) -> operation -> 'a1 answer option -> 'a1 answer
    option -> bool -> bool **)

let may_spend same o checked stored same_row =
  match checked with
  | Some seen ->
    (match stored with
     | Some current -> (&&) same_row (same_answer same seen current)
     | None -> false)
  | None -> modes_decide o

type standing =
| Eligible
| Ineligible
| Unverified

type refusal =
| Not_applicable
| Changed
| Not_verified

(** val objection : standing -> refusal option **)

let objection = function
| Eligible -> None
| Ineligible -> Some Changed
| Unverified -> Some Not_verified

type ('receipt, 'problem) spending =
| Spent_now of 'receipt
| Spent_before
| Not_this_one
| Could_not_spend of 'problem

type ('receipt, 'problem) verdict =
| Runs of 'receipt
| Refused of refusal
| Unavailable of 'problem

(** val attempt :
    (unit -> standing) -> (unit -> ('a1, 'a2) spending) -> (unit -> standing)
    -> ('a1, 'a2) verdict **)

let attempt look spend look_again =
  match objection (look ()) with
  | Some why -> Refused why
  | None ->
    (match spend () with
     | Spent_now r ->
       (match objection (look_again ()) with
        | Some why -> Refused why
        | None -> Runs r)
     | Spent_before -> Refused Not_applicable
     | Not_this_one -> Refused Not_applicable
     | Could_not_spend p -> Unavailable p)

type errand =
| Host_call
| Host_post
| Reviewed_call
| Unnamed_call

(** val may_share : errand -> errand -> bool **)

let may_share first next =
  match first with
  | Host_call ->
    (match next with
     | Host_call -> true
     | Host_post -> false
     | Reviewed_call -> false
     | Unnamed_call -> false)
  | Host_post -> false
  | Reviewed_call ->
    (match next with
     | Host_call -> false
     | Host_post -> false
     | Reviewed_call -> true
     | Unnamed_call -> false)
  | Unnamed_call -> false

(** val first_answer :
    ('a1 -> bool) -> (unit -> 'a1) list -> (unit -> 'a1) -> 'a1 **)

let rec first_answer passes_by tries without =
  match tries with
  | [] -> without ()
  | this :: rest ->
    let answer0 = this () in
    if passes_by answer0 then first_answer passes_by rest without else answer0
