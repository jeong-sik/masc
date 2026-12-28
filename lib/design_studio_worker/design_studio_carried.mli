(** The files that a release went out as: one tar, written by the engine. It
    says itself what is in it. *)

type t = {
  story : string list;  (** Where the design came from, and when somebody chose it. *)
  lost : Design_studio_loss.t list;  (** What did not come along into a file. *)
  files : (string * string) list;  (** Each path, and the bytes there. *)
}

val media : string
(** Of the tar. *)

val read : design:string -> string -> (t, string) result
(** Of the bytes of the tar. Every file that its list names is in it, as long as
    the list says. An [Error] goes on after a word for it: "the tar cannot be
    read: [it breaks off]". *)

type member = { path : string; offset : int; contents : string }

val index : design:string -> string -> (member list, string) result
(** The same files as [read], with the start of each file's contents in the tar. *)

val is_text : string -> bool
(** Whether the contents can be shown as plain text. *)
