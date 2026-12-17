
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

type 'a items =
| Items of 'a * 'a list

(** val named : 'a1 items -> 'a1 list **)

let named = function
| Items (head, tail) -> head :: tail

(** val keys : ('a1 -> 'a2) -> 'a1 items -> 'a2 list **)

let keys key failed =
  map key (named failed)

type 'a progress =
| First
| Shrunk
| Not_shrinking of 'a items
| Unread

type 'a entry =
| Cleared
| Counted of 'a items
| Uncounted

type 'a record =
| Record_unread
| Record_read of 'a entry list

(** val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let mem eqb x l =
  existsb (eqb x) l

(** val subset : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let subset eqb l l' =
  forallb (fun x -> mem eqb x l') l

(** val proper_subset :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let proper_subset eqb l l' =
  (&&) (subset eqb l l') (negb (subset eqb l' l))

(** val classify :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 items option -> 'a1 items ->
    'a1 progress **)

let classify key eqb base failed =
  match base with
  | Some previous ->
    if proper_subset eqb (keys key failed) (keys key previous)
    then Shrunk
    else Not_shrinking previous
  | None -> First

(** val next_baseline : 'a1 items option -> 'a1 entry -> 'a1 items option **)

let next_baseline base = function
| Cleared -> None
| Counted failed -> Some failed
| Uncounted -> base

(** val baseline : 'a1 entry list -> 'a1 items option **)

let baseline history =
  fold_left next_baseline history None

(** val progress_of :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 record -> 'a1 items -> 'a1
    progress **)

let progress_of key eqb chain failed =
  match chain with
  | Record_unread -> Unread
  | Record_read history -> classify key eqb (baseline history) failed

(** val entry_of : 'a1 items -> 'a1 progress -> 'a1 entry **)

let entry_of failed = function
| First -> Counted failed
| Shrunk -> Counted failed
| Not_shrinking _ -> Uncounted
| Unread -> Uncounted
