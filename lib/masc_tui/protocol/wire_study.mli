(** Study is a presentation an Add-on can advertise. Read only the current
    observation of the named installation, never its historical slice. *)

type target = {
  declaration_id : string;
  ask_id : string;
  title : string;
  study : Wire_lane_addons.study;
}

type query =
  | Latest
  | Resolve of { declaration_id : string; ask_id : string }
      (** Resolve the worker that currently serves this recorded answer. *)
  | Snapshot of target
type request = { generation : int; query : query }

type fraction = { n : int; d : int }
type measures = { score : fraction; participation : fraction; recovery : fraction }
type citation = { source_id : string; pin : string; quote : string }
type verdict = Correct | Incorrect | Skipped | Awaiting_judgment | Void
type expectation =
  | Choices of string list
  | Rubric of string list
  | Withheld  (** The verdict voids or contradicts the original key and explanation. *)

type grading_problem =
  | Grade_failed of string | Grants_changed | Body_unavailable | Exceeds_frame
  | Grade_wait of Wire_study_wait.reason option
      (** An objection can be pending while the previous verdict still counts. *)

type study_note = { topic : string; summary : string }

type card = {
  item_id : string;
  observed_at : float; (** The row's answer time distinguishes new attempts at the same item. *)
  judgment_id : string option; (** Latest judgment request, even if the verdict stayed the same. *)
  topic : string;
  prompt : string;
  choices : string list;
  response : string list option;
  expected : expectation;
  verdict : verdict;
  grading_problem : grading_problem option;
  rationale : string option;
  explanation : string option;
  study_note : study_note option; (** The note offered with this attempt, hidden for a withheld key. *)
  sources : citation list;
}

type report = { round : card list; review : card list; measures : measures option }
type reply =
  | Latest_answer of target option
  | Recorded_awaiting_worker of { declaration_id : string; ask_id : string }
  | Results of report

type read =
  | Complete of reply
  | Pages of { target : target; summary : measures; cursor : Wire_study_pages.t; waits : Wire_study_wait.t }

val path : query -> string
val decode : query -> Yojson.Safe.t -> (read, string) result
(** Only the live installation named by a snapshot can start a paged read. *)

val decode_pages : target -> summary:measures -> waits:Wire_study_wait.t -> string -> (reply, string) result
(** Decode the complete UTF-8 array of relative lanes only when the counts
    for all three fractions agree with the published summary. *)
