(** Stand-ins for the Docker CLI used by sandbox read consumers. *)

val guest_payload : string -> string
(** Run the actual guest status wrapper around a simulated command. The
    simulation receives the Docker argument vector with the wrapper removed.
    Use an unwrapped script for failures of the Docker transport itself. *)

val confined_file : image:string -> mounts:(string * string) list -> string
(** Translate the named container roots to the test's local directories and
    run the confined read with the command's own bound. *)
