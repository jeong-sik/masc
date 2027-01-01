(** The output of one observation: every row computed from the log. Nothing
    reads a row to decide anything, and no field says pass or fail.

    R counts review items that had a miss followed by a graded attempt on a
    later local day, and whether that first later attempt was correct. P is
    graded attempts over posed questions. An author input refusal is
    followed by a retry of the same phase or a final input refusal. A
    transition from notes to questions is a successful step.
    G is the judgments that changed a verdict a question already had,
    over graded attempts. R, P and G are n/d. *)

module Session = Operator_quiz_session

type error = Addon_records.Errors.log_error

val recovered : Operator_quiz_grading.item -> Iana_zone.t -> (bool option, [> error ]) result
(** Whether the first graded attempt on a later local day than the item's
    first such miss was correct; [None] when no miss has a later-day attempt.
    [Quiz_grade_laws.recovered] decides it from the days. *)

val scorecard_rows : Session.t list -> Iana_zone.t -> (Operator_quiz_row.t list, [> error ]) result
(** One [quiz/scorecard] row per window, [day], [7d], [30d] and [all]: the
    graded answers whose local day is within that many days up to the
    anchor. The anchor is the local day of the latest answer, not the
    calendar, so an observation with nothing new gives the same rows. No
    answer yet, no rows. A graded answer in a window that would start
    before 0001-01-01 is refused, as Python raised for it. *)

val review_rows : Session.t list -> Operator_quiz_grading.item list -> (Operator_quiz_row.t list, [> error ]) result
(** The wrong-answer note: one [quiz/review] row per item whose latest
    attempt is a miss, carrying its last answered question that was not
    judged void. A note and its evidence come from that same question.
    Older items without a note keep their accumulated citations. A question
    still open is no attempt and gets no row. *)

(** The log artifact of an export action. *)
type export = { id : string; mime_type : string; data_base64 : string }

type output = { rows : Operator_quiz_row.t list; export : export option }

val output_to_json : output -> Yojson.Safe.t
(** [{"rows", "coverage": []}], and [artifacts] holding the export when
    there is one, marked for the host to preserve. *)

type backup = Packet of export | Stored of string
val with_backup : now:float -> backup -> output -> output
(** Attach a log export to the measures as either a worker packet or the
    host's resolved evidence. The study rows themselves remain unchanged. *)

val observation :
  ?scopes:(string -> Operator_quiz_parts.History_scope.t option) ->
  ?grant_scopes:Operator_quiz_parts.Study.scopes ->
  ?grade_delivery:Operator_quiz_rows.grade_delivery ->
  zone:Iana_zone.t -> now:float -> ?export:export ->
  Session.t list -> (output, [> error ]) result
(** The rows of one observation, in the 0.6.x Python worker's order: sessions,
    questions, topics, items, scorecard, review and last the
    [quiz/measures] row. The session carries its own recorded scope unless
    [scopes] supplies the historical projection fixture. [grant_scopes]
    identifies the sources available to model requests. [grade_delivery]
    adds live diagnostics to waiting grades only. Items and topics come
    from answered sessions. An open ask carries its own study notes.
    The measures row is observed at [now] with an export, which it
    names as evidence, and otherwise at the latest row time, so an
    observation with nothing new gives the same rows. *)
