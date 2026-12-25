
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



type 'result progress =
| Unspent
| Spent of 'result option

type 'call maker =
| Host_makes of 'call
| Keeper_makes

type ('call, 'reason) stored =
| Readable of 'call
| Unreadable of 'reason

type ('result, 'held, 'call, 'reason) step =
| Tell of 'result
| Write of 'held
| Start of 'call
| Refuse of 'reason
| Look_back of ('call, 'reason) stored
| Leave

(** val visit :
    'a1 progress -> 'a2 option -> ('a3, 'a4) stored maker -> ('a1, 'a2, 'a3,
    'a4) step **)

let visit saved unwritten who =
  match saved with
  | Unspent ->
    (match unwritten with
     | Some ended -> Write ended
     | None ->
       (match who with
        | Host_makes its0 ->
          (match its0 with
           | Readable its -> Start its
           | Unreadable why -> Refuse why)
        | Keeper_makes -> Leave))
  | Spent recorded0 ->
    (match recorded0 with
     | Some recorded -> Tell recorded
     | None ->
       (match unwritten with
        | Some ended -> Write ended
        | None ->
          (match who with
           | Host_makes its -> Look_back its
           | Keeper_makes -> Leave)))

type ('ending, 'reason) outcome =
| Not_started of 'reason
| Ended of 'ending
| Unknown of 'reason

type spend =
| Spent_by_this_write
| Spent_before

(** val known : spend -> ('a1, 'a2) outcome -> ('a1, 'a2) outcome **)

let known answer = function
| Not_started why -> Not_started why
| Ended how -> Ended how
| Unknown why ->
  (match answer with
   | Spent_by_this_write -> Not_started why
   | Spent_before -> Unknown why)

type fate =
| Done
| Close
| Wait

(** val keeps_unused : bool -> bool -> bool -> bool **)

let keeps_unused goes_on used_one first =
  (||) ((||) goes_on used_one) (negb first)

(** val after_the_turn : 'a1 progress -> 'a2 maker -> bool -> fate **)

let after_the_turn saved who keep_unused =
  match who with
  | Host_makes _ ->
    (match saved with
     | Unspent -> Wait
     | Spent recorded -> (match recorded with
                          | Some _ -> Done
                          | None -> Wait))
  | Keeper_makes ->
    (match saved with
     | Unspent -> if keep_unused then Wait else Close
     | Spent _ -> Done)
