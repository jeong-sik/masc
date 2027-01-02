(** What a caller is told when the document renderer gave no document. The
    renderer's own words may name files of the host, so each reply says which
    kind of failure it was and nothing else. The server log keeps the words,
    except those about a document it could not convert: they may quote it. *)

val refused : Document_renderer.refusal -> Server_refusal.t
(** The document itself cannot be converted ([422]). *)

val unavailable : Document_renderer.unavailable -> Server_refusal.t
(** The renderer cannot answer now ([503]). A missing image names the command
    that installs it. *)
