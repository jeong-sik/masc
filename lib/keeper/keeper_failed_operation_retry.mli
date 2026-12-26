(** The projections of the operations that ever failed, asked again for every
    Keeper once the server is ready.

    Before a Keeper's owner is returned, a start finishes only the failures
    that a stop left half done ({!Keeper_chat_failure_projection.persist_all}).
    A transcript row or a wake that had answered with an error is still
    missing then, and this pass adds it. *)

type t
(** The Keepers of one base path as a start installed them. *)

val of_installed_owners : base_path:string -> t
(** Call it right after {!Keeper_owner_registry.install_from_store}. A shutdown
    that the last process did not finish goes on after that and can remove a
    Keeper, and its name can then be given to a new one. {!run} checks this
    identity before restoring that Keeper's transcript and journal. The
    separate notification goes to the asking Keeper by name. *)

val run : t -> unit
(** One Keeper after the other. What stays missing is logged for each Keeper
    and asked again at the next start. Only a cancellation is raised. Needs an
    Eio fiber. *)
