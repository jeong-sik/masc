(** Type-safe identifiers for the Keeper domain.
    Implements "Parse, Don't Validate" by making IDs abstract or private. *)

module Keeper_name : sig
  type t = private string
  (** The name of a Keeper is also the name of its folders and the beginning of
      its file names. A folder of this name, wherever masc keeps one for each
      Keeper, is this Keeper's and nobody else's:

      - The name matches the shared portable-name grammar [[A-Za-z0-9._-]+] and
        is not [.] or [..].
      - It is an id that Tasks and the Board take ({!Validation.Id_shape}): a
        Keeper claims Tasks and writes posts under its name. That bounds its
        length and refuses a dot at its start.
      - It holds no capital letter: a file system that does not tell case apart
        (APFS as installed) would give [Foo] and [foo] one directory.
      - It is not a folder masc keeps beside those of the Keepers: a store in
        [.masc/keepers], the bundles of Docker Keepers in [.masc/playground],
        a shared folder in [.masc/secrets], the trees of tenants and
        corporations on an SSH host.
      - It does not read as a file of another Keeper in [.masc/keepers]
        ({!Keeper_runtime_root_entry.names_a_root_file}). *)
  val max_length : int
  (** Longest accepted name, in bytes: {!Validation.Id_shape.max_length}. *)

  val of_string : string -> (t, string) result
  (** [Error] says which rule of {!t} the text breaks. A capital letter is
      refused, not lowered. *)
  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

module Trace_id : sig
  type t = private string
  val of_string : string -> (t, string) result
  val to_string : t -> string
  val equal : t -> t -> bool
end

module Task_id : sig
  type t = private string
  val of_string : string -> (t, string) result
  val to_string : t -> string
  val equal : t -> t -> bool
end

module Uid : sig
  (** Stable unique identifier for a keeper.  Format: "keeper-<uuidv4>". *)
  type t = private string
  val generate : unit -> t
  val of_string : string -> (t, string) result
  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

module For_testing : sig
  val unsafe_trace_id_of_string : string -> Trace_id.t
end

val uid_to_yojson : Uid.t -> [> `String of string ]
val uid_of_yojson : [ `String of string | `Null ] -> (Uid.t, string) result
