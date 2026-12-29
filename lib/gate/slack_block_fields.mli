(** Message-only checks for authored blocks. Inputs from Slack are still
    readable if part of a block is malformed or new to this build.
    Check control placement and the shape of menu options on the same
    path as approval replay. *)
val validate : path:string -> Yojson.Safe.t -> (unit, string) result

val button_text : path:string -> Yojson.Safe.t -> (string, string) result
(** Validate the button and return the visible label a data table must
    include in its character budget. *)
