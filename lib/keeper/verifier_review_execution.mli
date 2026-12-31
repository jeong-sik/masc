(** Observation of native executions durably attached to an immutable verifier
    original. No operation in this module dispatches or resumes a model. *)
type reference
val reference_runtime_id : reference -> string
val keeper_name : Verifier_review_original.t -> (Keeper_id.Keeper_name.t, string) result
(** The name the original's run has where a turn has its Keeper's. *)
val dirname : string
(** ["verifier-executions"], directly under [.masc]. *)
val session_root : base_path:string -> Verifier_review_original.t -> (string, string) result
(** Persistent private review tree, distinct from the producer and workspace. *)
val is_result_store : executions_root:string -> string -> bool
(** Whether the path is where a review below [executions_root] stores the
    results of its own tool calls: the blob store of its {!session_root}. *)
val capture : original:Verifier_review_original.t -> runtime_id:string -> execution:Types_core.verifier_execution_reference ->
  (Yojson.Safe.t, string) result
val references : original:Verifier_review_original.t -> Lane_addon_request_progress.t ->
  (reference list, string) result

val report_may_remain : base_path:string -> original:Verifier_review_original.t ->
  Lane_addon_request_progress.t -> runtime_id:string -> bool
(** Whether a call to this runtime that returned with an unknown outcome may
    still have its report read by {!observe}. [true] when the record of a native
    execution holds a settled report, has not ended, leaves an effect open or
    cannot be read. [false] when that record ended without a report: it closes
    before its call returns, so no report comes later. [false] for an official
    client's session: it reports only to the walk that opened it. [false] too
    when nothing is recorded for the runtime: an execution is recorded before
    its request goes out, so no request did. *)

type no_verdict_cause =
  | No_settled_report
      (** No recorded execution settled a report invocation. A report that
          was requested and never started may remain. *)
  | Answer_format_moved
      (** The original asked for an answer format that is no longer the
          review protocol, so no report its executions settled is taken as a
          verdict. *)

type observation =
  | Awaiting
  | Repair_required of string
  | No_execution
      (** The attempt recorded no execution. A reviewer's execution is recorded
          before its request is sent, so this attempt sent none. *)
  | No_verdict of
      { first : string * Verifier_review_ending.t
      ; later : (string * Verifier_review_ending.t) list
      ; cause : no_verdict_cause
      }
      (** Every recorded execution has ended with its effects settled, and no
          report is read for the reason [cause] names. Each execution's
          runtime and ending, in the order the executions were recorded:
          there is at least one.
          Whether the original is reviewed again is the caller's reading of
          what the walk left; this module only establishes that no verdict
          was produced. *)
  | Verdict of Task.Anti_rationalization.review_result

val observe : base_path:string -> original:Verifier_review_original.t ->
  Lane_addon_request_progress.t -> (observation, string) result
(** What an attempt left behind. The caller holds the review's claim and the
    walk that ran the attempt is over: a native journal shows a writer that
    still runs, an official client's session keeps nothing that would.
    Validate all recorded call bindings and read their exact root journals.
    An execution's ending and its report calls are read apart. The settled
    report invocations are counted over every recorded execution, and the
    report calls the provider responses asked for over the executions that
    settled one. One settled report that is the only one its execution asked
    for, admitted and
    settled successfully, supplies the verdict whatever ended its execution
    afterwards: the handler had already recorded it. A report that was asked
    for and holds no result never reached its handler, whether or not its
    invocation was opened. In an execution that settled no report it recorded
    nothing, and the walk went on to the next slot; beside a settled one of
    the same execution it shows the reviewer asked to
    report more than once. Under the current answer format, that, any other
    settled report history (a report
    the pre-execution gate refused is settled without an attempt), an
    admitted Tool attempt without a settled result other than a root-run
    read-only lookup tool granted to this original
    ({!Verification_authority_tools.of_tool_name}) and a journal that is
    missing or damaged are [Repair_required]; none of them authorizes
    execution. An official client's session is an ended execution
    ([Verifier_review_ending.Unrecorded]): it runs inside its walk, reports
    only to that walk and holds no tool that leaves an effect. An interrupted read-only lookup tool granted to
    the original mutates no domain state and settles no report, so when every
    unsettled attempt in the tree is such a root lookup, the ended execution is
    read as ended without requiring manual repair.
    A live or contended writer without a terminal remains [Awaiting] across
    all recorded executions, even when another execution needs repair or its
    observer is temporarily unavailable. Transient observer or storage
    unavailability (uninitialized execution runtime, missing Eio filesystem
    capability, or non-ENOENT I/O / storage failures) returns [Error] rather
    than [Repair_required], so callers never misclassify an unobservable live
    or verdict-settled run as repair-required. Confirmed writer loss without a
    canonical terminal is an ending like the others: its tree is read as the
    lost writer last committed it.
    A report answers the answer format its original asked for. When that
    format is no longer the review protocol, ended executions are [No_verdict]
    with [Answer_format_moved] whatever reports they settled: none is taken as
    a verdict. Each journal's report history is still read, and one that
    cannot be read stays an error. A live writer still makes the attempt
    [Awaiting], and an execution that needs repair still makes it
    [Repair_required]. *)

val succeeded : Agent_core.Agent.Execution_projection.settled_tool_invocation -> bool
(** Whether a settled call ran its tool and the tool answered successfully. A
    call the pre-execution gate refused, or one whose tool failed, did not. *)

type calls =
  { journaled : Agent_core.Agent.Execution_projection.settled_tool_invocation list list
        (** The settled calls of each recorded execution that keeps a call
            journal, in the order the executions were recorded and the calls
            settled. A report is a call like any other. *)
  ; unjournaled : int
        (** Recorded executions that keep no call journal: an official
            client's session. What they read is written nowhere. Records of
            the same runtime count as one, so this counts runtimes, not
            sessions. *)
  }

val settled_calls
  :  base_path:string
  -> original:Verifier_review_original.t
  -> Lane_addon_request_progress.t
  -> (calls, string) result
(** What the attempt recorded before it reported. An attempt with no recorded
    execution, an execution that has not ended and one that needs repair are
    an error naming the reason: nothing is read from a partial attempt. *)
