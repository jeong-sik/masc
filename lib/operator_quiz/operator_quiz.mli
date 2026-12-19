(** The operator quiz Lane Add-on's record, what it publishes and what it
    asks the host: the log events and their fold, grading, the rows of an
    observation, and what a session lists and does with each result. The log
    lines it writes keep the byte form the 0.6.x Python worker wrote, so a
    log that worker wrote reads here unless it holds a lesson event. *)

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
