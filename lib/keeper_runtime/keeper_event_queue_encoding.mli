(** Compact bytes for ordinary queue data. Legacy snapshots can hold
    nonfinite timestamps. [line] also handles these on one physical line
    for WAL writes and source references. *)
val snapshot : Yojson.Safe.t -> string
val line : Yojson.Safe.t -> string
