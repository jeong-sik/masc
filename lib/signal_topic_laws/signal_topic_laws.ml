
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type 'word level =
| Word of 'word
| Any

type 'word filter = { levels : 'word level list; below : bool }

type 'word topic = { words : 'word list; brokers_own : bool }

(** val fits : ('a1 -> 'a1 -> bool) -> 'a1 level -> 'a1 -> bool **)

let fits same_word one named =
  match one with
  | Word wanted0 -> same_word wanted0 named
  | Any -> true

(** val covers :
    ('a1 -> 'a1 -> bool) -> 'a1 level list -> bool -> 'a1 list -> bool **)

let covers same_word =
  let rec covers0 levels0 below0 words0 =
    match levels0 with
    | [] -> (match words0 with
             | [] -> true
             | _ :: _ -> below0)
    | one :: levels1 ->
      (match words0 with
       | [] -> false
       | named :: words1 ->
         (&&) (fits same_word one named) (covers0 levels1 below0 words1))
  in covers0

(** val starts_with_a_wildcard : 'a1 filter -> bool **)

let starts_with_a_wildcard one =
  match one.levels with
  | [] -> one.below
  | l :: _ -> (match l with
               | Word _ -> false
               | Any -> true)

(** val asks_for : ('a1 -> 'a1 -> bool) -> 'a1 filter -> 'a1 topic -> bool **)

let asks_for same_word one named =
  (&&) (negb ((&&) named.brokers_own (starts_with_a_wildcard one)))
    (covers same_word one.levels one.below named.words)

(** val wanted :
    ('a1 -> 'a1 -> bool) -> 'a1 filter list -> 'a1 topic -> bool **)

let wanted same_word filters named =
  existsb (fun one -> asks_for same_word one named) filters
