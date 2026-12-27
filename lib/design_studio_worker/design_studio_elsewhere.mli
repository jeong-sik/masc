(** What was made elsewhere becomes the first draft of a design, or another one
    of a design that is there. What did not come along is kept with it. Where
    that had no page, the draft holds a foundation alone. *)

module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Lift = Design_studio_lift
module Reply = Design_studio_reply
module Tools = Design_studio_tools

type 'a sent := 'a * (string * Yojson.Safe.t) list
(** With the arguments by which the call is known. *)

val import : Kit.t -> keeper:string -> Tools.import sent -> (Reply.answer, Reply.refusal) result

(** {1 For the operator} *)

(** What a person brings to the board. *)
type brought = {
  source : Lift.source;
  text : string;
  called : string;  (** As its file or its screen is. The design gets a free name near to it. *)
  brief : string;
  frames : string list option;
}

type begun =
  | Still_reading  (** The same again hears what comes of it. *)
  | Begun of { design : string; n : int }  (** It is being drawn. *)

type trouble =
  | Too_large
  | Unread of Engine.trouble
  | Unkept of string  (** For the log. *)

val largest : int
(** So many bytes can be read. *)

val begin_a_design : Kit.t -> brought sent -> (begun, trouble) result
(** Always a design of its own, which no Keeper comes into yet. The same call
    makes one, however often it comes. *)
