(** Strict readers of the values that the TRPG table's log and package files
    hold. What a reader cannot read is an error that names [label], never a
    default. *)

type log_error = Addon_records.Errors.log_error

val refuse : ('a, unit, string, ('b, [> log_error ]) result) format4 -> 'a

val exact : Yojson.Safe.t -> string list -> string -> (string -> Yojson.Safe.t, [> log_error ]) result
(** The fields of an object that names exactly these keys, once each. *)

val obj : Yojson.Safe.t -> string -> ((string * Yojson.Safe.t) list, [> log_error ]) result
(** Any object. A key that is named twice, at any depth, is refused: the
    writer could not write it back. *)

val array : Yojson.Safe.t -> string -> (Yojson.Safe.t list, [> log_error ]) result

val each : Yojson.Safe.t -> string -> (string -> Yojson.Safe.t -> ('a, ([> log_error ] as 'e)) result) ->
  ('a list, 'e) result
(** The items of an array, each read under the label [<label>[<index>]]. *)

val text : Yojson.Safe.t -> string -> (string, [> log_error ]) result
(** A string that is not empty. *)

val words : Yojson.Safe.t -> string -> (string, [> log_error ]) result
(** A string that is not blank. *)

val integer : Yojson.Safe.t -> string -> (int, [> log_error ]) result

val whole : Yojson.Safe.t -> string -> (int, [> log_error ]) result
(** An integer of 0 or more. The proved rules count in natural numbers, so a
    round, a place and a campaign are read by this. *)

val counted : Yojson.Safe.t -> string -> (int, [> log_error ]) result
(** An integer of 1 or more, as a campaign's number and a proposal's place
    are. *)

val real : Yojson.Safe.t -> string -> (float, [> log_error ]) result
(** A finite number. *)

val boolean : Yojson.Safe.t -> string -> (bool, [> log_error ]) result

val named : (string * 'a) list -> Yojson.Safe.t -> string -> ('a, [> log_error ]) result
(** The value that a string names in this closed list. *)
