open Masc_tui_core
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)

type connector =
  | Pipe
  | Space
  | Tee
  | Corner

type row_kind =
  | Node_row of {
      node : Wire_causal_waterfall.node;
      is_root : bool;
    }
  | Cycle_ref of {
      target_id : string;
      target_keeper : string option;
    }
  | Shared_ref of {
      target_id : string;
      target_keeper : string option;
    }

type tree_row = {
  depth : int;
  connectors : connector list;
  incoming_edge : Wire_causal_waterfall.edge_kind option;
  kind : row_kind;
}

type rendered_tree = {
  scope_notice : string;
  truncated : bool;
  root_id : string;
  rows : tree_row list;
}

let node_kind_tag = function
  | Wire_causal_waterfall.Node_turn -> "TURN"
  | Wire_causal_waterfall.Node_patchbay_passage -> "PASSAGE"
  | Wire_causal_waterfall.Node_verification -> "VERIFICATION"
  | Wire_causal_waterfall.Node_gap -> "GAP"

let edge_kind_label = function
  | Wire_causal_waterfall.Edge_delegation ->
      Say.make ~ko:"위임" ~en:"DELEGATION"
  | Wire_causal_waterfall.Edge_delegate_completion ->
      Say.make ~ko:"위임 완료" ~en:"DELEGATE_COMPLETION"
  | Wire_causal_waterfall.Edge_patchbay_delivery ->
      Say.make ~ko:"패치베이 전달" ~en:"PATCHBAY_DELIVERY"
  | Wire_causal_waterfall.Edge_patchbay_wake ->
      Say.make ~ko:"패치베이 기상" ~en:"PATCHBAY_WAKE"
  | Wire_causal_waterfall.Edge_verification_submission ->
      Say.make ~ko:"검증 제출" ~en:"VERIFICATION_SUBMISSION"
  | Wire_causal_waterfall.Edge_verification_followup ->
      Say.make ~ko:"검증 후속" ~en:"VERIFICATION_FOLLOWUP"

let gap_reason_label = function
  | Wire_causal_waterfall.Gap_missing ->
      Say.make ~ko:"누락(MISSING)" ~en:"MISSING"
  | Wire_causal_waterfall.Gap_unreadable ->
      Say.make ~ko:"읽기불가(UNREADABLE)" ~en:"UNREADABLE"

let build (wf : Wire_causal_waterfall.waterfall) : rendered_tree =
  let scope_notice =
    let cleaned = Text_util.sanitize_single_line wf.scope_notice in
    if String.equal cleaned "" then Wire_causal_waterfall.default_scope_notice
    else cleaned
  in
  let node_by_id =
    List.fold_left
      (fun acc (n : Wire_causal_waterfall.node) -> String_map.add n.id n acc)
      String_map.empty wf.nodes
  in
  let children_rev, in_degree =
    List.fold_left
      (fun (children_acc, indeg_acc) (e : Wire_causal_waterfall.edge) ->
        if String_map.mem e.parent_id node_by_id && String_map.mem e.child_id node_by_id
        then
          let prev_children =
            Option.value ~default:[] (String_map.find_opt e.parent_id children_acc)
          in
          let children_acc =
            String_map.add e.parent_id ((e.kind, e.child_id) :: prev_children)
              children_acc
          in
          let prev_deg =
            Option.value ~default:0 (String_map.find_opt e.child_id indeg_acc)
          in
          let indeg_acc = String_map.add e.child_id (prev_deg + 1) indeg_acc in
          (children_acc, indeg_acc)
        else (children_acc, indeg_acc))
      (String_map.empty, String_map.empty)
      wf.edges
  in
  let children_by_parent = String_map.map List.rev children_rev in
  let degree_of id = Option.value ~default:0 (String_map.find_opt id in_degree) in
  let zero_in_nodes =
    List.filter_map
      (fun (n : Wire_causal_waterfall.node) ->
        if degree_of n.id = 0 then Some n.id else None)
      wf.nodes
  in
  let initial_roots =
    if String_map.mem wf.root_id node_by_id && degree_of wf.root_id = 0 then
      wf.root_id
      :: List.filter (fun id -> not (String.equal id wf.root_id)) zero_in_nodes
    else if String_map.mem wf.root_id node_by_id then
      zero_in_nodes @ [ wf.root_id ]
    else zero_in_nodes
  in
  let all_node_ids =
    List.map (fun (n : Wire_causal_waterfall.node) -> n.id) wf.nodes
  in
  let visited = ref String_set.empty in
  let rows_rev = ref [] in
  let rec visit ~ancestors ~depth ~incoming_edge ~prefix_guides ~branch_conn
      node_id =
    let connectors =
      match branch_conn with
      | None -> prefix_guides
      | Some conn -> prefix_guides @ [ conn ]
    in
    if String_set.mem node_id ancestors then
      let target_keeper =
        Option.map
          (fun (n : Wire_causal_waterfall.node) -> n.keeper)
          (String_map.find_opt node_id node_by_id)
      in
      rows_rev :=
        {
          depth;
          connectors;
          incoming_edge;
          kind = Cycle_ref { target_id = node_id; target_keeper };
        }
        :: !rows_rev
    else if String_set.mem node_id !visited then
      let target_keeper =
        Option.map
          (fun (n : Wire_causal_waterfall.node) -> n.keeper)
          (String_map.find_opt node_id node_by_id)
      in
      rows_rev :=
        {
          depth;
          connectors;
          incoming_edge;
          kind = Shared_ref { target_id = node_id; target_keeper };
        }
        :: !rows_rev
    else
      match String_map.find_opt node_id node_by_id with
      | None -> ()
      | Some node ->
          visited := String_set.add node_id !visited;
          let next_ancestors = String_set.add node_id ancestors in
          let is_root = String.equal node.id wf.root_id in
          rows_rev :=
            { depth; connectors; incoming_edge; kind = Node_row { node; is_root } }
            :: !rows_rev;
          let children =
            Option.value ~default:[]
              (String_map.find_opt node_id children_by_parent)
          in
          let child_prefix =
            match branch_conn with
            | None -> []
            | Some Tee -> prefix_guides @ [ Pipe ]
            | Some Corner -> prefix_guides @ [ Space ]
            | Some (Pipe | Space) -> prefix_guides
          in
          let total = List.length children in
          List.iteri
            (fun idx (edge_kind, child_id) ->
              let child_conn =
                if idx = total - 1 then Some Corner else Some Tee
              in
              visit ~ancestors:next_ancestors ~depth:(depth + 1)
                ~incoming_edge:(Some edge_kind) ~prefix_guides:child_prefix
                ~branch_conn:child_conn child_id)
            children
  in
  let walk_if_unvisited id =
    if not (String_set.mem id !visited) then
      visit ~ancestors:String_set.empty ~depth:0 ~incoming_edge:None
        ~prefix_guides:[] ~branch_conn:None id
  in
  List.iter walk_if_unvisited initial_roots;
  List.iter walk_if_unvisited all_node_ids;
  {
    scope_notice;
    truncated = wf.truncated;
    root_id = wf.root_id;
    rows = List.rev !rows_rev;
  }

let row_count wf = List.length (build wf).rows

let header_rows (wf : Wire_causal_waterfall.waterfall) =
  if wf.truncated then 4 else 3

let glyph_s ~ascii g =
  if ascii then Glyph.to_ascii_fallback g else Glyph.to_utf8 g

let format_connectors ?(ascii = false) connectors =
  let g = glyph_s ~ascii in
  String.concat ""
    (List.map
       (function
         | Pipe -> g Glyph.Tree_pipe ^ " "
         | Space -> "  "
         | Tee -> g Glyph.Tree_tee ^ g Glyph.Box_h ^ " "
         | Corner -> g Glyph.Tree_corner ^ g Glyph.Box_h ^ " ")
       connectors)

let format_node_detail ~ascii ~lang (n : Wire_causal_waterfall.node) =
  let sep = " " ^ glyph_s ~ascii Glyph.Separator_dot ^ " " in
  let clean s = Text_util.sanitize_single_line s in
  let keeper_s = "@" ^ clean n.keeper in
  match n.kind with
  | Wire_causal_waterfall.Node_turn ->
      let ref_part =
        match n.turn_ref with Some tr -> [ clean tr ] | None -> []
      in
      let lat_part =
        match n.request_latency_ms with
        | Some ms -> [ Printf.sprintf "%dms" ms ]
        | None -> []
      in
      String.concat sep ([ node_kind_tag n.kind; keeper_s ] @ ref_part @ lat_part)
  | Wire_causal_waterfall.Node_patchbay_passage ->
      let patch_part =
        match n.patch_id with Some p -> [ "patch=" ^ clean p ] | None -> []
      in
      let cable_part =
        match n.cable_id with Some c -> [ "cable=" ^ clean c ] | None -> []
      in
      String.concat sep
        ([ node_kind_tag n.kind; keeper_s ] @ patch_part @ cable_part)
  | Wire_causal_waterfall.Node_verification ->
      let verif_part =
        match n.verification_id with
        | Some v -> [ "verif=" ^ clean v ]
        | None -> []
      in
      String.concat sep ([ node_kind_tag n.kind; keeper_s ] @ verif_part)
  | Wire_causal_waterfall.Node_gap ->
      let reason_s =
        match n.gap with
        | Some reason -> Say.resolve lang (gap_reason_label reason)
        | None -> "GAP"
      in
      let ref_part =
        match n.turn_ref with Some tr -> [ clean tr ] | None -> []
      in
      String.concat sep
        ([ Printf.sprintf "GAP(%s)" reason_s; keeper_s ] @ ref_part)

let format_row_text ?(ascii = false) ~lang (row : tree_row) =
  let g = glyph_s ~ascii in
  let prefix = format_connectors ~ascii row.connectors in
  let edge_prefix =
    match row.incoming_edge with
    | None -> ""
    | Some ek -> Printf.sprintf "[%s] " (Say.resolve lang (edge_kind_label ek))
  in
  let body =
    match row.kind with
    | Node_row { node; is_root } ->
        let root_tag = if is_root then "[ROOT] " else "" in
        root_tag ^ format_node_detail ~ascii ~lang node
    | Cycle_ref { target_id; target_keeper } ->
        let who =
          match target_keeper with
          | Some k -> " @" ^ Text_util.sanitize_single_line k
          | None -> ""
        in
        Printf.sprintf "%s cycle -> %s%s"
          (g Glyph.Transport_reconnecting)
          (Text_util.sanitize_single_line target_id)
          who
    | Shared_ref { target_id; target_keeper } ->
        let who =
          match target_keeper with
          | Some k -> " @" ^ Text_util.sanitize_single_line k
          | None -> ""
        in
        Printf.sprintf "%s ref -> %s%s" (g Glyph.Prompt_caret)
          (Text_util.sanitize_single_line target_id)
          who
  in
  Text_util.sanitize_single_line (prefix ^ edge_prefix ^ body)

let row_tone = function
  | Node_row { node; is_root } -> (
      match node.kind with
      | Wire_causal_waterfall.Node_turn ->
          if is_root then Some Theme.Status_active else Some Theme.Status_ok
      | Wire_causal_waterfall.Node_patchbay_passage -> Some Theme.Status_active
      | Wire_causal_waterfall.Node_verification -> Some Theme.Status_ai
      | Wire_causal_waterfall.Node_gap -> (
          match node.gap with
          | Some Wire_causal_waterfall.Gap_unreadable ->
              Some Theme.Status_critical
          | Some Wire_causal_waterfall.Gap_missing | None ->
              Some Theme.Status_attention))
  | Cycle_ref _ -> Some Theme.Status_attention
  | Shared_ref _ -> None
