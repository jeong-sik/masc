(** The files that a release went out as: one tar, written by the engine. It
    says itself what is in it. *)

type t = {
  story : string list;  (** Where the design came from, and who chose it. *)
  print : string list;
      (** How large each file for print is and how fine, a line each. Empty when no
          sheet has a fixed size. *)
  lost : Design_studio_loss.t list;  (** What did not come along into a file. *)
  files : (string * string) list;  (** Each path, and the bytes there. *)
}

val media : string
(** Of the tar. *)

val read : design:string -> string -> (t, string) result
(** Of the bytes of the tar. Every file that its list names is in it, as long as
    the list says. An [Error] goes on after a word for it: "the tar cannot be
    read: [it breaks off]". *)
