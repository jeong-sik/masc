(** What the worker asks the engine and what the engine answers, as
    [tools/design/src/protocol.ts] has it: one JSON object a line, each way. The
    engine measures and never decides. Bytes are named by their SHA-256 and lie
    in the folders that both know. *)

module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Words = Design_studio_words

include module type of struct include Design_studio_wire end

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

(** The screens from so many px on, and those below so many. *)
type widths = { from : int option; below : int option }

type edit =
  | Swap of { inside : string option; old : string; new_ : string }
      (** Exact text that stands once in an element, in a part or in the whole sheet. *)
  | Put of { markup : string; where : where; beside : string }
  | Move of { mark : string; where : where; beside : string }
  | Remove of string
  | Give of { given : Yojson.Safe.t; mark : string; facts : string; every : bool; only : widths option }
      (** What a person gave an element by hand: [Given] in [protocol.ts]. The engine alone reads it, and refuses what it
          does not know. [facts] are those of the drawing that the person had before them. With [every], the part that
          stands there has it at all of its places. Without [only], it holds on every screen. *)

val where_text : where -> string

type edited = {
  sheet : string;  (** The text itself. *)
  parts : (string * string) list;
  marks : (string * string) list;  (** The elements that are still there, before and after. *)
  touched : string list;
}

val edit :
  sheet:string -> parts:Words.part list -> decided:(Foundation.t * string list) option -> edit list -> edited question
(** Without an edit the texts come back, and each mark stands for itself.
    [decided] is the foundation of the page, with its names in order. By it a
    refusal finds the text that an edit writes with a value, such as 18px, and
    the page with the name of that value. *)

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

(** An element by its mark: what to say of it, and where it lies in CSS pixels of the page. *)
type named = { say : string; x : float; y : float; width : float; height : float }

val named : facts:string -> string -> named question
(** Refused with [No_place] where the drawing has none. *)

val measurements : (string list * Yojson.Safe.t) Argument_shape.t
val measured : facts:string -> (string list * Yojson.Safe.t) question
(** The marks of all that was measured in a drawing, in the order of the page, and the answer as it was sent, for
    whoever points at it. *)

val trial : Yojson.Safe.t Argument_shape.t
val tried : draft -> frame:string -> facts:string -> edit list -> Yojson.Safe.t question
(** What the page comes to at this frame with these edits: its picture, and what was measured in it. Each element has
    the mark that it has in the draft. [facts] are those of the draft at this frame. Nothing but the picture is kept. *)

type picture = {
  bytes : string;
  across : int;
  down : int;
  says : string list;  (** What is on it, a line each. *)
}

type state = Hover | Focus | Pressed | Open | Checked | Disabled | Wrong

(** Content that whoever drew the page did not think of: other texts, no rows or
    more of them, letters twice as large. *)
type stress = Long | Short | Empty | Many | Large

(** What can happen to an element or to a whole page. *)
type change =
  | Into of state
  | With of stress

type how =
  | At_rest
  | Changed of change
      (** The element, or else the page: for a state one element of each kind on it, each seen at rest, too. *)
  | At_moments of int list  (** In ms after the page has opened. *)
  | In_cases of (change * string option) list
      (** Each beside the drawing at rest. With the element that it happens to, or without one to all that is shown. *)

val state_text : state -> string
val stress_text : stress -> string

val look : draft -> frame:string -> at:string option -> scale:int -> how -> picture question
(** Refused with [No_place] where nothing on the page can be seen so. *)

val beside : (string * picture) list -> picture question
(** Each under its label. *)

val carry : draft -> drawn -> name:string -> version:string option -> story:string list -> string question
(** Packs a draft and its drawing into the files for whoever builds with it, with
    the story in it, a line each. Only those of a release have a version. The
    answer names one tar, which lies where drawings lie. *)
