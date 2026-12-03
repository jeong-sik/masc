(** The numeric backup names made when a Keeper rotates a log. *)
val backup_number : basename:string -> string -> int option

val jsonl_suffix : string
val is_current_jsonl : string -> bool

type segment = private
  { filename : string
  ; current_filename : string
  ; backup : int option
  }

val jsonl_segment : string -> segment option
(** A current JSONL basename or a canonical numbered backup of one. *)

val compare_oldest_first : segment -> segment -> int
(** Group by current basename, then order its segments from oldest to current. *)
