
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val skipn : int -> 'a1 list -> 'a1 list **)

let skipn n =
  let rec skipn0 n0 l =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> l)
      (fun n1 -> match l with
                 | [] -> []
                 | _ :: l0 -> skipn0 n1 l0)
      n0
  in skipn0 n

type 'a slot =
| Unfilled
| Filled of 'a

(** val settle_slot : 'a1 slot -> ('a1 -> 'a1 option) -> 'a1 slot **)

let settle_slot old follow =
  match old with
  | Unfilled -> Unfilled
  | Filled v ->
    (match follow v with
     | Some next -> Filled next
     | None -> Unfilled)

(** val display_next : int -> int -> int **)

let display_next limit shown =
  if (<=) limit shown then limit else Stdlib.Int.succ shown

(** val cache_allowed : bool -> bool -> bool **)

let cache_allowed =
  (&&)

(** val window : int -> 'a1 list -> 'a1 list **)

let window k xs =
  skipn ((fun n m -> Stdlib.max 0 (n-m)) (List.length xs) k) xs

(** val window_step : int -> 'a1 list -> 'a1 -> 'a1 list **)

let window_step k held x =
  window k (( @ ) held (x :: []))

(** val selected_step :
    'a1 option -> 'a1 option option -> 'a1 option option **)

let selected_step held = function
| Some o -> (match o with
             | Some value -> Some (Some value)
             | None -> Some held)
| None -> None

(** val decision_visible : int -> int -> int -> bool **)

let decision_visible bytes lines payload =
  (&&)
    ((&&) ((<=) (Stdlib.Int.succ 0) lines)
      ((<=) (Stdlib.Int.succ (Stdlib.Int.succ 0)) bytes))
    ((<=) payload
      ((fun n m -> Stdlib.max 0 (n-m)) bytes (Stdlib.Int.succ
        (Stdlib.Int.succ 0))))

(** val one_line : bool -> bool -> bool **)

let one_line has_data has_break =
  (&&) has_data (negb has_break)

(** val segment_after : int -> int -> int option **)

let segment_after limit highest =
  if (<=) limit highest then None else Some (Stdlib.Int.succ highest)

(** val may_follow : bool -> bool -> bool -> bool **)

let may_follow older rotated examined_malformed =
  (&&) (negb older) (negb ((&&) rotated examined_malformed))
