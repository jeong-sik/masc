(** What the worker asks the engine and what the engine answers, as
    [tools/design/src/protocol.ts] has it: one JSON object a line, each way. The
    engine measures and never decides. Bytes are named by their SHA-256 and lie
    in the folders that both know. *)

module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Words = Design_studio_words

type 'a question

(** What the engine needs for its answer. *)
type kind =
  | Greeting  (** It starts, and its browser. *)
  | Reading  (** Texts, and what it measured before. *)
  | Fetching  (** The network. *)
  | Drawing  (** The browser, which does one thing at a time. *)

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

val answer : string -> (int * (Yojson.Safe.t, Yojson.Safe.t) result, string) result
(** One line of the engine, with the number of its question: an answer, or a
    refusal. *)

val read : 'a question -> Yojson.Safe.t -> ('a, string) result
(** [Error] when it is not what this question is answered with. *)

val refusal : Yojson.Safe.t -> (no, string) result

(** {1 Texts} *)

type hello = {
  engine : string;  (** The hash of its code and data. *)
  browser : (string, no) result;  (** Its version or the refusal that stopped it from starting. *)
}

val hello : kept:string -> drawn:string -> fonts:string -> browser:string option -> hello question
(** The first question to every run. [browser] is a program that the operator named. *)

val foundation : string -> Foundation.t question
val changes : string -> known:Foundation.line list -> Foundation.change list question

val frames : string list -> string list question
(** Each as a drawing names it. *)

val element : sheet:string -> parts:Words.part list -> string -> (string * string option) question
(** The markup of the element with this mark, and the part whose markup it is. *)

type where = Before | After | First | Last

type edit =
  | Swap of { inside : string option; old : string; new_ : string }
      (** Exact text that stands once in an element, in a part or in the whole sheet. *)
  | Put of { markup : string; where : where; beside : string }
  | Move of { mark : string; where : where; beside : string }
  | Remove of string

val where_text : where -> string

type edited = {
  sheet : string;  (** The text itself. *)
  parts : (string * string) list;
  marks : (string * string) list;  (** The elements that are still there, before and after. *)
  touched : string list;
}

val edit : sheet:string -> parts:Words.part list -> edit list -> edited question
(** Without an edit the texts come back, and each mark stands for itself. *)

(** {1 Drawings} *)

type draft = { words : Words.t; order : string list }

val fonts : draft -> unit question
(** Brings its fonts into the folder. No other question reaches the network. The
    drawing says which ones did not come, and why. *)

type shown = {
  frame : string;
  width : int;
  height : int;
  picture : string;
  glance : string;  (** The picture at a size that a model reads. *)
  outline : string;
  facts : string;
}

type reading = { value : Laws.share; say : string; meant : string option }

type bound = {
  promise : string;
  house : bool;  (** Every design promises it, and no line of a foundation says so. *)
  low : Laws.share option;
  high : Laws.share option;
  readings : reading list;  (** The worst first. *)
}

type drawn = {
  page : string;
  shown : shown list;
  bounds : bound list;
  lacking : string list;
  notes : string list;
  whole : bool;  (** False when something was missing that can come later, such as a font. *)
}

val drawn : drawn Argument_shape.t

val draw : draft -> frames:string list -> brief:string -> (drawn * Yojson.Safe.t) question
(** With the answer as it was sent, to be kept. *)

type changed = { key : string; because : string list; line : string }
type difference = { changed : changed list; same : string list }

val differ : before:string list -> after:string list -> marks:(string * string) list option -> difference question
(** Of the facts of the frames that both were drawn at. *)

val place : facts:string -> x:int -> y:int -> (string option * string) question
(** The mark of the element that lies there, and what to say of it. *)

type picture = {
  bytes : string;
  across : int;
  down : int;
  says : string list;  (** What is on it, a line each. *)
}

val look : draft -> frame:string -> at:string option -> scale:int -> picture question
val beside : (string * picture) list -> picture question
(** Each under its label. *)
