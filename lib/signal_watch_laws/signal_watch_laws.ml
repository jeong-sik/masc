
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type comparison =
| Eq
| Lt
| Gt

module Nat =
 struct
 end

type ('key, 'value) look = ('key * 'value) list

type ('key, 'value) news =
| Appeared of 'key * 'value
| Gone of 'key * 'value
| Changed of 'key * 'value * 'value

(** val changes :
    ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look ->
    ('a1, 'a2) look -> ('a1, 'a2) news list **)

let changes compare same_value =
  let rec changes0 last now =
    let rec against now0 =
      match last with
      | [] ->
        (match now0 with
         | [] -> []
         | p :: rest -> let (k, v) = p in (Appeared (k, v)) :: (against rest))
      | p :: last' ->
        let (k, v) = p in
        (match now0 with
         | [] -> (Gone (k, v)) :: (changes0 last' [])
         | p0 :: now' ->
           let (k', v') = p0 in
           (match compare k k' with
            | Eq ->
              if same_value v v'
              then changes0 last' now'
              else (Changed (k, v, v')) :: (changes0 last' now')
            | Lt -> (Gone (k, v)) :: (changes0 last' now0)
            | Gt -> (Appeared (k', v')) :: (against now')))
    in against now
  in changes0

(** val watch :
    ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look
    option -> ('a1, 'a2) look option -> ('a1, 'a2) look option * ('a1, 'a2)
    news list **)

let watch compare same_value last = function
| Some now0 ->
  (match last with
   | Some last0 -> ((Some now0), (changes compare same_value last0 now0))
   | None -> ((Some now0), []))
| None -> (last, [])

type battery = { plugged_in : bool; charge : int option }

(** val battery_step :
    int -> int -> bool option -> battery -> bool * bool option **)

let battery_step low well warned now =
  let is_low =
    match now.charge with
    | Some percent -> (<=) percent low
    | None -> false
  in
  let is_well =
    (||) now.plugged_in
      (match now.charge with
       | Some percent -> (<=) well percent
       | None -> false)
  in
  (match warned with
   | Some warned0 ->
     if is_well
     then (false, (Some false))
     else if is_low
          then ((negb warned0), (Some true))
          else (false, (Some warned0))
   | None -> (false, (Some ((&&) (negb is_well) is_low))))
