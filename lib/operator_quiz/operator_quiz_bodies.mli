(** The bodies of the requests the quiz lists for the host: the author and
    grade exact requests and the ask. A body is a function of the session
    and what it read, so a restarted worker writes the same bytes, and the
    digest the log names stays the digest of the kept body. *)

module Event = Operator_quiz_event
module Material = Addon_records.Material

type prompts = { notes : string; author : string; grade : string }
(** The two steps of the author output have different inputs and prompts. *)

val session_id_of : string -> string
(** ["s-"] and the first 16 hex digits of the SHA-256 of the compose
    action's request id: the session that action opens. *)

val author_request_id : Operator_quiz_session.t -> string
(** [<session>-author-<n>], where [n] counts the session's exact requests
    so far. *)

type author_request = private { phase : Operator_quiz_parts.Author_phase.t; body : Yojson.Safe.t }

val notes_body :
  prompt:string ->
  Operator_quiz_session.t ->
  history:Operator_quiz_grading.item list ->
  scope:Operator_quiz_parts.History_scope.t ->
  Material.t list ->
  (author_request, [> Addon_records.Errors.log_error ]) result
(** The session's next author request, {!author_request_id}. Its one user
    message is the JSON
    payload, keys sorted: the language, the question count, the format,
    the recorded opening time, the history scope, the material records
    and the review items of [history] ([All])
    or only those whose latest attempt is a miss ([Open_debt_only]). A
    payload that cannot be written as UTF-8 JSON is a [`Log_error]. *)

val questions_body :
  prompt:string -> Operator_quiz_session.t ->
  scope:Operator_quiz_parts.History_scope.t ->
  Operator_quiz_note.t list ->
  (author_request, [> Addon_records.Errors.log_error ]) result
(** Only checked notes, with no record bodies or attempt history. *)

type input =
  | Records of { material : Material.t list; items : (string * Addon_records.Source.t list) list }
  | Notes of Operator_quiz_note.t list

type author_payload = { history_scope : Operator_quiz_parts.History_scope.t; input : input }

val author_payload :
  phase:Operator_quiz_parts.Author_phase.t option -> Yojson.Safe.t ->
  (author_payload, [> Addon_records.Errors.log_error ]) result
(** The phase and its exact input must agree with the retained event. *)

type dispute = { note : string; prior : Operator_quiz_grading.verdict; records : Material.t list }
(** The operator's words, the verdict they dispute, and the records the
    question cites, as this package read them. *)

val same_record : Material.t -> Addon_records.Source.t -> bool
(** Whether the source cites this record: its kind, source id and pin. *)

val grade_request_id : Operator_quiz_session.t -> Event.Posed.t -> string
(** [<ask>-grade-<question>-<n>], where [n] counts the question's grade
    requests so far. *)

val grade_body :
  prompt:string ->
  Operator_quiz_session.t ->
  Event.Posed.t ->
  Operator_quiz_parts.Response.t ->
  dispute:dispute option ->
  (Yojson.Safe.t, [> Addon_records.Errors.log_error ]) result
(** A grade request for one answered question, {!grade_request_id}. The
    payload holds the question as asked, the expected
    answer (the labels of the key's choices, or the rubric's points), the
    sources with their quotes, the answer, the judgments the question has,
    and the dispute or null. A dispute names in [missing_records] the sources
    whose record it does not hold; the field is absent when it holds them
    all. A posed question without [header], [prompt],
    [mode] or [choices], or a key naming no choice, is a [`Log_error]. *)

val ask : ask_id:string -> Event.Posed.t list -> Yojson.Safe.t
(** The questions and their open-book sections, without grading data,
    private record identities or unused notes. *)
