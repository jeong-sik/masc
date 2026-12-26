val await_settled : string list -> unit
(** Capture the versions of the given regular files and wait until a strict
    cache may keep them. Call before checking reuse, never before checking
    that a change is visible. The fixture must have finished writing. *)
