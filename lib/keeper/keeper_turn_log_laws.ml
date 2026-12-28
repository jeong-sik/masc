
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

(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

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

(** val predecessor : int -> int -> bool -> int option **)

let predecessor first width previous =
  if (&&) ((&&) ((<) 0 width) ((<=) width first))
       (eqb ((<) width first) previous)
  then Some ((fun x y -> if x <= y then 0 else x - y) first width)
  else None

(** val count : ('a1 -> int) -> int -> int -> 'a1 list -> int option **)

let count size =
  let rec count0 limit base = function
  | [] -> Some base
  | x :: rest ->
    let n = size x in
    if (&&) ((<) 0 n)
         ((<=) n ((fun x y -> if x <= y then 0 else x - y) limit base))
    then count0 limit ((+) base n) rest
    else None
  in count0

(** val collect :
    ('a1 -> int) -> ('a1 -> int -> int -> 'a2) -> 'a1 list -> int -> int ->
    'a2 list -> 'a2 list **)

let collect size make =
  let rec collect0 xs lo hi acc =
    match xs with
    | [] -> acc
    | x :: rest ->
      let n = size x in
      let end_at = Stdlib.Int.min n hi in
      let acc' =
        if (<) lo end_at
        then (make x lo ((fun x y -> if x <= y then 0 else x - y) end_at lo)) :: acc
        else acc
      in
      collect0 rest ((fun x y -> if x <= y then 0 else x - y) lo n)
        ((fun x y -> if x <= y then 0 else x - y) hi n) acc'
  in collect0

(** val slices :
    ('a1 -> int) -> ('a1 -> int -> int -> 'a2) -> 'a1 list -> int -> int ->
    'a2 list **)

let slices size make xs lo hi =
  Stdlib.List.rev (collect size make xs lo hi [])

type 'job requirement =
| Unchanged
| Remove of 'job
| Shrink of 'job

type ('plan, 'job) directive =
| Recheck
| Seal of 'plan * 'job
| Write_line of 'plan * 'job
| Install of 'plan

(** val prepare_change :
    bool -> 'a1 -> 'a2 requirement -> ('a1, 'a2) directive **)

let prepare_change closed p = function
| Unchanged -> Install p
| Remove job -> Write_line (p, job)
| Shrink job -> if closed then Write_line (p, job) else Seal (p, job)

(** val sealed : 'a1 -> 'a2 -> bool -> ('a1, 'a2) directive **)

let sealed p job = function
| true -> Recheck
| false -> Write_line (p, job)

(** val recovering : int -> bool **)

let recovering dropped =
  (<) 0 dropped

(** val rewrite_below : int -> int -> int option -> int **)

let rewrite_below kept dropped named =
  if recovering dropped
  then kept
  else (match named with
        | Some n -> if (&&) ((<) 0 n) ((<=) n kept) then n else 0
        | None -> kept)

(** val preserve_system : bool -> ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let preserve_system preserve is_system xs =
  if preserve then Stdlib.List.filter is_system xs else []

(** val before_rejected : ('a1 -> bool) -> 'a1 list -> 'a1 list option **)

let before_rejected assistant xs =
  match Stdlib.List.rev xs with
  | [] -> None
  | x :: rest -> if assistant x then Some (Stdlib.List.rev rest) else None

(** val admitted_offset :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> int -> int option **)

let admitted_offset eq current admitted opened =
  if eq current admitted then Some opened else None

type 'outcome saved =
| Nothing_saved
| Left_open
| Closing_save of 'outcome

type 'o end_action =
| Seal_exit
| Finish_with of 'o option

(** val close_at_exit : 'a1 saved -> bool -> 'a1 end_action **)

let close_at_exit s resumable =
  match s with
  | Nothing_saved -> Finish_with None
  | Left_open -> if resumable then Finish_with None else Seal_exit
  | Closing_save o -> Finish_with (Some o)

(** val close_at_boot : 'a1 file -> bool -> bool **)

let close_at_boot log resumable =
  match log with
  | Empty -> false
  | Written pending ->
    (match pending with
     | Some _ -> negb resumable
     | None -> false)

module Settlement =
 struct
  type closing_save =
  | Saved
  | Saved_leaving_last_round_open
  | Stale
  | Failed

  type exit =
  | Returned_ok
  | Returned_error
  | Raised
  | Cancelled

  module Label =
   struct
    type outcome =
    | Completed
    | Errored
    | Cancelled
    | Save_failed
    | Stale_save
    | Rolled_over
   end

  (** val of_exception : 'a1 option -> exit **)

  let of_exception = function
  | Some _ -> Cancelled
  | None -> Raised

  (** val after_save : bool -> closing_save option -> Label.outcome **)

  let after_save ok = function
  | Some c ->
    (match c with
     | Saved -> if ok then Label.Completed else Label.Errored
     | Saved_leaving_last_round_open ->
       if ok then Label.Rolled_over else Label.Errored
     | Stale -> Label.Stale_save
     | Failed -> Label.Save_failed)
  | None -> if ok then Label.Completed else Label.Errored

  (** val ending : exit -> closing_save option -> Label.outcome **)

  let ending body closing =
    match body with
    | Returned_ok -> after_save true closing
    | Returned_error -> after_save false closing
    | Raised -> after_save false closing
    | Cancelled -> Label.Cancelled

  (** val checkpoint :
      bool -> ('a1 option, 'a2) result -> closing_save * ('a1 option, 'a2)
      result **)

  let checkpoint rollover saved0 =
    let label =
      match saved0 with
      | Ok history ->
        (match history with
         | Some _ -> if rollover then Saved_leaving_last_round_open else Saved
         | None -> Stale)
      | Error _ -> Failed
    in
    (label, saved0)
 end
