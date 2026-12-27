open Result.Syntax
include Mermaid_ast

let parse = Mermaid_grammar.parse

(* The other axis. A graph laid across the pane is laid down it instead, and
   a graph laid down it across. *)
let turned = function
  | Left_right | Right_left -> Top_down
  | Top_down | Bottom_up -> Left_right

(* A graph that does not fit says whether it would have along the other axis.
   One extra layout, on the refusal path only. *)
let render_graph ~cols graph =
  match Mermaid_graph.render ~cols graph with
  | Error (Too_wide { cells; cols; turning_it_fits = _ }) ->
      let direction = turned graph.direction in
      let turning_it_fits =
        match Mermaid_graph.render ~cols { graph with direction } with
        | Ok _ -> Some direction
        | Error (Too_wide _ | Unsupported _ | Parse_error _) -> None
      in
      Error (Too_wide { cells; cols; turning_it_fits })
  | (Ok _ | Error (Unsupported _ | Parse_error _)) as answer -> answer

let render ~cols text =
  let* diagram = parse text in
  match diagram with
  | Graph graph -> render_graph ~cols graph
  | Sequence sequence -> Mermaid_sequence.render ~cols sequence

let render_adaptive ~cols text =
  let* diagram = parse text in
  match diagram with
  | Graph ({ direction = Left_right | Right_left; _ } as graph) -> (
      match Mermaid_graph.render ~cols graph with
      | Error (Too_wide _ as across) -> (
          match Mermaid_graph.render ~cols { graph with direction = Top_down } with
          | (Ok _ | Error (Too_wide _)) as down -> down
          | Error (Unsupported _ | Parse_error _) -> Error across)
      | (Ok _ | Error (Unsupported _ | Parse_error _)) as answer -> answer)
  | Graph ({ direction = Top_down | Bottom_up; _ } as graph) -> render_graph ~cols graph
  | Sequence sequence -> Mermaid_sequence.render ~cols sequence
