(** In-memory download of the daily radio book. *)

val make : mtime:int -> html:string -> Yojson.Safe.t -> (string, string) result
(** [make ~mtime ~html sheets] puts the offline [html] in [index.html] and stamps
    each member with the edition's POSIX second in UTC at ZIP's two-second resolution.
    Each sheet is UTF-8 CSV with a BOM and CRLF records. [sheets] maps
    unique station slugs with a [.csv] suffix to a pair of column labels
    and rows. Labels are strings. Each row contains one JSON scalar per
    column. Null cells are empty and formula-like text cells are protected
    without changing numeric values. Errors omit the submitted data. *)
