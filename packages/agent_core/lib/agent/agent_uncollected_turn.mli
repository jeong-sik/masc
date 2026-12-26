(** Close a run whose writer exited in a turn that has no collected answer.

    Such a turn cannot be resumed. An open provider attempt may already have
    reached the provider, and resuming it fails on the collected-turn counter
    (#52341). A turn that was only prepared holds the names of the tools it
    was prepared with, and the next process can prepare others: what the
    conversation shows can have been compacted since. The host closes the turn
    here and continues the work from the checkpoint it saved before it.

    Everything runs under the scope's writer lock, taken without waiting: a
    live writer, or another observation holding the claim, is an [Error]. The
    tree is read again under the lock before anything is written. *)

type retirement =
  | Not_uncollected
      (** The run is not that shape: its root is finished, its open turn is not
          the one the checkpoint precedes, an attempt of it succeeded or has
          Tool invocations, or the resume functions refuse the topology. Nothing is committed. *)
  | Retired of Execution_event.terminal * Execution_agent_scope.recovery_evidence
      (** The open provider attempt, the turn and the root were closed [Cancelled]
          in one abort; the evidence is read back from the closed tree. *)

type error =
  | Writer_failed of Execution_lane_writer.scope_failure
      (** The lock was not taken, the journal could not be opened or read, or
          the writer failed to close. A failed close can follow a committed
          abort: the host reads the terminal again before it decides. *)
  | Scope_failed of Execution_agent_scope.error
      (** The locator names no run, the Agent name differs from the run's, or
          a read or the abort failed. *)
  | Host_refused of string
      (** [before_close] did not record the takeover. Nothing was closed. *)
  | Raised of exn
      (** The writer raised something other than cancellation or a reserved
          exception. *)

val error_to_string : error -> string

(** [checkpoint_turn_count] is the turn count of the newest checkpoint the host
    saved for this run. A provider attempt of turn [k] opens only after the
    checkpoint with turn count [k]; a collected response moves it to [k + 1].
    A run whose single open turn has ordinal [checkpoint_turn_count] and no
    answer ({!Execution_agent_scope.turn_unanswered}) is [Retired]. Whether the response was recorded does not
    matter: a recorded response alone cannot rebuild the collected message.

    [before_close] runs after the judgement and before the first write, with
    what the run's Tool attempts leave. The host records there that its work
    goes on elsewhere, so a process that ends before or after the abort leaves
    that record. Its error leaves the journal as it was.

    Cancellation and reserved exceptions are re-raised; every other failure is
    an [Error] value. *)
val retire
  :  codec:Execution_codec_executor.t
  -> dir:Eio.Fs.dir_ty Eio.Path.t
  -> Execution_agent_scope.scope_locator
  -> agent_name:string
  -> checkpoint_turn_count:int
  -> before_close:(Execution_agent_scope.recovery_action -> (unit, string) result)
  -> (retirement, error) result
