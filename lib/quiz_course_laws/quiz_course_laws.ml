
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val pred : int -> int **)

let pred n =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> n)
    (fun u -> u)
    n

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

type ('answer, 'failure, 'name) state =
| Writing
| Asked
| Answered of 'answer
| Failed of 'failure
| Superseded of 'name

(** val still_writing : ('a1, 'a2, 'a3) state -> bool **)

let still_writing = function
| Writing -> true
| Asked -> false
| Answered _ -> false
| Failed _ -> false
| Superseded _ -> false

(** val waits_for_an_answer : ('a1, 'a2, 'a3) state -> bool **)

let waits_for_an_answer = function
| Writing -> false
| Asked -> true
| Answered _ -> false
| Failed _ -> false
| Superseded _ -> false

(** val when_posed : ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option **)

let when_posed = function
| Writing -> Some Asked
| Asked -> Some Asked
| Answered _ -> None
| Failed _ -> None
| Superseded _ -> None

(** val when_answered :
    'a1 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option **)

let when_answered what = function
| Writing -> None
| Asked -> Some (Answered what)
| Answered _ -> None
| Failed _ -> None
| Superseded _ -> None

(** val when_failed :
    'a2 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option **)

let when_failed why = function
| Writing -> Some (Failed why)
| Asked -> Some (Failed why)
| Answered _ -> None
| Failed _ -> None
| Superseded _ -> None

(** val when_another_opens :
    'a3 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state **)

let when_another_opens by_which = function
| Writing -> Superseded by_which
| Asked -> Asked
| Answered what -> Answered what
| Failed why -> Failed why
| Superseded first -> Superseded first

type ('answer, 'failure, 'name) posing =
| Pose_it of ('answer, 'failure, 'name) state
| Too_late
| Anothers_ask
| Under_two_asks
| Posed_before

(** val may_pose :
    ('a1, 'a2, 'a3) state -> bool option -> bool -> bool -> ('a1, 'a2, 'a3)
    posing **)

let may_pose now owned one_ask before =
  match when_posed now with
  | Some next ->
    (match owned with
     | Some b ->
       if b
       then if one_ask
            then if before then Posed_before else Pose_it next
            else Under_two_asks
       else Anothers_ask
     | None ->
       if one_ask
       then if before then Posed_before else Pose_it next
       else Under_two_asks)
  | None -> Too_late

type 'request want =
| The_next_record
| The_questions of 'request
| The_grades
| The_answer

(** val wanted : ('a1, 'a2, 'a3) state -> 'a4 option -> 'a4 want option **)

let wanted now latest =
  match now with
  | Writing ->
    (match latest with
     | Some which -> Some (The_questions which)
     | None -> Some The_next_record)
  | Asked -> Some The_answer
  | Answered _ -> Some The_grades
  | Failed _ -> None
  | Superseded _ -> None

(** val is_written : 'a1 want -> bool **)

let is_written = function
| The_next_record -> true
| The_questions _ -> true
| The_grades -> false
| The_answer -> false

(** val is_graded : 'a1 want -> bool **)

let is_graded = function
| The_next_record -> false
| The_questions _ -> false
| The_grades -> true
| The_answer -> false

(** val is_answered : 'a1 want -> bool **)

let is_answered = function
| The_next_record -> false
| The_questions _ -> false
| The_grades -> false
| The_answer -> true

(** val pick :
    ('a2 want -> bool) -> ('a1 -> 'a2 want option) -> 'a1 list -> ('a1 * 'a2
    want) list **)

let rec pick which want_of = function
| [] -> []
| one :: rest ->
  (match want_of one with
   | Some what ->
     if which what
     then (one, what) :: (pick which want_of rest)
     else pick which want_of rest
   | None -> pick which want_of rest)

(** val in_order :
    ('a1 -> 'a2 want option) -> 'a1 list -> ('a1 * 'a2 want) list **)

let in_order want_of quizzes =
  app (pick is_written want_of quizzes)
    (app (pick is_graded want_of quizzes) (pick is_answered want_of quizzes))

(** val free_to_ask :
    ('a4 -> ('a1, 'a2, 'a3) state) -> ('a4 -> 'a5 -> bool) -> 'a4 list -> 'a5
    list -> 'a5 list **)

let free_to_ask state_of asks quizzes items =
  filter (fun one ->
    negb
      (existsb (fun this ->
        (&&) (waits_for_an_answer (state_of this)) (asks this one)) quizzes))
    items

type read_kind =
| A_page
| A_file
| A_piece

(** val refusal_ends_it : read_kind -> bool **)

let refusal_ends_it = function
| A_page -> true
| A_file -> false
| A_piece -> true

type after_reading =
| Ask_for_questions
| Nothing_to_ask

(** val when_all_is_read : 'a1 list -> 'a2 list -> after_reading **)

let when_all_is_read records history =
  match records with
  | [] ->
    (match history with
     | [] -> Nothing_to_ask
     | _ :: _ -> Ask_for_questions)
  | _ :: _ -> Ask_for_questions

type 'line once_read =
| The_request of 'line * 'line list
| The_reason of 'line

(** val with_the_last_read : 'a1 -> 'a1 once_read -> 'a1 list **)

let with_the_last_read read = function
| The_request (first, more) -> first :: (app more (read :: []))
| The_reason why -> read :: (why :: [])

type scope =
| All
| Open_debt_only

(** val told : ('a1 -> bool) -> scope -> 'a1 list -> 'a1 list **)

let told owes how history =
  match how with
  | All -> history
  | Open_debt_only -> filter owes history

(** val drop_half : 'a1 list -> 'a1 list -> 'a1 list **)

let rec drop_half records = function
| [] -> records
| _ :: l ->
  (match l with
   | [] -> records
   | _ :: slower ->
     (match records with
      | [] -> []
      | _ :: newer -> drop_half newer slower))

(** val smaller : 'a1 list -> 'a1 list option **)

let smaller records = match records with
| [] -> None
| _ :: l ->
  (match l with
   | [] -> None
   | _ :: _ -> Some (drop_half records records))

(** val after_a_refusal :
    ('a1 -> bool) -> 'a1 list -> scope -> 'a2 list -> (scope * 'a2 list)
    option **)

let after_a_refusal owes history how records =
  let fewer =
    match smaller records with
    | Some less -> Some (how, less)
    | None -> None
  in
  (match how with
   | All ->
     if forallb owes history then fewer else Some (Open_debt_only, records)
   | Open_debt_only -> fewer)

type ('item, 'checked, 'reason) looked =
| Unfit of 'reason
| Fits of 'item * 'checked

type ('question, 'reason) written =
| Unreadable of 'reason
| Readable of 'question

type ('item, 'reason) refusal =
| Is_unfit of 'reason
| One_too_many
| Asked_already of 'item
| Is_unreadable of 'reason

type ('item, 'question, 'reason) place =
| Refuse of ('item, 'reason) refusal
| Take of 'item * 'question

(** val place_of :
    ('a2 -> 'a2 -> bool) -> (int -> 'a1 -> ('a2, 'a3, 'a5) looked) -> (int ->
    'a2 -> 'a3 -> 'a1 -> ('a4, 'a5) written) -> int -> int -> int -> 'a2 list
    -> 'a1 -> ('a2, 'a4, 'a5) place **)

let place_of same look make room index number taken one =
  match look index one with
  | Unfit why -> Refuse (Is_unfit why)
  | Fits (which, found) ->
    ((fun z s n -> if n <= 0 then z () else s (n - 1))
       (fun _ -> Refuse One_too_many)
       (fun _ ->
       if existsb (same which) taken
       then Refuse (Asked_already which)
       else (match make number which found one with
             | Unreadable why -> Refuse (Is_unreadable why)
             | Readable written_one -> Take (which, written_one)))
       room)

(** val choose :
    ('a2 -> 'a2 -> bool) -> (int -> 'a1 -> ('a2, 'a3, 'a5) looked) -> (int ->
    'a2 -> 'a3 -> 'a1 -> ('a4, 'a5) written) -> int -> int -> int -> 'a2 list
    -> 'a1 list -> (int * ('a2, 'a5) refusal) list * ('a2 * 'a4) list **)

let choose same look make =
  let rec choose0 room index number taken = function
  | [] -> ([], [])
  | one :: rest ->
    (match place_of same look make room index number taken one with
     | Refuse why ->
       let (refused, asked) =
         choose0 room (Stdlib.Int.succ index) number taken rest
       in
       (((index, why) :: refused), asked)
     | Take (which, written_one) ->
       let (refused, asked) =
         choose0 (pred room) (Stdlib.Int.succ index) (Stdlib.Int.succ number)
           (which :: taken) rest
       in
       (refused, ((which, written_one) :: asked)))
  in choose0

type ending =
| No_question_left
| Too_large_to_ask
| Ask_them

(** val when_chosen : ('a1 list -> bool) -> 'a1 list -> ending **)

let when_chosen fits asked = match asked with
| [] -> No_question_left
| _ :: _ -> if fits asked then Ask_them else Too_large_to_ask
