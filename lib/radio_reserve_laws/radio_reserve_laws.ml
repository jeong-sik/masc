
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type supply =
| Blocked
| Fresh
| Resting

(** val supply_of : int -> int -> bool -> bool -> bool -> supply **)

let supply_of minimum seconds reserved playable recent =
  if (&&) ((&&) ((<=) minimum seconds) (negb reserved)) playable
  then if recent then Resting else Fresh
  else Blocked

(** val room_for_words : int -> int -> int -> bool **)

let room_for_words room song step =
  (<) ((+) song step) room

type source =
| Listed of string
| Draw
| Revisit

(** val choose : string list -> (string -> bool) -> bool -> source **)

let choose wanted fresh any =
  match find fresh wanted with
  | Some id -> Listed id
  | None -> if any then Draw else Revisit

type hearing = { upload : string; heard : int }

(** val since : int -> hearing option -> int **)

let since latest = function
| Some song -> song.heard
| None -> latest

(** val oldest : int -> hearing list -> hearing option **)

let rec oldest latest = function
| [] -> None
| song :: rest ->
  let best = oldest latest rest in
  if (<) song.heard (since latest best) then Some song else best

(** val still_free : supply -> int option -> int option -> bool **)

let still_free now previous current =
  let unchanged =
    match previous with
    | Some a -> (match current with
                 | Some b -> (=) a b
                 | None -> false)
    | None -> (match now with
               | Blocked -> false
               | Fresh -> true
               | Resting -> false)
  in
  (match now with
   | Blocked -> false
   | Fresh -> unchanged
   | Resting -> unchanged)

(** val promised : bool -> bool -> int -> int option -> bool **)

let promised owned playable stop = function
| Some limit -> (&&) ((&&) (negb owned) playable) ((<=) stop limit)
| None -> false
