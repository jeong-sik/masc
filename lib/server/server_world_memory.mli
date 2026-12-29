(** The World observer accepts only durable addresses for shared memory.
    A current fact and the change that wrote it are distinct readings. *)

type reference
val reference : Yojson.Safe.t -> (reference, string) result

type link = private
  { source : int
  ; target : int
  ; kind : World_memory_types.edge_kind
  ; edge_seq : int
  }

type context = Previous of string | Opposing of string

type item = private
  { state : string
  ; title : string
  ; detail : string
  ; context : context option
  ; at_ms : int option
  ; actor : string option
  ; supporters : string list
  ; sequence : int option
  ; version : (string * int) option
  ; links : link list
  ; missing_relation : bool
  }

type t
type error = Invalid | Changed | Unavailable

val read :
  base_path:string -> reads_keeper:(string -> bool) -> focus:int option ->
  (int * reference) list -> (t, error) result
(** Numbered addresses in one request. The change log and the current shared
    facts have different scopes and may not be mixed. A missing address or
    a stale revision is [Changed], regardless of why it disappeared.
    For current facts the reader supplies all visible facts or, for a
    pinned memory, exactly the focus and its direct neighbours. *)

val find : t -> int -> item option
(** The item at this position in the original scene, if it was a memory. *)

val equal : t -> t -> bool
val missing_relation : t -> bool
val can_compare : t -> earlier:int -> later:int -> bool
(** Both changes wrote the same fact, in increasing sequence and revision. *)
