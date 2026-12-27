(** One question to the engine and its answer, a line of JSON each. Which
    questions there are is for {!Design_studio_protocol} and
    {!Design_studio_lift} to say. *)

type 'a question

(** What the engine needs for its answer. *)
type kind =
  | Greeting  (** It starts, and its browser. *)
  | Reading  (** Texts, and what it measured before. *)
  | Fetching  (** The network. *)
  | Drawing  (** The browser, which does one thing at a time. *)

val question : kind -> string -> (string * Yojson.Safe.t) list -> 'a Argument_shape.t -> 'a question
(** The word for what is asked, its fields, and what the answer to it is. *)

val kind : 'a question -> kind

val text : 'a question -> string
(** Without the number that it is sent under: two that are equal ask the same. *)

val line : id:int -> 'a question -> string

(** {1 Answers} *)

type why =
  | Bad_question
  | Unreadable
  | Not_applied
  | Unsettled
  | No_browser
  | Browser_ended
  | Too_heavy
  | No_place
  | Bytes_differ
  | Fault  (** Something in the engine is wrong. *)

type no = { why : why; say : string list  (** For whoever asked, a line each. *) }

val no : no Argument_shape.t

val answer : string -> (int * (Yojson.Safe.t, Yojson.Safe.t) result, string) result
(** One line of the engine, with the number of its question: an answer, or a
    refusal. *)

val read : 'a question -> Yojson.Safe.t -> ('a, string) result
(** [Error] when it is not what this question is answered with. *)

val refusal : Yojson.Safe.t -> (no, string) result
