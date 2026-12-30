(** An installation's questions to the operator (RFC operator-quiz §4.6, K4).

    One append-only log per declaration in the Lane store, with the Keeper
    question lifecycle ({!Keeper_ask.lifecycle_event}): the questions, the
    answer check and the first-terminal-wins fold are the Keeper's own. The
    asker is the installation, named by its declaration id and package title.
    The answer goes to the package. A question the package asks on behalf of a
    Keeper also names that Keeper ({!asked_for}), and the route that takes the
    answer sends it there as well; this log only keeps the name.

    There is no expiry. An open question stays open until the operator answers
    it or the package withdraws it. *)

type asked_for =
  { keeper : Keeper_id.Keeper_name.t
  ; called : bool
      (** Whether this server saw the Keeper call a tool of the installation
          before it recorded the question. The package writes the name, so the
          name alone sends nothing: only an answer to a question with [true]
          goes to the Keeper. *)
  }
(** The Keeper a package asks for. Read once, when the question is recorded,
    and kept with it: what the person sees before they answer is what the
    answer does, also after a restart. *)

val not_called : string
(** Why an answer goes to the package alone when [called] is [false]. *)

type ask = private
  { ask_id : string  (** The package's request id. *)
  ; declaration_id : string
  ; title : string  (** The package title, which surfaces show as the asker. *)
  ; questions : Keeper_ask.question list
  ; context : string option
  ; study_notes : Shared_types.Study_notes.t list
  ; asked_for : asked_for option  (** [None] is a question for nobody in particular. *)
  ; visibility : Lane_addon_visibility.visibility
  ; asked_at : float
  }

val ask :
  ask_id:string -> declaration_id:string -> title:string -> questions:Keeper_ask.question list ->
  ?context:string -> ?study_notes:Shared_types.Study_notes.t list ->
  ?asked_for:asked_for -> ?visibility:Lane_addon_visibility.visibility ->
  asked_at:float -> unit -> (ask, string) result
(** At least one question, unique question ids, non-blank ids and title.
    Notes are for the operator alone and cover exactly the asked questions. *)

val questions_of_json : Yojson.Safe.t -> (Keeper_ask.question list, string) result
(** A package's [questions] array, in the Keeper question wire form. *)

type row = string * (ask * Keeper_ask.resolution)

val rows : Lane_addon_store.t -> declaration_id:string -> (row list, string) result
(** The declaration's questions in the order they were asked. No log is no
    question. A log with a damaged line before its last is an error: a reader
    that skipped it would report a shortened history as complete. *)

val all_rows : Lane_addon_store.t -> ((string * row list) list, string) result
(** Each log is opened once. Groups are ordered by declaration id and rows
    within one log are in the order asked. *)

type record_outcome = Recorded | Already_recorded | Id_reused

val record : Lane_addon_store.t -> ask -> (record_outcome, string) result
(** Appends [Asked] once per request id. The same id asking the same questions
    for the same Keeper again is [Already_recorded], also under another package
    title, and keeps the first record's {!asked_for}. With other questions or
    for another Keeper, or for a broader audience, it is [Id_reused] and
    nothing is appended. *)

type answer_failure =
  | Ask_not_found
  | Already_answered of { answered_at : float }
  | Already_withdrawn of { withdrawn_at : float }
  | Rejected of Keeper_ask.invalid_answer list
  | Store_failed of string

val answer_failure_to_string : answer_failure -> string

val answer :
  Lane_addon_store.t -> declaration_id:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list -> responder:Keeper_ask.responder -> now:float ->
  (ask * Keeper_ask.answer list, answer_failure) result
(** Records the operator's answer when the question is open, and returns it
    with the question it answers. The first terminal event wins: a second
    answer, or one after the package withdrew, is refused with the recorded
    state. *)

type withdraw_outcome = Withdrawn | Was_answered | Was_withdrawn | Not_asked

val withdraw :
  Lane_addon_store.t -> declaration_id:string -> ask_id:string -> reason:string -> now:float ->
  (withdraw_outcome, string) result
(** Only the package withdraws its own question, through its host request. *)

val dirname : string
(** The directory asks sit in below the Lane add-on store. *)
