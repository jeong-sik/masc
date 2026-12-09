(** Task observations committed under the backlog lock and observed after it.

    A backlog commit returns the Task changes it made as values. They join a
    queue for their Task while the lock is still held, so each queue is in
    commit order, and {!Workspace_hooks.observe_task_fn} is called for them
    only after the lock is released. *)

(** What the observer raised for one observation. *)
type failure =
  { observation : Workspace_hooks.task_observation
  ; detail : string
  }

(** [with_backlog_lock config commit] runs [commit] under the backlog lock.
    When it returns [Ok (value, observations)], each observation joins its
    Task's queue before the lock is released. After the release this call
    empties every queue its observations joined, calling the observer in
    queue order. A queue another fiber is already emptying is left to that
    fiber; this call does not wait for it, so its observations may be
    observed after it returns.

    Every observer failure is logged once, by the fiber that called the
    observer. The result also carries the failures of this call's own
    observations when this call emptied their queue. When two commits move
    one Task at the same time, the one that leaves its observations to the
    other gets none of their failures back; they are only logged.

    A fiber empties a queue it started to the end. When an observer is
    cancelled, the rest of the queue is emptied under [Eio.Cancel.protect]
    and the cancellation is raised afterwards. *)
val with_backlog_lock
  :  Workspace_utils_backend_setup.config
  -> (unit -> ('a * Workspace_hooks.task_observation list) Masc_domain.masc_result)
  -> ('a * failure list) Masc_domain.masc_result

(** The observation as the JSON its readers log and digest. The log writes
    it, and the patchbay hashes it into the Task's revision digest.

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
