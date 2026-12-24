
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

type comparison =
| Eq
| Lt
| Gt

module Nat =
 struct
 end

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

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

(** val to_tell :
    ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look
    option -> ('a1, 'a2) look option -> ('a1, 'a2) news list **)

let to_tell compare same_value told now =
  match told with
  | Some told0 ->
    (match now with
     | Some now0 -> changes compare same_value told0 now0
     | None -> [])
  | None -> []

(** val named : ('a1, 'a2) news -> 'a1 **)

let named = function
| Appeared (k, _) -> k
| Gone (k, _) -> k
| Changed (k, _, _) -> k

(** val before : ('a1 -> 'a1 -> comparison) -> 'a1 option -> 'a1 -> bool **)

let before compare from k =
  match from with
  | Some from0 ->
    (match compare k from0 with
     | Eq -> false
     | Lt -> true
     | Gt -> false)
  | None -> false

(** val in_turn :
    ('a1 -> 'a1 -> comparison) -> 'a1 option -> ('a1, 'a2) news list -> ('a1,
    'a2) news list **)

let in_turn compare from l =
  app (filter (fun one -> negb (before compare from (named one))) l)
    (filter (fun one -> before compare from (named one)) l)

(** val settled :
    ('a1 -> 'a1 -> comparison) -> ('a1 -> bool) -> ('a1, 'a2) look -> ('a1,
    'a2) look -> ('a1, 'a2) look **)

let settled compare takes =
  let rec settled0 told now =
    let rec against now0 =
      match told with
      | [] ->
        (match now0 with
         | [] -> []
         | p :: rest ->
           let (k, v) = p in
           if takes k then (k, v) :: (against rest) else against rest)
      | p :: told' ->
        let (k, v) = p in
        (match now0 with
         | [] ->
           if takes k
           then settled0 told' []
           else (k, v) :: (settled0 told' [])
         | p0 :: now' ->
           let (k', v') = p0 in
           (match compare k k' with
            | Eq -> (k, (if takes k then v' else v)) :: (settled0 told' now')
            | Lt ->
              if takes k
              then settled0 told' now0
              else (k, v) :: (settled0 told' now0)
            | Gt ->
              if takes k' then (k', v') :: (against now') else against now'))
    in against now
  in settled0

(** val settle :
    ('a1 -> 'a1 -> comparison) -> ('a1 -> bool) -> ('a1, 'a2) look option ->
    ('a1, 'a2) look option -> ('a1, 'a2) look option **)

let settle compare takes told = function
| Some now0 ->
  (match told with
   | Some told0 -> Some (settled compare takes told0 now0)
   | None -> Some now0)
| None -> told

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

(** val battery_told :
    bool -> int -> int -> bool option -> battery -> bool option **)

let battery_told took low well warned now =
  let (rings, next) = battery_step low well warned now in
  if (&&) rings (negb took) then warned else next
