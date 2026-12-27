(** What a Mermaid source says, before anything decides where it is drawn. *)

type direction =
  | Top_down
  | Bottom_up
  | Left_right
  | Right_left

type shape =
  | Rect  (** [id[label]]; a [\<br/>] in the label starts a new row *)
  | Round  (** [id(label)]; a [\<br/>] in the label starts a new row *)
  | Diamond  (** [id{label}]; drawn as a box whose label wears ⟨ ⟩ *)
  | Hexagon  (** [id{{label}}]; drawn with slanted corners and pointed sides *)
  | Asymmetric  (** [id>label]] *)
  | Database  (** [id[(label)]]; drawn as a cylinder box with ╓ ╖ ╙ ╜ corners and ║ sides *)
  | Subroutine  (** [id[[label]]]; drawn as a double-line box with ╔ ╗ ╚ ╝ corners and ║ ═ borders *)
  | Stadium  (** [id([label])]; drawn with rounded ends *)
  | Circle  (** [id((label))]; approximated by a three-row elliptical outline *)
  | Bar  (** a state diagram's [<<fork>>] or [<<join>>]; a thick line across the flow *)

(** Where a state diagram's [[*]] was written: at the top of the diagram, or
    inside the composite state of that id. Each has a start and an end of
    its own. *)
type scope =
  | Top_level
  | Inside of string

(** What names a node. A state diagram's [[*]] names no state: it is where
    its scope starts on the left of a transition, and where it ends on the
    right. Those are nodes of their own, and none of them can meet a state
    the source named. *)
type node_id =
  | Named of string  (** an id the source wrote *)
  | Initial of scope  (** [[*] --> X] *)
  | Final of scope  (** [X --> [*]] *)

type node = {
  id : node_id;
  label : string;
    (** A [Rect] or [Round] node keeps each [\<br/>] of its label as ['\n']
        and is drawn one row per line. Every other shape, and an edge,
        takes the break as a space and draws one row. *)
  shape : shape;
}

type line_style =
  | Solid
  | Dotted
  | Thick

type edge = {
  from_id : node_id;
  to_id : node_id;
  directed : bool;  (** [-->] against [---] *)
  style : line_style;
  label : string option;
}

(** A [subgraph … end]. Its members are laid out on their own and the
    drawing is placed in the enclosing scope as one item, which makes a
    nested subgraph the same thing one level down. An edge may name a
    subgraph, and then it joins the box; an edge with one end inside a
    subgraph and the other outside it is refused, because the box would be
    drawn around a member the line already left.

    [group_direction] is a [direction] statement inside the subgraph.
    Mermaid ignores one at the top level, where the header has already
    said which way the diagram reads, and so do we. *)
type group = {
  group_id : string;
  group_label : string;  (** the title on the box, [group_id] when untitled *)
  group_direction : direction option;
  group_nodes : node_id list;  (** ids declared directly inside, source order *)
  group_children : group list;
}

type graph = {
  direction : direction;
  nodes : node list;  (** every node of the diagram, in order of first appearance *)
  edges : edge list;  (** in source order, one per source-target pair *)
  groups : group list;  (** the subgraphs at the top level, source order *)
}

type head =
  | Head_arrow  (** [->], [->>], [-)] and their dotted forms *)
  | Head_cross  (** [-x], [--x] *)

(** One thing that happens in a sequence diagram. Participants are named by
    their place in {!sequence.participants}. *)
type sequence_event =
  | Message of {
      m_from : int;
      m_to : int;
      m_text : string;
      m_style : line_style;  (** [Solid] or [Dotted]; a message is never [Thick] *)
      m_head : head;
    }
  | Note of {
      n_first : int;  (** the leftmost participant the note sits over *)
      n_last : int;  (** the rightmost one *)
      n_text : string;
    }
  | Block of block

(** [loop], [alt], [opt], [par], [critical], [break] or [rect], up to its
    [end]. An [else], [and] or [option] line starts another section of it. *)
and block = {
  opening : section;
  more : section list;
}

and section = {
  s_word : string;  (** the keyword as written: [loop], [else], … *)
  s_label : string;
  s_events : sequence_event list;
}

(** A diagram participant. *)
type participant = {
  pid : string;
  alias : string;  (** what the box says *)
}

(** A sequence diagram: participants across the top, one lifeline each,
    messages between them in source order. [participant X as Label] names
    the box; a participant first seen in a message is enrolled there. *)
type sequence = {
  participants : participant list;  (** in order of first appearance *)
  events : sequence_event list;
}

type diagram =
  | Graph of graph
  | Sequence of sequence

(** Why a source has no drawing. *)
type failure =
  | Unsupported of string
      (** the diagram's first word: [classDiagram], [gantt], …, or what in a
          diagram this renderer has no drawing for *)
  | Parse_error of {
      line : int;  (** 1-based, in the source as given *)
      what : string;
    }
  | Too_wide of {
      cells : int;
      cols : int;
      turning_it_fits : direction option;
    }
      (** the drawing needs [cells] columns and the caller has [cols].

          [turning_it_fits] is the direction the same graph does fit in, when
          there is one. A chain drawn across the pane can need several times
          the columns it needs rows drawn down it, and the reader can only act
          on that if the refusal says so. [None] when the other axis is no
          better, and always [None] for a sequence diagram, which has one
          shape. Nothing is redrawn: which way a graph reads is the author's. *)

(* How a state diagram's source writes a start or an end. *)
let pseudo_state_mark = "[*]"

(** What a message calls a node: the id the source wrote, or the [[*]] that
    stood for a start or an end. *)
let node_id_text = function
  | Named id -> id
  | Initial _ | Final _ -> pseudo_state_mark

(** The header word for a direction, so a message can name one as the source
    writes it. [TD] for {!Top_down}, which a header may also spell [TB]. *)
let direction_word = function
  | Top_down -> "TD"
  | Bottom_up -> "BT"
  | Left_right -> "LR"
  | Right_left -> "RL"
