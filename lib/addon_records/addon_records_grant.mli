(** The grants a session reads, fixed when it opens. The listing is then a
    function of the log alone, even before the worker's first observation. *)

type kind =
  | Board
  | Repository of string list  (** the files read for each new commit; never empty *)
  | Wiki
  | Github_pulls
  | Artifacts
  | Tasks
  | Goals
  | World_memory  (** shared, active facts in the retained change log *)

type t = private { source_id : string; kind : kind }

val kind_name : kind -> string
(** The spelling of the grant on the wire and in the log. *)

val paths : t -> string list
(** A repository grant's paths; empty for every other grant. *)

val to_json : t -> Yojson.Safe.t
(** [{"source_id", "kind", "paths"}], in that order. *)

val of_json : Yojson.Safe.t -> (t, [> Addon_records_errors.log_error ]) result
(** A logged grant: exactly those three fields, a non-blank kind this
    package reads, non-blank paths that a repository grant has and no
    other grant has, and a non-blank source id, refused in that order. *)

val of_binding : (string * Yojson.Safe.t) list -> (t list, [> Addon_records_errors.invalid_binding ]) result
(** The grants a session reads, from [binding.records]. The host checks the
    grant itself; the package keeps the source ids, kinds and paths it lists
    requests for. Refused: a binding or an entry that names a key twice,
    as ["binding names <key> twice"] or ["a binding.records entry names
    <key> twice"]; no records; an entry that is not an object or has no
    string [source_id]; a repository entry
    without a nonempty array of nonempty string paths, a kind this package
    does not read, and a source named twice. A blank source id or path is
    taken here as Python took it; the log then refuses to keep it. *)

val scopes_of_binding :
  (string * Yojson.Safe.t) list ->
  ((string * string) list, [> Addon_records_errors.invalid_binding ]) result
(** Each source id and its complete grant digest. Object member order and
    the order of paths or visibilities do not change the digest. *)

val since_of_binding : (string * Yojson.Safe.t) list -> (float, [> Addon_records_errors.invalid_binding ]) result
(** [binding.since]: a finite, non-negative Unix time in seconds, used when
    a record source has no usable cursor. A boolean is refused, and so is
    a binding that names a key twice. *)

val covers : string list -> string -> bool
(** The host's grant rule: a granted path ending in [/] covers what is
    under it; any other covers itself. *)
