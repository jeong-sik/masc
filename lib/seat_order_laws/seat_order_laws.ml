
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val add : int -> int -> int **)

let rec add = (+)

(** val sub : int -> int -> int **)

let rec sub = fun n m -> Stdlib.max 0 (n-m)

module Nat =
 struct
  (** val pred : int -> int **)

  let pred n =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> n)
      (fun u -> u)
      n

  (** val ltb : int -> int -> bool **)

  let ltb n m =
    (<=) (Stdlib.Int.succ n) m
 end

type seat_class =
| Priority
| Standard
| Background

(** val all_seat_classes : seat_class list **)

let all_seat_classes =
  Priority :: (Standard :: (Background :: []))

type 'w line = { ln_front : 'w list; ln_back : 'w list }

(** val empty_line : 'a1 line **)

let empty_line =
  { ln_front = []; ln_back = [] }

(** val waiting_in : 'a1 line -> 'a1 list **)

let waiting_in l =
  Stdlib.List.append l.ln_front (Stdlib.List.rev_append l.ln_back [])

(** val line_is_empty : 'a1 line -> bool **)

let line_is_empty l =
  match l.ln_front with
  | [] -> (match l.ln_back with
           | [] -> true
           | _ :: _ -> false)
  | _ :: _ -> false

(** val join_line : 'a1 -> 'a1 line -> 'a1 line **)

let join_line w l =
  { ln_front = l.ln_front; ln_back = (w :: l.ln_back) }

(** val first_claimed : ('a1 -> bool) -> 'a1 list -> 'a1 option * 'a1 list **)

let rec first_claimed claim = function
| [] -> (None, [])
| w :: later ->
  if claim w then ((Some w), later) else first_claimed claim later

(** val take_oldest : ('a1 -> bool) -> 'a1 line -> 'a1 option * 'a1 line **)

let take_oldest claim l =
  let (o, later) = first_claimed claim l.ln_front in
  (match o with
   | Some w -> ((Some w), { ln_front = later; ln_back = l.ln_back })
   | None ->
     let (o0, later0) =
       first_claimed claim (Stdlib.List.rev_append l.ln_back [])
     in
     (match o0 with
      | Some w -> ((Some w), { ln_front = later0; ln_back = [] })
      | None -> (None, empty_line)))

(** val without_first : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let rec without_first gone = function
| [] -> []
| w :: later -> if gone w then later else w :: (without_first gone later)

type 'w seats = { priority_line : 'w line; standard_line : 'w line;
                  background_line : 'w line; priority_run : int;
                  foreground_run : int; held : int; allowance : int;
                  run_limit : int option }

(** val open_seats : int -> int option -> 'a1 seats **)

let open_seats allowed limit =
  { priority_line = empty_line; standard_line = empty_line; background_line =
    empty_line; priority_run = 0; foreground_run = 0; held = 0; allowance =
    allowed; run_limit = limit }

(** val line_of : seat_class -> 'a1 seats -> 'a1 line **)

let line_of c s =
  match c with
  | Priority -> s.priority_line
  | Standard -> s.standard_line
  | Background -> s.background_line

(** val with_line : seat_class -> 'a1 line -> 'a1 seats -> 'a1 seats **)

let with_line c l s =
  match c with
  | Priority ->
    { priority_line = l; standard_line = s.standard_line; background_line =
      s.background_line; priority_run = s.priority_run; foreground_run =
      s.foreground_run; held = s.held; allowance = s.allowance; run_limit =
      s.run_limit }
  | Standard ->
    { priority_line = s.priority_line; standard_line = l; background_line =
      s.background_line; priority_run = s.priority_run; foreground_run =
      s.foreground_run; held = s.held; allowance = s.allowance; run_limit =
      s.run_limit }
  | Background ->
    { priority_line = s.priority_line; standard_line = s.standard_line;
      background_line = l; priority_run = s.priority_run; foreground_run =
      s.foreground_run; held = s.held; allowance = s.allowance; run_limit =
      s.run_limit }

(** val with_runs : int -> int -> 'a1 seats -> 'a1 seats **)

let with_runs over_standard over_background s =
  { priority_line = s.priority_line; standard_line = s.standard_line;
    background_line = s.background_line; priority_run = over_standard;
    foreground_run = over_background; held = s.held; allowance = s.allowance;
    run_limit = s.run_limit }

(** val with_held : int -> 'a1 seats -> 'a1 seats **)

let with_held n s =
  { priority_line = s.priority_line; standard_line = s.standard_line;
    background_line = s.background_line; priority_run = s.priority_run;
    foreground_run = s.foreground_run; held = n; allowance = s.allowance;
    run_limit = s.run_limit }

(** val nobody_waits : 'a1 seats -> bool **)

let nobody_waits s =
  (&&) ((&&) (line_is_empty s.priority_line) (line_is_empty s.standard_line))
    (line_is_empty s.background_line)

(** val waiting_count : 'a1 seats -> int **)

let waiting_count s =
  add
    (add (Stdlib.List.length (waiting_in s.priority_line))
      (Stdlib.List.length (waiting_in s.standard_line)))
    (Stdlib.List.length (waiting_in s.background_line))

(** val limit_reached : int option -> int -> bool **)

let limit_reached limit run =
  match limit with
  | Some most -> (<=) most run
  | None -> false

(** val next_class : 'a1 seats -> seat_class option **)

let next_class s =
  let priority_waits = negb (line_is_empty s.priority_line) in
  let standard_waits = negb (line_is_empty s.standard_line) in
  let background_waits = negb (line_is_empty s.background_line) in
  if (&&) background_waits
       ((||) (limit_reached s.run_limit s.foreground_run)
         (negb ((||) priority_waits standard_waits)))
  then Some Background
  else if priority_waits
       then if (&&) standard_waits (limit_reached s.run_limit s.priority_run)
            then Some Standard
            else Some Priority
       else if standard_waits then Some Standard else None

(** val passed_over : 'a1 seats -> 'a1 line -> int -> int **)

let passed_over s passed run =
  match s.run_limit with
  | Some _ -> if line_is_empty passed then 0 else Stdlib.Int.succ run
  | None -> 0

(** val count_grant : seat_class -> 'a1 seats -> 'a1 seats **)

let count_grant c s =
  match c with
  | Priority ->
    with_runs (passed_over s s.standard_line s.priority_run)
      (passed_over s s.background_line s.foreground_run) s
  | Standard ->
    with_runs 0 (passed_over s s.background_line s.foreground_run) s
  | Background -> with_runs s.priority_run 0 s

(** val settle_runs : 'a1 seats -> 'a1 seats **)

let settle_runs s =
  with_runs (if line_is_empty s.standard_line then 0 else s.priority_run)
    (if line_is_empty s.background_line then 0 else s.foreground_run) s

(** val grant_within :
    ('a1 -> bool) -> 'a2 list -> 'a1 seats -> 'a1 option * 'a1 seats **)

let rec grant_within claim tries s =
  match tries with
  | [] -> (None, (settle_runs s))
  | _ :: more ->
    let settled = settle_runs s in
    (match next_class settled with
     | Some c ->
       let (o, emptied) = take_oldest claim (line_of c settled) in
       (match o with
        | Some w -> ((Some w), (count_grant c (with_line c emptied settled)))
        | None -> grant_within claim more (with_line c emptied settled))
     | None -> (None, settled))

(** val grant : ('a1 -> bool) -> 'a1 seats -> 'a1 option * 'a1 seats **)

let grant claim s =
  grant_within claim all_seat_classes s

(** val seat_is_free : 'a1 seats -> bool **)

let seat_is_free s =
  (&&) (Nat.ltb s.held s.allowance) (nobody_waits s)

(** val take_free_seat : 'a1 seats -> 'a1 seats **)

let take_free_seat s =
  with_held (Stdlib.Int.succ s.held) s

(** val join : seat_class -> 'a1 -> 'a1 seats -> 'a1 seats **)

let join c w s =
  with_line c (join_line w (line_of c s)) s

(** val leave : ('a1 -> bool) -> seat_class -> 'a1 seats -> 'a1 seats **)

let leave gone c s =
  settle_runs
    (with_line c { ln_front =
      (without_first gone (waiting_in (line_of c s))); ln_back = [] } s)

(** val give_back : ('a1 -> bool) -> 'a1 seats -> 'a1 option * 'a1 seats **)

let give_back claim s =
  if Nat.ltb s.allowance s.held
  then (None, (with_held (Nat.pred s.held) s))
  else let (o, after) = grant claim s in
       (match o with
        | Some w -> ((Some w), after)
        | None -> (None, (with_held (Nat.pred after.held) after)))

(** val hand_out :
    ('a1 -> bool) -> int -> 'a1 seats -> 'a1 list * 'a1 seats **)

let rec hand_out claim free s =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> ([], s))
    (fun rest ->
    let (o, after) = grant claim s in
    (match o with
     | Some w ->
       let (others, last) = hand_out claim rest (take_free_seat after) in
       ((w :: others), last)
     | None -> ([], after)))
    free

(** val set_allowance :
    ('a1 -> bool) -> int -> int option -> 'a1 seats -> 'a1 list * 'a1 seats **)

let set_allowance claim allowed limit s =
  let runs_kept = match limit with
                  | Some _ -> s
                  | None -> with_runs 0 0 s in
  hand_out claim (sub allowed s.held) { priority_line = s.priority_line;
    standard_line = s.standard_line; background_line = s.background_line;
    priority_run = runs_kept.priority_run; foreground_run =
    runs_kept.foreground_run; held = s.held; allowance = allowed; run_limit =
    limit }
