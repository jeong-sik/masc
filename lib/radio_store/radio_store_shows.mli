(** One occurrence identifies the programme team's copy, music
    assignment and ordered song list. Read all of them in one transaction. *)

type t = private {
  slot : Radio_store_briefs.slot;
  host : string;
  programme : Radio_station.Config.programme Radio_schedule_laws.show;
}

val of_place :
  Radio_station.Config.t -> Radio_store_presenters.t -> current:bool -> start:int -> (t option, string) result
(** Use the presenter already resolved for the same occurrence. *)

val at :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel ->
  current:bool -> start:int -> (t option, string) result
(** The hosted show that starts exactly then. [current] means the
    settings still load. A substitute's booking is part of the identity. *)

type prepared = private { occurrence : t; note : Radio_store_briefs.note }

val prepared :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_store_presenters.t ->
  current:bool -> host:string -> (prepared option, string) result
(** The latest note of the given host's exact occurrence, including
    a substitute's booking. Call in the script's station transaction. *)

val cited :
  prepared -> rights:Radio_store_excerpt.rights option -> string ->
  (Radio_store_briefs.passage option, string) result
(** A changed revision, permission or reference cannot supply a passage. *)

val editor_line :
  Radio_station.Config.t -> outputs:string list -> string option -> ((string * string) option, string) result
(** The assigned newsroom member and their installed private desk. *)

val desks :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel ->
  outputs:string list -> now:float -> (Radio_store_commissions.desk option list, string) result
(** A position for each coming show, including a missing desk. Give
    these to [Commissions.ask_editors] on a current, live station.
    An already observed handover prevents a clock rollback from paging
    a previous team. *)

val next_desk :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel ->
  outputs:string list -> now:float -> (Radio_store_commissions.desk option, string) result
(** Read only the very next occurrence, even when its editor is absent.
    Do not resolve later assignments just to display or recheck this one. *)

type working = private {
  show : t;
  notes : Radio_store_briefs.notes;
  asked : Radio_store_briefs.asked option;
  revision : string;
}

val open_to_edit :
  Radio_store_database.t -> Radio_station.Config.t -> channel:string -> start:int ->
  outputs:string list -> actor:string option -> now:float -> (working, Radio_store_command.trouble) result
(** The caller loads current settings including overrides inside the
    transaction. Only the authenticated operator passes [None].
    A read does not issue or activate an assignment. *)
