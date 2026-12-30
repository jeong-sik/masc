(** What a person changes in a draft by hand, at the board: where an element
    lies, how large it is and how it looks. The draft stays as it is, and what
    comes of it is another one. *)

module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol

type change =
  | Give of { frame : string; given : Yojson.Safe.t; mark : string; every : bool; only : Protocol.widths option }
      (** As the edit of {!Protocol}, with the frame that the person had before them. *)
  | Move of { mark : string; where : Protocol.where; beside : string }

type asked = { design : string; draft : int; changes : change list }

val fields : asked Argument_shape.fields
(** What the board sends. The marks are those of the draft, also after earlier changes. *)

type trouble =
  | No_draft
  | No_frame  (** The draft is not drawn at this one. *)
  | Cannot_be_drawn
  | Not_applied  (** The engine told the log why. *)
  | Nothing_new
  | No_answer of Engine.trouble
  | Records  (** The log says what is wrong with them. *)

val message : trouble -> string
(** For the person. *)

val preview : Kit.t -> asked -> frame:string -> (Yojson.Safe.t, trouble) result
(** What this frame comes to: {!Protocol.trial}. Without a change, this is the draft itself. It is drawn anew first when
    an older engine drew it, which measured less. *)

val apply : Kit.t -> asked -> note:string -> (Design_studio_by_a_person.t, trouble) result
(** Keeps the draft that comes of it, and draws that. *)
