(** What the host shows: a row for each of the newest drafts, one for each of the
    newest questions, and one for each of the newest choices. A row stays as it
    is, so that a cable rings once for each of them. What a draft says is not in
    it: that is read with [design_read]. An answer that takes no draft has no
    row: it goes to the Keeper that asked, and gives nobody else anything to do. *)

module Store = Design_studio_store

val observation : Store.t -> (Yojson.Safe.t, string) result
