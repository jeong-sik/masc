val detail : exn -> string
(** What the system said: ["<call> <argument>: <message>"] of a
    [Unix.Unix_error], or the message of a [Sys_error]. Any other exception is
    raised again. *)
