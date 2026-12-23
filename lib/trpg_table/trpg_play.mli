(** What each call and each answer of the host writes to a campaign.

    Whether the table takes it, and what is written, is decided by the rules
    proved in [proofs/trpg_turns] and [proofs/trpg_scenes]. An [Error] says why
    nothing is written, for whoever called. *)

type events = Trpg_event.t list

(** {1 Opening} *)

type sitter = { seat : string; name : string; operator : bool; abilities : (string * int) list }

type call = {
  asked_as : string;  (** Which request opens it. *)
  premise : string;
  goal : string;
  ruleset : Trpg_ruleset.t;
  design : Trpg_scene_laws.proposal option;  (** The proposal that it opens from. *)
  follows : Trpg_ending.next;
  language : string;
  theme : string;
  party : sitter list;  (** Empty: seats are taken by declaring. *)
  pictures : bool;
}

val opens : Trpg_write.host -> number:int -> seed:int -> call -> at:float -> (events, string) result
(** Campaign [number]. Its number is in its id, so the same words open another
    campaign the next time. *)

(** {1 Playing} *)

val declares : Trpg_write.host -> Trpg_state.t -> seat:string -> ?round:int -> choice:int -> intent:string ->
  at:float -> unit -> (events, string) result
(** [round]: the one that the caller read before it declared. *)

val closes : Trpg_write.host -> Trpg_state.t -> ?round:int -> at:float -> unit -> (events, string) result
val sits : Trpg_write.host -> Trpg_state.t -> sitter -> at:float -> (events, string) result
(** The operator takes this seat at a table that opened without one. *)

val follows : Trpg_state.t -> Trpg_ending.next -> at:float -> (events, string) result
val stops : Trpg_write.host -> Trpg_state.t -> at:float -> (events, string) result

(** {1 What the host brings} *)

type answer = {
  what : Trpg_answer_laws.answered;
  came : events;
  instead : string -> events option;  (** What stands for it once it is known why it cannot be kept. *)
}

type error = [ `Invalid_result of string  (** Not an answer to what was asked. *) | `Not_now of string ]

val story : Trpg_write.host -> Trpg_state.t -> Yojson.Safe.t Trpg_answer.result_of -> at:float ->
  (answer, [> error ]) result
(** A scene, or the epilogue once the end is decided. *)

val decision : Trpg_write.host -> Trpg_state.t -> Trpg_answer.answered Trpg_answer.result_of -> at:float ->
  (answer, [> error ]) result
(** Whether a refused narration is asked for again. Words in place of a choice
    ask again, and the model reads them. *)

val declaration : Trpg_write.host -> Trpg_state.t -> Trpg_answer.answered Trpg_answer.result_of -> at:float ->
  (answer, [> error ]) result
(** What the operator's character does. It holds back when the operator did
    not say both what it does and which choice it takes, with the reason. *)

val picture : Trpg_state.drawing Trpg_scene_laws.asked -> Yojson.Safe.t Trpg_answer.result_of -> at:float -> answer
val no_picture : Trpg_state.drawing Trpg_scene_laws.asked -> string -> at:float -> events
(** The picture was not drawn, and why. The scene stays without it. *)

val unkept_picture : Trpg_state.drawing Trpg_scene_laws.asked -> at:float -> events
(** The same for an answer that cannot be kept, always in the same words: each
    write leaves room for them while the picture is waited for. *)
