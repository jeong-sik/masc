(** What a Keeper keeps in long-term memory
    (RFC a-keeper-keeps-knowledge-until-its-source-ends §3.1-§3.4).

    Functions extracted from their proofs ([proofs/keeper_knowledge]) decide
    what an answer changes, what a turn receives and whether a store holds
    together. They name people, sources and rows by number and know an item's
    words only by their length. This module gives them the numbers and puts
    the names and the words back.

    A person's name here is an id that nobody else has, not a display name. *)

(** One line of words: not blank, no line break. *)
type text = private string

val text : string -> (text, string) result

type kind =
  | Constraint
  | Preference
  | Decision
  | Lesson
  | Commitment

(** Which turns may receive an item. *)
type scope =
  | Keeper_wide
  | Actor of string (** Only a turn that this person alone hears. *)

type source =
  | Task of string
  | Goal of string

type binding =
  | Standing
  | Until_ends of source

(** One row that a question showed, by its name. *)
type evidence =
  { row : string
  ; private_to : string option
  (** The one person, not the Keeper's owner, who alone saw the row. *)
  }

type status =
  | Active
  | Superseded of int * int (** The item that took over, and the answer. *)
  | Retracted of int (** The answer. *)

type item =
  { id : int
  ; kind : kind
  ; scope : scope
  ; binding : binding
  ; text : text
  ; evidence : evidence list
  ; status : status
  }

type store =
  { next_id : int
  ; answers : int (** How many were committed. They are numbered from 0. *)
  ; read_to : int (** Where in the turn log reading stands. *)
  ; items : item list (** By [id]. An item that ended stays. *)
  }

val empty : store

(** An item as a turn receives it. Its bytes are what [capacity] and [room]
    count. *)
val line : text -> string

type question =
  { shown : int list (** The items it showed. *)
  ; rows : evidence list (** The rows it showed, each once. *)
  ; upto : int (** Where reading stands once it is answered. *)
  }

(** [cites] names rows of the question. *)
type operation =
  | Create of
      { kind : kind
      ; scope : scope
      ; binding : binding
      ; text : text
      ; cites : string list
      }
  | Confirm of
      { item : int
      ; cites : string list
      }
  | Revise of
      { item : int
      ; text : text
      ; cites : string list
      }
  | Merge of
      { items : int list
      ; kind : kind
      ; scope : scope
      ; binding : binding
      ; text : text
      ; cites : string list
      }
  | Retract of { item : int }

val operation_to_yojson : operation -> Yojson.Safe.t
val operation_of_yojson : Yojson.Safe.t -> (operation, string) result

(** What the store that owns a source says about it now. *)
type source_state =
  | Open
  | Ended
  | Unreadable

type refusal =
  | Not_shown of int
  | Unknown of int
  | Not_active of int
  | Source_ended of int
  | Source_unreadable of int
  | No_evidence
  | Evidence_outside_question
  | Wider_than_question
  | Binding_ended
  | Binding_unreadable
  | Core_full

(** The store after an answer, or why each refused operation was refused, by
    its place in the answer. An answer with a refused operation changes
    nothing.

    [capacity] is how many bytes the standing constraints and preferences of
    one scope may take. [source_state] gives a source one state throughout
    the call. *)
val commit
  :  capacity:(scope -> int)
  -> source_state:(source -> source_state)
  -> question
  -> store
  -> operation list
  -> (store, (int * refusal) list) result

(** Whether an item is active and its source has not ended. A source that
    cannot be read has not. *)
val in_effect : source_state:(source -> source_state) -> item -> bool

type audience =
  | Shared
  | Alone_with of string (** This person alone hears the turn. *)

type turn =
  { heard_by : audience
  ; works : source list (** The Tasks and Goals it works on. *)
  }

(** What a turn receives, out of the items that are in effect and that its
    audience may hear: every standing constraint and preference, then each
    item that still fits in [room] bytes, first those bound to what the turn
    works on and then the others in the order of [ranked]. *)
val recall
  :  source_state:(source -> source_state)
  -> turn
  -> store
  -> ranked:int list
  -> room:int
  -> item list

(** Whether the items hold together: each successor is a newer item of the
    store, and each active item has evidence that its scope may hold. *)
val valid : store -> bool
