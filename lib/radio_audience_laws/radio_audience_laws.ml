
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

type 'state tab = { tb_key : string; tb_heard : int; tb_state : 'state }

(** val own : string -> 'a1 tab -> bool **)

let own key t =
  (=) key t.tb_key

(** val still_here : int -> int -> 'a1 tab list -> 'a1 tab list **)

let still_here gone now tabs =
  filter (fun t -> (<=) now ((+) t.tb_heard gone)) tabs

(** val without : string -> 'a1 tab list -> 'a1 tab list **)

let without key tabs =
  filter (fun t -> negb (own key t)) tabs

(** val full : int -> string -> 'a1 tab list -> bool **)

let full limit key tabs =
  (&&) ((<=) limit (length tabs)) (negb (existsb (own key) tabs))

(** val heard : string -> int -> 'a1 -> 'a1 tab **)

let heard key now s =
  { tb_key = key; tb_heard = now; tb_state = s }

(** val takes :
    int -> string -> int -> 'a1 option -> 'a1 tab list -> 'a1 tab list option **)

let takes limit key now said tabs =
  match said with
  | Some s ->
    if full limit key tabs
    then None
    else Some ((heard key now s) :: (without key tabs))
  | None -> Some (without key tabs)

(** val counted : ('a1 -> bool) -> 'a1 tab list -> int **)

let counted here tabs =
  length (filter (fun t -> here t.tb_state) tabs)

(** val begins : int -> int -> int -> int **)

let begins hour start h =
  Stdlib.Int.max start (( * ) h hour)

(** val ends : int -> int -> int -> int **)

let ends hour stop h =
  Stdlib.Int.min stop ((+) (( * ) h hour) hour)

(** val within : int -> int -> int -> int -> int **)

let within hour start stop h =
  (fun a b -> if a <= b then 0 else a - b) (ends hour stop h)
    (begins hour start h)

(** val lowest : int option -> int -> int **)

let lowest before n =
  match before with
  | Some m -> Stdlib.Int.min m n
  | None -> n

(** val highest : int option -> int -> int **)

let highest before n =
  match before with
  | Some m -> Stdlib.Int.max m n
  | None -> n

(** val added : int option -> int -> int **)

let added before n =
  match before with
  | Some m -> (+) m n
  | None -> n

(** val counts_from : int -> int -> int option -> int **)

let counts_from gone now = function
| Some first -> first
| None -> (+) now gone

(** val due : int -> int -> bool **)

let due from now =
  (<=) from now
