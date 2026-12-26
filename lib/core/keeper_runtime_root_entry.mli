(** Typed filename authority for regular files directly under
    [.masc/keepers]. High-cardinality lane artifacts belong below the Keeper
    directory; these constructors are the closed set of root artifacts that
    current runtime producers own. *)

type keeper_artifact =
  | Metadata
  | Decision_log

type t =
  | Keeper of
      { keeper_name : string
      ; artifact : keeper_artifact
      ; rotation : int option
      }

val keeper_basename : keeper_name:string -> keeper_artifact -> string

(** Exact metadata interpretation, independent of overlapping artifact
    suffixes. *)
val metadata_keeper_name : string -> string option


(** All canonical interpretations of a producer-owned root filename,
    including numbered log rotations. No filesystem access is performed. *)
val classify_basename : string -> t list

val names_a_root_file : string -> bool
(** Whether a name can be that of a file kept directly under [.masc/keepers]
    for some Keeper: a root artifact, or a copy of one under its name and a
    further dotted ending. The Keepers' own folders sit in the same place, so
    [foo.json] as a folder would stand where the metadata of [foo] does. No
    filesystem access is performed. *)
