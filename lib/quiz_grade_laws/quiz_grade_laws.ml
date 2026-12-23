
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



(** val add : int -> int -> int **)

let rec add n m =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> m)
    (fun p -> Stdlib.Int.succ (add p m))
    n

module Nat =
 struct
  (** val leb : int -> int -> bool **)

  let rec leb n m =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> true)
      (fun n' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> false)
        (fun m' -> leb n' m')
        m)
      n

  (** val ltb : int -> int -> bool **)

  let ltb n m =
    leb (Stdlib.Int.succ n) m
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val firstn : int -> 'a1 list -> 'a1 list **)

let firstn n =
  let rec firstn0 n0 l =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> [])
      (fun n1 -> match l with
                 | [] -> []
                 | a :: l0 -> a :: (firstn0 n1 l0))
      n0
  in firstn0 n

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

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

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

type tally = { right_ones : int; wrong_ones : int; left_out_ones : int;
               waiting_ones : int; void_ones : int }

(** val tallied : verdict list -> tally **)

let rec tallied = function
| [] ->
  { right_ones = 0; wrong_ones = 0; left_out_ones = 0; waiting_ones = 0;
    void_ones = 0 }
| what :: rest ->
  let so_far = tallied rest in
  { right_ones =
  (match what with
   | Correct -> Stdlib.Int.succ so_far.right_ones
   | Incorrect -> so_far.right_ones
   | Skipped -> so_far.right_ones
   | Awaiting_judgment -> so_far.right_ones
   | Void -> so_far.right_ones);
  wrong_ones =
  (match what with
   | Correct -> so_far.wrong_ones
   | Incorrect -> Stdlib.Int.succ so_far.wrong_ones
   | Skipped -> so_far.wrong_ones
   | Awaiting_judgment -> so_far.wrong_ones
   | Void -> so_far.wrong_ones);
  left_out_ones =
  (match what with
   | Correct -> so_far.left_out_ones
   | Incorrect -> so_far.left_out_ones
   | Skipped -> Stdlib.Int.succ so_far.left_out_ones
   | Awaiting_judgment -> so_far.left_out_ones
   | Void -> so_far.left_out_ones);
  waiting_ones =
  (match what with
   | Correct -> so_far.waiting_ones
   | Incorrect -> so_far.waiting_ones
   | Skipped -> so_far.waiting_ones
   | Awaiting_judgment -> Stdlib.Int.succ so_far.waiting_ones
   | Void -> so_far.waiting_ones);
  void_ones =
  (match what with
   | Correct -> so_far.void_ones
   | Incorrect -> so_far.void_ones
   | Skipped -> so_far.void_ones
   | Awaiting_judgment -> so_far.void_ones
   | Void -> Stdlib.Int.succ so_far.void_ones) }

(** val in_the_score : tally -> int **)

let in_the_score these =
  add (add these.right_ones these.wrong_ones) these.left_out_ones

(** val later : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool **)

let later not_after one than =
  negb (not_after one than)

(** val first_on_a_later_day :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * verdict) list -> verdict option **)

let first_on_a_later_day not_after =
  let rec first_on_a_later_day0 than = function
  | [] -> None
  | p :: rest ->
    let (its, what) = p in
    if later not_after its than
    then Some what
    else first_on_a_later_day0 than rest
  in first_on_a_later_day0

(** val after_a_miss :
    ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> bool option **)

let after_a_miss not_after =
  let rec after_a_miss0 = function
  | [] -> None
  | p :: rest ->
    let (its, what) = p in
    if missed what
    then (match first_on_a_later_day not_after its rest with
          | Some v ->
            (match v with
             | Correct -> Some true
             | Incorrect -> Some false
             | Skipped -> Some false
             | Awaiting_judgment -> Some false
             | Void -> Some false)
          | None -> after_a_miss0 rest)
    else after_a_miss0 rest
  in after_a_miss0

(** val recovered :
    ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> bool option **)

let recovered not_after tries =
  after_a_miss not_after (filter (fun one -> graded (snd one)) tries)

(** val in_window :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> 'a1 -> bool **)

let in_window not_after start last its =
  match start with
  | Some from -> (&&) (not_after from its) (not_after its last)
  | None -> true

(** val scored_in :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a2 * ('a1 * verdict)) list
    -> ('a2 * verdict) list **)

let scored_in not_after start last these =
  map (fun one -> ((fst one), (snd (snd one))))
    (filter (fun one ->
      (&&) (graded (snd (snd one)))
        (in_window not_after start last (fst (snd one))))
      these)

(** val one_more :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> ('a1 * int) list **)

let one_more same_topic =
  let rec one_more0 about = function
  | [] -> (about, (Stdlib.Int.succ 0)) :: []
  | p :: rest ->
    let (one, count) = p in
    if same_topic about one
    then (one, (Stdlib.Int.succ count)) :: rest
    else (one, count) :: (one_more0 about rest)
  in one_more0

(** val misses_by_topic :
    ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> ('a1 * int) list **)

let misses_by_topic same_topic =
  let rec misses_by_topic0 = function
  | [] -> []
  | p :: rest ->
    let (about, what) = p in
    if missed what
    then one_more same_topic about (misses_by_topic0 rest)
    else misses_by_topic0 rest
  in misses_by_topic0

(** val goes_first :
    ('a1 -> 'a1 -> bool) -> ('a1 * int) -> ('a1 * int) -> bool **)

let goes_first named_before one other =
  if Nat.ltb (snd other) (snd one)
  then true
  else if Nat.ltb (snd one) (snd other)
       then false
       else named_before (fst one) (fst other)

(** val put :
    ('a1 -> 'a1 -> bool) -> ('a1 * int) -> ('a1 * int) list -> ('a1 * int)
    list **)

let put named_before =
  let rec put0 one = function
  | [] -> one :: []
  | first :: rest ->
    if goes_first named_before one first
    then one :: (first :: rest)
    else first :: (put0 one rest)
  in put0

(** val sorted :
    ('a1 -> 'a1 -> bool) -> ('a1 * int) list -> ('a1 * int) list **)

let sorted named_before =
  let rec sorted0 = function
  | [] -> []
  | one :: rest -> put named_before one (sorted0 rest)
  in sorted0

(** val most_missed :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> int -> ('a1 * verdict)
    list -> ('a1 * int) list **)

let most_missed same_topic named_before shown these =
  firstn shown (sorted named_before (misses_by_topic same_topic these))
