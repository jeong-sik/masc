(** Message-only checks for authored blocks. Inputs from Slack are still
    readable if part of a block is malformed or new to this build. *)
val validate : path:string -> Yojson.Safe.t -> (unit, string) result
