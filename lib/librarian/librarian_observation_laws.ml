
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

type 'stop notice =
| Offline
| Not_started
| Booting
| Busy
| Retired
| Stopped of 'stop
| Changed
| Mismatch
| Journal_mismatch

type ('stop, 'stamp) observation =
| Unchecked of 'stop notice
| Published of 'stamp

type 'stop assessment = { warning : 'stop notice option; incomplete : bool }

(** val warn : 'a1 notice -> 'a1 assessment **)

let warn n =
  { warning = (Some n); incomplete = true }

(** val decide :
    ('a2 -> 'a2 -> bool) -> ('a2 -> bool) -> ('a1, 'a2) observation -> ('a1,
    'a2) observation -> 'a1 assessment **)

let decide same matches before after =
  match before with
  | Unchecked n ->
    (match n with
     | Offline ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> { warning = (Some Offline); incomplete = false }
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Not_started ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started ->
             { warning = (Some Not_started); incomplete = false }
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Booting ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Busy ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Retired ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Stopped reason ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn (Stopped reason)
           | Not_started -> warn (Stopped reason)
           | Booting -> warn (Stopped reason)
           | Busy -> warn (Stopped reason)
           | Retired -> warn (Stopped reason)
           | Stopped reason0 -> warn (Stopped reason0)
           | Changed -> warn (Stopped reason)
           | Mismatch -> warn (Stopped reason)
           | Journal_mismatch -> warn (Stopped reason))
        | Published _ -> warn (Stopped reason))
     | Changed ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Mismatch ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n)
     | Journal_mismatch ->
       (match after with
        | Unchecked n0 ->
          (match n0 with
           | Offline -> warn n0
           | Not_started -> warn n0
           | Booting -> warn n0
           | Busy -> warn n0
           | Retired -> warn n0
           | Stopped reason -> warn (Stopped reason)
           | Changed -> warn n0
           | Mismatch -> warn n0
           | Journal_mismatch -> warn n0)
        | Published _ -> warn n))
  | Published earlier ->
    (match after with
     | Unchecked n ->
       (match n with
        | Offline -> warn n
        | Not_started -> warn n
        | Booting -> warn n
        | Busy -> warn n
        | Retired -> warn n
        | Stopped reason -> warn (Stopped reason)
        | Changed -> warn n
        | Mismatch -> warn n
        | Journal_mismatch -> warn n)
     | Published later ->
       if same earlier later
       then if matches earlier
            then { warning = None; incomplete = false }
            else warn Mismatch
       else warn Changed)

(** val checked :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 -> (int * 'a1) option -> bool **)

let checked same revision expected = function
| Some p ->
  let (read_revision, actual) = p in
  (&&) ((=) revision read_revision) (same expected actual)
| None -> false

(** val reconcile :
    'a1 assessment -> 'a1 assessment -> bool -> 'a1 assessment **)

let reconcile first0 last same_file =
  if first0.incomplete
  then (match last.warning with
        | Some n ->
          (match n with
           | Offline -> first0
           | Not_started -> first0
           | Booting -> first0
           | Busy -> first0
           | Retired -> first0
           | Stopped s -> warn (Stopped s)
           | Changed -> first0
           | Mismatch -> first0
           | Journal_mismatch -> first0)
        | None -> first0)
  else if last.incomplete
       then last
       else if same_file
            then (match first0.warning with
                  | Some _ -> first0
                  | None -> last)
            else warn Changed

(** val admission : 'a1 assessment -> bool -> bool -> bool **)

let admission a read_ok = function
| true -> (&&) read_ok (negb a.incomplete)
| false -> true

(** val covers : ('a1 -> int) -> int -> int -> 'a1 list -> bool **)

let rec covers number prev last = function
| [] -> (=) prev last
| row0 :: more ->
  ((fun z s n -> if n = 0 then z () else s (n - 1))
     (fun _ -> false)
     (fun p ->
     if (=) prev p then covers number (number row0) last more else false)
     (number row0))

(** val exact_tail :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 -> (int * 'a1) option -> bool **)

let exact_tail equal end_pos expected = function
| Some p ->
  let (pos, line) = p in
  if (=) end_pos pos then equal expected line else false
| None -> false

(** val with_history : 'a1 assessment -> bool -> 'a1 assessment **)

let with_history a valid =
  if a.incomplete then a else if valid then a else warn Journal_mismatch

(** val may_fold :
    ('a1 -> int) -> int -> int -> 'a1 list -> bool -> bool -> bool **)

let may_fold number through frontier prefix counts_ok retained_damage =
  (||) retained_damage
    ((&&) counts_ok (covers number through frontier prefix))

type inventory =
| Joined
| Current_only
| Split_store

(** val inventory_read :
    ('a1 -> 'a1 -> bool) -> (int * 'a1) option -> (int * 'a1) option -> bool
    -> int -> inventory **)

let inventory_read eq current named continuous unreadable =
  let complete =
    if (&&) continuous ((=) unreadable 0) then Joined else Current_only
  in
  (match named with
   | Some p ->
     let (revision, hash) = p in
     if checked eq revision hash current then complete else Split_store
   | None -> (match current with
              | Some _ -> Current_only
              | None -> complete))

(** val inherit_origin : bool -> bool -> bool -> bool **)

let inherit_origin known_before first_line empty_origin =
  (&&) ((&&) known_before first_line) empty_origin

(** val may_vanish : bool -> bool -> bool -> bool -> bool -> bool **)

let may_vanish current kept unreadable prior_changes_known observed_exit =
  (&&) ((&&) ((&&) (negb current) (negb kept)) (negb unreadable))
    ((||) prior_changes_known observed_exit)

(** val witnessed : bool -> int option -> 'a1 list -> 'a1 list **)

let witnessed restarted count backwards =
  match count with
  | Some n ->
    if (&&) (negb restarted) ((<=) n (Stdlib.List.length backwards))
    then Stdlib.List.rev (Stdlib.List.take n backwards)
    else []
  | None -> []

(** val covered_after : int -> int option -> int **)

let covered_after through = function
| Some first0 -> Stdlib.Int.max through first0
| None -> through

module Front =
 struct
  type row =
  | Closes
  | Resets
  | Opens
  | Broken

  type inspection =
  | Pass
  | Reset
  | Reject

  (** val start : int -> int option -> int **)

  let start unit_at = function
  | Some r -> Stdlib.Int.min unit_at r
  | None -> unit_at

  (** val reached : int -> int option -> int -> bool **)

  let reached unit_at request past =
    (&&) ((<) unit_at past)
      (match request with
       | Some r -> (<=) r past
       | None -> true)

  (** val spans : int -> int -> int -> bool **)

  let spans pos begin_ past =
    (&&) ((<) begin_ pos) ((<) pos past)

  (** val inspect :
      int -> bool -> int option -> int -> int -> row -> inspection **)

  let inspect unit_at partial request begin_ past event =
    if (||) ((||) (negb ((<) begin_ past)) (spans unit_at begin_ past))
         (match request with
          | Some r -> spans r begin_ past
          | None -> false)
    then Reject
    else (match event with
          | Closes -> Pass
          | Resets ->
            if (&&) ((&&) ((=) unit_at begin_) (negb partial))
                 (match request with
                  | Some r -> (<) begin_ r
                  | None -> true)
            then Pass
            else Reset
          | Opens -> if (=) unit_at begin_ then Reject else Pass
          | Broken -> Reject)

  (** val anchor : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

  let anchor same expected = function
  | Some found -> same expected found
  | None -> false

  (** val behind : int -> int -> bool **)

  let behind sends_from read_end =
    (<) read_end sends_from

  type 'id view =
  | Unavailable
  | At of 'id * int * bool

  type reply =
  | Continue
  | Carry

  (** val resolve :
      ('a1 -> 'a1 -> bool) -> 'a1 view -> 'a1 option -> bool -> reply **)

  let resolve same seen current clean =
    match seen with
    | Unavailable -> Continue
    | At (id, _, _) ->
      if (&&) (anchor same id current) clean then Carry else Continue

  (** val joins :
      ('a1 -> 'a1 -> bool) -> int -> int -> int -> 'a1 -> 'a1 -> bool -> bool
      -> bool **)

  let joins same line past expected covered after partial partition_ok =
    if partial
    then (&&) ((=) expected line) partition_ok
    else (&&) ((=) expected past) (same covered after)
 end

module Turn =
 struct
  type 'problem location =
  | No_unit
  | Unresolved of 'problem
  | Covered of int

  type ('failure, 'problem, 'summary) observed =
  | No_view of 'failure
  | View of 'problem location * 'summary option

  type ('failure, 'problem) note =
  | Unavailable of 'failure
  | Nothing_read
  | Invalid of 'problem

  (** val send :
      (('a1, 'a2) note -> 'a4) -> (int -> 'a3 option -> 'a4) -> ('a1, 'a2,
      'a3) observed -> 'a4 **)

  let send fallback carry = function
  | No_view reason -> fallback (Unavailable reason)
  | View (place, state) ->
    (match place with
     | No_unit -> fallback Nothing_read
     | Unresolved reason -> fallback (Invalid reason)
     | Covered point -> carry point state)

  (** val working_state :
      ('a1 -> 'a2 option) -> 'a1 option -> 'a2 option option -> 'a2 option **)

  let working_state render point staying =
    match point with
    | Some place ->
      (match staying with
       | Some held -> held
       | None -> render place)
    | None -> None
 end

(** val standalone : int option -> bool -> bool **)

let standalone revision prior =
  match revision with
  | Some n -> (&&) ((=) n (Stdlib.Int.succ 0)) (negb prior)
  | None -> true

module Counts =
 struct
  (** val foreign : int option -> int -> int -> int -> bool **)

  let foreign live archived folded counted =
    (||) ((<) folded counted)
      (match live with
       | Some tip0 -> (<) tip0 archived
       | None -> false)

  type plan =
  | Live_only
  | Lower_bound
  | Complete

  (** val select :
      ('a1 -> int) -> bool -> bool -> int -> int -> 'a1 list -> plan **)

  let select number detached intact through tip0 changes =
    if detached
    then Live_only
    else if (&&) intact (covers number through tip0 changes)
         then Complete
         else Lower_bound
 end

module Generation =
 struct
  type span = { first : int; tip : int }

  (** val first : span -> int **)

  let first s =
    s.first

  type entry =
  | Started of int
  | Commit of int
  | Damage

  (** val next : span -> entry -> span **)

  let next s = function
  | Started past -> { first = past; tip = 0 }
  | Commit number -> { first = s.first; tip = number }
  | Damage -> s

  (** val contains : span -> int -> bool **)

  let contains s offset =
    (<=) s.first offset
 end

module Counters =
 struct
  type header =
  | Missing
  | Legacy
  | Sealed of bool
  | Duplicate

  type decision =
  | Empty
  | Use
  | Partial
  | Reconstruct
  | Refuse

  (** val decide : header -> bool -> bool -> decision **)

  let decide stamp has_rows matches_seed =
    match stamp with
    | Missing ->
      if has_rows then if matches_seed then Reconstruct else Refuse else Empty
    | Legacy -> Partial
    | Sealed matches -> if matches then Use else Refuse
    | Duplicate -> Refuse

  (** val increment : int -> int -> bool -> int * bool **)

  let increment limit n partial =
    if (<) n limit then ((Stdlib.Int.succ n), partial) else (limit, true)
 end

module Recovery =
 struct
  (** val possible : int -> int -> bool **)

  let possible through inserted =
    (<=) inserted through

  (** val decide :
      int -> int -> bool -> Counters.header -> bool -> Counters.decision **)

  let decide rows keys possible_rows stamp seed =
    if (&&) ((=) rows keys) possible_rows
    then Counters.decide stamp ((<) 0 rows) seed
    else Counters.Refuse

  (** val candidate :
      bool -> bool -> int -> 'a1 list -> 'a1 list -> 'a1 list **)

  let candidate fresh cut boundary stated removed =
    if (&&) ((&&) fresh (negb cut)) ((<) 0 boundary) then removed else stated
 end

module Replay =
 struct
  (** val keep : bool -> bool -> bool -> bool **)

  let keep folded published copy =
    (||) ((||) folded published) (negb copy)

  (** val previous : bool -> 'a1 list -> 'a1 list -> 'a1 list **)

  let previous fresh backwards implied =
    if fresh
    then Stdlib.List.rev backwards
    else witnessed false (Some (Stdlib.List.length implied)) backwards

  type test =
  | Exact
  | At_most
  | Inserts_only

  (** val compare : bool -> bool -> bool -> test **)

  let compare fresh cut lower =
    if (&&) fresh (negb cut)
    then if lower then At_most else Exact
    else Inserts_only
 end

module LegacyFold =
 struct
  (** val exits :
      bool -> bool -> int option -> int -> 'a1 list -> 'a1 list **)

  let exits completed intact declared boundary rows =
    match declared with
    | Some last ->
      if (&&) ((&&) ((&&) completed intact) ((<) 0 boundary))
           ((=) last boundary)
      then rows
      else []
    | None -> []
 end
