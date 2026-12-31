(** Packs a draft as files that need nothing of the studio. A Keeper gives them
    out under a version. They are kept before the version is given out, so a call
    that fails uses none. The same draft is the same release, until somebody
    chooses it. For a person at the board nothing goes out. *)

module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Tools = Design_studio_tools

(** Why there are no files. *)
type trouble =
  | Not_drawn of Drawings.trouble
  | Not_whole  (** It was drawn without something that it needs, such as a font. *)
  | Being_packed  (** That takes longer than the call, and goes on. *)
  | Not_packed of Engine.trouble
  | Gone of string  (** The tar, right after it was packed. The same call packs it again. *)
  | Unreadable of string  (** What the tar has in it. The same call helps nobody. *)

type t = {
  tar : string;  (** What its bytes are called. They lie where the drawings do. *)
  bytes : string;
  carried : Carried.t;
}

val packed :
  Kit.t -> Designs.t -> Drafts.t -> version:Design_records_laws.version option -> chosen:Rounds.choice option ->
  (t, trouble) result
(** [chosen] stands in its story. Nothing is written down. The same files are
    packed once, and come at once from then on. *)

val answer : Kit.t -> keeper:string -> Tools.release -> (Reply.answer, Reply.refusal) result
(** With the tar. *)

val goes_on : trouble -> bool
(** Whether the same call gets further a moment later, with nothing done about it. *)

val message : trouble -> string
(** For the person who waits for the files. *)
