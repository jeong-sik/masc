(** What the package's files give the worker. They are written into the
    program, so a package and its worker cannot differ. *)

type t = {
  revision : string;
  max_reply_bytes : int;
  narrate : Trpg_table.Prompt.t;
  draw : string;  (** The prompt of a picture, filled. *)
  declare : string;  (** The prompt of a seat. *)
  next : string;  (** The prompt of the campaign that follows. *)
  package : Trpg_table.Package.t;
}

val load : unit -> (t, string) result
