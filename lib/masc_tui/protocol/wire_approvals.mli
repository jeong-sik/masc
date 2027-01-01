(** What waits for a person: a Keeper's questions and its held tool calls. *)

val keeper_asks_path : ?keeper:string -> ?include_resolved:bool -> unit -> string
(** [GET /graphql] path of [Query.keeperAsks(keeper:, includeResolved:)]. *)

val keeper_ask_answer_path : string
val keeper_tool_approvals_path : string
val keeper_tool_approval_path : string

(** {1 Approvals & Asks Inbox} *)

type ask_mode =
  | Ask_single
  | Ask_multi

type ask_choice = {
  choice_id : string;
  label : string;
  description : string option;
}

type ask_question = {
  question_id : string;
  header : string;
  prompt : string;
  mode : ask_mode;
  allow_free_text : bool;
  free_text_hint : string option;
  choices : ask_choice list;
}

type ask_resolution =
  | Ask_open
  | Ask_answered of { answered_at : float; question_ids : string list }
  | Ask_withdrawn of { reason : string; withdrawn_at : float }

type ask_row = {
  ask_id : string;
  keeper : string;
  asked_at : float;
  context : string option;
  questions : ask_question list;
  resolution : ask_resolution;
  viewer_can_answer : bool;
      (** Whether the server takes this credential's answer. *)
}

type ask_response =
  | Ask_chose of string list
  | Ask_wrote of string
  | Ask_skipped

type held_tool_approval = {
  approval_id : string;
  tool_call_id : string;
  keeper : string;
  tool : string;
  args_preview : string;
  question : string;
  because : string option;
  asked_at : float;
  timeout_sec : float option;
  viewer_can_answer : bool;
      (** Whether the server takes this credential's answer. *)
}

type tool_approval_decision =
  | Tool_approve
  | Tool_deny

val decode_asks_snapshot : Yojson.Safe.t -> (ask_row list, string) result
(** Decode a GraphQL [Query.keeperAsks] response via
    {!Planning_graphql_normalize} and {!Keeper_asks_graphql_j}. Rows must be
    distinct per Keeper. Questions and choices retain their exact IDs, which
    must be distinct within the ask and question respectively. *)

val decode_ask_choice : Yojson.Safe.t -> (ask_choice, string) result
val decode_ask_question : Yojson.Safe.t -> (ask_question, string) result
val decode_ask_resolution : Yojson.Safe.t -> (ask_resolution, string) result
val decode_ask_response : Yojson.Safe.t -> (ask_response, string) result
val decode_ask_answers : Yojson.Safe.t -> ((string * ask_response) list, string) result
val encode_ask_response : ask_response -> Yojson.Safe.t
val decode_tool_approvals : Yojson.Safe.t -> (held_tool_approval list, string) result
(** Reject repeated calls for the same Keeper, including contradictory approvals. *)

val encode_ask_answer :
  keeper:string ->
  ask_id:string ->
  ?session_id:string ->
  ?expected_workspace:Wire_common.expected_workspace ->
  answers:(string * ask_response) list ->
  unit ->
  Yojson.Safe.t
(** Encode [POST /api/v1/keepers/ask-answer] with server key ["name"],
    ["ask_id"], and tagged ["answers"] items. *)

val decode_ask_recorded :
  keeper:string -> expected_actor:string -> expected_workspace:Wire_common.expected_workspace option ->
  ask_id:string -> question_ids:string list -> Yojson.Safe.t -> (unit, string) result
(** A recorded submission names this question and each submitted item exactly once.
    The separate open count may be explicitly unavailable (null).
    It makes no claim about a subsequent Keeper turn. *)

val encode_tool_approval_decision :
  keeper:string ->
  tool_call_id:string ->
  approval_id:string ->
  decision:tool_approval_decision ->
  ?expected_workspace:Wire_common.expected_workspace ->
  unit ->
  Yojson.Safe.t
(** Encode [POST /api/v1/keepers/tool-approval] with server keys ["name"],
    ["tool_call_id"], ["approval_id"], and ["decision"] (["approve"|"deny"]). *)

type tool_approval_outcome =
  | Tool_approval_settled  (** The waiting call received the decision. *)
  | Tool_approval_remembered
      (** The wait had ended. The decision stands for the identical retried
          call. *)
  | Tool_approval_no_waiting_call
      (** No call was waiting and no matching ask was found, so the decision
          reached nothing. *)

val decode_tool_approval_outcome :
  keeper:string -> expected_actor:string -> expected_workspace:Wire_common.expected_workspace option ->
  tool_call_id:string -> approval_id:string -> decision:tool_approval_decision ->
  Yojson.Safe.t -> (tool_approval_outcome, string) result
(** Check the caller, target and decision before interpreting the outcome of
    [POST /api/v1/keepers/tool-approval]. Both true is an error. *)
