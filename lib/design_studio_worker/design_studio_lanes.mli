(** What the host shows of the drafts: one row for each of the newest, and the
    row stays as it is, so that a cable rings once for each draft. What a draft
    says is not in it: whoever may enter reads that with [design_read]. *)

module Store = Design_studio_store

val lane : string

val observation : Store.t -> (Yojson.Safe.t, string) result
