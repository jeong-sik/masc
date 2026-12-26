(** A private, empty working directory for one official client. It is
    removed on completion, cancellation and failure. *)
val with_directory : unavailable:'e -> (string -> ('a, 'e) result) -> ('a, 'e) result
