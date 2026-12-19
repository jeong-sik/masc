(** The operator quiz Lane Add-on's record, what it publishes and what it
    asks the host: the OCaml form of [addons/operator-quiz/quiz_log.py],
    [quiz_grading.py], [quiz_projection.py] and [quiz_flow.py], without the
    lesson a quiz could follow. The log lines it writes are byte for byte
    the Python worker's, so a log the Python worker wrote reads here. *)

module Parts = Operator_quiz_parts
module Event = Operator_quiz_event
module Event_reader = Operator_quiz_event_reader
module Log = Operator_quiz_log
module Session = Operator_quiz_session
module Grading = Operator_quiz_grading
module Row = Operator_quiz_row
module Rows = Operator_quiz_rows
module Projection = Operator_quiz_projection
module Draft = Operator_quiz_draft
module Bodies = Operator_quiz_bodies
module Results = Operator_quiz_results
module Store = Operator_quiz_store
module Listing = Operator_quiz_listing
module Flow = Operator_quiz_flow
