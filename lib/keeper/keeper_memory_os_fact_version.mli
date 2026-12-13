(** The exact ordinary-memory projection shared by retrieval and provenance. *)

val store_wire_name : string

val fields
  :  claim:string
  -> category:string
  -> basis:Keeper_memory_os_types.basis
  -> first_seen:float
  -> memory_id:string
  -> origin:Keeper_memory_os_types.origin_kind
  -> last_seen:float
  -> (string * Yojson.Safe.t) list

val of_fields : first_seen:float -> last_seen:float -> (string * Yojson.Safe.t) list -> string
(** Includes the exact stored times in addition to the display projection.
    An old extended year, if printable, is retained only in the version
    preimage so previously recorded references still resolve. *)

val of_fact : Keeper_memory_os_types.fact -> string option
(** [None] denotes a fact outside ordinary Memory. *)
