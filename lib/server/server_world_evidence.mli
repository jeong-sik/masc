(** Pure preparation and validation for the World's three Exact Output calls.
    Source numbers are scoped to one observation, even across catalog pages.
    The model cannot name a record outside the input of the current call. *)

type t
type page
type draft
type verdict = Supported | Unsupported | Insufficient

type 'a step = private
  { prompt : string
  ; message : string
  ; schema : Yojson.Safe.t
  ; decode : Yojson.Safe.t -> ('a, string) result
  }

val read : string -> (t, string) result

val catalog : t -> page option
(** [None] for a pinned observation. A reader's choice needs no model vote. *)

val split : page -> (page * page) option
(** Two disjoint halves, only after the provider refuses the size. *)

val select : t -> page -> int list step
val with_links : t -> int list -> int list
(** Complete each selected path via explicit Keeper → Task → Goal references. *)

val narrate : t -> int list -> draft step
(** For a pinned observation use the entire neighborhood supplied by the
    reader. For a catalog question only the selected positions are citable. *)

val review : t -> draft -> verdict step

val publish
  :  selectors:string list
  -> narrator:string
  -> reviewer:string
  -> draft
  -> Yojson.Safe.t
