(** In-memory download of the daily radio book. *)

val make : timezone:string -> at:int -> html:string -> Yojson.Safe.t -> (string, string) result
(** [make ~timezone ~at ~html sheets] puts the offline [html] in [index.html].
    Each member carries the local clock reading at Unix second [at] in the
    station's IANA [timezone], rounded down to ZIP's two-second resolution.
    Each sheet is UTF-8 CSV with a BOM and CRLF records. [sheets] maps
    unique station slugs with a [.csv] suffix to a pair of column labels
    and rows. Labels are strings. Each row contains one JSON scalar per
    column. Null cells are empty and formula-like text cells are protected
    without changing numeric values. Errors omit the submitted data. *)
