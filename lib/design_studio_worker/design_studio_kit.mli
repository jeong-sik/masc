(** What every tool works with, and what each of them asks first: who comes in,
    and what an address stands for. *)

module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Jobs = Design_studio_jobs
module Lift = Design_studio_lift
module Names = Design_studio_names
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

type t = private {
  store : Store.t;
  names : Names.t;
  kept : Bytes.t;
  engine : Engine.t;
  drawings : Drawings.t;
  looks : (Protocol.picture, Engine.trouble) result Jobs.t;
      (** Pictures of a part of a page, or of several beside each other. *)
  tars : (string, Engine.trouble) result Jobs.t;  (** The files of drafts. *)
  lifts : (Lift.t, Engine.trouble) result Jobs.t;  (** What was made elsewhere. *)
  colours : (string list, Engine.trouble) result Jobs.t;  (** Of pictures. *)
  places : Pins.there option Jobs.t;  (** What lies at the place of a pin, by the pin's number. *)
  folder : string option;  (** Where the files of a caller are. *)
  now : unit -> float;
  chance : int -> int;  (** A number from 0 and below this one, by lot. *)
  until : unit Eio.Promise.t Lazy.t;
      (** When this call has waited for long enough, counted from when it first
          waits: for the start of the engine, its answers and its drawings
          together. What it waited for goes on. *)
}

val create :
  sw:Eio.Switch.t -> state:string -> folder:string option -> browser:string option ->
  start:(unit -> (Line_program.t, string) result) -> now:(unit -> float) -> chance:(int -> int) ->
  sleep:(float -> unit) -> unit -> t
(** One for each call of a Keeper, all of them of the same studio. *)

val for_a_person : t -> t
(** The same for a call of the board, which waits for a shorter time. *)

val records : t -> (Store.db -> ('a, string) result) -> ('a, Reply.refusal) result
val down : ('a, string) result -> ('a, Reply.refusal) result
(** Of the records, or of the disk. *)

val known : t -> keeper:string -> string -> (Designs.t * bool, Reply.refusal) result
(** A design, and whether this Keeper comes into it. *)

val entered : t -> keeper:string -> string -> (Designs.t, Reply.refusal) result

val entered_in : Store.db -> keeper:string -> string -> ((Designs.t, Reply.refusal) result, string) result
(** The same in the transaction of whoever writes: a moment later the operator
    may have taken the Keeper out. *)

val not_let_in : Designs.t -> Reply.refusal

val release : t -> Designs.t -> Design_records_laws.version -> (Releases.t, Reply.refusal) result

val draft : t -> keeper:string -> Tools.at_draft -> (Designs.t * Drafts.t, Reply.refusal) result
(** To go on from it: only a Keeper that comes into the design does that. *)

val to_give_out : t -> keeper:string -> Tools.at_draft -> (Designs.t * Drafts.t, Reply.refusal) result
(** A draft that a person chose is there for every Keeper to give out. To read
    it and to go on from it takes the same as before. *)

(** A draft for somebody who looks at it or wears it. What went out is open to
    every Keeper. [address] is the one that the call has: the draft that a
    release was made of may be closed to the caller. *)
type seen = { design : Designs.t; draft : Drafts.t; address : string }

val seen : t -> keeper:string -> Tools.at_draft -> (seen, Reply.refusal) result

val address : Drafts.t -> string
val words : t -> Drafts.t -> (Words.t, Reply.refusal) result

val page : t -> Words.t -> (string option, Reply.refusal) result
(** [None] as long as there is no page. The engine draws a specimen of the
    foundation then, and says so itself. *)

val worn : t -> keeper:string -> Tools.at_draft -> (string * Foundation.t, Reply.refusal) result
(** The foundation of a draft that is seen, and the address of that draft. *)

val wearing : t -> keeper:string -> string list -> (Drafts.t list, Reply.refusal) result
(** The drafts that were given the whole foundation of the one with these
    addresses, its own and those of its releases, of the designs that this
    Keeper comes into. *)

(** What helps when the engine gives no answer. *)
type remedy =
  | Another_text of Protocol.no  (** What was asked about is at fault. *)
  | Another_try
  | The_operator

val remedy : Engine.trouble -> remedy

val refusal : Engine.trouble -> Reply.refusal

val ask : t -> 'a Protocol.question -> ('a, Reply.refusal) result

val ask_for_long :
  t -> ('a, Engine.trouble) result Jobs.t -> 'a Protocol.question -> ('a, Engine.trouble) result option
(** [None]: it takes longer than this call. The work goes on, and whoever asks
    the same later hears what came of it. *)

val forget : ('a, Engine.trouble) result Jobs.t -> 'a Protocol.question -> unit
(** Whoever asks the same later has it done again. *)

val frames : t -> known:string list -> string list -> (string list, Reply.refusal) result
(** As a drawing names them. Those that are known are named so already. *)

val frame : t -> known:string list -> string -> (string, Reply.refusal) result
