
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
  (** val divmod : int -> int -> int -> int -> int * int **)

  let rec divmod x y q u =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> (q, u))
      (fun x' ->
      (fun z s n -> if n <= 0 then z () else s (n - 1))
        (fun _ -> divmod x' y (Stdlib.Int.succ q) y)
        (fun u' -> divmod x' y q u')
        u)
      x
 end

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type way_out =
| From_point of int
| On_beat of int
| Anywhere

(** val next_beat : int -> int -> int **)

let next_beat beat elapsed =
  ( * ) beat
    ((fun a b -> if b = 0 then 0 else a / b)
      ((+) elapsed
        ((fun a b -> if a <= b then 0 else a - b) beat (Stdlib.Int.succ 0)))
      beat)

(** val leaves : way_out -> int -> int -> int **)

let leaves way elapsed stops =
  Stdlib.Int.max elapsed
    (Stdlib.Int.min stops
      (match way with
       | From_point point -> point
       | On_beat beat -> next_beat beat elapsed
       | Anywhere -> 0))

type 'slot use =
| Opens of 'slot
| Signs
| Fills

(** val announces : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 use -> bool **)

let announces same on_air made_for =
  match on_air with
  | Some programme ->
    (match made_for with
     | Opens own -> same own programme
     | Signs -> false
     | Fills -> false)
  | None ->
    (match made_for with
     | Opens _ -> false
     | Signs -> true
     | Fills -> false)

(** val following : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list **)

let rec following same heard = function
| [] -> []
| one :: later ->
  if same one heard then later else following same heard later

(** val next_in_turn :
    ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 option -> 'a1 list -> 'a1
    option **)

let next_in_turn same ready last_heard names =
  match last_heard with
  | Some heard -> find ready (app (following same heard names) names)
  | None -> find ready names
