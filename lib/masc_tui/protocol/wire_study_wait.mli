(** Transient host observations for pending grades. No provider text, job
    names or request bodies travel with the study pages. *)

type reason =
  | Provider_unavailable of { limited : bool; authentication : bool; denied : bool }
  | Held_until of string  (** Checked RFC 3339 timestamp from the host. *)
  | Not_connected
  | Disabled
  | No_slots
  | Authentication_refused
  | Configuration_refused
  | In_progress
  | Awaiting_patch

type t
val empty : t
val snapshot : declaration_id:string -> Yojson.Safe.t -> t
(** The caller checks the live worker and declaration. Only a complete,
    unambiguous queue can explain a particular waiting request. *)

val for_questions : t -> lane:string -> Yojson.Safe.t list -> t
(** Discard requests owned by more than one question in this read. *)

val find : t -> Yojson.Safe.t -> reason option
(** Match the grading record by its exact request id. *)
