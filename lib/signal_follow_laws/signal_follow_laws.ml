
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

module Nat =
 struct
 end

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type 'name origin = { secure : bool; host : 'name; port : int }

type reach =
| This_computer
| Inside
| Everyone

type 'name place = { origin_of : 'name origin; reached_by : reach }

type 'name request = { at_place : 'name place; carries : bool; hops : int }

type refusal =
| Too_many_hops
| Leaves_https
| Comes_nearer

type 'name step =
| Follow of 'name request
| Refuse of refusal

(** val same_origin :
    ('a1 -> 'a1 -> bool) -> 'a1 origin -> 'a1 origin -> bool **)

let same_origin same_name one other =
  (&&) ((&&) (eqb one.secure other.secure) (same_name one.host other.host))
    ((=) one.port other.port)

(** val nearer : reach -> reach -> bool **)

let nearer one other =
  match one with
  | This_computer ->
    (match other with
     | This_computer -> false
     | Inside -> true
     | Everyone -> true)
  | Inside ->
    (match other with
     | This_computer -> false
     | Inside -> false
     | Everyone -> true)
  | Everyone -> false

(** val arrive : 'a1 request -> reach -> 'a1 request **)

let arrive now reached =
  { at_place = { origin_of = now.at_place.origin_of; reached_by = reached };
    carries = now.carries; hops = now.hops }

(** val follow :
    ('a1 -> 'a1 -> bool) -> 'a1 request -> 'a1 place -> 'a1 step **)

let follow same_name now next =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> Refuse Too_many_hops)
    (fun rest ->
    if (&&) now.at_place.origin_of.secure (negb next.origin_of.secure)
    then Refuse Leaves_https
    else if nearer next.reached_by now.at_place.reached_by
         then Refuse Comes_nearer
         else Follow { at_place = next; carries =
                ((&&) now.carries
                  (same_origin same_name now.at_place.origin_of
                    next.origin_of));
                hops = rest })
    now.hops

type 'text call = { asks_rightly : bool; from_a_page : bool; said : 'text list }

type entry =
| Comes_in
| Other_method
| Web_page
| Unknown_caller

(** val enter : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 call -> entry **)

let enter same_text token one =
  if negb one.asks_rightly
  then Other_method
  else if one.from_a_page
       then Web_page
       else (match token with
             | Some token0 ->
               (match one.said with
                | [] -> Unknown_caller
                | first :: rest ->
                  if forallb (same_text token0) (first :: rest)
                  then Comes_in
                  else Unknown_caller)
             | None -> Comes_in)
