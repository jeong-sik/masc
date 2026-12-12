
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val root_from :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) option -> int **)

let root_from eq id = function
| Some p -> let (file, offset) = p in if eq file id then offset else 0
| None -> 0

type scan_error =
| Misaligned
| Unreadable

(** val retry_from_start : int -> scan_error -> bool **)

let retry_from_start from = function
| Misaligned -> (<) 0 from
| Unreadable -> false

type ('session, 'bundle) line =
| Invalid
| Metadata
| Closed of 'session * 'bundle list * 'bundle list
| Reset of 'session * 'session * 'bundle list

(** val roots : ('a1 -> 'a2 -> 'a3) -> ('a1, 'a2) line -> 'a3 list **)

let roots root = function
| Invalid -> []
| Metadata -> []
| Closed (after, prior, own) ->
  Stdlib.List.map (root after) (Stdlib.List.append prior own)
| Reset (before, _, named) -> Stdlib.List.map (root before) named

(** val sweep_row :
    ('a1 -> 'a2 -> 'a3) -> 'a3 list -> ('a1, 'a2) line -> 'a3 list option **)

let sweep_row root acc row = match row with
| Invalid -> None
| Metadata -> Some (Stdlib.List.append (roots root row) acc)
| Closed (_, _, _) -> Some (Stdlib.List.append (roots root row) acc)
| Reset (_, _, _) -> Some (Stdlib.List.append (roots root row) acc)

(** val take_lock : bool -> bool -> bool **)

let take_lock busy gate_unchanged =
  (&&) (negb busy) gate_unchanged

(** val allow_sweep : bool -> bool -> bool -> bool **)

let allow_sweep busy canonical_unchanged retained_unchanged =
  (&&) ((&&) (negb busy) canonical_unchanged) retained_unchanged
