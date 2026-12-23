
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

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
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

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

type 'key deed =
| Press of 'key
| Release of 'key
| Run of int

type 'key refusal =
| No_keys
| Hold_out_of_range
| Frames_out_of_range
| Held_longer_than_the_call
| No_such_key of 'key

type 'key pressing =
| Do_all of 'key deed list
| Refused of 'key refusal

(** val tap_each : int -> int -> 'a1 list -> 'a1 deed list **)

let tap_each hold =
  let rec tap_each0 hold0 frames = function
  | [] -> []
  | one :: rest ->
    (Press one) :: ((Run hold0) :: ((Release one) :: ((Run
      (sub frames hold0)) :: (tap_each0 hold0 frames rest))))
  in tap_each0 hold

(** val hold_together : int -> int -> 'a1 list -> 'a1 deed list **)

let hold_together hold frames keys =
  app (map (fun x -> Press x) keys) ((Run
    hold) :: (app (map (fun x -> Release x) keys) ((Run
               (sub frames hold)) :: [])))

(** val in_range : int -> int -> bool **)

let in_range most frames =
  (&&) (Nat.leb (Stdlib.Int.succ 0) frames) (Nat.leb frames most)

(** val press :
    int -> bool -> int -> int -> ('a1 -> bool) -> 'a1 list -> 'a1 pressing **)

let press most in_turn hold frames has_a_place keys = match keys with
| [] -> Refused No_keys
| _ :: _ ->
  if in_range most hold
  then if in_range most frames
       then if Nat.leb hold frames
            then (match find (fun one -> negb (has_a_place one)) keys with
                  | Some one -> Refused (No_such_key one)
                  | None ->
                    Do_all
                      (if in_turn
                       then tap_each hold frames keys
                       else hold_together hold frames keys))
            else Refused Held_longer_than_the_call
       else Refused Frames_out_of_range
  else Refused Hold_out_of_range

type ('id, 'image) disks = { inside : 'id; written : 'image;
                             shelf : ('id * 'image) list }

type ('machine, 'id, 'image) step =
| Back_up
| Go_on_with of 'machine * ('id, 'image) disks

(** val kept :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option **)

let kept same =
  let rec kept0 which = function
  | [] -> None
  | p :: rest ->
    let (one, its) = p in
    if same one which then Some its else kept0 which rest
  in kept0

(** val without :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> ('a1 * 'a2) list **)

let without same which on =
  filter (fun one -> negb (same (fst one) which)) on

(** val put_in :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a2 -> ('a1, 'a2) disks -> ('a1, 'a2) disks **)

let put_in same which from_file now =
  let all = (now.inside, now.written) :: (without same now.inside now.shelf)
  in
  { inside = which; written =
  (match kept same which all with
   | Some left_as -> left_as
   | None -> from_file);
  shelf = (without same which all) }

(** val change :
    ('a2 -> 'a2 -> bool) -> 'a2 -> 'a3 -> ('a2, 'a3) disks option ->
    ('a3 * ('a1 -> ('a1, 'a2, 'a3) step list)) option **)

let change same which from_file = function
| Some now0 ->
  let next = put_in same which from_file now0 in
  Some (next.written, (fun copy -> Back_up :: ((Go_on_with (copy,
  next)) :: [])))
| None -> None

(** val announced :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option **)

let announced same before = function
| Some now ->
  (match before with
   | Some was -> if same was now then None else Some now
   | None -> Some now)
| None -> None
