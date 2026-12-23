
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

type ('t, 'n) turn = { trace : 't; number : 'n }

type ('t, 'n) mark = { next_turn : ('t, 'n) turn; chat_end : 'n }

type ('t, 'n) place = { in_turn : ('t, 'n) turn option; in_chat : 'n option }

type ('t, 'n, 'w) line =
| Started
| Started_midway
| Cleared of ('t, 'n) mark * 'w list
| Entered of 'w list

(** val opens : ('a1, 'a2, 'a3) line -> bool **)

let opens = function
| Started -> true
| Started_midway -> true
| Cleared (_, _) -> false
| Entered _ -> false

(** val every_line :
    ('a1, 'a2, 'a3) line option list -> ('a1, 'a2, 'a3) line list option **)

let every_line read =
  let rec every_line0 = function
  | [] -> Some []
  | o :: rest ->
    (match o with
     | Some l ->
       (match every_line0 rest with
        | Some lines -> Some (l :: lines)
        | None -> None)
     | None -> None)
  in every_line0 read

(** val whole :
    ('a1, 'a2, 'a3) line option list -> ('a1, 'a2, 'a3) line list option **)

let whole read =
  match every_line read with
  | Some l0 ->
    (match l0 with
     | [] -> None
     | l :: rest -> if opens l then Some (l :: rest) else None)
  | None -> None

(** val first_lines : bool -> ('a1, 'a2) mark -> ('a1, 'a2, 'a3) line list **)

let first_lines nothing_before at_ =
  if nothing_before
  then Started :: ((Cleared (at_, [])) :: [])
  else Started_midway :: []

(** val start_after :
    ('a1, 'a2) mark option -> ('a1, 'a2, 'a3) line -> ('a1, 'a2) mark option **)

let start_after now = function
| Started -> now
| Started_midway -> now
| Cleared (at_, _) -> Some at_
| Entered _ -> now

(** val start_of : ('a1, 'a2, 'a3) line list -> ('a1, 'a2) mark option **)

let start_of lines =
  fold_left start_after lines None

(** val ran_since :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> ('a1, 'a2) turn ->
    ('a1, 'a2) turn -> bool **)

let ran_since same_trace leb running first t =
  if same_trace t.trace first.trace
  then leb first.number t.number
  else same_trace t.trace running

(** val shown :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> ('a1, 'a2) mark
    option -> ('a1, 'a2) place -> bool **)

let shown same_trace leb running now p =
  match now with
  | Some m ->
    (match p.in_turn with
     | Some t ->
       (match p.in_chat with
        | Some c ->
          (&&) (ran_since same_trace leb running m.next_turn t)
            (leb m.chat_end c)
        | None -> ran_since same_trace leb running m.next_turn t)
     | None ->
       (match p.in_chat with
        | Some c -> leb m.chat_end c
        | None -> false))
  | None -> true

type 'w known = { here : 'w list; earlier : 'w list }

(** val know : 'a3 -> 'a3 known -> ('a1, 'a2, 'a3) line -> 'a3 known **)

let know unknown k = function
| Started -> k
| Started_midway -> { here = (unknown :: k.here); earlier = k.earlier }
| Cleared (_, kept) -> { here = kept; earlier = (app k.here k.earlier) }
| Entered ws -> { here = (app ws k.here); earlier = k.earlier }

(** val known_of : 'a3 -> ('a1, 'a2, 'a3) line list -> 'a3 known **)

let known_of unknown lines =
  fold_left (know unknown) lines { here = []; earlier = [] }

(** val kept_by_a_clear :
    'a3 -> bool -> ('a1, 'a2, 'a3) line list -> 'a3 list **)

let kept_by_a_clear unknown everything_went lines =
  if everything_went then [] else (known_of unknown lines).here

(** val late_writers :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a3 -> 'a1 -> ('a1, 'a2)
    place -> ('a1, 'a2, 'a3) line list -> 'a3 list **)

let late_writers same_trace leb unknown running p lines =
  if shown same_trace leb running (start_of lines) p
  then []
  else (known_of unknown lines).earlier
