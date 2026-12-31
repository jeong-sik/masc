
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

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type 'choice scene_flaw =
| Too_few_or_too_many
| Rolls_no_ability of 'choice
| Difficulty_outside of 'choice
| Stakes_outside of 'choice
| All_roll_one_ability
| Two_are_alike

(** val choice_flaw :
    ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1
    scene_flaw option **)

let choice_flaw ability difficulty_fits stakes_fit one =
  match ability one with
  | Some _ ->
    if difficulty_fits one
    then if stakes_fit one then None else Some (Stakes_outside one)
    else Some (Difficulty_outside one)
  | None -> Some (Rolls_no_ability one)

(** val first_flaw :
    ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1
    scene_flaw option **)

let first_flaw ability difficulty_fits stakes_fit =
  let rec first_flaw0 = function
  | [] -> None
  | one :: rest ->
    (match choice_flaw ability difficulty_fits stakes_fit one with
     | Some flaw -> Some flaw
     | None -> first_flaw0 rest)
  in first_flaw0

(** val other_ability : ('a1 -> int option) -> 'a1 -> 'a1 -> bool **)

let other_ability ability one another =
  match ability one with
  | Some a ->
    (match ability another with
     | Some b -> negb (Nat.eqb a b)
     | None -> true)
  | None -> (match ability another with
             | Some _ -> true
             | None -> false)

(** val two_abilities : ('a1 -> int option) -> 'a1 list -> bool **)

let two_abilities ability = function
| [] -> false
| one :: rest -> existsb (other_ability ability one) rest

(** val some_alike : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool **)

let some_alike alike =
  let rec some_alike0 = function
  | [] -> false
  | one :: rest -> (||) (existsb (alike one) rest) (some_alike0 rest)
  in some_alike0

(** val flaw_of :
    ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 ->
    bool) -> int -> int -> 'a1 list -> 'a1 scene_flaw option **)

let flaw_of ability difficulty_fits stakes_fit alike least most offered =
  if (&&) (Nat.leb least (length offered)) (Nat.leb (length offered) most)
  then (match first_flaw ability difficulty_fits stakes_fit offered with
        | Some flaw -> Some flaw
        | None ->
          if two_abilities ability offered
          then if some_alike alike offered then Some Two_are_alike else None
          else Some All_roll_one_ability)
  else Some Too_few_or_too_many

(** val can_be_told : int -> bool **)

let can_be_told abilities =
  Nat.leb (Stdlib.Int.succ (Stdlib.Int.succ 0)) abilities

type 'seat sitter = { sits : 'seat; for_the_operator : bool; has_names : 
                      bool; scores_fit : bool }

type says = { a_premise : bool; a_goal : bool; one_line : bool;
              a_language : bool; a_known_theme : bool }

type 'seat opening_flaw =
| Nobody_sits
| Too_many_sit
| Shares_a_seat of 'seat sitter
| Two_operators
| Has_no_name of 'seat sitter
| Scores_do_not_fit of 'seat sitter
| No_premise
| No_goal
| Goal_of_many_lines
| No_language
| No_such_theme

(** val asked_as_seats : 'a1 sitter list -> int **)

let asked_as_seats party =
  length (filter (fun one -> negb one.for_the_operator) party)

(** val party_flaw :
    ('a1 -> 'a1 -> bool) -> 'a1 sitter list -> 'a1 opening_flaw option **)

let party_flaw same =
  let rec party_flaw0 = function
  | [] -> None
  | one :: rest ->
    if existsb (fun other -> same one.sits other.sits) rest
    then Some (Shares_a_seat one)
    else if (&&) one.for_the_operator
              (existsb (fun s -> s.for_the_operator) rest)
         then Some Two_operators
         else if one.has_names
              then if one.scores_fit
                   then party_flaw0 rest
                   else Some (Scores_do_not_fit one)
              else Some (Has_no_name one)
  in party_flaw0

(** val seating_flaw :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 sitter list -> 'a1 opening_flaw option **)

let seating_flaw same most party = match party with
| [] -> Some Nobody_sits
| _ :: _ ->
  if Nat.leb (asked_as_seats party) most
  then party_flaw same party
  else Some Too_many_sit

(** val opens :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 sitter list -> says -> 'a1 opening_flaw
    option **)

let opens same most party call =
  match seating_flaw same most party with
  | Some flaw -> Some flaw
  | None ->
    if call.a_premise
    then if call.a_goal
         then if call.one_line
              then if call.a_language
                   then if call.a_known_theme
                        then None
                        else Some No_such_theme
                   else Some No_language
              else Some Goal_of_many_lines
         else Some No_goal
    else Some No_premise

type 'request asked = { by_name : 'request; of_round : int }

type 'request pictures = { waited_for : 'request asked list; last_round : int }

(** val is_ask : ('a1 -> 'a1 -> bool) -> 'a1 asked -> 'a1 asked -> bool **)

let is_ask same one another =
  (&&) (same one.by_name another.by_name)
    (Nat.eqb one.of_round another.of_round)

(** val ask_picture :
    'a1 pictures -> int -> 'a1 asked -> 'a1 pictures option **)

let ask_picture now told one =
  if (&&) (Nat.eqb one.of_round told) (Nat.ltb now.last_round one.of_round)
  then Some { waited_for = (app now.waited_for (one :: [])); last_round =
         one.of_round }
  else None

(** val picture_came :
    ('a1 -> 'a1 -> bool) -> 'a1 pictures -> 'a1 asked -> 'a1 pictures option **)

let picture_came same now one =
  if existsb (is_ask same one) now.waited_for
  then Some { waited_for =
         (filter (fun other -> negb (is_ask same one other)) now.waited_for);
         last_round = now.last_round }
  else None

(** val no_pictures : 'a1 pictures **)

let no_pictures =
  { waited_for = []; last_round = 0 }
