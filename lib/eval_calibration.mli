(** Eval_calibration — Verdict logging and evaluator calibration loop.

    Persists anti-rationalization verdicts to date-partitioned JSONL
    ([.masc/verdicts/YYYY-MM/DD.jsonl]).  Supports human-label ground-truth
    tracking, divergence analysis, and few-shot calibration example
    generation.

    @since #3068 *)

(** {1 Types} *)

type record_type =
  | Verdict_record
  | Label_record

type label_verdict =
  | Approve_label
  | Reject_label

val label_verdict_to_string : label_verdict -> string
val verdict_to_string : Task.Anti_rationalization.verdict -> string
val verdict_of_string : string -> Task.Anti_rationalization.verdict option

type notes_hash = private string

type review_source = private { verification_id : string; attempt : int }

type verdict_record = {
  record_type : record_type;
  notes_hash : notes_hash;
  review_source : review_source option;
  task_id : string;
  task_title : string;
  agent_name : string;
  verdict : Task.Anti_rationalization.verdict;
  evaluator_runtime : string;
  generator_runtime : string option;
  producer_execution : Runtime_response_identity.t option;
  evaluator_execution : Runtime_response_identity.t option;
  timestamp : float;
}

type label_record = {
  record_type : record_type;
  notes_hash : notes_hash;
  human_verdict : label_verdict;
  labeler : string;
  reason : string;
  shared_note : Harness_note.t option;
  timestamp : float;
}

type divergence = {
  notes_hash : notes_hash;
  evaluator_verdict : Task.Anti_rationalization.verdict;
  human_verdict : label_verdict;
  task_title : string;
  shared_note : Harness_note.t option;
}

(** One row of the store, as one of its two writers wrote it. *)
type stored_record =
  | Verdict of verdict_record
  | Label of label_record

(** The newest rows of the store, oldest first. [unreadable_rows] counts
    malformed JSON and rows the record decoder refused. *)
type window = {
  verdicts : verdict_record list;
  labels : label_record list;
  unreadable_rows : int;
}

type divergence_scan = {
  divergences : divergence list;
  unreadable_rows : int;  (** As in {!window}. *)
}

type examples_unavailable =
  | Read_failed of Dated_jsonl.read_error
  | Incomplete_history of int

type correct_verdict =
  | Verdict_approve
  | Verdict_reject of string

val correct_verdict_to_string : correct_verdict -> string

type calibration_example = {
  task_title : string;
  notes_excerpt : Harness_note.t option;
  correct_verdict : correct_verdict;
}

(** {1 Store management} *)

val store : base_path:string -> Dated_jsonl.t
(** The verdict store of the workspace at [base_path]
    ([.masc/verdicts/]). Every reader and writer below takes the workspace
    it works on, so verdicts and labels of two workspaces never mix. *)

(** {1 Hashing} *)

val notes_hash_of_string : string -> (notes_hash, string) result
(** The same canonical submission identifier for stored rows and operator input. *)

val notes_hash : task_title:string -> notes:string -> notes_hash
(** SHA256 hex digest of [(task_title ^ "\n" ^ notes)].
    Used to cross-reference verdict and label records. *)

(** {1 Recording} *)

val install_written_observer : (base_path:string -> unit) -> unit
(** Install the process-wide observer {!record_verdict} and
    {!record_human_label} call after they append a record (RFC-0480 §3.4).
    A skipped append calls nothing. The observer must not raise. *)

val record_review_verdict :
  base_path:string ->
  original:Verifier_review_original.t ->
  result:Task.Anti_rationalization.review_result ->
  unit
(** A retained review supplies both the request and its exact attempt.
    The verdict holds a reference. It does not copy the submission body. *)

val record_verdict :
  base_path:string ->
  task_id:string ->
  req:Task.Anti_rationalization.review_request ->
  result:Task.Anti_rationalization.review_result ->
  unit ->
  unit
(** Append a standalone verdict without a retained review. A result without a verdict is
    a no-op: nobody judged, so there is nothing to remember. The row's
    [producer_execution] is [null]: a retained review original freezes the
    generator runtime, not the identity of the submitting response, so the
    review cannot name one even when both have the same runtime. *)

val record_human_label_with_commit :
  on_committed:(label_record -> unit) ->
  base_path:string ->
  shared_note:Harness_note.t option ->
  notes_hash:notes_hash ->
  human_verdict:label_verdict ->
  labeler:string ->
  reason:string ->
  unit
(** Like {!record_human_label}, but expose the recorded row at the append
    boundary, before retention and observer callbacks. The callback runs
    under the store lock and must neither block nor raise. *)

val record_human_label :
  base_path:string ->
  shared_note:Harness_note.t option ->
  notes_hash:notes_hash ->
  human_verdict:label_verdict ->
  labeler:string ->
  reason:string ->
  unit
(** Append a human judgment. A new judgment replaces the previous
    quotation even when [shared_note] is [None]. The reason stays private. *)

(** {1 Reading} *)

val stored_record_of_json : Yojson.Safe.t -> (stored_record, string) result
(** The inverse of the writers above, and the only decoder of a stored
    row. Only an explicit share writes [shared_note].
    Only a retained review writes [review_source]. When present it
    must name a verification and an attempt. [generator_runtime],
    [producer_execution] and [evaluator_execution] are [null] for [None]. A
    row with such a key missing or repeated, a value of another JSON type, or
    a verdict, label or record type outside the current vocabulary is an
    [Error] naming the key. A key no writer writes is not looked at. *)

type history

val read_history :
  ?since:string -> ?until:string -> base_path:string -> max_rows:int -> unit ->
  (history, Dated_jsonl.read_error) result
(** Read the newest [max_rows] physical rows within the inclusive UTC dates
    supplied. A missing store has no entries. A failed read has no answer. *)

val window : ?max_rows:int -> history -> window
(** Select the newest [max_rows] rows before separating verdicts and labels.
    Omit the limit for all rows from the same read. *)

(** {1 Analysis} *)

val read_evaluator_window :
  ?since:string -> ?until:string -> base_path:string -> unit ->
  (window, Dated_jsonl.read_error) result
(** The physical rows used to select calibration examples. *)

val latest_judgments : window -> (verdict_record * label_record option) list
(** The last recorded machine verdict for each title and submission, paired
    with the last human judgment in this window. Labels alone have no case. *)

val find_divergences :
  ?since:string -> ?until:string -> base_path:string -> unit ->
  (divergence_scan, Dated_jsonl.read_error) result
(** Find cases where evaluator and human verdicts disagree.
    Date filters use ["YYYY-MM-DD"] format. *)

val select_examples : base_path:string -> max_examples:int ->
  (calibration_example list, examples_unavailable) result
(** Select few-shot calibration examples from recent divergences.
    Prioritizes false positives (evaluator approve + human reject). An incomplete
    read cannot establish which human verdict is current. *)

val format_few_shot_block : calibration_example list -> string
(** Format examples into a text block for prompt injection.
    Returns [""] for an empty list. *)
