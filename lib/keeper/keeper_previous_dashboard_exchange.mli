(** In a reverse read of the current conversation, identify the preceding
    dashboard exchange only when its question fell outside the recent lines.
    No text, clock or distance determines which operation answered it. *)
type t

val start : t

(** A row that could not be read may have been a different person's
    input or a second answer. No older pair can cross it. *)
val interrupted : t

(** [supplied] identifies the input already rendered for this request.
    [shown] says whether this user or assistant row made the recent lines. *)
val read :
  t -> supplied:(Keeper_chat_store.chat_message -> bool) -> shown:bool ->
  Keeper_chat_store.chat_message -> t

(** Only after seeing the admitted input can we extend the reverse read. *)
val seeking : t -> bool

(** The earlier input, its single answer, and whether that answer is
    already in the recent lines. Both rows still need the usual preview
    visibility and redaction checks. *)
val missing : t -> (Keeper_chat_store.chat_message * Keeper_chat_store.chat_message * bool) option
