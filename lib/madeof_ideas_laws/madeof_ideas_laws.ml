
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

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val add : int -> int -> int **)

let rec add n m =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> m)
    (fun p -> Stdlib.Int.succ (add p m))
    n

(** val sub : int -> int -> int **)

let rec sub n m =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> n)
    (fun k ->
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> n)
      (fun l -> sub k l)
      m)
    n

module Nat =
 struct
  (** val eqb : int -> int -> bool **)

  let rec eqb n m =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> true)
        (fun _ -> false)
        m)
      (fun n' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> false)
        (fun m' -> eqb n' m')
        m)
      n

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

(** val hd_error : 'a1 list -> 'a1 option **)

let hd_error = function
| [] -> None
| x :: _ -> Some x

(** val rev : 'a1 list -> 'a1 list **)

let rev l =
  let rec rev0 = function
  | [] -> []
  | x :: l' -> app (rev0 l') (x :: [])
  in rev0 l

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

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

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list **)

let combine l =
  let rec combine0 l0 l' =
    match l0 with
    | [] -> []
    | x :: tl ->
      (match l' with
       | [] -> []
       | y :: tl' -> (x, y) :: (combine0 tl tl'))
  in combine0 l

type slot =
| One
| Two
| Three

type round =
| Forwards
| Backwards

type part =
| Idea of slot
| Ranking of round

(** val slots : slot list **)

let slots =
  One :: (Two :: (Three :: []))

(** val same_slot : slot -> slot -> bool **)

let same_slot one other =
  match one with
  | One -> (match other with
            | One -> true
            | Two -> false
            | Three -> false)
  | Two -> (match other with
            | One -> false
            | Two -> true
            | Three -> false)
  | Three -> (match other with
              | One -> false
              | Two -> false
              | Three -> true)

type miss =
| Not_usable
| Nobody_to_ask

type ('answer, 'why) told =
| Said of 'answer
| Missed of 'why * miss

type ('answer, 'why) asked = { came : 'answer option; missed : 'why list;
                               over : bool }

(** val unasked : ('a1, 'a2) asked **)

let unasked =
  { came = None; missed = []; over = false }

(** val tries : int **)

let tries =
  Stdlib.Int.succ (Stdlib.Int.succ 0)

(** val heard : ('a1, 'a2) told -> ('a1, 'a2) asked -> ('a1, 'a2) asked **)

let heard what question =
  if question.over
  then question
  else (match what with
        | Said given ->
          { came = (Some given); missed = question.missed; over = true }
        | Missed (because, how) ->
          { came = None; missed = (because :: question.missed); over =
            (match how with
             | Not_usable ->
               Nat.leb tries (length (because :: question.missed))
             | Nobody_to_ask -> true) })

(** val reopened : ('a1, 'a2) asked -> ('a1, 'a2) asked **)

let reopened question =
  match question.came with
  | Some _ -> question
  | None -> unasked

(** val has_come : ('a1, 'a2) asked -> bool **)

let has_come question =
  match question.came with
  | Some _ -> true
  | None -> false

type ('idea, 'ranking, 'why) state = { first_idea : ('idea, 'why) asked;
                                      second_idea : ('idea, 'why) asked;
                                      third_idea : ('idea, 'why) asked;
                                      forwards : ('ranking, 'why) asked;
                                      backwards : ('ranking, 'why) asked }

(** val begun : ('a1, 'a2, 'a3) state **)

let begun =
  { first_idea = unasked; second_idea = unasked; third_idea = unasked;
              forwards = unasked; backwards = unasked }

(** val idea_at : ('a1, 'a2, 'a3) state -> slot -> ('a1, 'a3) asked **)

let idea_at now = function
  | One -> now.first_idea
  | Two -> now.second_idea
  | Three -> now.third_idea

(** val ranking_at : ('a1, 'a2, 'a3) state -> round -> ('a2, 'a3) asked **)

let ranking_at now = function
  | Forwards -> now.forwards
  | Backwards -> now.backwards

type ('idea, 'ranking, 'why) news =
| Of_idea of slot * ('idea, 'why) told
| Of_ranking of round * ('ranking, 'why) told

(** val hear :
    ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) news -> ('a1, 'a2, 'a3) state **)

let hear now = function
| Of_idea (which, what) ->
  (match which with
   | One ->
     { first_idea = (heard what now.first_idea); second_idea =
       now.second_idea; third_idea = now.third_idea; forwards = now.forwards;
       backwards = now.backwards }
   | Two ->
     { first_idea = now.first_idea; second_idea =
       (heard what now.second_idea); third_idea = now.third_idea; forwards =
       now.forwards; backwards = now.backwards }
   | Three ->
     { first_idea = now.first_idea; second_idea = now.second_idea;
       third_idea = (heard what now.third_idea); forwards = now.forwards;
       backwards = now.backwards })
| Of_ranking (which, what) ->
  (match which with
   | Forwards ->
     { first_idea = now.first_idea; second_idea = now.second_idea;
       third_idea = now.third_idea; forwards = (heard what now.forwards);
       backwards = now.backwards }
   | Backwards ->
     { first_idea = now.first_idea; second_idea = now.second_idea;
       third_idea = now.third_idea; forwards = now.forwards; backwards =
       (heard what now.backwards) })

(** val reopen : ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state **)

let reopen now =
  { first_idea = (reopened now.first_idea); second_idea =
    (reopened now.second_idea); third_idea = (reopened now.third_idea);
    forwards = (reopened now.forwards); backwards = (reopened now.backwards) }

(** val recorded : ('a1, 'a2, 'a3) news list list -> ('a1, 'a2, 'a3) state **)

let recorded calls =
  fold_left (fun now call0 -> fold_left hear call0 (reopen now)) calls begun

(** val came_to : ('a1, 'a2, 'a3) state -> slot list **)

let came_to now =
  filter (fun which -> has_come (idea_at now which)) slots

(** val given_by : ('a1, 'a2) asked -> 'a1 list **)

let given_by question =
  match question.came with
  | Some what -> what :: []
  | None -> []

(** val rankings : ('a1, 'a2, 'a3) state -> 'a2 list **)

let rankings now =
  app (given_by now.forwards) (given_by now.backwards)

(** val is_ranked : ('a1, 'a2, 'a3) state -> bool **)

let is_ranked now =
  match rankings now with
  | [] -> false
  | _ :: _ -> true

(** val places_all : slot list -> bool **)

let places_all order =
  (&&) (Nat.eqb (length order) (length slots))
    (forallb (fun which -> existsb (same_slot which) order) slots)

(** val place : slot -> slot list -> int **)

let rec place which = function
  | [] -> 0
| one :: rest ->
  if same_slot which one then 0 else Stdlib.Int.succ (place which rest)

(** val places : slot -> slot list list -> int **)

let rec places which = function
  | [] -> 0
| order :: rest -> add (place which order) (places which rest)

(** val stands_before :
    slot list -> slot list list -> slot -> slot -> bool **)

let stands_before first orders one other =
  (||) (Nat.ltb (places one orders) (places other orders))
    ((&&) (Nat.eqb (places one orders) (places other orders))
      (Nat.leb (place one first) (place other first)))

(** val insert : (slot -> slot -> bool) -> slot -> slot list -> slot list **)

let rec insert before one sorted = match sorted with
| [] -> one :: []
| next0 :: rest ->
  if before one next0
  then one :: sorted
  else next0 :: (insert before one rest)

(** val best_first : (slot -> slot -> bool) -> slot list -> slot list **)

let rec best_first before = function
  | [] -> []
  | one :: rest -> insert before one (best_first before rest)

(** val most_kept : int **)

let most_kept =
  Stdlib.Int.succ (Stdlib.Int.succ 0)

(** val highest : ('a2 -> slot list) -> ('a1, 'a2, 'a3) state -> slot list **)

let highest order_of now =
  match map order_of (rankings now) with
  | [] -> came_to now
  | first :: rest ->
    firstn most_kept (best_first (stands_before first (first :: rest)) first)

type 'why ask = { about : part; attempt : int; again : 'why option }

(** val asks_of : part -> ('a1, 'a2) asked -> 'a2 ask list **)

let asks_of about0 question =
  if question.over
  then []
  else { about = about0; attempt = (Stdlib.Int.succ
         (length question.missed)); again = (hd_error question.missed) } :: []

(** val idea_asks : ('a1, 'a2, 'a3) state -> 'a3 ask list **)

let idea_asks now =
  app (asks_of (Idea One) now.first_idea)
    (app (asks_of (Idea Two) now.second_idea)
      (asks_of (Idea Three) now.third_idea))

(** val ranking_asks : ('a1, 'a2, 'a3) state -> 'a3 ask list **)

let ranking_asks now =
  app (asks_of (Ranking Forwards) now.forwards)
    (asks_of (Ranking Backwards) now.backwards)

type 'why next =
| Ask of 'why ask list
| Keep of slot list

(** val next_of : ('a2 -> slot list) -> ('a1, 'a2, 'a3) state -> 'a3 next **)

let next_of order_of now =
  match idea_asks now with
  | [] ->
    if forallb (fun which -> has_come (idea_at now which)) slots
    then (match ranking_asks now with
          | [] -> Keep (highest order_of now)
          | one :: rest -> Ask (one :: rest))
    else Keep (came_to now)
  | one :: rest -> Ask (one :: rest)

type standing =
| Unknown
| Gathering
| Ready of bool

type call =
| Begin_it
| Leave_it
| Ask_for_the_rest

(** val when_called : standing -> call **)

let when_called = function
  | Unknown -> Begin_it
  | Gathering -> Leave_it
  | Ready ranked -> if ranked then Leave_it else Ask_for_the_rest

(** val unknown_fact :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 option **)

let unknown_fact same sheet named =
  find (fun one -> negb (existsb (same one) sheet)) named

(** val pull : int -> 'a1 -> 'a1 list -> 'a1 * 'a1 list **)

let rec pull place0 first others =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> (first, others))
    (fun before ->
    match others with
    | [] -> (first, others)
    | next0 :: rest ->
      let (one, left) = pull before next0 rest in (one, (first :: left)))
    place0

(** val draw : (int -> int -> int) -> int -> int -> 'a1 list -> 'a1 list **)

let rec draw roll turn wanted pool =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> [])
    (fun more ->
    match pool with
    | [] -> []
    | first :: others ->
      let (one, left) = pull (roll turn (length pool)) first others in
      one :: (draw roll (Stdlib.Int.succ turn) more left))
    wanted

(** val reading_order : (int -> int -> int) -> round -> slot list **)

let reading_order roll which =
  let drawn = draw roll 0 (length slots) slots in
  (match which with
   | Forwards -> drawn
   | Backwards -> rev drawn)

(** val hand :
    (int -> int -> int) -> ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let hand roll suits ways =
  let suited = draw roll 0 (length slots) (filter suits ways) in
  app suited
    (draw roll 0 (sub (length slots) (length suited))
      (filter (fun one -> negb (suits one)) ways))

(** val deal :
    (int -> int -> int) -> ('a1 -> bool) -> 'a1 list -> (slot * 'a1) list **)

let deal roll suits ways =
  combine slots (hand roll suits ways)
