(** Tells a waiting fiber that something changed since it last looked.

    The signal says only that there is a change. Changes announced before the
    fiber looks are one signal, so a burst costs one read. A change announced
    while the fiber reads stays raised, and the next {!await} ends at once. *)

type t

val create : unit -> t
(** A signal with no change announced. *)

val announce : t -> unit
(** Says that something changed. It never waits: a writer may call it under
    its own lock, from any domain, and outside an Eio scheduler. *)

val await : t -> unit
(** Waits for a change and takes it. One fiber waits on a signal. *)

val clear : t -> unit
(** Takes a change that is already announced, without waiting: the read that
    starts next answers it. *)
