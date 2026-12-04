(** Read only the observed physical files, ordered oldest first. An error
    discards the read if rotation or replacement changed the selected history.
    Giving a current filename restricts the observation to that trace. *)
val with_snapshot :
  ?current_filename:string -> dir:string ->
  ((Keeper_log_rotation.segment * Unix.stats) list -> ('a, string) result) -> ('a, string) result

type extent = All_rows | Earlier_rows
type tail = { lines : string list; extent : extent }

(** The newest nonblank rows across current and retained segments, returned in
    chronological order. The row limit applies to the entire trace. *)
val read_tail : current_path:string -> max_lines:int -> (tail, string) result
