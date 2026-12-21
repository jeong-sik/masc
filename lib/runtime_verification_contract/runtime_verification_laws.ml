
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

type answer =
| Passed
| Empty
| Unidentified
| No_call
| Unconsumed

type claim =
| Answered of answer
| Interrupted
| Before_call

(** val judge : bool -> bool -> bool -> bool -> answer **)

let judge response identified called consumed =
  if response
  then if identified
       then if called
            then if consumed then Passed else Unconsumed
            else No_call
       else Unidentified
  else Empty

(** val returned : answer -> bool **)

let returned = function
| Passed -> true
| Empty -> false
| Unidentified -> false
| No_call -> false
| Unconsumed -> false

(** val same_answer : answer -> answer -> bool **)

let same_answer left right =
  match left with
  | Passed ->
    (match right with
     | Passed -> true
     | Empty -> false
     | Unidentified -> false
     | No_call -> false
     | Unconsumed -> false)
  | Empty ->
    (match right with
     | Passed -> false
     | Empty -> true
     | Unidentified -> false
     | No_call -> false
     | Unconsumed -> false)
  | Unidentified ->
    (match right with
     | Passed -> false
     | Empty -> false
     | Unidentified -> true
     | No_call -> false
     | Unconsumed -> false)
  | No_call ->
    (match right with
     | Passed -> false
     | Empty -> false
     | Unidentified -> false
     | No_call -> true
     | Unconsumed -> false)
  | Unconsumed ->
    (match right with
     | Passed -> false
     | Empty -> false
     | Unidentified -> false
     | No_call -> false
     | Unconsumed -> true)

(** val agrees : claim -> bool -> bool -> bool -> bool -> bool **)

let agrees verdict response identified called roundtrip =
  match verdict with
  | Answered result ->
    (&&) (eqb roundtrip (returned result))
      (same_answer result (judge response identified called roundtrip))
  | Interrupted -> negb ((||) ((||) response identified) roundtrip)
  | Before_call ->
    negb ((||) ((||) ((||) response identified) called) roundtrip)
