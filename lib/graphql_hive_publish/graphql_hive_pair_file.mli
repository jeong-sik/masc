(** The small JSON file that names what Hive last took, so a restart does not
    send it again (RFC the-registry-knows-who-reads-each-field §3.2, §3.5).
    The schema publish and the app deployment each keep one. *)

val load : string -> Yojson.Safe.t option
(** [None] when the file is missing, unreadable or not JSON. *)

val save : string -> Yojson.Safe.t -> (unit, string) result
(** Makes the folder and replaces the file atomically. *)
