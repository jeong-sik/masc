(** The page that shows the table, written into the worker. *)

type t = private {
  files : (string * (string * string)) list;  (** By path: its media type and its text. *)
  layout : Yojson.Safe.t;  (** How the lines are laid out, and how many frames one read brings. *)
  name : string;
      (** Of these files and this layout. The page carries it, and the stream names the page that is served
          now: a tab that another worker's page left open loads itself again. *)
}

val most_frames : int
val load : unit -> (t, string) result
