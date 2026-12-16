(** Immutable input of one branch. No session handle, mutable Keeper metadata
    or capability is copied. The caller authenticates the owner and source. *)
module Laws = Keeper_fork_laws

type request =
  { turn : string
  ; call : string
  ; resource : string option
  ; channel : Yojson.Safe.t option
  }

type invitation =
  { installation : string
  ; output : string
  ; event : string
  ; channel_id : string
  ; thread : string
  ; ask : string
  ; revision : string
  }

type delivery = { installation : string; output : string; event : string }
type source =
  | Thought of request
  | Panel_delivery of delivery
  | Panel of invitation
  | Dialogue of Keeper_fork_dialogue.t

type input =
  { keeper : string
  ; trace : string
  ; parent : string
  ; task : string option
  ; basis : string option
  ; persona : string
  ; route : string
  ; subject : string
  ; context : string
  ; source : source
  }

type draft =
  { text : string
  ; runtime : string
  ; input_tokens : int option
  ; output_tokens : int option
  }

type phase = (draft, string, string) Laws.phase
type outcome = (draft, string, string) Laws.outcome

type resource
val same_resource : resource -> resource -> bool
val resource : input -> resource
val owned : trace:string -> uid:string option -> input -> bool
val scope : input -> Laws.scope
val thought_id : keeper:string -> trace:string -> turn:string -> call:string -> string
val panel_id : keeper:string -> event:string -> string
(** A webhook is already a unique occurrence. A restart or a new lifetime
    under the same name must not submit it a second time. The original
    trace still owns the snapshot and result. *)

val dialogue_id : keeper:string -> operation:string -> string
(** One native event retains this id across changes of lifetime or policy. *)

val id : input -> string
(** Stable across replays of the original invocation. A changed payload
    under that identity is a conflict. *)

val invitation_to_json : invitation -> Yojson.Safe.t
val invitation_of_json : Yojson.Safe.t -> (invitation, string) result
val input_to_json : input -> Yojson.Safe.t
val input_of_json : Yojson.Safe.t -> (input, string) result
val draft_to_json : draft -> Yojson.Safe.t
val draft_of_json : Yojson.Safe.t -> (draft, string) result
val result_to_json : outcome -> Yojson.Safe.t
val phase_name : phase -> string
val digest : Yojson.Safe.t -> string

val pocket :
  input -> sequence:int64 -> basis:string option -> outcome -> Yojson.Safe.t
(** Projection for the owner. A pocket never copies the private context or
    persona, and carries no instructions to automatically apply a proposal. *)

val previous_pocket :
  target:input -> input -> sequence:int64 -> basis:string option -> outcome -> Yojson.Safe.t
(** For the auto-attached predecessor only. An expired basis, unavailable
    snapshot or changed task yields an opaque reference, never the old value. *)
