
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



(** val eqb : bool -> bool -> bool **)

let eqb b1 b2 =
  if b1 then if b2 then true else false else if b2 then false else true

module Nat =
 struct
 end

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

type 'd image = int * 'd

(** val matches : ('a1 -> 'a1 -> bool) -> 'a1 image -> 'a1 image -> bool **)

let matches same left right =
  (&&) ((=) (fst left) (fst right)) (same (snd left) (snd right))

type resolution =
| Reuse
| Replay
| Conflict
| Invalid_revision

(** val recover :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 image -> 'a1 image -> resolution **)

let recover same basis named observed =
  if same (snd named) (snd observed)
  then if (=) (fst named) (fst observed) then Reuse else Invalid_revision
  else (match basis with
        | Some prior ->
          ((fun z s n -> if n = 0 then z () else s (n - 1))
             (fun _ -> Conflict)
             (fun previous ->
             if (&&) (same prior (snd observed)) ((=) previous (fst observed))
             then Replay
             else Conflict)
             (fst named))
        | None -> Conflict)

module Tail =
 struct
  (** val accepts : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

  let accepts same expected0 = function
  | Some actual -> same expected0 actual
  | None -> false
 end

module Receipt =
 struct
  (** val check :
      ('a1 -> 'a1 -> bool) -> int -> 'a1 -> int -> 'a1 option -> bool **)

  let check same offset prior found previous =
    if (=) offset found then Tail.accepts same prior previous else true

  (** val baseline :
      ('a1 -> 'a1 -> bool) -> 'a1 image -> int -> 'a1 image -> bool **)

  let baseline same expected0 start found =
    (&&) ((=) start 0) (matches same expected0 found)
 end

module Row =
 struct
  type point =
  | Origin
  | Complete of int
  | Inside of int

  type cause =
  | Direct
  | Answer of bool
  | Adoption of bool
  | Checkpoint
  | Skip of bool * bool

  type effects = { facts : bool; notes : bool; promotions : bool }

  (** val facts : effects -> bool **)

  let facts e =
    e.facts

  (** val notes : effects -> bool **)

  let notes e =
    e.notes

  (** val promotions : effects -> bool **)

  let promotions e =
    e.promotions

  type fault =
  | Bad_sequence
  | Bad_position
  | Bad_effects
  | Bad_snapshot

  (** val position : point -> int -> bool **)

  let position p offset =
    match p with
    | Origin -> (=) offset 0
    | Complete line -> (&&) ((<) 0 line) ((<) line offset)
    | Inside line -> (&&) ((<) 0 line) ((=) line offset)

  (** val first : point -> bool **)

  let first = function
  | Origin -> true
  | Complete _ -> false
  | Inside _ -> false

  (** val place : cause -> point -> int -> bool **)

  let place why p offset =
    (&&) (position p offset)
      (match why with
       | Direct -> true
       | Answer reading -> if reading then negb (first p) else true
       | Adoption _ -> true
       | Checkpoint -> true
       | Skip (restart, allowed0) -> (&&) allowed0 (eqb (first p) restart))

  (** val empty : effects -> bool **)

  let empty e =
    negb ((||) ((||) e.facts e.notes) e.promotions)

  (** val allowed : cause -> effects -> bool **)

  let allowed why e =
    match why with
    | Direct -> true
    | Answer _ -> true
    | Adoption _ -> empty e
    | Checkpoint -> negb ((||) e.facts e.notes)
    | Skip (_, _) -> empty e

  (** val digest : cause -> effects -> bool -> bool **)

  let digest why e unchanged =
    match why with
    | Direct -> negb unchanged
    | Answer _ -> eqb unchanged (negb e.facts)
    | Adoption consistent -> consistent
    | Checkpoint -> unchanged
    | Skip (_, _) -> unchanged

  (** val check :
      int -> cause -> effects -> bool -> point -> int -> fault option **)

  let check seq why e unchanged p offset =
    if (=) seq 0
    then Some Bad_sequence
    else if negb (place why p offset)
         then Some Bad_position
         else if negb (allowed why e)
              then Some Bad_effects
              else if negb (digest why e unchanged)
                   then Some Bad_snapshot
                   else None
 end

module Snapshot =
 struct
  type 'a presence =
  | Missing
  | Present of 'a
  | Uncertain

  (** val read : bool -> 'a1 option -> 'a1 presence **)

  let read entry_absent = function
  | Some data -> Present data
  | None -> if entry_absent then Missing else Uncertain

  (** val confirm :
      ('a1 -> 'a1 -> bool) -> 'a1 -> bool -> 'a1 option -> bool **)

  let confirm same expected0 synced after =
    (&&) synced (Tail.accepts same expected0 after)
 end

module Opening =
 struct
  type stop =
  | Diverged
  | Lost
  | Bad_memory
  | Unwritable
  | Raised

  (** val permitted : stop -> bool **)

  let permitted = function
  | Diverged -> true
  | Lost -> true
  | Bad_memory -> false
  | Unwritable -> false
  | Raised -> false

  type ('a, 'b) evidence =
  | Absent
  | Damaged of 'a
  | Readable of 'b
  | Unconfirmed

  type 'b startup =
  | Start
  | Restore of 'b
  | Unreadable
  | Retry

  (** val boot : ('a1, 'a2) evidence -> 'a2 startup **)

  let boot = function
  | Absent -> Start
  | Damaged _ -> Unreadable
  | Readable row -> Restore row
  | Unconfirmed -> Retry

  type ('a, 'b) adoption =
  | From_start of 'a option
  | Continue of 'b
  | No_write

  (** val adopt : ('a1, 'a2) evidence -> ('a1, 'a2) adoption **)

  let adopt = function
  | Absent -> From_start None
  | Damaged tip -> From_start (Some tip)
  | Readable row -> Continue row
  | Unconfirmed -> No_write

  type 't inspection =
  | Mismatch
  | Rejected
  | Checked of 't

  (** val inspect :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> (unit -> 'a2 option) -> 'a2
      inspection **)

  let inspect same wanted actual decode =
    if same actual wanted
    then (match decode () with
          | Some m -> Checked m
          | None -> Rejected)
    else Mismatch
 end

module Sampling =
 struct
  type leaf =
  | Gone
  | Appeared
  | Obstructed

  type ('a, 'e) observation =
  | Found of 'a
  | Empty
  | Changed
  | Fault of 'e

  (** val miss : leaf -> bool -> 'a2 -> ('a1, 'a2) observation **)

  let miss entry reachable reason =
    match entry with
    | Gone -> if reachable then Empty else Fault reason
    | Appeared -> Changed
    | Obstructed -> Fault reason

  (** val poll :
      (int -> ('a1, 'a2) observation) -> int -> ('a1, 'a2) observation **)

  let poll take =
    let rec poll0 fuel =
      match take fuel with
      | Found bytes -> Found bytes
      | Empty -> Empty
      | Changed ->
        ((fun z s n -> if n = 0 then z () else s (n - 1))
           (fun _ -> Changed)
           (fun remaining -> poll0 remaining)
           fuel)
      | Fault reason -> Fault reason
    in poll0
 end

module Clock =
 struct
  type problem =
  | Row_time
  | First_seen
  | Last_seen

  (** val boot :
      ('a1 -> bool) -> 'a1 -> ('a2, 'a3) Opening.evidence -> 'a3
      Opening.startup **)

  let boot valid at_time journal =
    match Opening.boot journal with
    | Opening.Start -> if valid at_time then Opening.Start else Opening.Retry
    | Opening.Restore from -> Opening.Restore from
    | Opening.Unreadable -> Opening.Unreadable
    | Opening.Retry -> Opening.Retry

  (** val inspect :
      ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a2 list -> problem
      option **)

  let inspect valid first0 last =
    let rec inspect0 = function
    | [] -> None
    | fact :: rest ->
      if valid (first0 fact)
      then if valid (last fact) then inspect0 rest else Some Last_seen
      else Some First_seen
    in inspect0

  (** val check :
      ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list ->
      problem option **)

  let check valid first0 last at_time added =
    if valid at_time then inspect valid first0 last added else Some Row_time
 end

module Inheritance =
 struct
  (** val extend :
      ('a1 -> 'a1 -> 'a1) -> ('a1 -> 'a1 -> 'a1) -> ('a1 * 'a1) ->
      ('a1 * 'a1) -> 'a1 * 'a1 **)

  let extend earlier later a b =
    ((earlier (fst a) (fst b)), (later (snd a) (snd b)))

  (** val expected :
      ('a1 -> 'a1 -> 'a1) -> ('a1 -> 'a1 -> 'a1) -> 'a1 -> bool ->
      ('a1 * 'a1) list -> ('a1 * 'a1) option **)

  let expected earlier later current fresh = function
  | [] -> None
  | head :: rest ->
    let span = fold_left (extend earlier later) rest head in
    Some ((earlier (fst span) current),
    (if fresh then current else earlier (snd span) current))

  (** val accepts :
      ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> (unit -> 'a1 option) ->
      bool **)

  let accepts valid same value previous =
    if valid value
    then true
    else (match previous () with
          | Some origin -> same value origin
          | None -> false)

  (** val check :
      ('a1 -> bool) -> ('a1 -> bool) -> bool -> 'a1 list -> Clock.problem
      option **)

  let check first0 last row_time added =
    Clock.check (fun b -> b) first0 last row_time added
 end
