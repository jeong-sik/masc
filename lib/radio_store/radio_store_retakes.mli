(** Recordings of approved scripts. One scheduler per open station.
    SQLite owns the decision, only the current attempt and its delay
    live in this process. *)

type t
type attempt
type outcome = Settled | Retry of string

val create : Radio_store_database.t -> t
val refusal : t -> Radio_store_script.kept -> string option

val invalid_recording_approval : string
(** Cancellation reason when the approval no longer has a valid invitation
    or settled patch decision. *)

val decide :
  t -> (Radio_store_database.t -> ('a * Radio_store_script.kept, 'e) result) -> ('a, 'e) result
(** Run the editor's transaction on this connection. On success,
    forget the old delay and set aside any reading still in progress.
    A repeated approval without new words also makes the copy due.
    The callback must return the row only after its transaction commits. *)

val candidates :
  t -> channels:string list -> now:(unit -> float) -> (Radio_store_script.kept list, string) result
(** In submission order, on channels whose clock has committed. Call
    outside any transaction. Normally a snapshot suffices. If a live
    programme's first approval is invalid, recheck in a writer and withdraw
    it before returning the next eligible recording. Pending rounds keep
    their place. This list reserves nothing. *)

val run :
  t -> now:(unit -> float) -> retry_seconds:(unit -> int) -> Radio_store_script.kept ->
  (attempt -> (outcome, string) result) -> (bool, string) result
(** Claim the same decision again at the start of the recording.
    The callback runs outside the database lock. Use [Settled] after
    queuing, withdrawal or loss of the turn. [Retry] carries a reason
    suitable for the private shelf. An internal error is not published.
    [retry_seconds] is read only for a current failure, outside the lock.
    [Ok true] asks the clock to reconsider the queue. *)

val current : attempt -> Radio_store_database.t -> (bool, string) result
(** Inside a snapshot or writer, before asking another voice engine.
    Also check the current settings and the programme's material. *)

val inspect :
  attempt ->
  (Radio_store_database.t -> Radio_store_script.kept -> ('a option, string) result) ->
  ('a option, string) result
(** A short read inside the attempt's own station. The callback sees
    the exact approval only if the reader still owns the turn. *)

val commit :
  attempt -> now:(unit -> float) ->
  (Radio_store_database.writing -> at:float -> Radio_store_script.kept -> ('a, string) result) ->
  ('a option, string) result
(** Check the exact approval and current turn inside the writer before
    the final checks of the material and the queue change. [None] when
    that recording no longer belongs to this decision. Only an invalid
    approval of this same live turn is withdrawn. *)
