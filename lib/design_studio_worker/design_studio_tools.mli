(** What Keepers may ask, and the tools as the host lists them. *)

module Address = Design_studio_address
module Foundation = Design_studio_foundation
module Protocol = Design_studio_protocol
module S = Mcp_protocol.Mcp_types

type at_draft = { design : string; which : Address.which }

type given_foundation =
  | Written of string
  | Worn of at_draft  (** The whole one of this draft. *)

type picture_file = { called : string; file : string  (** In the shared folder. *) }

type draw = {
  design : string;
  page : string;
  brief : string option;
  foundation : given_foundation option;
  parts : (string * string) list option;
  pictures : picture_file list option;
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

(** The first three belong to a design, and the others to a draft. *)
type what = Brief | Answers | Pins | Page | Foundation_text | Parts | Report | Outline

type read = { subject : Address.t option; what : what option; from : int }

type look = {
  subjects : Address.t list;
  frame : string option;
  at : string option;  (** The mark of an element. *)
  scale : int;
}

type show =
  | Ask of { design : string; drafts : int list; question : string }
  | Take_back of { design : string; round : int; because : string }

(** With the arguments by which the same call is known when it comes again. *)
type asked =
  | Draw of draw * (string * Yojson.Safe.t) list
  | Edit of edit * (string * Yojson.Safe.t) list
  | Read of read
  | Look of look
  | Show of show

type export = {
  name : string;
  keeps : bool;  (** A call can write something down. *)
  says : string;
  takes : asked Argument_shape.t;
}

val exports : export list

val what_text : what -> string

val of_a_design : string Argument_shape.t
(** The name of one. *)

(** {1 Calls that an answer names} *)

val draw_name : string
val edit_name : string

val to_read : ?what:what -> ?from:int -> string -> string
(** Of an address. *)

val to_read_on : ?what:what -> from:int -> unit -> string
(** In a list of all designs. *)

val to_look : ?frame:string -> string list -> string

(** {1 For the host} *)

val observe : string
val observation : unit Argument_shape.t

val host_requests : string
val further : string option Argument_shape.t
(** The name after which the list goes on. *)

val host_result : string
val delivery : (string * Yojson.Safe.t) Argument_shape.t
(** The name of a request, and what came of it. *)

val tool : ?output_schema:Yojson.Safe.t -> ?keeps:bool -> string -> string -> Yojson.Safe.t -> S.tool
(** Its name, what it does and what it takes. *)

val all : S.tool list
