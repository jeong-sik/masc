(** Read only the observed physical files, ordered oldest first. An error
    discards the read if rotation or replacement changed the selected history.
    Giving a current filename restricts the observation to that trace. *)
val with_snapshot :
  ?current_filename:string -> dir:string ->
  ((Keeper_log_rotation.segment * Unix.stats) list -> ('a, string) result) -> ('a, string) result

type extent = All_rows | Earlier_rows | Continued_page
type cursor
type page_error = Invalid_cursor | Source_changed | Read_error of string
type line = { text : string; before : cursor }
type tail = { lines : line list; extent : extent; older : cursor option }

val cursor_of_string : string -> (cursor, page_error) result
val cursor_to_string : cursor -> string

(** One chronological window, moving toward older rows with [older]. Cursors
    bind the query and physical segment inventory. A current-file append can
    continue; rotation, replacement and shrinkage invalidate the cursor. *)
val read_page :
  current_path:string -> trace_id:string -> turn_id:int option -> limit:int ->
  max_lines:int -> ?cursor:cursor -> unit -> (tail, page_error) result
