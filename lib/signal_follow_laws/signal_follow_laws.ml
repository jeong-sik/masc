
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

type 'name origin = { secure : bool; host : 'name; port : int }

type 'name place = { origin_of : 'name origin; public : bool }

type 'name request = { at_place : 'name place; carries : bool; hops : int }

type refusal =
| Too_many_hops
| Leaves_https
| Reaches_inside

type 'name step =
| Follow of 'name request
| Refuse of refusal

(** val same_origin :
    ('a1 -> 'a1 -> bool) -> 'a1 origin -> 'a1 origin -> bool **)

let same_origin same_name one other =
  (&&) ((&&) (eqb one.secure other.secure) (same_name one.host other.host))
    ((=) one.port other.port)

(** val follow :
    ('a1 -> 'a1 -> bool) -> 'a1 request -> 'a1 place -> 'a1 step **)

let follow same_name now next =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> Refuse Too_many_hops)
    (fun rest ->
    if (&&) now.at_place.origin_of.secure (negb next.origin_of.secure)
    then Refuse Leaves_https
    else if (&&) now.at_place.public (negb next.public)
         then Refuse Reaches_inside
         else Follow { at_place = next; carries =
                ((&&) now.carries
                  (same_origin same_name now.at_place.origin_of
                    next.origin_of));
                hops = rest })
    now.hops
