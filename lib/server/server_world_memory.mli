(** The World observer accepts only durable addresses for shared memory.
    A current fact and the change that wrote it are distinct readings. *)

type reference
type target = Scene | Pinned of int | Compare of int * int | Matches of int
(** [Matches n] fixes the first [n] memory addresses as the reader's
    selection. Only their direct current neighbours may follow them. *)

val reference : Yojson.Safe.t -> (reference, string) result

type link = private
  { source : int
  ; target : int
  ; kind : World_memory_types.edge_kind
  ; edge_seq : int
  }

type context = Previous of string | Opposing of string

type origin = private
  | Current_fact of { id : string; revision : int; alignment : World_memory_sources.alignment }
  | Claim_change of { seq : int; id : string; revision : int; current_revision : int option }
  | Other_change of int
(** Only a current fact carries the current Curator classification of its
    sources. A change keeps its recorded wording and revision. [current_revision]
    is the active, readable revision of that same id at this read, if any.
    Its absence does not prove a retraction. *)

type item = private
  { state : string
  ; title : string
  ; detail : string
  ; context : context option
  ; at_ms : int option
  ; actor : string option
  ; supporters : string list
  ; origin : origin
  ; links : link list
  ; missing_relation : bool
  }

type t
type error = Invalid | Changed | Unavailable
type period =
  { from_unix : float
  ; to_unix : float
  ; expected_missing : int option  (** The diff's gap count when the client sent it. *)
  }

val read :
  base_path:string -> reads_keeper:(string -> bool) -> target:target -> period:period option ->
  (int * reference) list -> (t, error) result
(** Numbered addresses in one request. The change log and the current shared
    facts have different scopes and may not be mixed. A missing address or
    a stale revision is [Changed], regardless of why it disappeared.
    For current facts the reader supplies all visible facts or, for a
    pinned memory or matches, exactly the choices and their direct neighbours. With a
    period, every change that this reader can see in it must be present. *)

type checked_period = private
  { bounds : period
  ; missing_evidence : int
  ; first_change_ms : int option
  ; last_change_ms : int option
  }

val checked_period : t -> checked_period option
(** The requested interval and the actual extrema of the retained, visible
    changes in it. With no visible changes both instants are absent. Times
    do not follow sequence order. A focused question has no interval. *)

val find : t -> int -> item option
(** The item at this position in the original scene, if it was a memory. *)

val observes_curator : t -> bool
(** Whether changes to the file-backed source classifications can affect
    this reading while a model is queued. *)

type coverage = Catalog | Used of int list

val recheck :
  base_path:string -> reads_keeper:(string -> bool) -> target:target ->
  (int * reference) list -> t -> coverage -> (unit, error) result
(** All original positions must still be readable with the same state for
    the counts. Once selection is complete, require the exact wording and
    connections only of the positions used, including counterevidence.
    Pinned and filtered questions always check their full neighbourhood. *)

val missing_relation : t -> bool
val can_compare : t -> earlier:int -> later:int -> bool
(** Both changes wrote the same fact, in increasing sequence and revision. *)
