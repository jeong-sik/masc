(** How the server ends: a signal starts four phases (tell the clients, run the
    shutdown hooks, flush the Board, cancel the rest) under a watchdog that ends
    the process when they do not finish in time. *)

type t
(** One server's shutdown. Create it before the scheduler starts: what ends the
    scheduler from inside is told apart by {!pending_signal} after it. *)

val create : startup_config:Masc.Shutdown.config -> t
(** [startup_config] is used when the settings read at the time of the signal
    are not valid. *)

val install_signal_handlers : t -> unit
(** SIGTERM and SIGINT mark the process as shutting down and leave the first
    signal for {!run_when_signalled}. *)

val pending_signal : t -> Masc.Shutdown.signal option
(** A signal that arrived and that {!run_when_signalled} has not taken. *)

val run_when_signalled : t -> clock:_ Eio.Time.clock -> unit
(** Waits for a signal, starts the watchdog and runs the phases. Returns when
    the server is to be cancelled. *)

val disarm : t -> unit
(** The server ended: stops the watchdog, or waits for the exit it already
    began. *)
