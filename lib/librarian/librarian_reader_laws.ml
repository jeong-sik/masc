
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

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

type 'i coverage =
| First
| Entire of int
| Inside of int * 'i

(** val consistent : 'a1 coverage -> int -> bool **)

let consistent through offset =
  match through with
  | First -> (=) offset 0
  | Entire row -> (&&) ((<) 0 row) ((<) row offset)
  | Inside (row, _) -> (&&) ((<) 0 row) ((=) row offset)

(** val needs_row : 'a1 coverage -> bool **)

let needs_row = function
| First -> false
| Entire _ -> false
| Inside (_, _) -> true

(** val usable : 'a1 coverage -> int -> bool -> bool **)

let usable through offset present =
  (&&) (consistent through offset) ((||) (negb (needs_row through)) present)

(** val resume : 'a1 coverage -> int -> 'a1 option **)

let resume through row =
  match through with
  | First -> None
  | Entire _ -> None
  | Inside (start0, name) -> if (=) start0 row then Some name else None

(** val advance : int -> int -> 'a1 -> 'a1 -> bool -> int * 'a1 **)

let advance row past before after = function
| true -> (past, after)
| false -> (row, before)

type ('o, 'm) opening =
| Seen of 'o * 'm
| Uncertain of 'o
| Absent

(** val passed : ('a1, 'a2) opening -> ('a1, 'a2) opening **)

let passed o = match o with
| Seen (opened, _) -> Uncertain opened
| Uncertain _ -> o
| Absent -> o

(** val split : ('a1, 'a2) opening -> bool -> 'a1 option * 'a2 option **)

let split o reset =
  match o with
  | Seen (opened, m) -> ((Some opened), (if reset then None else Some m))
  | Uncertain opened -> ((Some opened), None)
  | Absent -> (None, None)

(** val earlier : int -> int -> bool **)

let earlier =
  (<)

type boundary =
| More
| Found_close
| Moved

(** val replay_boundary : int -> int -> bool -> boundary **)

let replay_boundary row closed same_bytes =
  if (<) row closed
  then More
  else if (&&) ((=) row closed) same_bytes then Found_close else Moved

(** val cut : int -> int -> int -> int **)

let cut start0 stop at_byte =
  Stdlib.Int.max start0 (Stdlib.Int.min stop at_byte)

(** val attribute : bool -> 'a1 list -> 'a1 list -> 'a1 list * 'a1 list **)

let attribute trusted before owned =
  if trusted then (before, owned) else ((Stdlib.List.append before owned), [])

type admission =
| Read_rows
| Wrong_file
| Lost

(** val check_cursor :
    ('a2 -> 'a2 -> bool) -> 'a2 -> 'a2 option -> 'a1 coverage -> int ->
    admission **)

let check_cursor eq expected observed through offset =
  match observed with
  | Some actual ->
    if eq expected actual
    then if consistent through offset then Read_rows else Lost
    else Wrong_file
  | None -> Wrong_file

(** val same_partition :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool -> bool **)

let same_partition eq saved current intact =
  match saved with
  | Some key -> eq key current
  | None -> intact

(** val legacy_turn : bool -> bool list -> bool **)

let legacy_turn reset sources = match sources with
| [] -> (&&) reset (existsb (fun x -> x) sources)
| b :: l ->
  if b
  then (match l with
        | [] -> true
        | _ :: _ -> (&&) reset (existsb (fun x -> x) sources))
  else (&&) reset (existsb (fun x -> x) sources)

module Collector =
 struct
  (** val start :
      ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1 * int) * 'a2 coverage) option ->
      bool -> int * bool **)

  let start same current cursor intact =
    match cursor with
    | Some p ->
      let (p0, through) = p in
      let (file, offset) = p0 in
      let from =
        if usable through offset intact
        then root_from same current (Some (file, offset))
        else 0
      in
      (from, ((&&) ((<) 0 from) (needs_row through)))
    | None -> (0, false)
 end
