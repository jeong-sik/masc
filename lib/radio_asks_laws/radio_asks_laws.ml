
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

module Nat =
 struct
 end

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

type 'answer kept = { kp_question : string; kp_answer : 'answer;
                      kp_until : int }

(** val is_to : string -> 'a1 kept -> bool **)

let is_to question k =
  (=) question k.kp_question

(** val fresh : int -> 'a1 kept -> bool **)

let fresh now k =
  (<) now k.kp_until

(** val recalled : int -> string -> 'a1 kept list -> 'a1 option **)

let recalled now question memory =
  match find (fun k -> (&&) (is_to question k) (fresh now k)) memory with
  | Some k -> Some k.kp_answer
  | None -> None

(** val all_but_last : 'a1 list -> 'a1 list **)

let rec all_but_last = function
| [] -> []
| x :: rest -> (match rest with
                | [] -> []
                | _ :: _ -> x :: (all_but_last rest))

(** val others : int -> string -> 'a1 kept list -> 'a1 kept list **)

let others now question memory =
  filter (fun k -> (&&) (fresh now k) (negb (is_to question k))) memory

(** val with_a_place : int -> 'a1 list -> 'a1 list **)

let with_a_place most l =
  if (<) (length l) most then l else all_but_last l

(** val with_answer :
    int -> int -> string -> 'a1 -> int -> 'a1 kept list -> 'a1 kept list **)

let with_answer most now question a ends memory =
  { kp_question = question; kp_answer = a; kp_until =
    ends } :: (with_a_place most (others now question memory))

type 'login said =
| Gave of 'login * string * int
| Turned_away of 'login * int

type step =
| Use of string
| Ask
| Wait

(** val next :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 -> 'a1 said option -> step **)

let next same now mine = function
| Some s ->
  (match s with
   | Gave (asked, token, ends) ->
     if (&&) (same asked mine) ((<) now ends) then Use token else Ask
   | Turned_away (asked, ends) ->
     if (&&) (same asked mine) ((<) now ends) then Wait else Ask)
| None -> Ask

(** val used_for : int -> int -> int -> int -> int **)

let used_for early least most told =
  Stdlib.Int.max least
    (Stdlib.Int.min ((fun a b -> if a <= b then 0 else a - b) told early)
      most)

(** val without_token : string -> 'a1 said option -> 'a1 said option **)

let without_token token = function
| Some s ->
  (match s with
   | Gave (asked, held, ends) ->
     if (=) held token then None else Some (Gave (asked, held, ends))
   | Turned_away (asked, ends) -> Some (Turned_away (asked, ends)))
| None -> None
