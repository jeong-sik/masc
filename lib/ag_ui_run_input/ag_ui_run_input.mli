(** What an AG-UI 1.0 [RunAgentInput] asks of a Keeper
    (RFC-agui-1-0-conformance D3 「입력 해석」).

    masc keeps the conversation, so the path reads one message from the
    client's history: the last user message. Its id names the operation, and
    its text parts are the turn's input. Everything else the client sent is
    either checked here or ignored by design. *)

(** A content part the turn cannot use. 1.0 forbids failing a run over one
    ([run-input.md]), so the path skips it and says so. A part type 1.0 does
    not name is skipped the same way: a later 1.x may add one. *)
type part_kind =
  | Image
  | Audio
  | Video
  | Document
  | Unknown_part of string  (** The part's [type]. *)

type skipped_part = {
  index : int;  (** Position in the message's content list, from 0. *)
  kind : part_kind;
}

(** The [protocolVersion] the client stated. Every case proceeds and the
    response says ["1.0"]; all but [Exact] are logged. Another major version
    is a {!rejection} instead. *)
type protocol =
  | Exact  (** ["1.0"]. *)
  | Unstated
  | Other_minor of string  (** Major 1, not ["1.0"]. *)
  | Unreadable of string  (** The text before the first dot is not all digits. *)

type request =
  | Turn of {
      message_id : string;
      text : string;  (** The text parts joined in order. *)
      skipped : skipped_part list;
    }
  | No_user_message
      (** No user message at all: the run closes with a snapshot and no turn. *)
  | No_text of {
      message_id : string;
      skipped : skipped_part list;
    }
      (** The last user message's text is empty or blank: no turn either.
          The chat stream path treats a blank message the same way. *)

type t = {
  run_id : string;  (** Echoed on this response's [RUN_*] and not stored. *)
  protocol : protocol;
  request : request;
}

(** Inputs answered with HTTP 400 before any event. *)
type rejection =
  | Not_run_agent_input of string
  | Thread_mismatch of {
      expected : string;
      received : string;
    }
      (** One Keeper holds one conversation, so a client cannot open another. *)
  | Other_major of string
  | Resume_present
      (** masc never interrupts a run, so there is nothing to resume. *)

val interpret : keeper_name:string -> string -> (t, rejection) result
(** [interpret ~keeper_name body] reads the request body. The body must be
    one JSON object. [protocolVersion] is judged first, then the 1.0 shape;
    the thread must be {!Ag_ui.keeper_thread_id} of [keeper_name].

    A [null] [protocolVersion] or [resume] reads as absent, as
    [@ag-ui/client] reads a [null] it receives. The last [protocolVersion]
    and [resume] values are used. The generated reader checks each
    [messages] field for the required shape, including earlier duplicates. *)

val rejection_message : rejection -> string
(** The body of the 400 response. *)

val operation_id :
  submitted_by:string ->
  keeper_name:string ->
  message_id:string ->
  (Keeper_operation_id.t, string) result
(** The operation a user message names: ["agui-"] and the first 32 hex digits
    of the sha256 of the three values. The same sender re-sending the same
    message to the same Keeper names the same operation. *)
