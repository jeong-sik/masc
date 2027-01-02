(** How the worker ends while runs go on. masc gives it two seconds, and an app
    can take as long to answer one question. So nobody waits for the runs: a
    movement that has begun comes to its end, none begins any more, and whoever
    had the screen before a run gets it back. *)

type t

exception Over
(** The worker ends, so nothing more goes into an app. *)

val create : unit -> t

val movement : t -> (unit -> 'a) -> 'a
(** Something that must not end in its middle, such as a button that goes down
    and comes up again. It asks nothing of an app, so it is soon done.
    @raise Over when the worker ends. *)

val borrow : t -> (unit -> unit) -> unit
(** One run at a time takes the screen from somebody. This gives it back.
    @raise Over when the worker ends. *)

val give_back : t -> unit
(** What {!borrow} took, once: a second call does nothing. *)

val is_over : t -> bool
(** The worker ends, so whoever waits for an app stops waiting. *)

val now : t -> unit
(** Returns when no movement goes on and the screen is given back. Runs can
    still wait for their apps. *)
