(** The operator quiz Lane Add-on's record and what it publishes: the OCaml
    form of [addons/operator-quiz/quiz_log.py], [quiz_grading.py] and
    [quiz_projection.py]. The log lines it writes are byte for byte the
    Python worker's, so a log the Python worker wrote reads here. *)

module Parts = Operator_quiz_parts
module Event = Operator_quiz_event
module Event_reader = Operator_quiz_event_reader
module Log = Operator_quiz_log
module Session = Operator_quiz_session
module Grading = Operator_quiz_grading
module Row = Operator_quiz_row
module Rows = Operator_quiz_rows
module Projection = Operator_quiz_projection
