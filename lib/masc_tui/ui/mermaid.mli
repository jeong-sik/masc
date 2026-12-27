(** Mermaid diagrams drawn as text.

    A keeper writes ```` ```mermaid ```` fences into chat and posts, and the
    dashboard draws them in a browser. The TUI has no browser and starts no
    process, so this module reads the source and lays it out itself: nodes
    become boxes, edges become box-drawing lines with a one-cell head, and
    the whole comes back as rows the chat and the Code surface place like
    any other fenced block.

    What is drawn is a closed set. [graph] and [flowchart] in the four
    directions, with rectangular, rounded, diamond, hexagonal, asymmetric,
    cylindrical, subroutine, stadium and circle nodes; solid, dotted and
    thick edges; edge labels in both spellings, chains and [&] groups.
    [stateDiagram] and [stateDiagram-v2] in the four directions, with rounded
    state boxes, initial and terminal [[*]] pseudo-states, [-->] transitions
    and their labels, state descriptions, [<<choice>>] states drawn as a
    diamond, and composite states drawn as titled boxes around their members.
    A [[*]] inside a composite state is that state's own start or end. A
    composite state may open on an id the source named before, and the box
    is then that state; a state named inside several composite states is
    drawn in the last of them, which is where Mermaid places it. A
    composite state that this would put inside itself is refused.
    [<<fork>>] and [<<join>>] states are drawn as a thick bar across the
    flow, without their id, as Mermaid draws them. A state id is
    one token of letters, digits, [_] or non-ASCII text. A [note left of] or
    [note right of] a state, on one line or running to [end note], is read
    but its text is not drawn.
    [subgraph] blocks are drawn as titled bounding boxes around their
    members; [classDef], [class], [style] and [click] statements, and
    [linkStyle] in a flowchart, are accepted and do not change the text
    canvas.
    [sequenceDiagram] draws participants, lifelines, messages with their
    text, notes, and the blocks that frame them: [loop], [alt], [opt],
    [par], [critical], [break] and [rect]. A [box] only groups participants
    in a browser, so what it holds is drawn without a frame. [autonumber],
    [activate], [deactivate] and [title] are accepted and change nothing.

    A diagram of any other kind, or a line this grammar cannot read, comes
    back as a {!failure} naming the kind or the line, and the caller shows
    the source under that name. Nothing is guessed. Same source, same width:
    same bytes. Width is measured in display cells.

    {!Mermaid_grammar} reads the source into {!Mermaid_ast}.
    {!Mermaid_graph} and {!Mermaid_sequence} each draw one kind of diagram
    on a {!Mermaid_canvas}. *)

include module type of struct
  include Mermaid_ast
end

val parse : string -> (diagram, failure) result
(** The source of one fence, without the fence markers. Blank lines and
    [%%] comment lines are skipped; [;] separates statements on one line of
    a graph. *)

val render : cols:int -> string -> (string list, failure) result
(** {!parse}, then lay out and draw. Each row is at most [cols] cells and
    carries no trailing spaces; rows are not padded. *)

val render_adaptive : cols:int -> string -> (string list, failure) result
(** Like {!render}, but when a horizontal graph ([Left_right] or [Right_left])
    fails with {!Too_wide}, automatically retries vertically in {!Top_down}
    orientation before returning a failure. *)
