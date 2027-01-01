(** The closed parts of the quiz's events: an answer as the host delivers
    it, the key a question was asked with, a judgment, why a grade request
    or a session failed, and the two names a session records. Each reader
    refuses a value with the words the 0.6.x Python worker used. *)

type log_error = Addon_records.Errors.log_error

(** A reading session and a review consume different inputs. Only a reading
    session can choose a starting window. Only a review pins earlier answers.
    Its targets are determined once, before the action is acknowledged. *)
module Study : sig
  type format = Mixed | Quick | Explain
  type 'targets mode =
    | Read of { format : format; initial_window_hours : int option }
    | Review of 'targets

  type scopes = (string * string) list
  type target = { ask_id : string; question_id : string }
  type file_versions = All_versions | Last_read
  type t = { mode : target list mode; scopes : scopes; file_versions : file_versions }

  val file_versions : (string * Yojson.Safe.t) list -> (file_versions, string) result
  (** The installation's choice for note preparation, fixed when the
      round opens. A missing setting keeps every version as before. *)

  val file_versions_field : file_versions -> string * Yojson.Safe.t
  (** The binding field used to report the choice for a reading round. *)

  val formats : format list
  val mixed : unit mode
  val name : 'a mode -> string
  val of_string : string -> unit mode option
  val requested : t -> unit mode
  val covers : scopes -> t option -> bool
  val to_json : t -> Yojson.Safe.t
  val of_json : grants:Addon_records.Grant.t list -> Yojson.Safe.t -> (t, [> log_error ]) result
end

(** One answer, in the Keeper ask wire form. *)
module Response : sig
  type t = Chose of string list | Wrote of string | Skipped

  val to_json : t -> Yojson.Safe.t
  (** [{"kind": "chose", "choice_ids"}], [{"kind": "wrote", "text"}] or
      [{"kind": "skipped"}]. *)

  val of_json : Yojson.Safe.t -> (t, [> log_error ]) result
  (** Exactly those fields. Choice ids are non-blank strings and may be
      none; a written text is any string, blank included. *)
end

(** One question's answer within an [answer_received]. *)
module Answer : sig
  type t = { question_id : string; response : Response.t }

  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, [> log_error ]) result
end

(** What a question was asked with as its expected answer: the correct
    choice ids, or the points a written answer must state. *)
module Key : sig
  type t = Choices of string list | Rubric of string list

  val to_json : t -> Yojson.Safe.t

  val of_json : Yojson.Safe.t -> (t, [> log_error ]) result
  (** An empty list of choice ids or points is refused. *)
end

(** A judgment a grade output brings. A void one says the question or key
    is wrong, so the question is no attempt. *)
module Judgment : sig
  type t = Correct | Incorrect | Void

  val to_json : t -> Yojson.Safe.t
  (** [{"kind": "correct" | "incorrect" | "void"}]. *)

  val of_json : Yojson.Safe.t -> (t, [> log_error ]) result
end

(** The final results a grade request can end with that bring no judgment:
    the answer stays awaiting judgment and the next compose asks again.
    [Request_exceeds_frame] is a grade request that alone would not fit the
    package's reply frame. *)
module Grade_failure : sig
  type t =
    | Invalid_output
    | Input_refused
    | Outcome_unknown
    | Not_allowed
    | Result_exceeds_frame
    | Request_exceeds_frame

  val to_string : t -> string
  (** The [kind] a [grade_failed] line carries, such as ["input_refused"]. *)

  val of_string : string -> t option
end

(** Why a session failed. *)
module Failure : sig
  type t =
    | Not_allowed of { request_id : string; reason : string }
    | Author_invalid_output of { request_id : string }
    | Author_input_refused of { request_id : string; refusal : string }
        (** [refusal] is the host's refusal kind, such as ["context_overflow"]. *)
    | Author_outcome_unknown of { request_id : string }
    | No_note_passed  (** Preparation supplied no usable, cited topic. *)
    | No_question_passed
    | No_material  (** Every grant was read and none held a record to ask about. *)
    | Result_exceeds_frame of { request_id : string }
        (** An author or ask result too large for the frame. *)
    | Author_request_exceeds_frame of { request_id : string }
        (** One material record alone made the author request too large to list. *)
    | Ask_request_exceeds_frame of { request_id : string }
        (** The complete ask cannot fit alone in the host request listing frame. *)

  val kind_name : t -> string
  (** The [kind] the failure is written with, such as ["no_material"]. *)

  val to_json : t -> Yojson.Safe.t
  (** [kind] first, then [request_id], then [reason] or [refusal]. *)

  val of_json : Yojson.Safe.t -> (t, [> log_error ]) result
end

(** Which history an author request was written with. *)
module History_scope : sig
  type t = Quiz_course_laws.scope = All | Open_debt_only

  val to_string : t -> string
  (** ["all"] or ["open_debt_only"]. *)

  val of_string : string -> t option
end

(** Both steps use the installation's existing author output. *)
module Author_phase : sig
  type t = Prepare_notes | Write_questions
  val to_string : t -> string
  val of_string : string -> t option
end

(** The package's exact outputs, as [lane.toml] declares them. *)
module Exact_output : sig
  type t = Author | Grade

  val to_string : t -> string
  (** ["author"] or ["grade"]. *)

  val of_string : string -> t option
end
