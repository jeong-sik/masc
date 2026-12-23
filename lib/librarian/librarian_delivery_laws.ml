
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

(** val seek :
    ('a1 -> bool) -> 'a1 list -> 'a1 list -> (('a1 list * 'a1) * 'a1 list)
    option **)

let seek holds =
  let rec seek0 seen = function
  | [] -> None
  | x :: rest ->
    if holds x
    then Some (((Stdlib.List.rev seen), x), rest)
    else seek0 (x :: seen) rest
  in seek0

(** val select :
    ('a1 -> bool) -> 'a1 list -> (('a1 list * 'a1) * 'a1 list) option **)

let select holds rows =
  seek holds [] rows

(** val pending : ('a1 -> bool) -> bool -> 'a1 list -> bool **)

let pending holds blocked rows =
  (||) blocked (existsb holds rows)

(** val read_through :
    ('a1 -> 'a2 option) -> ('a1 * 'a2) list -> 'a1 list -> ('a1 * 'a2) list **)

let read_through load =
  let rec read_through0 seen = function
  | [] -> Stdlib.List.rev seen
  | span :: rest ->
    (match load span with
     | Some content -> read_through0 ((span, content) :: seen) rest
     | None -> Stdlib.List.rev seen)
  in read_through0

(** val successful_after :
    ('a1 -> 'a2 option) -> 'a1 list -> ('a1 * 'a2) list **)

let successful_after load spans =
  read_through load [] spans

type tail_read =
| Ends_at of int
| Rejected_at of int
| Cannot_read
| No_log

type verdict =
| Revalidate
| Wrong_line
| Repair
| Retry

(** val same_line : int -> int -> int -> bool **)

let same_line requested found past =
  (&&) ((=) requested found) ((<) found past)

(** val tail_check : int -> int -> tail_read -> verdict **)

let tail_check found past = function
| Ends_at last -> if (<=) past last then Revalidate else Wrong_line
| Rejected_at pos -> if (=) pos found then Repair else Revalidate
| Cannot_read -> Retry
| No_log -> Wrong_line

type ('m, 'd) stop =
| Exhausted
| Unknown of int * int * 'm * 'm
| Bad of int * int * 'm * 'd

type ('s, 'm, 'd) passage =
| Finished
| Question of 's list * 's * 's list
| Record_gap of int * int * 'm * 'm
| Require_operator of int * int * 'm * 'd

(** val at_stop : ('a2, 'a3) stop -> ('a1, 'a2, 'a3) passage **)

let at_stop = function
| Exhausted -> Finished
| Unknown (line, past, b, a) -> Record_gap (line, past, b, a)
| Bad (line, past, m, sha) -> Require_operator (line, past, m, sha)

(** val dispatch :
    ('a1 -> bool) -> 'a1 list -> ('a2, 'a3) stop -> ('a1, 'a2, 'a3) passage **)

let dispatch holds spans barrier =
  match select holds spans with
  | Some p ->
    let (p0, after) = p in let (before, x) = p0 in Question (before, x, after)
  | None -> at_stop barrier

(** val retained : tail_read -> int -> bool **)

let retained tail rows_end =
  match tail with
  | Ends_at last -> (<=) last rows_end
  | Rejected_at pos -> (<) pos rows_end
  | Cannot_read -> false
  | No_log -> false

(** val confirm : tail_read -> int -> bool -> bool -> bool **)

let confirm tail rows_end same_id same_row =
  (&&) ((&&) same_id (retained tail rows_end)) same_row

(** val confirm_window : tail_read -> bool -> int option -> bool **)

let confirm_window tail same_id = function
| Some rows_end -> confirm tail rows_end same_id true
| None -> false

type 'file diagnosis =
| Different of 'file
| Lost_position of int * int
| No_fault

type 'file restart =
| Begin_file of 'file * 'file
| Begin_again of int * int
| Check_again
| Refuse

(** val recover :
    ('a1 -> 'a1 -> bool) -> 'a1 -> int -> 'a1 -> 'a1 -> int -> 'a1 diagnosis
    -> 'a1 restart **)

let recover equal expected saved requested current size fault =
  if equal requested current
  then (match fault with
        | Different seen ->
          if (&&) (equal seen current) (negb (equal expected current))
          then Begin_file (expected, current)
          else Refuse
        | Lost_position (offset0, length) ->
          if equal expected current
          then if (&&) ((=) offset0 saved) ((=) length size)
               then Begin_again (offset0, length)
               else Check_again
          else Refuse
        | No_fault -> Refuse)
  else Refuse

(** val still_lost : int -> int -> 'a1 diagnosis -> bool **)

let still_lost saved size = function
| Different _ -> false
| Lost_position (offset0, length) ->
  (&&) ((=) offset0 saved) ((=) length size)
| No_fault -> false

(** val seal_position : int -> int -> 'a1 diagnosis -> bool -> int -> bool **)

let seal_position saved size again same_prefix final_size =
  (&&) ((&&) (still_lost saved size again) same_prefix) ((=) size final_size)

(** val number_after : int -> int -> int option **)

let number_after limit previous =
  if (<) previous limit then Some (Stdlib.Int.succ previous) else None

type boundary =
| Complete
| Partial of bool

(** val progression : int -> int -> int -> boundary -> bool **)

let progression saved line after ending =
  (&&) ((<=) saved line)
    (match ending with
     | Complete -> (<) line after
     | Partial different -> (&&) ((=) line after) different)

type conversation =
| Goes_on
| Starts_over
| Ended

(** val update : 'a1 option -> 'a1 option -> 'a1 option **)

let update previous replacement = match replacement with
| Some _ -> replacement
| None -> previous

(** val shown_work : conversation -> 'a1 option -> 'a1 option **)

let shown_work range previous =
  match range with
  | Goes_on -> previous
  | Starts_over -> None
  | Ended -> previous

(** val left_work : conversation -> 'a1 option -> 'a1 option -> 'a1 option **)

let left_work range previous own =
  match range with
  | Goes_on -> update previous own
  | Starts_over -> own
  | Ended -> None

(** val ends_range : bool -> bool -> bool **)

let ends_range =
  (&&)

(** val follow :
    ('a1 -> bool) -> ('a1 -> bool) -> bool -> conversation -> 'a1 list ->
    conversation **)

let follow holds clears =
  let rec follow0 read_some so_far = function
  | [] -> so_far
  | x :: rest ->
    let read_some0 = (||) read_some (holds x) in
    if clears x
    then if read_some0 then Ended else follow0 read_some0 Starts_over rest
    else follow0 read_some0 so_far rest
  in follow0

(** val conversation_of :
    ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> conversation **)

let conversation_of holds clears rows =
  follow holds clears false Goes_on rows

type ('file, 'mark, 'within, 'text) position = { identity : 'file;
                                                 offset : int;
                                                 through : (int * 'within)
                                                           option;
                                                 covered : 'mark;
                                                 working : 'text option }

type ('file, 'mark, 'within, 'text) movement =
| Keep of 'text option
| Move of int * 'within * int * 'mark * boundary * conversation * 'text option
| Restart of 'file * 'mark

(** val move :
    ('a1, 'a2, 'a3, 'a4) position -> ('a1, 'a2, 'a3, 'a4) movement -> ('a1,
    'a2, 'a3, 'a4) position option **)

let move c = function
| Keep work ->
  Some { identity = c.identity; offset = c.offset; through = c.through;
    covered = c.covered; working = (update c.working work) }
| Move (line, w, next, mark, ending, range, work) ->
  if progression c.offset line next ending
  then Some { identity = c.identity; offset = next; through = (Some (line,
         w)); covered = mark; working = (left_work range c.working work) }
  else None
| Restart (file, first) ->
  Some { identity = file; offset = 0; through = None; covered = first;
    working = None }

type ('f, 'm) cause =
| Content
| Unknown_span of 'm
| Refused_line of int
| Replaced of 'f * 'f
| Cut of int

(** val allows_pass :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cause -> int -> 'a2 -> boundary -> bool **)

let allows_pass equal hole line mark ending =
  match hole with
  | Content -> true
  | Unknown_span after ->
    (match ending with
     | Complete -> equal after mark
     | Partial _ -> false)
  | Refused_line n ->
    (match ending with
     | Complete -> (=) n line
     | Partial _ -> false)
  | Replaced (_, _) -> false
  | Cut _ -> false

(** val allows_restart :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cause -> 'a1 -> int -> 'a1 -> bool **)

let allows_restart equal hole file offset0 start =
  match hole with
  | Content -> false
  | Unknown_span _ -> false
  | Refused_line _ -> false
  | Replaced (previous, next) ->
    (&&) ((&&) (equal file previous) (equal start next))
      (negb (equal file start))
  | Cut n -> (&&) (equal file start) ((=) n offset0)

(** val item_advanced : bool -> bool -> int -> int -> bool **)

let item_advanced same_line_ same_store previous current =
  (||) (negb ((&&) same_line_ same_store)) ((<) previous current)

type resolution =
| Recorded
| Did_not_land
| Diverged

(** val resolve : int -> int -> int -> bool -> bool -> resolution **)

let resolve slot last_at rows_end same_candidate same_old =
  if (&&) ((&&) ((=) slot last_at) ((<) slot rows_end)) same_candidate
  then Recorded
  else if (&&) ((=) slot rows_end) same_old then Did_not_land else Diverged

type 'row observation =
| Unconfirmed
| Unreadable
| Empty
| Synced_row of int * int * 'row

type 'row acknowledgement =
| Committed of int
| Need_boot
| Broken
| Conflict of 'row option

(** val same_previous : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

let same_previous same row = function
| Some known -> same row known
| None -> false

(** val reconcile :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 option -> 'a1 -> 'a1 observation ->
    'a1 acknowledgement **)

let reconcile same slot previous candidate = function
| Unconfirmed -> Need_boot
| Unreadable -> Broken
| Empty -> Conflict None
| Synced_row (at_line, past, row) ->
  (match resolve slot at_line past (same row candidate)
           (same_previous same row previous) with
   | Recorded -> Committed past
   | Did_not_land -> Need_boot
   | Diverged -> Conflict (Some row))
