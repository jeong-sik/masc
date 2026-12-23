
module Nat =
 struct
 end

type width =
| All
| Units of int
| Items of int

type offered = { units : int; head_items : int }

type passed =
| Whole_units of int
| Head_items of int

type range = { size : int; remaining : int }

type memory = { unit_ranges : range list; item_ranges : range list }

(** val empty : memory **)

let empty =
  { unit_ranges = []; item_ranges = [] }

(** val wider : offered -> bool **)

let wider q =
  (||) ((<) (Stdlib.Int.succ 0) q.units)
    ((&&) ((=) q.units (Stdlib.Int.succ 0))
      ((<) (Stdlib.Int.succ 0) q.head_items))

(** val passed_count : offered -> bool -> passed **)

let passed_count q = function
| true -> Head_items q.head_items
| false -> Whole_units q.units

(** val push : range list -> int -> range list **)

let push level n =
  match level with
  | [] -> { size = n; remaining = n } :: []
  | e :: _ ->
    if (&&) ((=) e.size n) ((=) e.remaining n)
    then level
    else { size = n; remaining = n } :: level

(** val refused : memory -> width -> offered -> memory **)

let refused m asked q =
  let u =
    match asked with
    | All -> push m.unit_ranges q.units
    | Units _ -> push m.unit_ranges q.units
    | Items _ -> m.unit_ranges
  in
  let i =
    if (=) q.units (Stdlib.Int.succ 0)
    then push m.item_ranges q.head_items
    else m.item_ranges
  in
  { unit_ranges = u; item_ranges = i }

(** val sub : range list -> int -> range list **)

let rec sub level k =
  match level with
  | [] -> []
  | e :: rest ->
    if (<) k e.remaining
    then { size = e.size; remaining = ((-) e.remaining k) } :: (sub rest k)
    else sub rest k

(** val committed : memory -> passed -> memory **)

let committed m = function
| Whole_units n ->
  if (<) 0 n
  then { unit_ranges = (sub m.unit_ranges n); item_ranges = [] }
  else m
| Head_items n ->
  if (<) 0 n
  then { unit_ranges = m.unit_ranges; item_ranges = (sub m.item_ranges n) }
  else m

(** val limit : range -> int **)

let limit e =
  if (&&) ((=) e.remaining e.size) ((<) (Stdlib.Int.succ 0) e.size)
  then (fun n -> n / 2) e.size
  else e.remaining

(** val next : memory -> width **)

let next m =
  match m.item_ranges with
  | [] -> (match m.unit_ranges with
           | [] -> All
           | e :: _ -> Units (limit e))
  | e :: _ -> Items (limit e)

(** val within : int -> width -> width **)

let within most = function
| All -> Units most
| Units n -> Units (if (<=) n most then n else most)
| Items n -> Items n

(** val checked_end : int -> int -> int -> int option **)

let checked_end bound first count =
  if (<=) first bound
  then if (<=) count ((-) bound first) then Some ((+) first count) else None
  else None

(** val checked_past :
    ('a1 -> (int * int) option) -> int -> int -> 'a1 list -> int option **)

let checked_past project =
  let rec checked_past0 bound first = function
  | [] -> if (<=) first bound then Some first else None
  | x :: rest ->
    (match project x with
     | Some p ->
       let (skip, take) = p in
       if (=) take 0
       then None
       else (match checked_end bound first take with
             | Some next0 ->
               (match checked_end bound skip take with
                | Some _ -> checked_past0 bound next0 rest
                | None -> None)
             | None -> None)
     | None -> None)
  in checked_past0
