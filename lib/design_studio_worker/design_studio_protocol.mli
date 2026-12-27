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

type frame = {
  called : string;  (** As a drawing names it, such as [menu 390 dark]. *)
  size : string;  (** The same without the name of a page. *)
}

val frames : string list -> frame list question

val page_files : sheet:string -> parts:Words.part list -> string list question
(** What the pages of a sheet are called when they go out, such as [menu.html].
    None for a blank one. *)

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

(** One page alone, with its fonts and pictures inside. *)
type page = {
  name : string option;  (** [None] for a sheet that names no pages: it is one. *)
  html : string;
}

type shown = {
  frame : string;
  page : string option;  (** The one that it shows. [None] for all of them beside each other, or for the only one. *)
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
  pages : page list;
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

val inspection : Yojson.Safe.t Argument_shape.t
val inspect : facts:string -> x:int -> y:int -> Yojson.Safe.t question
(** The measured boxes from the outside to the element a pin would name. *)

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

val carry : draft -> drawn -> name:string -> version:string -> story:string list -> string question
(** Packs a draft and its drawing into the files of a release, with the story in
    it, a line each. The answer names one tar, which lies where drawings lie. *)
