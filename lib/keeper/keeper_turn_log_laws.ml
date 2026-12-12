
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type ('a, 'b) sum =
| Inl of 'a
| Inr of 'b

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

type witness = (bool * int) option

(** val replacement : bool -> int -> witness -> int -> bool **)

let replacement same_trace point opening through =
  (||) ((||) (negb same_trace) ((<) through point))
    (match opening with
     | Some p ->
       let (same, baseline) = p in (||) (negb same) ((<) through baseline)
     | None -> false)

(** val named_below : bool -> int -> witness -> int -> int **)

let named_below same_trace point opening through =
  if replacement same_trace point opening through then 0 else point

(** val split_at : bool -> int -> int -> int -> int **)

let split_at reset start baseline through =
  if reset
  then through
  else Stdlib.Int.max start (Stdlib.Int.min baseline through)

type phase =
| Blank
| Between
| In_turn of int * bool

type row =
| Start
| Admission of int
| End_turn of int * bool
| Reset

type fault =
| Missing_start
| Duplicate_start
| Duplicate_open of int
| Missing_open
| Wrong_turn of int * int
| Claim_after_reset of int

(** val advance : phase -> row -> (phase, fault) sum **)

let advance p r =
  match p with
  | Blank ->
    (match r with
     | Start -> Inl Between
     | Admission _ -> Inr Missing_start
     | End_turn (_, _) -> Inr Missing_start
     | Reset -> Inr Missing_start)
  | Between ->
    (match r with
     | Start -> Inr Duplicate_start
     | Admission k -> Inl (In_turn (k, false))
     | End_turn (_, _) -> Inr Missing_open
     | Reset -> Inl Between)
  | In_turn (k, reset) ->
    (match r with
     | Start -> Inr Duplicate_start
     | Admission _ -> Inr (Duplicate_open k)
     | End_turn (j, own) ->
       if (=) k j
       then if (&&) reset own then Inr (Claim_after_reset k) else Inl Between
       else Inr (Wrong_turn (k, j))
     | Reset -> Inl (In_turn (k, true)))

type 't file =
| Empty
| Written of 't option

type ('entry, 'change, 'outcome) event =
| Admit of 'entry
| Finish of int option * 'outcome
| Process_start
| Announce of 'change

type ('t, 'entry, 'change, 'outcome) instruction =
| Begin
| Gap
| Open of 'entry
| Close of 't * 'outcome
| Announced of 'change

(** val empty_file : 'a1 file -> bool **)

let empty_file = function
| Empty -> true
| Written _ -> false

(** val schedule :
    ('a1 -> int) -> 'a4 -> 'a4 -> 'a1 file -> bool -> ('a2, 'a3, 'a4) event
    -> ('a1, 'a2, 'a3, 'a4) instruction list **)

let schedule offset missing exited log replaced act =
  let pre = if replaced then Gap :: [] else [] in
  (match log with
   | Empty ->
     (match act with
      | Admit e -> Begin :: ((Open e) :: [])
      | Finish (_, _) -> []
      | Process_start -> Begin :: []
      | Announce c -> Begin :: ((Announced c) :: []))
   | Written pending ->
     (match pending with
      | Some t ->
        (match act with
         | Admit e -> app pre ((Close (t, missing)) :: ((Open e) :: []))
         | Finish (admitted, why) ->
           (match admitted with
            | Some k ->
              if (=) (offset t) k
              then app pre ((Close (t, why)) :: [])
              else []
            | None -> [])
         | Process_start -> app pre ((Close (t, exited)) :: [])
         | Announce c -> app pre ((Announced c) :: []))
      | None ->
        (match act with
         | Admit e -> app pre ((Open e) :: [])
         | Finish (_, _) -> []
         | Process_start -> []
         | Announce c -> app pre ((Announced c) :: []))))
