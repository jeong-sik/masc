(** Pure preparation and validation for the World's three Exact Output calls.
    Source numbers are scoped to one observation, even across catalog pages.
    The model cannot name a record outside the input of the current call. *)

type request
type t
type page
type draft
type verdict = Supported | Unsupported | Insufficient

type stage = Select | Narrate | Review
val stage_name : stage -> string
(** The same stage identifier goes to the model and the waiting reader. *)

type 'a step = private
  { stage : stage
  ; prompt : string
  ; coverage : Server_world_memory.coverage
  ; message : string
  ; schema : Yojson.Safe.t
  ; decode : Yojson.Safe.t -> ('a, string) result
  }

val read : string -> (request, string) result
val references : request -> (int * Server_world_memory.reference) list
val target : request -> Server_world_memory.target
val period : request -> Server_world_memory.period option
val prepare : request -> Server_world_memory.t -> (t, string) result
(** Resolve each memory position from the ledger before counting or prompting.
    A comparison requires two ordered writes of one claim. *)

val catalog : t -> page option
(** [None] for a pinned observation. With matches only the chosen rows
    enter selection. Direct neighbours can still qualify the answer. *)

val split : page -> (page * page) option
(** Two disjoint halves, only after the provider refuses the size. *)

val select : t -> page -> int list step
val with_links : t -> int list -> int list
(** Complete each selected path via explicit Keeper → Task → Goal references. *)

val narrate : t -> int list -> draft step
(** For a pinned observation use the entire neighborhood supplied by the
    reader. For a catalog question only the selected positions are citable. *)

val review : t -> draft -> verdict step
(** Only citations support the answer. The reviewer also checks recorded
    objections and the other selected memories for omitted qualifications.
    No new relationship is inferred or written to the ledger. *)

val publish
  :  t
  -> selectors:string list
  -> narrator:string
  -> reviewer:string
  -> draft
  -> Yojson.Safe.t
