(** Transient host observations for pending grades. No provider text, job
    names or request bodies travel with the study pages. *)

type unheard =
  | No_server_fiber | Server_stopping | Patches_unread | Pass_raised
  | No_walk_took | Walk_refused | Unknown_cause

type reason =
  | Provider_unavailable of { limited : bool; authentication : bool; denied : bool }
  | Model_held of string option  (** A checked RFC 3339 timestamp when supplied. *)
  | Patch_held of string option
  | Not_connected
  | Disabled
  | No_slots
  | Registry_unavailable
  | Authentication_refused
  | Configuration_refused
  | In_progress
  | Awaiting_patch
  | Patch_unanswered
  | Patch_unheard of unheard
  | Patch_unreadable
  | Patch_refused

type t
val empty : t
val snapshot : declaration_id:string -> Yojson.Safe.t -> t
(** The caller checks the live worker and declaration. Only a complete,
    unambiguous queue can explain a particular waiting request. *)

val for_questions : t -> lane:string -> Yojson.Safe.t list -> t
(** Discard requests owned by more than one question in this read. *)

val find : t -> Yojson.Safe.t -> reason option
(** Match the grading record by its exact request id. *)
