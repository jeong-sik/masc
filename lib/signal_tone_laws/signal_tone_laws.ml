
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
  (** val ltb : int -> int -> bool **)

  let ltb n m =
    (<=) (Stdlib.Int.succ n) m
 end

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val found : int -> int list -> int -> int list -> (int * int) option **)

let rec found times before place = function
| [] -> None
| power :: after ->
  if forallb (fun other -> Nat.ltb (( * ) times other) power)
       (app before after)
  then Some (place, power)
  else found times (app before (power :: [])) (Stdlib.Int.succ place) after

(** val stands_out : int -> int list -> (int * int) option **)

let stands_out times powers =
  found times [] 0 powers

type tone =
| Key of int * int
| Wanted
| Loud

(** val key_in : int -> int -> int list -> int list -> int -> tone option **)

let key_in times share rows columns whole =
  match stands_out times rows with
  | Some p ->
    let (row, one) = p in
    (match stands_out times columns with
     | Some p0 ->
       let (column, other) = p0 in
       if (<=) whole (( * ) share ((+) one other))
       then Some (Key (row, column))
       else None
     | None -> None)
  | None ->
    (match stands_out times columns with
     | Some _ -> None
     | None -> None)

(** val hear :
    int -> int -> int -> int list -> int list -> int option -> int option ->
    int -> tone option **)

let hear times share quiet rows columns wanted loud whole =
  let clear =
    if Nat.ltb whole quiet
    then None
    else (match key_in times share rows columns whole with
          | Some key -> Some key
          | None ->
            (match wanted with
             | Some power ->
               if (<=) whole (( * ) share power) then Some Wanted else None
             | None -> None))
  in
  (match clear with
   | Some heard -> Some heard
   | None ->
     (match loud with
      | Some least -> if (<=) least whole then Some Loud else None
      | None -> None))

(** val tell : int -> int option -> int -> bool * int option **)

let tell rest last now =
  match last with
  | Some before ->
    if Nat.ltb ((fun n m -> Stdlib.max 0 (n-m)) now before) rest
    then (false, last)
    else (true, (Some now))
  | None -> (true, (Some now))
