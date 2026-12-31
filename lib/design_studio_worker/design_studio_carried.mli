(** The files that a draft becomes for whoever builds with it: one tar, written
    by the engine. It says itself what is in it. *)

type file = {
  path : string;
  offset : int;  (** Where its contents begin in the tar. *)
  contents : string;
}

type t = {
  story : string list;  (** Where the design came from, and when somebody chose it. *)
  lost : Design_studio_loss.t list;  (** What did not come along into a file. *)
  begins : Yojson.Safe.t option;
      (** How somebody begins with it in each toolkit. The engine writes that and
          the board reads it: [Start] in [tools/design/src/carry/starts.ts].
          [None]: it went out before its files said so. *)
  files : file list;
}

val media : string
(** Of the tar. *)

val block : int
(** As much of a tar as {!is_one} has to see. *)

val is_one : string -> bool
(** Whether bytes that begin so are a tar. *)

val read : design:string -> string -> (t, string) result
(** Of the bytes of the tar. Every file that its list names is in it, as long as
    the list says. An [Error] goes on after a word for it: "the tar cannot be
    read: [it breaks off]". *)

val contents : file list -> string -> string option
(** Of the one with this path. *)

val is_text : string -> bool
(** Whether the contents can be shown as plain text. *)
