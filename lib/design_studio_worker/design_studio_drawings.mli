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

type state =
  | Drawn of Protocol.drawn
  | Being_drawn
  | Not_drawn of trouble
  | Never_drawn  (** Or its drawing is gone, or another version of the worker wrote it. *)

val state : t -> asked -> state
(** Without drawing. *)

val frame : ?db:Store.db -> t -> asked -> string -> Protocol.shown option
(** A frame visible on the board, with the page and drawing files present.
    Pass [db] when deciding a write inside the studio's current transaction.
    This never starts a drawing. *)

val give_a_turn : t -> asked -> unit
(** For a draft in the state [Never_drawn], when nobody waits for it: it is
    drawn when it is its turn, the newest first and one after the other. A
    drawing that somebody waits for comes before all but the one that is being
    made. {!state} says what became of it. Fonts are not brought for it. *)

val take_turns_back : t -> unit
(** For when somebody looks at other drafts now. The one that is being drawn
    goes on. *)

val comes_first : t -> (unit -> 'a) -> 'a
(** Every call is answered in here. None of the drawings in turn begins before
    the answer is there, not even between two that the call needs. *)

val latest : t -> asked -> made option
(** The drawing currently on record, without starting a render. *)

val by_engine : t -> asked -> engine:string -> until:unit Eio.Promise.t Lazy.t -> (made, trouble) result
(** The one by this engine, which draws it when another one did. An older engine measured less, so whoever goes on from
    its measurements needs new ones. *)

val file : t -> string -> (string, string) result
(** The bytes of something that a drawing names, or of a tar that the engine packed. *)

val part : t -> string -> from:int -> most:int -> (string * int, string) result
(** Some of them, as {!Design_studio_bytes.part} reads them. *)
