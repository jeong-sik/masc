(** What a review execution read before it reported, for the verdict event.
    The reads are projected from the execution journal, so a verdict another
    process resumes carries them too. Live lookups are listed beside record
    reads until the lookup surface is removed (RFC #54954, layer 1). *)

type kind =
  | Record  (** A page of the record the submission captured. *)
  | Live    (** A lookup at review time: a file of the producer, a web page. *)
  | Other   (** A tool that is neither. *)

val kind_of_tool : string -> kind
(** The kind of a tool of the review surface, by the name its calls carry. A
    name the surface does not list is [Other]. *)

type read = { kind : kind; tool : string; input : Yojson.Safe.t; succeeded : bool }
(** One settled tool call. [input] is redacted and previewed the way the run
    registry observes it. [succeeded] is false for a call the gate refused and
    for one whose tool failed. *)

type t =
  | Reads of read list
      (** Every settled call of the attempt except the report, in the order the
          executions were recorded and the calls settled. A verdict that read
          nothing is [Reads []]. *)
  | Unavailable of string
      (** The attempt's journals could not be read, or an execution has not
          ended or needs repair. The reason is named; nothing is inferred. *)

val reads_of_calls :
  Agent_core.Agent.Execution_projection.settled_tool_invocation list list -> t
(** The projection of the settled calls of a recorded attempt, one list per
    execution. Pure. *)

val of_attempt :
  base_path:string ->
  original:Verifier_review_original.t ->
  Lane_addon_request_progress.t ->
  t
(** Read the attempt's journals and project them. A journal that cannot be read
    is [Unavailable] with its reason; the caller's verdict is not refused. *)

val to_yojson : t -> Yojson.Safe.t
(** [Reads] is an object with [reads] (one object per call: [kind], [tool],
    [input], [succeeded]) and the counts [record], [live] and [other].
    [Unavailable] is an object with [unavailable]. *)
