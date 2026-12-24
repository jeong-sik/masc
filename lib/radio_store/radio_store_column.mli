(** A list of texts in one column, as the JSON that Python's [json.dumps]
    writes. *)

val texts : string list -> (Addon_database.value, string) result
val texts_at : Addon_database.row -> int -> (string list, string) result
