(** A group check's run as evidence of a Task submission (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3
    「제출과 묶기」).

    A [check:<run-id>] reference is captured like the other shared records: the
    submission keeps its own copy of what the run's record said, so the verdict
    authority reads the run as it stood when the work was submitted. Beside it
    stands what masc computed itself: whether the files the run saw are
    submitted as it saw them, and which submitted files it did not see. A
    submission may name several runs that each saw some of its files.

    Nothing here decides whether the submission may go ahead. A run that
    failed, gave no verdict, checked other files or belongs to another Task or
    Keeper is captured as it is, and its copy says so. *)

type refusal =
  | No_check_record  (** This server keeps no record of group checks. *)
  | Unknown_run of string
  | Run_not_ended of string
      (** The record has no end for the run: it still runs, or its end could not
          be written yet. There is no outcome to submit. *)
  | Record_unread of string
      (** The server could not read every row of the record when it started, and
          the run, or its end, may be one of them: the record has no such run,
          or reads it as interrupted only for want of an end. *)

val refusal_to_string : refusal -> string

type ended_run
(** A run that the record holds with its end. *)

val ended_runs :
  Keeper_check_run_record.t option ->
  run_ids:string list ->
  (ended_run list, refusal) result
(** Read each run from the record, in order. The first one that cannot be
    evidence refuses them all. Nothing is written. *)

val evidence :
  base_path:string ->
  files:Workspace_verification_store.submitted_evidence_item list ->
  ended_run list ->
  Workspace_verification_store.submitted_evidence_item list
(** One [Evidence_check] for each run, in order, compared with the copies that
    [files], the submission's own items, keep.

    The copies of the files the run saw are packed as the check packed them
    ({!Keeper_check_deliverable.pack}) and the two SHA-256 values are compared,
    so they are the same only when every byte is. A submitted file that the run
    did not see is named, not read. When a file the run saw is not submitted, no
    file is read back. When the submission holds no bytes for one of them, the
    result names that file instead of guessing. *)
