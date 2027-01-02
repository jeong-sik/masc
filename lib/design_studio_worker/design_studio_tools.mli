(** What Keepers may ask. {!Design_studio_exports} reads it from their arguments. *)

module Address = Design_studio_address
module Decides = Design_studio_decides
module Foundation = Design_studio_foundation
module Lift = Design_studio_lift
module Protocol = Design_studio_protocol

type at_draft = { design : string; which : Address.which }

type given_foundation =
  | Written of string
  | Worn of at_draft  (** The whole one of this draft. *)

(** A file that is there already. *)
type a_file =
  | Stored of string  (** What masc calls it. Its bytes come with the call. *)
  | In_folder of string  (** Its path in the shared folder. *)

type picture_file = { called : string; file : a_file }

type font_file = {
  family : string;
  file : a_file;
  weight : string option;
  italic : bool;
}

type draw = {
  design : string;
  project : string option;  (** None: where it is, or where the design of its foundation is. *)
  page : string option;  (** None: as in [from], or else a foundation alone. *)
  brief : string option;
  foundation : given_foundation option;
  parts : (string * string) list option;
  pictures : picture_file list option;
  fonts : font_file list option;
  frames : string list option;
  lang : string option;
  from : int option;
  note : string;
  see : string list option;
}

type edit = {
  draft : at_draft;
  page : Protocol.edit list;
  lines : string option;  (** That change its foundation. *)
  take : (Foundation.facet * at_draft) list;
  note : string;
  see : string list;
}

(** The first four belong to a design, and the others to a draft. *)
type what = Brief | Answers | Pins | Releases | Page | Foundation_text | Parts | Report | Outline | Losses | Flows

type piece =
  | Text of what
  | Found of { what : what; find : string }  (** The places where this text says these words. *)
  | File of string  (** Of a release. *)

type read = { subject : Address.t option; piece : piece option; from : int option }

type look = {
  subjects : Address.t list;
  frame : string option;
  at : Address.place option;
  scale : int;
  how : Protocol.how;  (** At rest when there are several to look at. *)
}

type show =
  | Ask of {
      design : string;
      drafts : int list;
      question : string;
      decides : Decides.t;
      because : string option;  (** Why it asks, for the person. *)
    }
  | Take_back of { design : string; round : int; because : string }

type release = { draft : at_draft; note : string }

type given = Written_here of string | A_file of a_file

(** Something that was made elsewhere. *)
type import = {
  design : string;
  project : string option;
  source : Lift.source;
  given : given;
  brief : string option;
  frames : string list option;
  lang : string option;
  note : string;
  see : string list option;
}

(** Words of a Keeper at an element of a draft, for whoever reads the design. *)
type remark = {
  draft : at_draft;
  mark : string;  (** Of an element that is on the page. *)
  frame : string option;
  say : string;
}

(** With the arguments by which the same call is known when it comes again. *)
type asked =
  | Draw of draw * (string * Yojson.Safe.t) list
  | Edit of edit * (string * Yojson.Safe.t) list
  | Read of read
  | Read_project of { project : string; from : int option }
  | Save_flow of Design_studio_flows.save
  | Look of look
  | Show of show
  | Release of release
  | Import of import * (string * Yojson.Safe.t) list
  | Colours of { design : string; picture : a_file }  (** For whoever begins this design. *)
  | Invite of { design : string; keeper : string }
  | Put_into of { project : string option; designs : string list }  (** Into none, without a project. *)
  | Remark of remark

val what_text : what -> string

(** {1 Calls that an answer names} *)

val draw_name : string
val edit_name : string
val read_name : string
val flow_name : string
val look_name : string
val show_name : string
val release_name : string
val import_name : string
val invite_name : string
val pin_name : string
val project_name : string

val to_read : ?what:what -> ?find:string -> ?file:string -> ?from:int -> string -> string
(** Of an address. *)

val to_read_on : ?what:what -> from:int -> unit -> string
(** In a list of all designs. *)

val to_read_project : ?from:int -> string -> string
(** [from] counts its designs. *)

val to_look : ?frame:string -> string list -> string
