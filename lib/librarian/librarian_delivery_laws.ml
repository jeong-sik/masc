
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
        | Lost_position (offset, length) ->
          if equal expected current
          then if (&&) ((=) offset saved) ((=) length size)
               then Begin_again (offset, length)
               else Check_again
          else Refuse
        | No_fault -> Refuse)
  else Refuse

(** val still_lost : int -> int -> 'a1 diagnosis -> bool **)

let still_lost saved size = function
| Different _ -> false
| Lost_position (offset, length) -> (&&) ((=) offset saved) ((=) length size)
| No_fault -> false

(** val seal_position : int -> int -> 'a1 diagnosis -> bool -> int -> bool **)

let seal_position saved size again same_prefix final_size =
  (&&) ((&&) (still_lost saved size again) same_prefix) ((=) size final_size)
