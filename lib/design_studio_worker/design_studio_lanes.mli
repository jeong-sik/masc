(** What the host shows: a row for each of the newest drafts, one for each of the
    newest questions, and one for each of the newest answers. A row stays as it
    is, so that a cable rings once for each of them. What a draft or a person
    says is not in it: that is read with [design_read]. *)

module Store = Design_studio_store

val observation : Store.t -> (Yojson.Safe.t, string) result
