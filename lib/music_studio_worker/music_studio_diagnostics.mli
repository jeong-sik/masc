(** What musicians and Keepers did in Music Studio and how it ended, without
    what they wrote. The Lane shows the last {!kept}. *)

type t

val create : songs:string -> t
(** The records lie in this folder, the one of the songs. *)

val kept : int

type entry
(** One of the things that are recorded. *)

val entry : surface:string -> event:string -> outcome:string -> reason:string -> (entry, string) result
(** [Error] for anything else. *)

val entry_of_json : Yojson.Safe.t -> (entry, string) result

type arrangement =
  | Request_arrangement
  | Propose_arrangement
  | Apply_arrangement
  | Discard_arrangement

type ending = Succeeded | Conflicted | Rejected | Unconfirmed

val of_arrangement : arrangement -> ending -> entry

val record : t -> now:float -> entry -> (unit, string) result

val rows : t -> (Yojson.Safe.t list, string) result
(** As the Lane shows them, the newest first. *)

val row :
  id:string -> kind:string -> lane:string -> subject:string -> title:string -> at:float ->
  (string * Yojson.Safe.t) list -> Yojson.Safe.t
(** One row of a Lane, with these fields. *)
