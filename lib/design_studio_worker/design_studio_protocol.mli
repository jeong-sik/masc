(** What the worker asks the engine and what the engine answers, as
    [tools/design/src/protocol.ts] has it: one JSON object a line, each way. The
    engine measures and never decides. Bytes are named by their SHA-256 and lie
    in the folders that both know. *)

module Foundation = Design_studio_foundation
module Laws = Design_records_laws
module Loss = Design_studio_loss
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

type spot = { frame : string; x : float; y : float; width : float; height : float }
(** Where an element lies at one of the sizes, in px of the page. *)

type shown = {
  frame : string;
  width : int;
  height : int;
  picture : string;
  glance : string;  (** The picture at a size that a model reads. *)
  outline : string;
  facts : string;
}

type habit = {
  key : string;
  say : string;  (** It reads on after "it has": [a cream ground]. *)
}

type reading = {
  value : Laws.share;
  say : string;
  meant : string option;
  spots : spot list;
      (** Where it breaks what every design promises, unless somebody meant it so. A
          size that nobody asked for can be among them, and has no picture. None
          for the page as a whole. *)
}

type bound = {
  promise : string;
  house : string option;
      (** What the engine calls it when every design promises it, and no line of a
          foundation says so. *)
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
  habits : habit list;  (** Looks that can be counted among designs. *)
  usual : string option;  (** Those that many pages have when a model draws them, in a line. *)
  whole : bool;  (** False when something was missing that can come later, such as a font. *)
}

val drawn : drawn Argument_shape.t

val draw : draft -> frames:string list -> brief:string -> (drawn * Yojson.Safe.t) question
(** With the answer as it was sent, to be kept. *)

type changed = {
  key : string;
  because : string list;
  line : string;
  was : spot list;  (** Where it is seen in the drawing before. *)
  is : spot list;  (** And in this one. What only followed has no place in either. *)
}

type difference = { changed : changed list; same : string list }

val differ : before:string list -> after:string list -> marks:(string * string) list option -> difference question
(** Of the facts of the frames that both were drawn at. *)

val page_itself : string
(** What a change goes back to in a page that was typed anew. No name of a
    foundation looks like it. *)

val place : facts:string -> x:int -> y:int -> (string option * string) question
(** The mark of the element that lies there, and what to say of it. *)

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

val from_far : (string * string * picture) list -> picture question
(** Whole drafts by their label and frame, each twice: what a screen shows of
    it, small, and the same blurred until only its masses are left. *)

(** What a sheet of a fixed size is printed for, in the words of whoever asks:
    how large the paper or the picture is, and how much is cut off around it. *)
type print = { size : string option; bleed : string option }

val carry :
  draft -> drawn -> name:string -> version:string -> story:string list -> print:print option -> string question
(** Packs a draft and its drawing into the files of a release, with the story in
    it, a line each. The answer names one tar, which lies where drawings lie. *)

(** {1 What was made elsewhere} *)

type source =
  | Page
  | Css  (** Its custom properties. *)
  | Tokens  (** Design tokens, as JSON. *)
  | Tailwind  (** The theme in a style sheet. *)
  | Design_md

val source_text : source -> string
val sources : (string * source) list
val source : source Argument_shape.t

type lifted = {
  foundation : string;  (** Its text. *)
  sheet : string option;
      (** The page again, with names of the foundation in the place of its values. A
          {!Page} has one. *)
  told : string list;
      (** What was found and what was not, in lines that find room in one answer. *)
  lost : Loss.t list;  (** All that did not come along as it was. *)
}

val lift : source -> bytes:string -> name:string -> lang:string -> lifted question
(** Reads a foundation with this name off these bytes. It fetches nothing. *)

val colours : bytes:string -> string list question
(** Those of a picture that could be the paper, the ink or the accent of a
    foundation, a line each. What they are for, a picture does not say. *)
