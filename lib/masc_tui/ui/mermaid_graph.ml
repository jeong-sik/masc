open Result.Syntax
open Mermaid_ast
module Canvas = Mermaid_canvas
module Layers = Mermaid_layers
module Placement = Mermaid_placement

let display_width = Masc_tui_term.Grapheme.display_width

let refused what = Error (Unsupported what)

(* A scope that is already drawn. *)
type drawing = {
  rows : string list;
  width : int;
  height : int;
}

type box =
  | Node of node
  | Subgraph of {
      title : string;
      drawing : drawing;
    }

(* ── Sizes ─────────────────────────────────────────────────────────────── *)

let border = 2 (* a cell on each side *)
let inset = 2 (* from the edge of a box to its text: the border and a space *)

(* A fork or a join is a bar across the flow. Mermaid draws it 70 by 10
   pixels with its label cleared (forkJoin.ts): one cell thick here, so
   seven cells long, in whichever axis crosses the flow. *)
let bar = { Placement.along = 1; across = 7 }

(* The rows a node says, each as the parts that stand side by side. The
   grammar keeps a line break of a box label as a newline, and only boxes
   have more than one row. A bar says nothing. *)
let label_rows node =
  match node.shape with
  | Rect | Round -> List.map (fun line -> [ line ]) (String.split_on_char '\n' node.label)
  | Diamond -> [ [ "⟨"; node.label; "⟩" ] ]
  | Hexagon -> [ [ " "; node.label; " " ] ]
  | Asymmetric | Database | Subroutine | Stadium | Circle -> [ [ node.label ] ]
  | Bar -> []

let title_parts title = [ " "; title; " " ]

let parts_width parts = display_width (String.concat "" parts)

let size_of axis box =
  let lying ~width ~height =
    match axis with
    | Placement.Rows -> { Placement.along = height; across = width }
    | Placement.Columns -> { Placement.along = width; across = height }
  in
  match box with
  | Node node -> (
      match label_rows node with
      | [] -> bar
      | rows ->
          let widest =
            List.fold_left (fun widest row -> Int.max widest (parts_width row)) 0 rows
          in
          lying ~width:(widest + (2 * inset)) ~height:(List.length rows + border))
  | Subgraph { title; drawing } ->
      (* The title rides the top edge, with a piece of that edge at each end. *)
      lying
        ~width:
          (Int.max (drawing.width + border) (parts_width (title_parts title) + (2 * inset)))
        ~height:(drawing.height + border)

(* ── Scopes ────────────────────────────────────────────────────────────── *)

(* What an id names, seen from one scope. *)
type owner =
  | Itself of int  (* the box at this position *)
  | Within of int  (* something drawn inside the subgraph at this one *)

(* Every id drawn inside a subgraph. *)
let rec ids_within group =
  group.group_nodes
  @ List.concat_map
      (fun child -> Named child.group_id :: ids_within child)
      group.group_children

(* The boxes of a scope are its own nodes and then its subgraphs, each in
   source order, which is what the layout breaks ties on. *)
let owners ~nodes ~groups =
  let owners = Hashtbl.create 16 in
  List.iteri (fun k node -> Hashtbl.replace owners node.id (Itself k)) nodes;
  let first_group = List.length nodes in
  List.iteri
    (fun k group ->
      let box = first_group + k in
      List.iter (fun id -> Hashtbl.replace owners id (Within box)) (ids_within group);
      Hashtbl.replace owners (Named group.group_id) (Itself box))
    groups;
  owners

(* Where an edge is drawn. *)
type home =
  | Here of Layers.link
  | Inside_box of int * edge

(* An edge either joins two boxes of this scope, or lives entirely inside
   one subgraph and belongs to that scope instead. An edge with one end
   inside a subgraph and the other outside has no drawing here: the box is
   the item, and a line to a member would have to cross a border the box
   owns. Naming the subgraph on that side draws the link between boxes. *)
let home_of owners edge =
  let owner id ~role =
    match Hashtbl.find_opt owners id with
    | Some owner -> Ok owner
    | None ->
        refused (Printf.sprintf "an edge %s a node no statement declared: %s" role (node_id_text id))
  in
  let* from_owner = owner edge.from_id ~role:"from" in
  let* to_owner = owner edge.to_id ~role:"to" in
  match (from_owner, to_owner) with
  | Itself from_box, Itself to_box when from_box = to_box ->
      refused (Printf.sprintf "an edge from %s to itself" (node_id_text edge.from_id))
  | Itself from_box, Itself to_box -> Ok (Here { from_box; to_box; edge })
  | Within one, Within other when one = other -> Ok (Inside_box (one, edge))
  | Within _, (Itself _ | Within _) | Itself _, Within _ ->
      refused
        (Printf.sprintf "an edge that crosses a subgraph boundary, %s to %s"
           (node_id_text edge.from_id) (node_id_text edge.to_id))

(* ── Drawing ───────────────────────────────────────────────────────────── *)

let axis_of = function
  | Top_down | Bottom_up -> Placement.Rows
  | Left_right | Right_left -> Placement.Columns

(* The rows and columns a placement takes. *)
let sides direction ({ along; across } : Placement.spot) =
  match axis_of direction with
  | Placement.Rows -> (along, across)
  | Placement.Columns -> (across, along)

(* The two directions that read against an axis count from its far end. *)
let cell_of direction ~(size : Placement.spot) ({ along; across } : Placement.spot) =
  match direction with
  | Top_down -> (along, across)
  | Bottom_up -> (size.along - 1 - along, across)
  | Left_right -> (across, along)
  | Right_left -> (across, size.along - 1 - along)

let head_glyph direction ~with_the_flow =
  match (direction, with_the_flow) with
  | Top_down, true | Bottom_up, false -> "v"
  | Top_down, false | Bottom_up, true -> "^"
  | Left_right, true | Right_left, false -> ">"
  | Left_right, false | Right_left, true -> "<"

let draw_node canvas node ({ top; left; bottom; right } as edges : Canvas.box) =
  let frame ?(rounded = false) stroke =
    Canvas.frame canvas stroke ~rounded edges;
    List.iteri
      (fun k parts -> Canvas.text canvas (top + 1 + k, left + inset) parts)
      (label_rows node)
  in
  let middle = (top + bottom) / 2 in
  let on_left (above, beside, below) =
    Canvas.glyph canvas (top, left) above;
    Canvas.glyph canvas (middle, left) beside;
    Canvas.glyph canvas (bottom, left) below
  and on_right (above, beside, below) =
    Canvas.glyph canvas (top, right) above;
    Canvas.glyph canvas (middle, right) beside;
    Canvas.glyph canvas (bottom, right) below
  in
  match node.shape with
  (* The stroke a thick edge uses, so edges meet it as they meet a border. *)
  | Bar -> Canvas.line canvas (Plain Thick) (top, left) (bottom, right)
  | Rect | Diamond -> frame (Plain Solid)
  | Round -> frame (Plain Solid) ~rounded:true
  | Subroutine -> frame Double
  | Database -> frame Cylinder
  | Stadium ->
      frame (Plain Solid) ~rounded:true;
      Canvas.glyph canvas (middle, left) "(";
      Canvas.glyph canvas (middle, right) ")"
  | Circle ->
      frame (Plain Solid);
      on_left ("/", "(", "\\");
      on_right ("\\", ")", "/")
  | Hexagon ->
      frame (Plain Solid);
      on_left ("/", "‹", "\\");
      on_right ("\\", "›", "/")
  | Asymmetric ->
      frame (Plain Solid);
      on_left ("\\", "›", "/")

let draw_box canvas (edges : Canvas.box) = function
  | Node node -> draw_node canvas node edges
  | Subgraph { title; drawing } ->
      Canvas.frame canvas (Plain Solid) ~rounded:false edges;
      Canvas.text canvas (edges.top, edges.left + inset) (title_parts title);
      List.iteri
        (fun k row -> Canvas.text canvas (edges.top + 1 + k, edges.left + 1) [ row ])
        drawing.rows

let draw direction (placement : box Placement.t) =
  let cell = cell_of direction ~size:placement.size in
  let height, width = sides direction placement.size in
  let canvas = Canvas.create ~rows:height ~cols:width in
  let draw_line ({ style; corners } : Placement.line) =
    let rec runs = function
      | from :: (next :: _ as rest) ->
          Canvas.line canvas (Plain style) (cell from) (cell next);
          runs rest
      | [ _ ] | [] -> ()
    in
    runs corners
  in
  let draw_label ({ text; width; at } : Placement.label) =
    (* Text reads left to right whichever way the diagram does. *)
    let leftmost =
      match direction with
      | Right_left -> { at with along = at.along + width - 1 }
      | Top_down | Bottom_up | Left_right -> at
    in
    Canvas.edge_label canvas (cell leftmost) text
  in
  List.iter
    (fun (box, ({ first; last } : Placement.area)) ->
      let one_row, one_col = cell first and other_row, other_col = cell last in
      draw_box canvas
        { top = Int.min one_row other_row
        ; left = Int.min one_col other_col
        ; bottom = Int.max one_row other_row
        ; right = Int.max one_col other_col
        }
        box)
    placement.boxes;
  List.iter draw_line placement.passes;
  List.iter
    (fun (route : Placement.route) ->
      draw_line route.line;
      Option.iter
        (function
          | Placement.With_the_flow at ->
              Canvas.glyph canvas (cell at) (head_glyph direction ~with_the_flow:true)
          | Placement.Against_the_flow at ->
              Canvas.glyph canvas (cell at) (head_glyph direction ~with_the_flow:false))
        route.arrow;
      Option.iter draw_label route.label)
    placement.routes;
  let+ rows = Canvas.rows canvas in
  { rows; width; height }

(* One scope: the nodes and subgraphs declared directly in it, and the edges
   that join them. *)
let rec draw_scope ~cols ~direction ~node_of ~nodes ~groups ~edges =
  let* homes = Masc_result_list.map (home_of (owners ~nodes ~groups)) edges in
  let first_group = List.length nodes in
  let* subgraphs =
    Masc_result_list.mapi
      (fun k group ->
        let edges =
          List.filter_map
            (function
              | Inside_box (box, edge) when box = first_group + k -> Some edge
              | Inside_box _ | Here _ -> None)
            homes
        in
        draw_group ~cols ~direction ~node_of ~edges group)
      groups
  in
  let boxes = List.map (fun node -> Node node) nodes @ subgraphs in
  let links =
    List.filter_map
      (function
        | Here link -> Some link
        | Inside_box _ -> None)
      homes
  in
  let axis = axis_of direction in
  let* placement =
    Layers.arrange ~boxes:(List.length boxes) links
    |> Placement.place axis ~size_of:(size_of axis) boxes
  in
  let _, cells = sides direction placement.size in
  if cells > cols then Error (Too_wide { cells; cols; turning_it_fits = None })
  else draw direction placement

and draw_group ~cols ~direction ~node_of ~edges group =
  let* nodes = Masc_result_list.map node_of group.group_nodes in
  match
    draw_scope
      ~cols:(Int.max 1 (cols - border))
      ~direction:(Option.value group.group_direction ~default:direction)
      ~node_of ~nodes ~groups:group.group_children ~edges
  with
  | Ok drawing -> Ok (Subgraph { title = group.group_label; drawing })
  (* The pane that cannot take the box is this one, not the budget handed
     down, and the box is its border plus what it holds. *)
  | Error (Too_wide { cells; cols = _; turning_it_fits }) ->
      Error (Too_wide { cells = cells + border; cols; turning_it_fits })
  | Error ((Unsupported _ | Parse_error _) as failure) -> Error failure

let render ~cols graph =
  let declared = Hashtbl.create 16 in
  List.iter (fun node -> Hashtbl.replace declared node.id node) graph.nodes;
  let node_of id =
    Option.to_result
      (Hashtbl.find_opt declared id)
      ~none:(Unsupported ("a subgraph member no statement declared: " ^ node_id_text id))
  in
  let grouped = Hashtbl.create 16 in
  List.iter
    (fun group -> List.iter (fun id -> Hashtbl.replace grouped id ()) (ids_within group))
    graph.groups;
  let+ drawing =
    draw_scope ~cols ~direction:graph.direction ~node_of
      ~nodes:(List.filter (fun node -> not (Hashtbl.mem grouped node.id)) graph.nodes)
      ~groups:graph.groups ~edges:graph.edges
  in
  drawing.rows
