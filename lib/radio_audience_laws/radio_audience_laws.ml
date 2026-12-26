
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

let due =
  (<=)

type ('limits, 'query) access =
| Counting_off
| Invalid_values of string
| Unknown_channel of 'query
| Show of 'limits * 'query

(** val report :
    'a1 option -> (unit -> ('a2, string) result) -> ('a2 -> bool) -> ('a1,
    'a2) access **)

let report counting read known =
  match counting with
  | Some settings ->
    (match read () with
     | Ok asked ->
       if known asked then Show (settings, asked) else Unknown_channel asked
     | Error why -> Invalid_values why)
  | None -> Counting_off

(** val includes : string option -> string -> bool **)

let includes requested channel =
  match requested with
  | Some named -> (=) named channel
  | None -> true

(** val first_hour : int -> int -> int -> int **)

let first_hour width current hours =
  (fun a b -> if a <= b then 0 else a - b) current
    (( * )
      ((fun a b -> if a <= b then 0 else a - b) hours (Stdlib.Int.succ 0))
      width)

(** val complete : int -> int -> int -> bool **)

let complete width start now =
  (<=) ((+) start width) now

(** val newest :
    (int -> 'a1 list -> bool) -> int -> 'a1 list -> (int * 'a1 list) option **)

let rec newest fits omitted rows = match rows with
| [] -> None
| _ :: later ->
  if fits omitted rows
  then Some (omitted, rows)
  else newest fits (Stdlib.Int.succ omitted) later

(** val page : (int -> 'a1 list -> bool) -> 'a1 list -> int * 'a1 list **)

let page fits rows =
  match newest fits 0 rows with
  | Some result -> result
  | None -> (0, rows)
