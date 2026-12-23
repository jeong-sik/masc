
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val add : int -> int -> int **)

let rec add = (+)

(** val mul : int -> int -> int **)

let rec mul = ( * )

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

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

(** val step : state -> request -> state option **)

let step t r =
  match t with
  | Empty ->
    (match r with
     | Open -> Some (Playing (Stdlib.Int.succ 0))
     | Finish _ -> None
     | Play -> None
     | Picture -> None)
  | Playing n ->
    (match r with
     | Open -> None
     | Finish e -> Some (Over (n, e))
     | Play -> Some (Playing n)
     | Picture -> Some (Playing n))
  | Over (n, e) ->
    (match r with
     | Open -> Some (Playing (Stdlib.Int.succ n))
     | Finish _ -> None
     | Play -> None
     | Picture -> Some (Over (n, e)))

(** val next : state -> request -> state **)

let next t r =
  match step t r with
  | Some t' -> t'
  | None -> t

(** val number : state -> int **)

let number = function
| Empty -> 0
| Playing n -> n
| Over (n, _) -> n

(** val next_number : state -> int **)

let next_number t =
  Stdlib.Int.succ (number t)

type choice =
| Next
| Design
| Stop

(** val broken : ending -> bool **)

let broken = function
| GoalMet -> false
| GoalMissed -> false
| PartyDown -> false
| StoppedByOperator -> false
| Broken _ -> true

(** val opens_next : choice -> ending -> bool **)

let opens_next c e =
  match c with
  | Next -> negb (broken e)
  | Design -> negb (broken e)
  | Stop -> false

(** val designs_next : choice -> ending -> bool **)

let designs_next c e =
  match c with
  | Next -> false
  | Design -> negb (broken e)
  | Stop -> false

(** val state_opens_next : choice -> state -> bool **)

let state_opens_next c = function
| Empty -> false
| Playing _ -> false
| Over (_, e) -> opens_next c e

type points = { goal : int; success : int; survivor : int }

type tally = { rolls : bool list; standing : bool list; result : ending }

(** val count : bool list -> int **)

let count bs =
  length (filter (fun b -> b) bs)

(** val met : ending -> bool **)

let met = function
| GoalMet -> true
| GoalMissed -> false
| PartyDown -> false
| StoppedByOperator -> false
| Broken _ -> false

(** val score_counts : points -> bool -> int -> int -> int **)

let score_counts p m s v =
  add (add (if m then p.goal else 0) (mul p.success s)) (mul p.survivor v)

(** val score : points -> tally -> int **)

let score p f =
  score_counts p (met f.result) (count f.rolls) (count f.standing)
