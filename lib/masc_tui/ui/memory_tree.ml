module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme
module Cell_grid = Masc_tui_term.Cell_grid
module Grapheme = Masc_tui_term.Grapheme

type edge_style =
  | Confirmed
  | Unconfirmed

type line_kind =
  | Header
  | Scope
  | Note
  | Event_selected
  | Event_other
  | Edge of edge_style
  | Fact_before
  | Fact_after
  | Reason
  | Separator

type line = {
  kind : line_kind;
  text : string;
}

let sanitize_single_line = Memory_lineage.sanitize_single_line

let fit ~max_width text =
  let clean = sanitize_single_line text in
  if Grapheme.display_width clean <= max_width then clean
  else Grapheme.truncate_to_width ~max_width clean

let wrap_with_prefix ~max_width ~first_prefix ~cont_prefix text =
  let prefix_w =
    Int.max
      (Grapheme.display_width first_prefix)
      (Grapheme.display_width cont_prefix)
  in
  let body_w = Int.max 1 (max_width - prefix_w) in
  let wrapped = Memory_lineage.wrap_full_lines ~max_cells:body_w text in
  List.mapi
    (fun idx row ->
      let p = if idx = 0 then first_prefix else cont_prefix in
      fit ~max_width (p ^ row))
    wrapped

let successor_count_text (ev : Memory_lineage.event) =
  match ev.kind with
  | Memory_lineage.Relation_unavailable -> "?"
  | Created | Reobserved | Revised | Absorbed | Retracted | Removed
  | Invalidated ->
      string_of_int (List.length ev.after)

let render_lines ?(tz_offset_sec = 0) ~ko ?now ?(keeper_name = "") ~max_width
    (chart : Memory_lineage.chart) =
  let max_width = Int.max 1 max_width in
  let now =
    match now with
    | Some ts -> ts
    | None -> chart.selected.recorded_at
  in
  let text korean english = if ko then korean else english in
  let fact_index = Hashtbl.create (List.length chart.facts) in
  List.iteri
    (fun i (f : Memory_lineage.fact) ->
      Hashtbl.replace fact_index f.memory_id (i + 1))
    chart.facts;
  let fact_tag (f : Memory_lineage.fact) =
    match Hashtbl.find_opt fact_index f.memory_id with
    | Some idx -> Printf.sprintf "F%d" idx
    | None -> "F?"
  in
  let acc = ref [] in
  let push kind s = acc := { kind; text = fit ~max_width s } :: !acc in
  let clean_keeper = String.trim (sanitize_single_line keeper_name) in
  let header_text =
    if String.equal clean_keeper "" then
      text "기억 형성 트리" "Memory formation tree"
    else
      text "기억 형성 트리 · " "Memory formation tree · " ^ clean_keeper
  in
  push Header header_text;
  let scope_text =
    Printf.sprintf
      (if ko then "관측 범위: 최근 %d / 최대 %d회 · 연결된 변화 %d건 · 사실 %d건"
       else "Observed window: latest %d / up to %d entries · %d events · %d facts")
      chart.journal_lines chart.limit (List.length chart.events)
      (List.length chart.facts)
  in
  List.iter (push Scope)
    (wrap_with_prefix ~max_width ~first_prefix:"" ~cont_prefix:"  " scope_text);
  let notes = Memory_lineage.dedup_notes chart.notes in
  List.iter
    (fun note ->
      List.iter (push Note)
        (wrap_with_prefix ~max_width ~first_prefix:"! " ~cont_prefix:"  " note))
    notes;
  let event_count = List.length chart.events in
  List.iteri
    (fun ev_idx (ev : Memory_lineage.event) ->
      let is_selected =
        String.equal ev.identity chart.selected.identity
      in
      let unconfirmed =
        Memory_lineage.equal_event_kind ev.kind
          Memory_lineage.Relation_unavailable
      in
      let edge_style = if unconfirmed then Unconfirmed else Confirmed in
      let rail = if unconfirmed then "┆" else "│" in
      let hbar = if unconfirmed then "┄" else "─" in
      let branch_mid = if unconfirmed then "├┄ " else "├─ " in
      let branch_last = if unconfirmed then "└┄ " else "└─ " in
      let arrow_mid = if unconfirmed then "├┄▶ " else "├─▶ " in
      let arrow_last = if unconfirmed then "└┄▶ " else "└─▶ " in
      let star = if is_selected then "★ " else "" in
      let ts = Memory_lineage.format_instant ~tz_offset_sec ~now ev.recorded_at in
      let header =
        Printf.sprintf "╭%s %s%s · r%d · %s (%d → %s)" hbar star
          (Memory_lineage.kind_label ~ko ev.kind)
          ev.revision ts (List.length ev.before) (successor_count_text ev)
      in
      let ev_kind = if is_selected then Event_selected else Event_other in
      push ev_kind header;
      (* Prior facts *)
      (match ev.before with
       | [] ->
           push Fact_before
             (Printf.sprintf "%s %s (%s)" rail
                (text "이전" "Before")
                (text "이전 본문 없음" "no prior claim"))
       | before_facts ->
           let total = List.length before_facts in
           List.iteri
             (fun i (f : Memory_lineage.fact) ->
               let is_last = i = total - 1 in
               let prefix =
                 rail ^ " " ^ (if is_last then branch_last else branch_mid)
               in
               let cont =
                 rail ^ " " ^ (if is_last then "   " else rail ^ "  ")
               in
               let _, badge = Memory_lineage.fact_status ~ko chart f in
               let claim = Memory_lineage.fact_claim_text ~ko chart f in
               let heading =
                 Printf.sprintf "[%s · %s · %s]" (fact_tag f) badge
                   (sanitize_single_line f.memory_id)
               in
               push Fact_before (prefix ^ heading);
               List.iter (push Fact_before)
                 (wrap_with_prefix ~max_width ~first_prefix:(cont ^ "  ")
                    ~cont_prefix:(cont ^ "  ") claim))
             before_facts);
      (* Optional transition reason *)
      (match ev.reason with
       | Some r when not (String.equal (String.trim r) "") ->
           let label = text "사유: " "Reason: " in
           List.iter (push Reason)
             (wrap_with_prefix ~max_width
                ~first_prefix:(rail ^ " " ^ label)
                ~cont_prefix:(rail ^ "   ") (String.trim r))
       | Some _ | None -> ());
      (* Successor facts *)
      (match ev.after with
       | [] ->
           let empty_msg =
             if unconfirmed then
               text "? 후속 관계 보고 안 됨" "? Successor relation not reported"
             else text "후속 기억 없음" "no successor"
           in
           push (Edge edge_style) (arrow_last ^ empty_msg)
       | after_facts ->
           let total = List.length after_facts in
           List.iteri
             (fun i (f : Memory_lineage.fact) ->
               let is_last = i = total - 1 in
               let prefix = if is_last then arrow_last else arrow_mid in
               let cont = if is_last then "    " else rail ^ "   " in
               let _, badge = Memory_lineage.fact_status ~ko chart f in
               let claim = Memory_lineage.fact_claim_text ~ko chart f in
               let heading =
                 Printf.sprintf "[%s · %s · %s]" (fact_tag f) badge
                   (sanitize_single_line f.memory_id)
               in
               push (Edge edge_style) (prefix ^ heading);
               List.iter (push Fact_after)
                 (wrap_with_prefix ~max_width ~first_prefix:(cont ^ "  ")
                    ~cont_prefix:(cont ^ "  ") claim))
             after_facts);
      if ev_idx < event_count - 1 then begin
        let connector = if unconfirmed then "┆" else "│" in
        push (Edge edge_style) connector
      end)
    chart.events;
  List.rev !acc

let render ?tz_offset_sec ~ko ?now ?keeper_name ~max_width chart =
  render_lines ?tz_offset_sec ~ko ?now ?keeper_name ~max_width chart
  |> List.map (fun l -> l.text)

let style_of_line ~(theme : Theme.t) = function
  | Header -> Typography.anchor theme
  | Scope | Separator -> Typography.whisper theme
  | Note -> Typography.status theme Theme.Status_attention
  | Event_selected -> Typography.accent ~bold:true theme
  | Event_other -> Typography.structure ~bold:true theme
  | Edge Confirmed -> Typography.structure theme
  | Edge Unconfirmed -> Typography.status theme Theme.Status_attention
  | Fact_before -> Typography.primary theme
  | Fact_after -> Typography.status theme Theme.Status_ok
  | Reason -> Typography.whisper theme

let draw_lines grid ~(rect : Rect.t) ~(theme : Theme.t) ?(scroll = 0) lines =
  if rect.w <= 0 || rect.h <= 0 then 0
  else
    let total = List.length lines in
    let max_scroll = Int.max 0 (total - rect.h) in
    let start = Int.min max_scroll (Int.max 0 scroll) in
    let visible =
      lines
      |> List.filteri (fun idx _ -> idx >= start && idx < start + rect.h)
    in
    List.iteri
      (fun row (item : line) ->
        let style = style_of_line ~theme item.kind in
        ignore
          (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:(rect.y + row)
             ~style item.text
            : int))
      visible;
    total

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ?tz_offset_sec ~ko ?now
    ?keeper_name ?(scroll = 0) chart =
  if rect.w <= 0 || rect.h <= 0 then 0
  else
    let lines =
      render_lines ?tz_offset_sec ~ko ?now ?keeper_name ~max_width:rect.w chart
    in
    draw_lines grid ~rect ~theme ~scroll lines

let short_id memory_id =
  let clean = sanitize_single_line memory_id in
  let body =
    match String.index_opt clean ':' with
    | Some i when i + 1 < String.length clean ->
        String.sub clean (i + 1) (String.length clean - i - 1)
    | Some _ | None -> clean
  in
  if String.length body <= 10 then body else String.sub body 0 10

let render_category_lines ?(tz_offset_sec = 0) ~ko ?now ~max_width
    (graph : Memory_lineage.category_graph) =
  let max_width = Int.max 1 max_width in
  let text korean english = if ko then korean else english in
  let now =
    match now with
    | Some ts -> ts
    | None ->
        List.fold_left
          (fun acc (c : Memory_lineage.category_cluster) ->
            List.fold_left
              (fun a (f : Memory_lineage.category_fact) -> Float.max a f.last_seen)
              acc c.facts)
          0.0 graph.clusters
  in
  let acc = ref [] in
  let push kind s = acc := { kind; text = fit ~max_width s } :: !acc in
  let clean_keeper = String.trim (sanitize_single_line graph.keeper) in
  let hdr =
    if String.equal clean_keeper "" then
      text "기억 카테고리 · 유도 트리" "Memory Category & Derivation Tree"
    else
      text "기억 카테고리 · 유도 트리 · " "Memory Category Tree · " ^ clean_keeper
  in
  push Header hdr;
  let total_facts =
    List.fold_left
      (fun n (c : Memory_lineage.category_cluster) -> n + List.length c.facts)
      0 graph.clusters
  in
  let scope =
    Printf.sprintf
      (if ko then "r%d · 카테고리 %d개 · 사실 %d건 · 연결 %d건 · 무효화 %d건"
       else "r%d · %d categories · %d facts · %d edges · %d invalidated")
      graph.revision (List.length graph.clusters) total_facts
      (List.length graph.edges) (List.length graph.invalidations)
  in
  List.iter (push Scope)
    (wrap_with_prefix ~max_width ~first_prefix:"" ~cont_prefix:"  " scope);
  let claim_lookup : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (c : Memory_lineage.category_cluster) ->
      List.iter
        (fun (f : Memory_lineage.category_fact) ->
          Hashtbl.replace claim_lookup f.memory_id f.claim)
        c.facts)
    graph.clusters;
  let cluster_count = List.length graph.clusters in
  List.iteri
    (fun ci (c : Memory_lineage.category_cluster) ->
      let drv_n =
        List.fold_left
          (fun n (f : Memory_lineage.category_fact) ->
            match f.basis with
            | Memory_lineage.Basis_derived _ -> n + 1
            | Memory_lineage.Basis_observed
            | Memory_lineage.Basis_observed_board _ -> n)
          0 c.facts
      in
      let molt_s =
        if c.pending_molt then text " · ⚠ 정리 대기" " · ! pending molt" else ""
      in
      let chdr =
        Printf.sprintf "╭─ [%s] %d%s (%s %d)%s" c.category (List.length c.facts)
          (text "건" "") (text "유도" "derived") drv_n molt_s
      in
      push (if c.pending_molt then Note else Event_other) chdr;
      let ftotal = List.length c.facts in
      List.iteri
        (fun fi (f : Memory_lineage.category_fact) ->
          let is_last = fi = ftotal - 1 in
          let is_focus =
            match graph.focus_id with
            | Some fid -> String.equal fid f.memory_id
            | None -> false
          in
          let branch = if is_last then "└─ " else "├─ " in
          let cont = if is_last then "   " else "│  " in
          let basis_s =
            match f.basis with
            | Memory_lineage.Basis_observed -> text "관측" "obs"
            | Memory_lineage.Basis_observed_board { post_id; comment_id } -> (
                match comment_id with
                | Some cid -> "board:" ^ post_id ^ "#" ^ cid
                | None -> "board:" ^ post_id)
            | Memory_lineage.Basis_derived ds ->
                Printf.sprintf "%s(%d)" (text "유도" "drv") (List.length ds)
          in
          let star = if is_focus then "★ " else "" in
          let fhdr =
            Printf.sprintf "│ %s%s[%s · %s · %s · %dx · %s]" branch star
              (short_id f.memory_id) basis_s f.origin f.retrieved_count
              (Memory_lineage.format_instant ~tz_offset_sec ~now f.last_seen)
          in
          push (if is_focus then Event_selected else Fact_after) fhdr;
          List.iter (push Fact_before)
            (wrap_with_prefix ~max_width ~first_prefix:("│ " ^ cont ^ "  ")
               ~cont_prefix:("│ " ^ cont ^ "  ") f.claim);
          (match f.basis with
          | Memory_lineage.Basis_observed
          | Memory_lineage.Basis_observed_board _ -> ()
          | Memory_lineage.Basis_derived derivs ->
              List.iter
                (fun (d : Memory_lineage.derivation_link) ->
                  let prems =
                    List.map
                      (fun pid ->
                        match Hashtbl.find_opt claim_lookup pid with
                        | Some cl ->
                            Printf.sprintf "%s (%s)" (short_id pid)
                              (Grapheme.truncate_to_width ~max_width:28
                                 (sanitize_single_line cl))
                        | None -> short_id pid)
                      d.premise_ids
                    |> String.concat ", "
                  in
                  let line =
                    Printf.sprintf "%s [%s]: %s"
                      (text "유도 전제" "derived from") d.rule_id prems
                  in
                  List.iter (push (Edge Confirmed))
                    (wrap_with_prefix ~max_width
                       ~first_prefix:("│ " ^ cont ^ "  └─▶ ")
                       ~cont_prefix:("│ " ^ cont ^ "      ") line))
                derivs);
          if f.merged_from <> [] then
            let ids = String.concat ", " (List.map short_id f.merged_from) in
            List.iter (push (Edge Confirmed))
              (wrap_with_prefix ~max_width
                 ~first_prefix:("│ " ^ cont ^ "  └─⊕ ")
                 ~cont_prefix:("│ " ^ cont ^ "      ")
                 (Printf.sprintf "%s: %s"
                    (text "병합 원본" "merged from") ids));
          if f.revised_from <> [] then
            let ids = String.concat ", " (List.map short_id f.revised_from) in
            List.iter (push Reason)
              (wrap_with_prefix ~max_width
                 ~first_prefix:("│ " ^ cont ^ "  └─↗ ")
                 ~cont_prefix:("│ " ^ cont ^ "      ")
                 (Printf.sprintf "%s: %s"
                    (text "수정 원본" "revised from") ids)))
        c.facts;
      if ci < cluster_count - 1 then push Separator "")
    graph.clusters;
  if graph.invalidations <> [] then begin
    push Separator "";
    push Note
      (Printf.sprintf "╭┄ %s (%d)"
         (text "근거 상실로 무효화된 유도 기억" "Invalidated Derived Facts")
         (List.length graph.invalidations));
    List.iter
      (fun (inv : Memory_lineage.support_invalidation) ->
        let miss =
          String.concat ", " (List.map short_id inv.missing_premise_ids)
        in
        push (Edge Unconfirmed)
          (Printf.sprintf "┆ ├┄▶ [%s] %s: %s" (short_id inv.memory_id)
             (text "누락 전제" "missing") miss);
        List.iter (push Reason)
          (wrap_with_prefix ~max_width ~first_prefix:"┆     "
             ~cont_prefix:"┆     " inv.claim))
      graph.invalidations
  end;
  List.rev !acc

let render_merge_lines ?(tz_offset_sec = 0) ~ko ?now ~max_width
    (mg : Memory_lineage.merge_graph) =
  let max_width = Int.max 1 max_width in
  let text korean english = if ko then korean else english in
  let now =
    match now with
    | Some ts -> ts
    | None ->
        List.fold_left
          (fun acc (ev : Memory_lineage.event) -> Float.max acc ev.recorded_at)
          0.0 mg.events
  in
  let cat_tbl : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter (fun (id, cat) -> Hashtbl.replace cat_tbl id cat) mg.fact_categories;
  let fact_index = Hashtbl.create (List.length mg.facts) in
  List.iteri
    (fun i (f : Memory_lineage.fact) ->
      Hashtbl.replace fact_index f.memory_id (i + 1))
    mg.facts;
  let fact_tag (f : Memory_lineage.fact) =
    let base =
      match Hashtbl.find_opt fact_index f.memory_id with
      | Some idx -> Printf.sprintf "F%d" idx
      | None -> "F?"
    in
    match Hashtbl.find_opt cat_tbl f.memory_id with
    | Some c -> Printf.sprintf "%s·%s" base c
    | None -> base
  in
  let acc = ref [] in
  let push kind s = acc := { kind; text = fit ~max_width s } :: !acc in
  let clean_keeper = String.trim (sanitize_single_line mg.keeper) in
  let hdr =
    if String.equal clean_keeper "" then
      text "기억 병합·변천 트리" "Memory Merge & Consolidation Tree"
    else
      text "기억 병합·변천 트리 · " "Memory Merge Tree · " ^ clean_keeper
  in
  push Header hdr;
  let scope =
    Printf.sprintf
      (if ko then "관측 창: %d/%d 저널 줄 · 전체 변화 %d건 · 관련 사실 %d건"
       else "Observed window: %d/%d journal lines · %d events · %d facts")
      mg.journal_lines mg.limit (List.length mg.events) (List.length mg.facts)
  in
  List.iter (push Scope)
    (wrap_with_prefix ~max_width ~first_prefix:"" ~cont_prefix:"  " scope);
  List.iter
    (fun note ->
      List.iter (push Note)
        (wrap_with_prefix ~max_width ~first_prefix:"! " ~cont_prefix:"  " note))
    (Memory_lineage.dedup_notes mg.notes);
  let total_ev = List.length mg.events in
  List.iteri
    (fun ev_idx (ev : Memory_lineage.event) ->
      let is_selected =
        match mg.selected_event_id with
        | Some sid -> String.equal ev.identity sid
        | None -> false
      in
      let unconfirmed =
        Memory_lineage.equal_event_kind ev.kind
          Memory_lineage.Relation_unavailable
      in
      let edge_style = if unconfirmed then Unconfirmed else Confirmed in
      let rail = if unconfirmed then "┆" else "│" in
      let hbar = if unconfirmed then "┄" else "─" in
      let branch_mid = if unconfirmed then "├┄ " else "├─ " in
      let branch_last = if unconfirmed then "└┄ " else "└─ " in
      let arrow_mid = if unconfirmed then "├┄▶ " else "├─▶ " in
      let arrow_last = if unconfirmed then "└┄▶ " else "└─▶ " in
      let star = if is_selected then "★ " else "" in
      let ts = Memory_lineage.format_instant ~tz_offset_sec ~now ev.recorded_at in
      let header =
        Printf.sprintf "╭%s %s%s · r%d · %s (%d → %s)" hbar star
          (Memory_lineage.kind_label ~ko ev.kind)
          ev.revision ts (List.length ev.before) (successor_count_text ev)
      in
      push (if is_selected then Event_selected else Event_other) header;
      let claim_of (f : Memory_lineage.fact) =
        match f.claim with
        | Some c when not (String.equal (String.trim c) "") -> c
        | Some _ | None -> text "? 본문 보고 안 됨" "? Claim not reported"
      in
      (match ev.before with
      | [] ->
          push Fact_before
            (Printf.sprintf "%s %s (%s)" rail (text "이전" "Before")
               (text "신규 생성" "new entry"))
      | xs ->
          let total = List.length xs in
          List.iteri
            (fun i (f : Memory_lineage.fact) ->
              let is_last = i = total - 1 in
              let prefix = rail ^ " " ^ (if is_last then branch_last else branch_mid) in
              let cont = rail ^ " " ^ (if is_last then "   " else rail ^ "  ") in
              push Fact_before
                (Printf.sprintf "%s[%s · %s]" prefix (fact_tag f) (short_id f.memory_id));
              List.iter (push Fact_before)
                (wrap_with_prefix ~max_width ~first_prefix:(cont ^ "  ")
                   ~cont_prefix:(cont ^ "  ") (claim_of f)))
            xs);
      (match ev.reason with
      | Some r when not (String.equal (String.trim r) "") ->
          List.iter (push Reason)
            (wrap_with_prefix ~max_width
               ~first_prefix:(rail ^ " " ^ text "사유: " "Reason: ")
               ~cont_prefix:(rail ^ "   ") (String.trim r))
      | Some _ | None -> ());
      (match ev.after with
      | [] ->
          push (Edge edge_style)
            (arrow_last
             ^ (if unconfirmed then
                  text "? 후속 관계 미확인" "? Successor unconfirmed"
                else text "종료 (후속 없음)" "terminal (no successor)"))
      | xs ->
          let total = List.length xs in
          List.iteri
            (fun i (f : Memory_lineage.fact) ->
              let is_last = i = total - 1 in
              let prefix = if is_last then arrow_last else arrow_mid in
              let cont = if is_last then "    " else rail ^ "   " in
              push (Edge edge_style)
                (Printf.sprintf "%s[%s · %s]" prefix (fact_tag f) (short_id f.memory_id));
              List.iter (push Fact_after)
                (wrap_with_prefix ~max_width ~first_prefix:(cont ^ "  ")
                   ~cont_prefix:(cont ^ "  ") (claim_of f)))
            xs);
      if ev_idx < total_ev - 1 then
        push (Edge edge_style) (if unconfirmed then "┆" else "│"))
    mg.events;
  List.rev !acc

let render_world_lines ~ko ~max_width (wg : Memory_lineage.world_graph) =
  let max_width = Int.max 1 max_width in
  let text korean english = if ko then korean else english in
  let acc = ref [] in
  let push kind s = acc := { kind; text = fit ~max_width s } :: !acc in
  push Header (text "월드 메모리 종합 · 충돌 트리" "World Memory Synthesis & Conflict Tree");
  push Scope
    (Printf.sprintf
       (if ko then "주장 %d건 · 관계 %d건 · 충돌 %d건"
        else "%d claims · %d edges · %d conflicts")
       (List.length wg.claims) (List.length wg.edges) wg.conflict_count);
  let outgoing : (string, Memory_lineage.world_graph_edge list) Hashtbl.t =
    Hashtbl.create 16
  in
  List.iter
    (fun (e : Memory_lineage.world_graph_edge) ->
      let prev = Option.value ~default:[] (Hashtbl.find_opt outgoing e.from_id) in
      Hashtbl.replace outgoing e.from_id (e :: prev))
    wg.edges;
  let by_cat : (string, Memory_lineage.world_claim_node list) Hashtbl.t =
    Hashtbl.create 12
  in
  List.iter
    (fun (c : Memory_lineage.world_claim_node) ->
      let cat =
        let s = String.trim (sanitize_single_line c.category) in
        if String.equal s "" then "fact" else s
      in
      let prev = Option.value ~default:[] (Hashtbl.find_opt by_cat cat) in
      Hashtbl.replace by_cat cat (c :: prev))
    wg.claims;
  let groups =
    Hashtbl.fold (fun k v acc -> (k, List.rev v) :: acc) by_cat []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  List.iter
    (fun (cat, claims) ->
      push Event_other (Printf.sprintf "╭─ [%s] %d" cat (List.length claims));
      let n = List.length claims in
      List.iteri
        (fun i (c : Memory_lineage.world_claim_node) ->
          let is_last = i = n - 1 in
          let branch = if is_last then "└─ " else "├─ " in
          let cont = if is_last then "   " else "│  " in
          let keepers = String.concat ", " c.supporting_keepers in
          push Fact_after
            (Printf.sprintf "│ %s[%s · %s · %s (%d)]" branch (short_id c.claim_id)
               (Memory_lineage.world_claim_stage_to_string c.stage)
               keepers c.support_count);
          List.iter (push Fact_before)
            (wrap_with_prefix ~max_width ~first_prefix:("│ " ^ cont ^ "  ")
               ~cont_prefix:("│ " ^ cont ^ "  ") c.claim);
          let outs = List.rev (Option.value ~default:[] (Hashtbl.find_opt outgoing c.claim_id)) in
          List.iter
            (fun (e : Memory_lineage.world_graph_edge) ->
              let is_conflict =
                Memory_lineage.equal_world_edge_kind e.kind
                  Memory_lineage.World_contradicts
              in
              let style = if is_conflict then Unconfirmed else Confirmed in
              let arrow = if is_conflict then "└┄▶ " else "└─▶ " in
              let lbl = Memory_lineage.world_edge_kind_label ~ko e.kind in
              let msg =
                if String.equal (String.trim e.reason) "" then
                  Printf.sprintf "%s -> %s" lbl (short_id e.to_id)
                else
                  Printf.sprintf "%s -> %s (%s)" lbl (short_id e.to_id) e.reason
              in
              List.iter (push (Edge style))
                (wrap_with_prefix ~max_width
                   ~first_prefix:("│ " ^ cont ^ "  " ^ arrow)
                   ~cont_prefix:("│ " ^ cont ^ "      ") msg))
            outs)
        claims)
    groups;
  List.rev !acc

let render_multi_lines ?tz_offset_sec ~ko ?now ?keeper_name ~max_width = function
  | Memory_lineage.Single_lineage chart ->
      render_lines ?tz_offset_sec ~ko ?now ?keeper_name ~max_width chart
  | Memory_lineage.Category_graph graph ->
      render_category_lines ?tz_offset_sec ~ko ?now ~max_width graph
  | Memory_lineage.Merge_pipeline mg ->
      render_merge_lines ?tz_offset_sec ~ko ?now ~max_width mg
  | Memory_lineage.World_graph wg ->
      render_world_lines ~ko ~max_width wg
  | Memory_lineage.Merge_metrics_chart mc ->
      let max_width = Int.max 1 max_width in
      let text korean english = if ko then korean else english in
      let acc = ref [] in
      let push kind s = acc := { kind; text = fit ~max_width s } :: !acc in
      push Header
        (match mc.kind with
        | Memory_lineage.Chart_categories ->
            text "카테고리별 기억 분포 요약" "Category Distribution Summary"
        | Memory_lineage.Chart_merge_velocity ->
            text "리비전별 기억 병합 추이 요약" "Revision Merge Velocity Summary");
      List.iter
        (fun (c : Memory_lineage.category_metric) ->
          push Fact_after
            (Printf.sprintf "├─ %-18s %3d (%s %d · %s %d)" c.category
               (c.observed + c.derived) (text "관측" "obs") c.observed
               (text "유도" "drv") c.derived))
        mc.categories;
      List.iter
        (fun (b : Memory_lineage.revision_merge_bucket) ->
          push Event_other
            (Printf.sprintf "├─ %-6s +%d  ~%d  -%d" b.label b.created
               b.merged_or_revised b.removed_or_invalidated))
        mc.buckets;
      List.rev !acc

let draw_multi grid ~(rect : Rect.t) ~(theme : Theme.t) ?tz_offset_sec ~ko ?now
    ?keeper_name ?(scroll = 0) diag =
  if rect.w <= 0 || rect.h <= 0 then 0
  else
    let lines =
      render_multi_lines ?tz_offset_sec ~ko ?now ?keeper_name ~max_width:rect.w
        diag
    in
    draw_lines grid ~rect ~theme ~scroll lines
