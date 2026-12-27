(** What came of drawing the drafts. A drawing follows from what a draft says,
    so any of them can be thrown away and made again. One is kept with the
    engine and the browser that made it: another version of them can draw the
    same draft in another way. *)

module Bytes = Design_studio_bytes
module Drafts = Design_studio_drafts
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Protocol = Design_studio_protocol
module Store = Design_studio_store

type t

val create : sw:Eio.Switch.t -> Store.t -> kept:Bytes.t -> drawn:Bytes.t -> Engine.t -> now:(unit -> float) -> t
(** The engine reads the first folder and writes the second one. *)

type made = { drawn : Protocol.drawn; maker : Engine.maker }

(** Why there is no drawing. *)
type trouble =
  | Records of string  (** Of the file with the tables, or of the words of the draft. *)
  | Flawed of { flaw : Foundation.flaw; mending : Foundation.mending list }
  | Unanswered of Engine.trouble
  | Goes_on  (** Somebody can ask for it again later. *)

val to_draw : t -> Drafts.t -> (Protocol.draft, trouble) result

type asked = {
  draft : Drafts.t;
  brief : string;  (** Of its design. *)
}

val make : t -> asked -> fetch:bool -> until:unit Eio.Promise.t Lazy.t -> (made, trouble) result
(** The drawing that is kept, or one that is made now. It goes on after
    [until], and is kept when it is there. With [fetch], fonts that are missing
    are brought from outside first. A page that is too heavy is not drawn again. *)

val pair :
  t -> engine:string -> before:asked -> after:asked -> made -> until:unit Eio.Promise.t Lazy.t ->
  (made * made, asked * trouble) result
(** The drawings of two drafts, both by this engine and by the same browser.
    What an engine writes down about a drawing is for itself: another one can
    write it in another way. [made] is the one of the second that is there
    already. An [Error] names the draft that has no drawing. *)

val both :
  t -> before:asked -> after:asked -> until:unit Eio.Promise.t Lazy.t -> (made * made, asked * trouble) result
(** The same by the engine that answers now, for somebody who does not wait for
    a browser. What is not there by [until] is made all the same, and is there
    for whoever asks next. *)

type state =
  | Drawn of Protocol.drawn
  | Being_drawn
  | Not_drawn of trouble
  | Never_drawn

val state : t -> asked -> state
(** Without drawing. *)

val file : t -> string -> (string, string) result
(** The bytes of something that a drawing names. *)
