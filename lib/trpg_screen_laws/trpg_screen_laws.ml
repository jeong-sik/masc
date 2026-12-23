
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

type ('name, 'reason) served =
| Readable of 'name * int * int
| Unreadable of 'reason

type ('name, 'reason) message =
| Problem of 'reason
| Table of 'name * int * int
| List_changed of int
| Frames of int * int

type ('name, 'reason) page = { told : 'name option; told_list : int;
                               problem : 'reason option; shown : int;
                               just_opened : bool }

(** val opened : int -> ('a1, 'a2) page **)

let opened last =
  { told = None; told_list = 0; problem = None; shown = last; just_opened =
    true }

(** val is_named : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> bool **)

let is_named same_name p log =
  match p.told with
  | Some old ->
    if same_name old log
    then (match p.problem with
          | Some _ -> true
          | None -> false)
    else true
  | None -> true

(** val head :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> int -> int -> ('a1,
    'a2) message list **)

let head same_name p log frames listed =
  if is_named same_name p log
  then (Table (log, frames, listed)) :: []
  else if Stdlib.Int.equal p.told_list listed
       then []
       else (List_changed listed) :: []

(** val had : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> int -> int **)

let had same_name p log frames =
  let least = if (<) p.shown frames then p.shown else frames in
  (match p.told with
   | Some old -> if same_name old log then least else frames
   | None -> least)

(** val tail :
    int -> ('a1, 'a2) page -> int -> int -> ('a1, 'a2) message list **)

let tail most p has frames =
  if (<) has frames
  then (Frames
         ((if (<=) frames
                ((+) has (if p.just_opened then Stdlib.Int.succ 0 else most))
           then Stdlib.Int.succ has
           else frames),
         frames)) :: []
  else []

(** val is_shown : ('a2 -> 'a2 -> bool) -> ('a1, 'a2) page -> 'a2 -> bool **)

let is_shown same_reason p why =
  match p.problem with
  | Some old -> same_reason old why
  | None -> false

(** val follow :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) page ->
    ('a1, 'a2) served -> ('a1, 'a2) page * ('a1, 'a2) message list **)

let follow same_name same_reason most p = function
| Readable (log, frames, listed) ->
  ({ told = (Some log); told_list = listed; problem = None; shown = frames;
    just_opened = false },
    (app (head same_name p log frames listed)
      (tail most p (had same_name p log frames) frames)))
| Unreadable why ->
  ({ told = p.told; told_list = p.told_list; problem = (Some why); shown =
    p.shown; just_opened = false },
    (if is_shown same_reason p why then [] else (Problem why) :: []))
