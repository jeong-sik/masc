(** What a delivered result of an author request, an ask or a grade
    request comes to, decided from the result alone (RFC operator-quiz
    §4.9, §6.2). The flow writes what these return. A result this package
    cannot consume is an [`Invalid_result] in the 0.6.x Python worker's
    words: it is not accepted, so the host keeps it and shows the failed
    delivery. *)

module Event = Operator_quiz_event

type fields = (string * Yojson.Safe.t) list

val status : Yojson.Safe.t -> (fields * string, [> Addon_records.Errors.invalid_result ]) result
(** The result's fields and its [status]. Refused: anything but an object
    with a string status (["a result must be an object with a status"]). *)

val python_str : Yojson.Safe.t -> string
(** Python's [str] of the value json.loads gives: a string as it is,
    anything else as its [repr] (null is ["None"]). A refusal reason the
    host leaves out is therefore ["None"], as Python wrote it. *)

type author =
  | Drafts of Yojson.Safe.t list  (** [answered]: [output.questions], each still to read *)
  | Input_refused of string  (** the host's refusal kind, to answer with a smaller request *)
  | Author_failed of Operator_quiz_parts.Failure.t

val author : request_id:string -> fields -> string -> (author, [> Addon_records.Errors.invalid_result ]) result
(** An author result by its status. [invalid_output] and
    [output_limit_reached] are the output's failure; [request_id_reused]
    is a refusal by rule. A status an author request cannot end with is
    refused, and so is an answer without [output.questions]. *)

type ask = Answered of Event.Answer_received.t | Ask_failed of Operator_quiz_parts.Failure.t

val ask :
  ask_id:string -> Event.Posed.t list -> fields -> string -> (ask, [> Addon_records.Errors.invalid_result ]) result
(** An answer to the posed questions, or the host's refusal of the ask by
    rule. Refused: an answer whose answers, responder or time are
    malformed; answers that do not name each posed question once; a choice
    on a question asked with a rubric; an answer the log could not keep;
    and any other status, a withdrawal included, since this package never
    withdraws. *)

val grade : Event.Grade_requested.t -> fields -> string -> (Event.grading, [> Addon_records.Errors.invalid_result ]) result
(** A judgment, or the final failure that leaves the answer waiting. The
    grade schema's verdict and rationale are required of an answer; a
    rationale of only white space is the output's failure. A result the
    log could not keep becomes the output's failure too, so the answer
    waits visibly instead of the result being delivered again and again. *)
