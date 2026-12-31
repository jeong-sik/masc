(** The events of one write.

    Which lines a call writes, and in which order, is decided by
    [proofs/trpg_turns]. Here each line gets what the rules do not speak of:
    names, texts, dice and times. *)

type host = {
  narrate : Trpg_prompt.t;
  draw : string;  (** The prompt of a picture, filled. *)
  declare : string;  (** The prompt of a seat. *)
  next : string;  (** The prompt of the campaign that follows. *)
  fits : Yojson.Safe.t -> bool;  (** Whether the host can be sent a list that holds this request alone. *)
}
(** How the host is asked. *)

type special = (Trpg_turn_laws.line * (Trpg_state.t -> (Trpg_event.t list, string) result)) list
(** The lines that need something from the caller, made for the table as the
    events before them left it. *)

val escape : Trpg_answer_laws.escape -> Trpg_ending.t

val ending : Trpg_state.t -> Trpg_answer_laws.escape -> Trpg_ending.t
(** How the campaign ends now: as it was decided, or else this way. *)

val with_picture : host -> Trpg_state.t -> at:float -> Trpg_event.t -> (Trpg_event.t list, string) result
(** A scene or an epilogue, and the request for its picture in a campaign that
    draws. A picture that could never be asked for is refused at once: the
    text stays. *)

val events : host -> Trpg_state.t -> at:float -> otherwise:Trpg_answer_laws.escape -> special ->
  Trpg_turn_laws.line list -> (Trpg_event.t list, string) result
(** The events of these lines. [otherwise]: how the campaign ends if a line
    ends it and nothing decided the end. A request for a narration that does
    not fit even without the earlier rounds ends the campaign. *)

val answer : host -> Trpg_state.t -> at:float -> ?otherwise:Trpg_answer_laws.escape -> special ->
  Trpg_turn_laws.answer -> (Trpg_event.t list, string) result
(** The same for what the rules answered, or why they refused. *)
