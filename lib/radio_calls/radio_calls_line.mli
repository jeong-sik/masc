(** The line from the station to its presenters: MASC on this computer. *)

type t = {
  workspace : string;  (** The folder that has the keys, [secrets/lane-webhooks/]. *)
  port : int;
  installation : string;
}

type ended =
  | Not_now  (** It was sent or stopped since it was read, or the station does not play. *)
  | Too_late  (** The shift that it announces began before MASC had it. *)
  | Called of {
      outcome : Radio_calls_laws.outcome;
      counts : bool;  (** The signal is delivered now. *)
      trouble : string option;
          (** Why the outcome is another one than [O_arrived]. It can have the name of the output, and so of a
              presenter. *)
    }

val deliver :
  _ Eio.Time.clock -> Radio_store.Database.t -> t -> now:(unit -> float) -> connections:(unit -> int) ->
  Radio_store.Signal.kept -> (ended, string) result
(** Makes one call and keeps what became of the signal. It waits 5 seconds for an
    answer, and 20 when the signal was tried before: a busy MASC may have it
    already. [connections]: how often MASC connected to the station. When that
    changes during the call, the next attempt does not wait long.

    Nothing is kept when the one that waits for it is cancelled, and MASC may have the
    call then. Runs in {!Masc_http_client.with_scoped_pool}. *)
