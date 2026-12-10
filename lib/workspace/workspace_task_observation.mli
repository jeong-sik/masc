(** Task observations committed under the backlog lock and observed after it.

    A backlog commit records each Task change it made as it commits it. The
    change joins a queue for its Task while the lock is still held, so each
    queue is in commit order, and {!Workspace_hooks.observe_task_fn} is called
    for it only after the lock is released. *)

(** [with_backlog_lock config commit] runs [commit ~record] under the backlog
    lock. [commit] calls [record] for each move right after the backlog write
    that commits it, before anything else it does under the lock, so a move it
    committed is observed even when what follows raises. [record] is called
    only inside [commit]. Moves of one Task share a queue for as long as the
    lock knows the backlog as one, however its path is spelled.

    After the release, the queues of the recorded moves are emptied, calling
    the observer in queue order. A queue another fiber is already emptying is
    left to that fiber; this call does not wait for it, so its moves may be
    observed after it returns. A queue this call starts emptying is emptied to
    the end in a fiber of the server's root switch: forked on its owner
    domain, or sent there from another domain. This call waits until each
    move it recorded in that queue is observed or logged, not for moves
    queued after them. When the calling fiber is cancelled it stops waiting
    and the queue is still emptied. With no live root switch, or outside any
    Eio fiber, the caller empties the queue to the end itself. When [commit]
    raises, the queues are handed off the same way and the call does not wait.

    What the observer raises is logged with the move and does not reach the
    caller. A cancellation the observer raises while the emptying fiber is not
    cancelled is the observer's failure too. When the emptying fiber itself is
    cancelled, which for a root switch fiber means the server is stopping,
    every move it has not observed is logged as not observed and dropped; a
    calling fiber that was emptying then raises its cancellation. [Error] with
    no lock taken when the backlog's root cannot be resolved. *)
val with_backlog_lock
  :  Workspace_utils_backend_setup.config
  -> (record:(Workspace_hooks.task_observation -> unit) -> 'a Masc_domain.masc_result)
  -> 'a Masc_domain.masc_result

(** What a handoff says, as one sha256 hex: its summary, reason, next step,
    failure mode and evidence refs, sorted and without repeats. [updated_at]
    and [updated_by] are left out, so the same handoff sent again hashes the
    same. {!details_json} writes it as [handoff_digest], and the patchbay puts
    it in a Task's revision digest. *)
val handoff_content_digest : Masc_domain.task_handoff_context -> string

(** The observation as the JSON the log writes. The patchbay does not read
    it: a Task's revision digest is made from the observation itself.

    It holds the statuses on both sides and the performer each one names
    ([from_performer], [to_performer], from
    {!Masc_domain.task_performer_of_status}), the notes and reason,
    [handoff_digest] when the move wrote a handoff, [duration_ms], and the
    verdict's [authority], in that order. [handoff_digest] is a sha256 of the
    handoff's summary, reason, next step, failure mode and evidence refs,
    sorted and without repeats. The handoff text itself is not included.

    Times other than [duration_ms] and the verification id are not included.
    Two submissions from the same status with the same notes, reason and
    handoff content therefore give the same JSON, and a change to any of them
    gives a different one. The from-status is included too, so a submission
    that replaces a pending one differs from a resubmission after a rejection
    even with the same content. *)
val details_json : Workspace_hooks.task_observation -> Yojson.Safe.t
