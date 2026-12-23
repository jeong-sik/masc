
type 'name slot =
| Named of 'name
| Current_autosave
| Previous_autosave

(** val callers_own : 'a1 slot -> 'a1 option **)

let callers_own = function
| Named chosen -> Some chosen
| Current_autosave -> None
| Previous_autosave -> None

type consent =
| Keep_previous_autosave
| Discard_previous_autosave

type 'held discard = { previous : 'held; current : 'held }

(** val would_lose :
    consent -> (unit -> 'a1 option) -> (unit -> 'a1 option) -> 'a1 discard
    option **)

let would_lose agreed previous_now current_now =
  match agreed with
  | Keep_previous_autosave ->
    (match previous_now () with
     | Some p ->
       (match current_now () with
        | Some c -> Some { previous = p; current = c }
        | None -> None)
     | None -> None)
  | Discard_previous_autosave -> None

(** val restore_would_lose :
    'a1 slot -> (unit -> bool) -> consent -> (unit -> 'a2 option) -> (unit ->
    'a2 option) -> 'a2 discard option **)

let restore_would_lose s there agreed previous_now current_now =
  match s with
  | Named _ ->
    if there () then would_lose agreed previous_now current_now else None
  | Current_autosave -> None
  | Previous_autosave -> None

type 'held objection =
| Slot_saved_again
| Previous_replaced
| Would_discard of 'held discard

(** val restore_objection :
    'a1 slot -> bool -> bool -> consent -> (unit -> 'a2 option) -> (unit ->
    'a2 option) -> 'a2 objection option **)

let restore_objection s slot_as_read previous_as_agreed agreed previous_now current_now =
  if slot_as_read
  then if previous_as_agreed
       then (match restore_would_lose s (fun _ -> true) agreed previous_now
                     current_now with
             | Some what -> Some (Would_discard what)
             | None -> None)
       else Some Previous_replaced
  else Some Slot_saved_again

type notes = { kept : bool; marked : bool }

(** val first_notes : 'a1 slot option -> notes **)

let first_notes from =
  { kept =
    (match from with
     | Some s ->
       (match s with
        | Named _ -> false
        | Current_autosave -> true
        | Previous_autosave -> false)
     | None -> false);
    marked = false }

type deed =
| Keep_autosave
| Write_autosave
| Set_mark
| Drop_mark

type 'answer plan =
| Say of notes * 'answer
| Try of notes * deed * 'answer plan * (string -> 'answer plan)

(** val unmarked : notes -> notes **)

let unmarked n =
  { kept = n.kept; marked = false }

(** val drop_mark : notes -> (string option -> 'a1) -> 'a1 plan **)

let drop_mark n say =
  Try ((unmarked n), Drop_mark, (Say ((unmarked n), (say None))), (fun why ->
    Say ((unmarked n), (say (Some why)))))

(** val leave : notes -> string option plan **)

let leave n =
  drop_mark n (fun why -> why)

(** val before_restore : notes -> 'a1 slot -> string option plan **)

let before_restore n = function
| Named _ -> leave n
| Current_autosave -> Say (n, None)
| Previous_autosave -> leave n

type autosave =
| Saved
| Exited
| Exited_still_marked of string
| Not_kept of string * string option
| Not_written of string * string option
| Saved_not_marked of string

(** val write_autosave : notes -> autosave plan **)

let write_autosave n =
  Try (n, Write_autosave,
    (if n.marked
     then Say (n, Saved)
     else Try (n, Set_mark, (Say ({ kept = n.kept; marked = true }, Saved)),
            (fun why -> Say (n, (Saved_not_marked why))))),
    (fun why -> drop_mark n (fun x -> Not_written (why, x))))

(** val after_run : notes -> bool -> autosave plan **)

let after_run n = function
| true ->
  drop_mark n (fun still ->
    match still with
    | Some why -> Exited_still_marked why
    | None -> Exited)
| false ->
  if n.kept
  then write_autosave n
  else Try (n, Keep_autosave,
         (write_autosave { kept = true; marked = n.marked }), (fun why ->
         drop_mark n (fun x -> Not_kept (why, x))))

type start =
| Already_running
| Nothing_to_resume
| Resume_autosave

(** val at_start : bool -> (unit -> bool) -> (unit -> bool) -> start **)

let at_start running mark_there autosave_there =
  if running
  then Already_running
  else if mark_there ()
       then if autosave_there () then Resume_autosave else Nothing_to_resume
       else Nothing_to_resume
