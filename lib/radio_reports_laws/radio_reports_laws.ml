
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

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

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val holds : int -> int -> int -> bool **)

let holds lasts since now =
  (&&) ((<=) since now) ((<) now ((+) since lasts))

(** val just_sent : int -> int -> int -> int -> int -> int -> bool **)

let just_sent ahead behind sent kept from upto =
  (&&) ((&&) ((<=) sent ((+) from ahead)) ((<=) upto ((+) sent behind)))
    ((<=) kept behind)

(** val known : int list -> int -> bool **)

let known there place =
  existsb ((=) place) there

(** val one_of_each : int list -> int list list -> int list option **)

let rec one_of_each there = function
| [] -> Some []
| area :: others ->
  (match find (known there) area with
   | Some place ->
     (match one_of_each there others with
      | Some places -> Some (place :: places)
      | None -> None)
   | None -> None)

(** val heads : int list list -> int list **)

let rec heads = function
| [] -> []
| area :: others ->
  (match area with
   | [] -> heads others
   | place :: _ -> place :: (heads others))

(** val tails : int list list -> int list list **)

let rec tails = function
| [] -> []
| area :: others ->
  (match area with
   | [] -> tails others
   | _ :: more -> more :: (tails others))

(** val in_rounds : int list -> int list list -> int list **)

let rec in_rounds turns areas =
  match turns with
  | [] -> []
  | _ :: more -> app (heads areas) (in_rounds more (tails areas))

(** val visited : int list -> int list list -> int list **)

let visited there areas =
  in_rounds (flat_map (filter (known there)) areas)
    (map (filter (known there)) areas)

(** val elsewhere : int list -> int list list -> int list **)

let elsewhere there areas =
  filter (fun place ->
    negb (existsb (fun area -> known area place) areas)) there

(** val turned : int -> int list -> int list **)

let turned first places =
  app (filter (fun place -> (<=) first place) places)
    (filter (fun place -> (<) place first) places)

(** val local_order : int -> int list -> int list list -> int list **)

let local_order first there areas =
  app (visited there areas) (turned first (elsewhere there areas))

type reading = { rd_place : int; rd_warmth : int }

(** val colder : reading -> reading -> bool **)

let colder a b =
  if (=) a.rd_warmth b.rd_warmth
  then (<) a.rd_place b.rd_place
  else (<) a.rd_warmth b.rd_warmth

(** val coldest : reading -> reading list -> reading **)

let rec coldest best = function
| [] -> best
| m :: more -> coldest (if colder m best then m else best) more

(** val warmest : reading -> reading list -> reading **)

let rec warmest best = function
| [] -> best
| m :: more -> warmest (if colder best m then m else best) more

(** val extremes : reading list -> (reading * reading) option **)

let extremes = function
| [] -> None
| first :: others ->
  (match others with
   | [] -> None
   | _ :: _ -> Some ((coldest first others), (warmest first others)))
