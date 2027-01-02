(** Reading the fields of a JSON object in a record or in a request. An error
    names the field. *)

type fields = (string * Yojson.Safe.t) list

val refused : string -> string -> ('a, string) result
(** [refused field what]: it is not what it must be. *)

val need : (string -> Yojson.Safe.t -> ('a, string) result) -> string -> fields -> ('a, string) result

val may : (string -> Yojson.Safe.t -> ('a, string) result) -> string -> fields -> ('a option, string) result
(** [None] when it is null or not there. *)

val only : string list -> fields -> (unit, string) result
(** Refuses any other field, and one that is there twice. *)

(** {1 What a field holds} *)

val as_text : string -> Yojson.Safe.t -> (string, string) result
val as_token : string -> Yojson.Safe.t -> (string, string) result
val as_whole : string -> Yojson.Safe.t -> (int, string) result
val as_real : string -> Yojson.Safe.t -> (float, string) result
(** A whole number, too. *)

val as_choice : string -> Yojson.Safe.t -> (bool, string) result
val as_list : (string -> Yojson.Safe.t -> ('a, string) result) -> string -> Yojson.Safe.t -> ('a list, string) result
val as_object : (fields -> ('a, string) result) -> string -> Yojson.Safe.t -> ('a, string) result

val station_outputs : Yojson.Safe.t -> (string list, string) result
(** Unique output names supplied by the station, separate from caller input. *)
