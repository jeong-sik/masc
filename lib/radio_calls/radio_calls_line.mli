(** The line from the station to its presenters: MASC on this computer. *)

type t = {
  workspace : string;  (** The folder that has the keys, [secrets/lane-webhooks/]. *)
  port : int;
  installation : string;
}

val check_key : workspace:string -> installation:string -> output:string -> (unit, string) result
(** Validate an installed output's private key using the same owner,
    permissions and snapshot checks as delivery. Returns no key material. *)

val send_reserved :
  _ Eio.Time.clock -> t -> retry:bool -> Radio_calls_letter.t -> Radio_calls_laws.outcome
(** One attempt for a station that has already reserved the signal. The
    caller owns its deadline, interruption and all database changes.
    Uses the same request window and receipt checks as {!deliver}. Run
    inside {!Masc_http_client.with_scoped_pool}. *)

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

type check =
  Radio_store.Database.writing -> Radio_store.Signal.kept -> at:float -> (Radio_calls_laws.instruction, string) result
(** Recheck the actual assignment under the same write lock as the
    reservation. Postpone or retire the signal before returning
    [Keep_waiting]. No network or other irreversible work in the check. *)

val deliver :
  _ Eio.Time.clock -> Radio_store.Database.t -> t -> now:(unit -> float) -> connections:(unit -> int) ->
  ?check:check -> ?stop:unit Eio.Promise.t -> Radio_store.Signal.kept -> (ended, string) result
(** Makes one call and keeps what became of the signal. It waits 5 seconds for an
    answer, and 20 when the signal was tried before: a busy MASC may have it
    already. [connections]: how often MASC connected to the station. When that
    changes during the call, the next attempt does not wait long.

    The station dispatcher always passes [check]. With it, a postponed
    attempt remains in the queue. An explicit single delivery without
    [check] is an immediate attempt. Only after committing the reservation
    does this contact MASC. Cancellation can leave the receipt unknown.
    Resolve [stop] only after committing a preparation's interruption.
    It cancels the network request only. If both finish, keep the
    response, including at the shift boundary. The same race also
    enforces the 5 or 20 second request window. Errors in storing it
    reach the caller even if a live call also needs this line.
    A response accepted by the body reader before its scope is
    cancelled still goes through the same event and receipt checks.
    Cancelling the caller itself propagates.
    A preempted or expired preparation will not retry. A receipt already
    obtained is recorded even if cancellation wins the database lock.
    Runs in {!Masc_http_client.with_scoped_pool}. *)

type review = {
  action : Radio_calls_laws.instruction;
  publish : unit -> unit;
}

type inspect =
  Radio_store.Database.writing -> Radio_store.Signal.kept -> at:float -> (review, string) result
(** The publication belongs to this reservation alone. It must be
    nonblocking and must not raise. It runs once after a successful
    commit, including a committed postponement, never on rollback. *)

val plain : check -> inspect

val inspected :
  _ Eio.Time.clock -> Radio_store.Database.t -> t -> now:(unit -> float) -> connections:(unit -> int) ->
  check:inspect -> stop:unit Eio.Promise.t -> Radio_store.Signal.kept -> (ended, string) result
