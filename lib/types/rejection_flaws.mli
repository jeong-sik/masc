(** The flaws a rejection names (RFC
    a-production-template-brings-qualified-desks-and-typed-checks D5).

    A flaw is a short id and one line on what is wrong. A list names at least
    one flaw and each id once. An id has no whitespace at either end, so two
    ids that read the same are the same string, and ids are compared as
    written. *)

type flaw =
  { id : string
  ; description : string
  }
[@@deriving show, eq]

(** A list that holds at least one flaw, each id once. *)
type t

(** Why flaws do not make a list. *)
type refusal =
  | No_flaws
  | Blank_id
  | Padded_id of string  (** The id, which starts or ends with whitespace. *)
  | Blank_description of string  (** The flaw's id. *)
  | Repeated_id of string

val of_list : flaw list -> (t, refusal) result
val of_items : flaw Failure_progress_laws.items -> (t, refusal) result
val refusal_to_string : refusal -> string

(** In the order they were named. *)
val to_list : t -> flaw list

(** The list as the extracted progress laws read it. *)
val items : t -> flaw Failure_progress_laws.items

val id : flaw -> string
val ids : t -> string list

(** [t] with each flaw that [by] names again carrying [by]'s description. The
    ids and their order stay [t]'s. *)
val redescribe : t -> by:t -> t

(** A JSON list of objects with exactly [id] and [description]. The reader
    refuses any other shape, and a list {!of_list} refuses. *)
val to_yojson : t -> Yojson.Safe.t

(** One flaw as {!to_yojson} writes it. *)
val flaw_to_yojson : flaw -> Yojson.Safe.t

val of_yojson : Yojson.Safe.t -> (t, string) result
val pp : Format.formatter -> t -> unit
val show : t -> string
val equal : t -> t -> bool
