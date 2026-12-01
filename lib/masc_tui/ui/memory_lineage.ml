module Grapheme = Masc_tui_term.Grapheme
module Palette = Masc_tui_term.Palette
module Ids = Set.Make (String)
module Observed = Map.Make (String)

type fact = {
  memory_id : string;
  claim : string option;
}

type event_kind =
  | Created
  | Reobserved
  | Revised
  | Absorbed
  | Retracted
  | Removed
  | Invalidated
  | Relation_unavailable

type event = {
  identity : string;
  recorded_at : float;
  revision : int;
  kind : event_kind;
  before : fact list;
  after : fact list;
  reason : string option;
}

type activity = {
  events : event list;
  limit : int;
  journal_lines : int;
  notes : string list;
}

type chart = {
  selected : event;
  events : event list;
  facts : fact list;
  journal_lines : int;
  limit : int;
  notes : string list;
}

type t = chart

type snapshot = {
  fact : fact;
  revision : int;
  category : string;
  origin : string;
  first_seen : float;
  last_seen : float;
  activity_entries : int option;
}

type diagram =
  | Lineage of chart
  | Current_snapshot of snapshot

let equal_event_kind a b =
  match a, b with
  | Created, Created
  | Reobserved, Reobserved
  | Revised, Revised
  | Absorbed, Absorbed
  | Retracted, Retracted
  | Removed, Removed
  | Invalidated, Invalidated
  | Relation_unavailable, Relation_unavailable ->
      true
  | ( Created,
      ( Reobserved | Revised | Absorbed | Retracted | Removed | Invalidated
      | Relation_unavailable ) )
  | ( Reobserved,
      ( Created | Revised | Absorbed | Retracted | Removed | Invalidated
      | Relation_unavailable ) )
  | ( Revised,
      ( Created | Reobserved | Absorbed | Retracted | Removed | Invalidated
      | Relation_unavailable ) )
  | ( Absorbed,
      ( Created | Reobserved | Revised | Retracted | Removed | Invalidated
      | Relation_unavailable ) )
  | ( Retracted,
      ( Created | Reobserved | Revised | Absorbed | Removed | Invalidated
      | Relation_unavailable ) )
  | ( Removed,
      ( Created | Reobserved | Revised | Absorbed | Retracted | Invalidated
      | Relation_unavailable ) )
  | ( Invalidated,
      ( Created | Reobserved | Revised | Absorbed | Retracted | Removed
      | Relation_unavailable ) )
  | ( Relation_unavailable,
      ( Created | Reobserved | Revised | Absorbed | Retracted | Removed
      | Invalidated ) ) ->
      false

let identities (ev : event) =
  List.fold_left
    (fun ids (f : fact) -> Ids.add f.memory_id ids)
    Ids.empty (ev.before @ ev.after)

let non_empty_claim = function
  | Some claim when not (String.equal (String.trim claim) "") -> Some claim
  | Some _ | None -> None

let observed_facts events =
  List.concat_map (fun (ev : event) -> ev.before @ ev.after) events
  |> List.fold_left
       (fun observed (f : fact) ->
         let normalized = { f with claim = non_empty_claim f.claim } in
         match Observed.find_opt f.memory_id observed with
         | Some { claim = Some _; _ } -> observed
         | None | Some { claim = None; _ } ->
             Observed.add f.memory_id normalized observed)
       Observed.empty
  |> Observed.bindings
  |> List.map snd

let select ~event_id (act : activity) =
  match
    List.find_opt (fun (ev : event) -> String.equal ev.identity event_id) act.events
  with
  | None -> None
  | Some selected ->
      let rec expand ids =
        let next =
          List.fold_left
            (fun ids ev ->
              let endpoints = identities ev in
              if Ids.disjoint ids endpoints then ids else Ids.union ids endpoints)
            ids act.events
        in
        if Ids.equal ids next then ids else expand next
      in
      let ids = expand (identities selected) in
      let events =
        List.filter
          (fun (ev : event) ->
            String.equal ev.identity event_id
            || not (Ids.disjoint ids (identities ev)))
          act.events
      in
      Some
        {
          selected;
          events;
          facts = observed_facts events;
          journal_lines = act.journal_lines;
          limit = act.limit;
          notes = act.notes;
        }

let sanitize_single_line text =
  let len = String.length text in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    match text.[i] with
    | '\n' | '\r' | '\t' -> Buffer.add_char buf ' '
    | ch -> Buffer.add_char buf ch
  done;
  Grapheme.sanitize_controls (Buffer.contents buf)

let sanitize_multiline text =
  String.split_on_char '\n' text
  |> List.map (fun line ->
         let len = String.length line in
         let buf = Buffer.create len in
         for i = 0 to len - 1 do
           match line.[i] with
           | '\r' -> ()
           | '\t' -> Buffer.add_char buf ' '
           | ch -> Buffer.add_char buf ch
         done;
         Grapheme.sanitize_controls (Buffer.contents buf))
  |> String.concat "\n"

let dedup_notes items =
  let seen = Hashtbl.create (List.length items) in
  List.filter_map
    (fun item ->
      let clean = String.trim (sanitize_single_line item) in
      if String.equal clean "" || Hashtbl.mem seen clean then None
      else begin
        Hashtbl.add seen clean ();
        Some clean
      end)
    items

let wrap_single_line ~max_cells line =
  let limit = Int.max 1 max_cells in
  let words = String.split_on_char ' ' line in
  let rows = ref [] in
  let cur = Buffer.create (min 128 (String.length line)) in
  let cur_w = ref 0 in
  let flush () =
    if Buffer.length cur > 0 then begin
      rows := Buffer.contents cur :: !rows;
      Buffer.clear cur;
      cur_w := 0
    end
  in
  let append_long_word w =
    let clusters = Grapheme.split_clusters w in
    List.iter
      (fun (seg, seg_w) ->
        if !cur_w > 0 && !cur_w + seg_w > limit then flush ();
        Buffer.add_string cur seg;
        cur_w := !cur_w + seg_w;
        if !cur_w >= limit then flush ())
      clusters
  in
  List.iter
    (fun word ->
      if String.equal word "" then ()
      else
        let w_width = Grapheme.display_width word in
        if !cur_w = 0 then begin
          if w_width <= limit then begin
            Buffer.add_string cur word;
            cur_w := w_width
          end
          else append_long_word word
        end
        else if !cur_w + 1 + w_width <= limit then begin
          Buffer.add_char cur ' ';
          Buffer.add_string cur word;
          cur_w := !cur_w + 1 + w_width
        end
        else begin
          flush ();
          if w_width <= limit then begin
            Buffer.add_string cur word;
            cur_w := w_width
          end
          else append_long_word word
        end)
    words;
  flush ();
  match List.rev !rows with
  | [] -> [ "" ]
  | wrapped -> wrapped

let wrap_full_lines ~max_cells value =
  let sanitized = sanitize_multiline value in
  String.split_on_char '\n' sanitized
  |> List.concat_map (fun line ->
         let trimmed = String.trim line in
         if String.equal trimmed "" then [ "" ]
         else wrap_single_line ~max_cells trimmed)

(* Pure Howard Hinnant civil-from-days calendar decomposition. *)
let civil_of_unix ~tz_offset_sec ts =
  let shifted =
    Int64.add (Int64.of_float (Float.floor ts)) (Int64.of_int tz_offset_sec)
  in
  let secs_per_day = 86_400L in
  let rem = Int64.rem shifted secs_per_day in
  let day_s =
    if Int64.compare rem 0L < 0 then Int64.add rem secs_per_day else rem
  in
  let days = Int64.div (Int64.sub shifted day_s) secs_per_day in
  let z = Int64.add days 719_468L in
  let era =
    Int64.div
      (if Int64.compare z 0L >= 0 then z else Int64.sub z 146_096L)
      146_097L
  in
  let doe = Int64.to_int (Int64.sub z (Int64.mul era 146_097L)) in
  let yoe = (doe - (doe / 1460) + (doe / 36524) - (doe / 146096)) / 365 in
  let y_base = yoe + (Int64.to_int era * 400) in
  let doy = doe - ((365 * yoe) + (yoe / 4) - (yoe / 100)) in
  let mp = ((5 * doy) + 2) / 153 in
  let day = doy - (((153 * mp) + 2) / 5) + 1 in
  let month = if mp < 10 then mp + 3 else mp - 9 in
  let year = if month <= 2 then y_base + 1 else y_base in
  let ds = Int64.to_int day_s in
  let hour = ds / 3600 in
  let minute = (ds mod 3600) / 60 in
  (year, month, day, hour, minute)

let max_format_unix_s = 253_402_300_799.0 (* 9999-12-31T23:59:59Z *)

let format_instant ?(tz_offset_sec = 0) ~now at =
  if (not (Float.is_finite at)) || at <= 0.0 || at > max_format_unix_s then "?"
  else
    let y, m, d, hh, mm = civil_of_unix ~tz_offset_sec at in
    if (not (Float.is_finite now)) || now <= 0.0 || now > max_format_unix_s then
      Printf.sprintf "%04d-%02d-%02d %02d:%02d" y m d hh mm
    else
      let ny, nm, nd, _, _ = civil_of_unix ~tz_offset_sec now in
      if y = ny && m = nm && d = nd then Printf.sprintf "%02d:%02d" hh mm
      else if y = ny then Printf.sprintf "%02d-%02d %02d:%02d" m d hh mm
      else Printf.sprintf "%04d-%02d-%02d %02d:%02d" y m d hh mm

let escape_mermaid value =
  let clean = sanitize_single_line value in
  let buffer = Buffer.create (String.length clean) in
  String.iter
    (function
      | '#' -> Buffer.add_string buffer "#35;"
      | '&' -> Buffer.add_string buffer "#38;"
      | '"' -> Buffer.add_string buffer "#quot;"
      | '`' -> Buffer.add_string buffer "#96;"
      | '<' -> Buffer.add_string buffer "#60;"
      | '>' -> Buffer.add_string buffer "#62;"
      | c -> Buffer.add_char buffer c)
    clean;
  Buffer.contents buffer

let mermaid_label ~max_cells text =
  wrap_full_lines ~max_cells text
  |> List.map escape_mermaid
  |> String.concat "<br/>"

let snapshot_lines ?tz_offset_sec ~ko ?now ~max_width (snapshot : snapshot) =
  let now = Option.value ~default:snapshot.last_seen now in
  let instant = format_instant ?tz_offset_sec ~now in
  let text korean english = if ko then korean else english in
  let claim =
    match non_empty_claim snapshot.fact.claim with
    | Some claim -> claim
    | None -> text "본문 보고 안 됨" "Claim not reported"
  in
  let scope =
    match snapshot.activity_entries with
    | None -> text "변천 이력 미관측" "Activity unavailable"
    | Some n ->
        Printf.sprintf (if ko then "조회된 변천 이력 %d건" else "Activity entries returned: %d") n
  in
  [ Printf.sprintf "%s · r%d" (text "현재 스냅샷" "Current snapshot") snapshot.revision;
    snapshot.fact.memory_id; claim;
    Printf.sprintf (if ko then "분류: %s · 출처: %s" else "Category: %s · Origin: %s")
      snapshot.category snapshot.origin;
    Printf.sprintf (if ko then "최초 %s · 최근 %s" else "First seen %s · Last seen %s")
      (instant snapshot.first_seen) (instant snapshot.last_seen);
    scope ]
  |> List.concat_map (wrap_full_lines ~max_cells:max_width)

let snapshot_mermaid ?tz_offset_sec ~ko ?now snapshot =
  let label =
    snapshot_lines ?tz_offset_sec ~ko ?now ~max_width:46 snapshot
    |> List.map escape_mermaid |> String.concat "<br/>"
  in
  Printf.sprintf "flowchart TD\nFact[\"%s\"]\n" label

let kind_label ~ko = function
  | Created -> if ko then "＋ 생성" else "+ Created"
  | Reobserved -> if ko then "↻ 재관측" else "Reobserved"
  | Revised -> if ko then "↗ 수정" else "Revised"
  | Absorbed -> if ko then "◇ 흡수" else "Absorbed"
  | Retracted -> if ko then "× 삭제" else "Retracted"
  | Removed -> if ko then "− 제외" else "Removed"
  | Invalidated -> if ko then "! 무효화" else "Invalidated"
  | Relation_unavailable ->
      if ko then "? 관계 보고 안 됨" else "? Relation not reported"

let hex_of_rgb rgb =
  Printf.sprintf "#%02x%02x%02x" (Palette.red rgb) (Palette.green rgb)
    (Palette.blue rgb)

let resolved_claim (chart : chart) (f : fact) =
  let observed =
    List.find_opt
      (fun (known : fact) -> String.equal known.memory_id f.memory_id)
      chart.facts
  in
  match Option.bind observed (fun known -> non_empty_claim known.claim) with
  | Some _ as c -> c
  | None -> non_empty_claim f.claim

let fact_claim_text ~ko (chart : chart) (f : fact) =
  match resolved_claim chart f with
  | Some claim -> claim
  | None -> if ko then "? 본문 보고 안 됨" else "? Claim not reported"

let fact_status ~ko (chart : chart) (f : fact) =
  let touches =
    List.filter_map
      (fun (ev : event) ->
        let in_after =
          List.exists
            (fun (x : fact) -> String.equal x.memory_id f.memory_id)
            ev.after
        in
        let in_before =
          List.exists
            (fun (x : fact) -> String.equal x.memory_id f.memory_id)
            ev.before
        in
        if in_after then Some (`After ev)
        else if in_before then Some (`Before ev)
        else None)
      chart.events
  in
  let last_touch = List.fold_left (fun _ x -> Some x) None touches in
  match resolved_claim chart f, last_touch with
  | None, _ ->
      ("unconfirmed", if ko then "본문 보고 안 됨" else "Claim not reported")
  | Some _, Some (`After ev | `Before ev)
    when equal_event_kind ev.kind Relation_unavailable ->
      ("unconfirmed", if ko then "관계 보고 안 됨" else "Relation not reported")
  | Some _, Some (`After _) ->
      ("retained", if ko then "유지됨" else "Retained")
  | Some _, Some (`Before ev) ->
      let badge =
        match ev.kind with
        | Retracted -> if ko then "삭제됨" else "Retracted"
        | Removed -> if ko then "제외됨" else "Removed"
        | Invalidated -> if ko then "무효화" else "Invalidated"
        | Created | Reobserved | Revised | Absorbed | Relation_unavailable ->
            if ko then "이전 기억" else "Prior"
      in
      ("consumed", badge)
  | Some _, None ->
      ("unconfirmed", if ko then "변화 보고 안 됨" else "Change not reported")

let event_tone_name = function
  | Created -> "ok"
  | Relation_unavailable -> "warn"
  | Retracted | Removed | Invalidated -> "bad"
  | Reobserved | Revised | Absorbed -> "info"

let successor_count_text (ev : event) =
  match ev.kind with
  | Relation_unavailable -> "?"
  | Created | Reobserved | Revised | Absorbed | Retracted | Removed
  | Invalidated ->
      string_of_int (List.length ev.after)

let transition_svg ?(tz_offset_sec = 0) ~ko ~now ~palette (chart : chart) =
  let text korean english = if ko then korean else english in
  let xml value =
    let clean = sanitize_single_line value in
    let buffer = Buffer.create (String.length clean) in
    String.iter
      (function
        | '&' -> Buffer.add_string buffer "&amp;"
        | '<' -> Buffer.add_string buffer "&lt;"
        | '>' -> Buffer.add_string buffer "&gt;"
        | '"' -> Buffer.add_string buffer "&quot;"
        | '\'' -> Buffer.add_string buffer "&apos;"
        | c -> Buffer.add_char buffer c)
      clean;
    Buffer.contents buffer
  in
  let foreground = Palette.foreground palette in
  let background = Palette.background palette in
  let ink = hex_of_rgb foreground in
  let page = hex_of_rgb background in
  let accent slot fallback =
    match Palette.ansi palette slot with
    | Some rgb -> hex_of_rgb rgb
    | None -> hex_of_rgb fallback
  in
  let before_accent =
    accent 14 (Palette.make_rgb ~red:96 ~green:182 ~blue:212)
  in
  let after_accent =
    accent 10 (Palette.make_rgb ~red:124 ~green:190 ~blue:160)
  in
  let warn_accent =
    accent 11 (Palette.make_rgb ~red:234 ~green:179 ~blue:8)
  in
  let panel = page in
  let ev = chart.selected in
  let successor_count = successor_count_text ev in
  let card_line_height = 22 in
  let card_gap = 18 in
  let prepare_cards facts =
    List.mapi
      (fun i (f : fact) ->
        let lines = wrap_full_lines ~max_cells:36 (fact_claim_text ~ko chart f) in
        let height = max 108 (56 + (List.length lines * card_line_height) + 16) in
        (i, f, lines, height))
      facts
  in
  let before_cards = prepare_cards ev.before in
  let after_cards = prepare_cards ev.after in
  let empty_height = 148 in
  let col_height cards =
    match cards with
    | [] -> empty_height
    | _ :: _ ->
        let sum = List.fold_left (fun acc (_, _, _, h) -> acc + h) 0 cards in
        sum + (card_gap * (List.length cards - 1))
  in
  let reason_lines =
    match ev.reason with
    | Some r when not (String.equal (String.trim r) "") ->
        wrap_full_lines ~max_cells:24 (String.trim r)
    | Some _ | None -> []
  in
  let center_main_height = 148 in
  let reason_box_height =
    if reason_lines = [] then 0 else 22 + (List.length reason_lines * 20)
  in
  let center_col_height =
    if reason_lines = [] then center_main_height
    else center_main_height + 14 + reason_box_height
  in
  let before_col_h = col_height before_cards in
  let after_col_h = col_height after_cards in
  let body_height =
    max 220 (max center_col_height (max before_col_h after_col_h))
  in
  let body_top = 140 in
  let center_top = body_top + ((body_height - center_col_height) / 2) in
  let center_mid_y = center_top + (center_main_height / 2) in
  let notes_wrapped =
    dedup_notes chart.notes
    |> List.concat_map (fun note -> wrap_full_lines ~max_cells:106 ("! " ^ note))
  in
  let notes_height =
    if notes_wrapped = [] then 0
    else 24 + (List.length notes_wrapped * 20) + 18
  in
  let footer_block_height = 86 in
  let height =
    body_top + body_height + 24 + notes_height + footer_block_height
  in
  let buffer = Buffer.create 4096 in
  let add fmt = Printf.bprintf buffer fmt in
  add
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1240\" height=\"%d\" viewBox=\"0 0 1240 %d\">\n"
    height height;
  add "<title>%s</title>\n"
    (xml (text "선택한 기억의 변화" "Selected memory change"));
  add "<rect width=\"1240\" height=\"%d\" rx=\"20\" fill=\"%s\"/>\n" height page;
  add
    "<defs><marker id=\"arrow\" markerWidth=\"8\" markerHeight=\"8\" refX=\"7\" refY=\"4\" orient=\"auto\"><path d=\"M0 1 L7 4 L0 7\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.5\"/></marker></defs>\n"
    ink;
  add "<g font-family=\"Menlo,monospace\" fill=\"%s\">\n" ink;
  let line ~x ~y ~size ?(weight = "400") ?color value =
    let fill_attr =
      match color with
      | Some c -> Printf.sprintf " fill=\"%s\"" c
      | None -> ""
    in
    add "<text x=\"%d\" y=\"%d\" font-size=\"%d\" font-weight=\"%s\"%s>%s</text>\n"
      x y size weight fill_attr (xml value)
  in
  line ~x:32 ~y:43 ~size:26 ~weight:"700" (text "기억의 변화" "Memory change");
  line ~x:32 ~y:73 ~size:14
    (Printf.sprintf "r%d  ·  %s" ev.revision
       (format_instant ~tz_offset_sec ~now ev.recorded_at));
  line ~x:32 ~y:118 ~size:16 ~weight:"700"
    (Printf.sprintf "%s  %02d" (text "이전 기억" "Before") (List.length ev.before));
  line ~x:504 ~y:118 ~size:16 ~weight:"700" (text "선택한 변화" "Selected change");
  line ~x:824 ~y:118 ~size:16 ~weight:"700"
    (Printf.sprintf "%s  %s" (text "이후 기억" "After") successor_count);
  let dash =
    match ev.kind with
    | Relation_unavailable -> " stroke-dasharray=\"6 5\""
    | Created | Reobserved | Revised | Absorbed | Retracted | Removed
    | Invalidated ->
        ""
  in
  let curve ~x1 ~y1 ~x2 ~y2 =
    let middle = (x1 + x2) / 2 in
    add
      "<path d=\"M%d %d C%d %d %d %d %d %d\" fill=\"none\" stroke=\"%s\" stroke-width=\"1.5\"%s marker-end=\"url(#arrow)\"/>\n"
      x1 y1 middle y1 middle y2 x2 y2 ink dash
  in
  let layout_cards total_h cards =
    let start_y = body_top + ((body_height - total_h) / 2) in
    let rec loop y = function
      | [] -> []
      | (i, f, lines, h) :: rest -> (i, f, lines, y, h) :: loop (y + h + card_gap) rest
    in
    loop start_y cards
  in
  let before_placed = layout_cards before_col_h before_cards in
  let after_placed = layout_cards after_col_h after_cards in
  List.iter
    (fun (_, _, _, y, h) ->
      curve ~x1:416 ~y1:(y + (h / 2)) ~x2:500 ~y2:center_mid_y)
    before_placed;
  List.iter
    (fun (_, _, _, y, h) ->
      curve ~x1:740 ~y1:center_mid_y ~x2:824 ~y2:(y + (h / 2)))
    after_placed;
  let draw_cards ~x ~accent placed =
    List.iter
      (fun (i, (f : fact), lines, y, card_h) ->
        add
          "<rect x=\"%d\" y=\"%d\" width=\"384\" height=\"%d\" rx=\"14\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1.5\"/>\n"
          x y card_h panel accent;
        add "<rect x=\"%d\" y=\"%d\" width=\"3\" height=\"%d\" rx=\"1.5\" fill=\"%s\"/>\n"
          (x + 1) (y + 14) (card_h - 28) accent;
        line ~x:(x + 16) ~y:(y + 26) ~size:12 ~weight:"700"
          (Printf.sprintf "#%02d · %s" (i + 1)
             (Grapheme.truncate_to_width ~max_width:42
                (sanitize_single_line f.memory_id)));
        add
          "<line x1=\"%d\" y1=\"%d\" x2=\"%d\" y2=\"%d\" stroke=\"%s\" stroke-opacity=\"0.25\"/>\n"
          (x + 14) (y + 36) (x + 370) (y + 36) ink;
        List.iteri
          (fun row value ->
            line ~x:(x + 16) ~y:(y + 58 + (row * card_line_height)) ~size:15 value)
          lines)
      placed
  in
  draw_cards ~x:32 ~accent:before_accent before_placed;
  draw_cards ~x:824 ~accent:after_accent after_placed;
  let empty ~x value =
    let ey = body_top + ((body_height - empty_height) / 2) in
    add
      "<rect x=\"%d\" y=\"%d\" width=\"384\" height=\"%d\" rx=\"14\" fill=\"none\" stroke=\"%s\" stroke-dasharray=\"4 5\"/>\n"
      x ey empty_height ink;
    let lines = wrap_full_lines ~max_cells:34 value in
    let top_pad = max 34 (((empty_height - (List.length lines * 22)) / 2) + 14) in
    List.iteri
      (fun row line_text ->
        line ~x:(x + 18) ~y:(ey + top_pad + (row * 22)) ~size:15 line_text)
      lines
  in
  (match before_placed with
   | [] ->
       empty ~x:32
         (text "이전 본문이 기록되지 않았습니다" "No prior claim in this record")
   | _ :: _ -> ());
  (match after_placed, ev.kind with
   | [], Relation_unavailable ->
       empty ~x:824
         (text "? 후속 관계 보고 안 됨" "? Successor relation not reported")
   | ( [],
       ( Created | Reobserved | Revised | Absorbed | Retracted | Removed
       | Invalidated ) ) ->
       empty ~x:824 (text "후속 기억이 없는 변화입니다" "No successor in this change")
   | _ :: _, _ -> ());
  add
    "<rect x=\"500\" y=\"%d\" width=\"240\" height=\"%d\" rx=\"24\" fill=\"%s\" stroke=\"%s\" stroke-width=\"2\"/>\n"
    center_top center_main_height panel ink;
  List.iteri
    (fun row value ->
      line ~x:522 ~y:(center_top + 42 + (row * 23)) ~size:18 ~weight:"700" value)
    (wrap_full_lines ~max_cells:18 (kind_label ~ko ev.kind));
  line ~x:522 ~y:(center_top + 100) ~size:26 ~weight:"700"
    (Printf.sprintf "%d → %s" (List.length ev.before) successor_count);
  line ~x:522 ~y:(center_top + 126) ~size:13 (Printf.sprintf "r%d" ev.revision);
  if reason_lines <> [] then begin
    let ry = center_top + center_main_height + 14 in
    add
      "<rect x=\"500\" y=\"%d\" width=\"240\" height=\"%d\" rx=\"12\" fill=\"%s\" stroke=\"%s\" stroke-opacity=\"0.45\" stroke-width=\"1.2\"/>\n"
      ry reason_box_height panel ink;
    List.iteri
      (fun row rline ->
        line ~x:514 ~y:(ry + 22 + (row * 20)) ~size:13 rline)
      reason_lines
  end;
  if notes_wrapped <> [] then begin
    let ny = body_top + body_height + 20 in
    let nh = notes_height - 14 in
    add
      "<rect x=\"32\" y=\"%d\" width=\"1176\" height=\"%d\" rx=\"10\" fill=\"none\" stroke=\"%s\" stroke-dasharray=\"5 3\" stroke-width=\"1.2\"/>\n"
      ny nh warn_accent;
    List.iteri
      (fun idx note_line ->
        line ~x:48 ~y:(ny + 24 + (idx * 20)) ~size:13 ~color:warn_accent note_line)
      notes_wrapped
  end;
  let footer = height - 62 in
  add "<path d=\"M32 %d H1208\" stroke=\"%s\" stroke-opacity=\"0.35\"/>\n"
    (footer - 20) ink;
  line ~x:32 ~y:footer ~size:13
    (Printf.sprintf
       (if ko then "관측 범위: 최근 %d / 최대 %d회 · 연결된 변화 %d건"
        else "Observed window: latest %d / up to %d entries · %d connected changes")
       chart.journal_lines chart.limit (List.length chart.events));
  line ~x:32 ~y:(footer + 25) ~size:13
    (text "원문 전체 · Esc 목록으로 · 목록에서 Enter 원문 / Ctrl-O 연결 트리"
       "Full claims · Esc back · From the list: Enter full text / Ctrl-O connected tree");
  add "</g></svg>\n";
  Buffer.contents buffer

let palette_json = function
  | None -> `Null
  | Some palette ->
      let slot_hex n fallback =
        match Palette.ansi palette n with
        | Some rgb -> hex_of_rgb rgb
        | None -> fallback
      in
      `Assoc
        [
          ("ok", `String (slot_hex 10 "#4ade80"));
          ("info", `String (slot_hex 12 "#60a5fa"));
          ("warn", `String (slot_hex 11 "#fbbf24"));
          ("bad", `String (slot_hex 9 "#f87171"));
          ("cyan", `String (slot_hex 14 "#22d3ee"));
        ]

let formation_graph_json ?(tz_offset_sec = 0) ~ko ?now ?palette
    ?(keeper_name = "") (chart : chart) =
  let now =
    match now with
    | Some ts -> ts
    | None -> chart.selected.recorded_at
  in
  let text korean english = if ko then korean else english in
  let facts = chart.facts in
  let index = Hashtbl.create (List.length facts) in
  let fact_nodes =
    List.mapi
      (fun i (f : fact) ->
        Hashtbl.replace index f.memory_id i;
        let status, badge = fact_status ~ko chart f in
        let lines = wrap_full_lines ~max_cells:46 (fact_claim_text ~ko chart f) in
        `Assoc
          [
            ("id", `String (Printf.sprintf "F%d" i));
            ("kind", `String "fact");
            ("tag", `String (Printf.sprintf "F%d" (i + 1)));
            ("memoryId", `String (sanitize_single_line f.memory_id));
            ("status", `String status);
            ("badge", `String badge);
            ("lines", `List (List.map (fun l -> `String l) lines));
          ])
      facts
  in
  let event_nodes_and_edges =
    List.mapi
      (fun i (ev : event) ->
        let eid = Printf.sprintf "E%d" i in
        let is_selected = String.equal ev.identity chart.selected.identity in
        let timestamp = format_instant ~tz_offset_sec ~now ev.recorded_at in
        let reason_lines =
          match ev.reason with
          | Some r when not (String.equal (String.trim r) "") ->
              wrap_full_lines ~max_cells:42 (String.trim r)
          | Some _ | None -> []
        in
        let counts =
          Printf.sprintf "%d → %s" (List.length ev.before)
            (successor_count_text ev)
        in
        let node =
          `Assoc
            [
              ("id", `String eid);
              ("kind", `String "event");
              ("tag", `String (kind_label ~ko ev.kind));
              ("tone", `String (event_tone_name ev.kind));
              ("selected", `Bool is_selected);
              ("selectedLabel", `String (text "★ 선택됨" "★ Selected"));
              ("counts", `String counts);
              ("revision", `String (Printf.sprintf "r%d" ev.revision));
              ("timestamp", `String timestamp);
              ("reasonLines", `List (List.map (fun l -> `String l) reason_lines));
            ]
        in
        let is_unconfirmed = equal_event_kind ev.kind Relation_unavailable in
        let before_edges =
          List.filter_map
            (fun (f : fact) ->
              Hashtbl.find_opt index f.memory_id
              |> Option.map (fun fi ->
                     `Assoc
                       [
                         ("from", `String (Printf.sprintf "F%d" fi));
                         ("to", `String eid);
                         ( "role",
                           `String
                             (if is_unconfirmed then "unconfirmed" else "input") );
                         ("dashed", `Bool is_unconfirmed);
                       ]))
            ev.before
        in
        let after_edges =
          List.filter_map
            (fun (f : fact) ->
              Hashtbl.find_opt index f.memory_id
              |> Option.map (fun fi ->
                     `Assoc
                       [
                         ("from", `String eid);
                         ("to", `String (Printf.sprintf "F%d" fi));
                         ( "role",
                           `String
                             (if is_unconfirmed then "unconfirmed" else "output") );
                         ("dashed", `Bool is_unconfirmed);
                       ]))
            ev.after
        in
        (node, before_edges @ after_edges))
      chart.events
  in
  let event_nodes = List.map fst event_nodes_and_edges in
  let edges = List.concat_map snd event_nodes_and_edges in
  let wrapped_notes =
    dedup_notes chart.notes
    |> List.concat_map (fun note -> wrap_full_lines ~max_cells:84 note)
  in
  let subtitle =
    Printf.sprintf
      (if ko then "관측 범위: 최근 %d / 최대 %d회 · 연결된 변화 %d건 · 사실 %d건"
       else "Observed window: latest %d / up to %d entries · %d events · %d facts")
      chart.journal_lines chart.limit (List.length chart.events)
      (List.length chart.facts)
  in
  let clean_keeper = String.trim (sanitize_single_line keeper_name) in
  let title =
    if String.equal clean_keeper "" then text "기억 형성" "Memory formation"
    else text "기억 형성 · " "Memory formation · " ^ clean_keeper
  in
  let payload =
    `Assoc
      [
        ("title", `String title);
        ("subtitle", `String subtitle);
        ("palette", palette_json palette);
        ( "legend",
          `Assoc
            [
              ("retained", `String (text "유지됨" "Retained"));
              ("consumed", `String (text "이전 기억" "Prior"));
              ("unconfirmed", `String (text "보고 안 됨" "Not reported"));
              ("solid", `String (text "확인된 전이" "Confirmed transition"));
              ("dashed", `String (text "관계 보고 안 됨" "Relation not reported"));
              ( "footer",
                `String
                  (text
                     "+/- 확대·축소 · 방향키/hjkl 이동 · 0 맞춤 · Esc 목록으로"
                     "+/- zoom · arrows/hjkl pan · 0 fit · Esc back") );
            ] );
        ("notes", `List (List.map (fun n -> `String n) wrapped_notes));
        ("nodes", `List (fact_nodes @ event_nodes));
        ("edges", `List edges);
      ]
  in
  Yojson.Safe.to_string payload

let mermaid ?(tz_offset_sec = 0) ~ko ?now (chart : chart) =
  let now =
    match now with
    | Some ts -> ts
    | None -> chart.selected.recorded_at
  in
  let buffer = Buffer.create 2048 in
  let add fmt = Printf.bprintf buffer fmt in
  add "flowchart TD\n";
  add "classDef scope fill:#1e293b,stroke:#475569,color:#cbd5e1\n";
  add "classDef note fill:#422006,stroke:#f59e0b,color:#fef3c7\n";
  add "classDef retained fill:#052e16,stroke:#22c55e,color:#dcfce7\n";
  add "classDef prior fill:#082f49,stroke:#38bdf8,color:#e0f2fe\n";
  add
    "classDef unconfirmed fill:#451a03,stroke:#f59e0b,color:#fef3c7,stroke-dasharray: 5 4\n";
  add "classDef evt fill:#1e1b4b,stroke:#818cf8,color:#e0e7ff\n";
  add
    "classDef selected fill:#172554,stroke:#22d3ee,color:#ecfeff,stroke-width:2.5px\n";
  let scope =
    Printf.sprintf
      (if ko then "관측 범위: 최근 %d / 최대 %d회 · 연결된 변화 %d건"
       else "Observed window: latest %d / up to %d entries · %d events")
      chart.journal_lines chart.limit (List.length chart.events)
  in
  add "Scope[\"%s\"]:::scope\n" (escape_mermaid scope);
  dedup_notes chart.notes
  |> List.iteri (fun i note ->
         add "Note%d[\"! %s\"]:::note\n" i (mermaid_label ~max_cells:60 note));
  let facts = chart.facts in
  let index = Hashtbl.create (List.length facts) in
  List.iteri
    (fun i (f : fact) ->
      Hashtbl.replace index f.memory_id i;
      let status, badge = fact_status ~ko chart f in
      let cls =
        match status with
        | "retained" -> "retained"
        | "consumed" -> "prior"
        | _ -> "unconfirmed"
      in
      let header = Printf.sprintf "[F%d · %s · %s]" (i + 1) badge f.memory_id in
      let body = fact_claim_text ~ko chart f in
      add "F%d(\"%s<br/>%s\"):::%s\n" i (escape_mermaid header)
        (mermaid_label ~max_cells:46 body)
        cls)
    facts;
  let edge_idx = ref 0 in
  let dotted_edges = ref [] in
  List.iteri
    (fun i (ev : event) ->
      let is_selected = String.equal ev.identity chart.selected.identity in
      let selected = if is_selected then "★ " else "" in
      let header =
        Printf.sprintf "%s%s · r%d · %s" selected (kind_label ~ko ev.kind)
          ev.revision (format_instant ~tz_offset_sec ~now ev.recorded_at)
      in
      let reason_part =
        match ev.reason with
        | Some r when not (String.equal (String.trim r) "") ->
            "<br/>" ^ mermaid_label ~max_cells:42 (String.trim r)
        | Some _ | None -> ""
      in
      let cls = if is_selected then "selected" else "evt" in
      add "E%d[\"%s%s\"]:::%s\n" i (escape_mermaid header) reason_part cls;
      let is_unconfirmed = equal_event_kind ev.kind Relation_unavailable in
      let arrow = if is_unconfirmed then "-.->" else "-->" in
      let emit_edge src dst =
        add "%s %s %s\n" src arrow dst;
        if is_unconfirmed then dotted_edges := !edge_idx :: !dotted_edges;
        incr edge_idx
      in
      List.iter
        (fun (f : fact) ->
          Option.iter
            (fun fi -> emit_edge (Printf.sprintf "F%d" fi) (Printf.sprintf "E%d" i))
            (Hashtbl.find_opt index f.memory_id))
        ev.before;
      List.iter
        (fun (f : fact) ->
          Option.iter
            (fun fi -> emit_edge (Printf.sprintf "E%d" i) (Printf.sprintf "F%d" fi))
            (Hashtbl.find_opt index f.memory_id))
        ev.after)
    chart.events;
  List.iter
    (fun idx ->
      add "linkStyle %d stroke:#f59e0b,stroke-dasharray: 5 4\n" idx)
    (List.rev !dotted_edges);
  Buffer.contents buffer

let transition_mermaid ?(tz_offset_sec = 0) ~ko ?now (chart : chart) =
  let ids = identities chart.selected in
  mermaid ~tz_offset_sec ~ko ?now
    {
      chart with
      events = [ chart.selected ];
      facts =
        List.filter (fun (f : fact) -> Ids.mem f.memory_id ids) chart.facts;
    }

(* ---------- Multi-Node Category, Merge Process, Metrics & World Graphs ---------- *)

type derivation_link = {
  rule_id : string;
  premise_ids : string list;
}

type fact_basis =
  | Basis_observed
  | Basis_observed_board of {
      post_id : string;
      comment_id : string option;
    }
  | Basis_derived of derivation_link list

type category_fact = {
  memory_id : string;
  claim : string;
  category : string;
  origin : string;
  first_seen : float;
  last_seen : float;
  retrieved_count : int;
  basis : fact_basis;
  revised_from : string list;
  merged_from : string list;
}

type support_invalidation = {
  memory_id : string;
  claim : string;
  missing_premise_ids : string list;
}

type category_cluster = {
  category : string;
  pending_molt : bool;
  facts : category_fact list;
}

type category_edge_kind =
  | Edge_derives of string
  | Edge_revises
  | Edge_merges
  | Edge_invalidated_premise

type category_edge = {
  from_id : string;
  to_id : string;
  kind : category_edge_kind;
}

type category_graph = {
  keeper : string;
  revision : int;
  focus_id : string option;
  clusters : category_cluster list;
  invalidations : support_invalidation list;
  edges : category_edge list;
}

type merge_graph = {
  keeper : string;
  events : event list;
  facts : fact list;
  fact_categories : (string * string) list;
  selected_event_id : string option;
  journal_lines : int;
  limit : int;
  notes : string list;
}

type merge_chart_kind =
  | Chart_categories
  | Chart_merge_velocity

type category_metric = {
  category : string;
  observed : int;
  derived : int;
}

type revision_merge_bucket = {
  label : string;
  created : int;
  merged_or_revised : int;
  removed_or_invalidated : int;
}

type merge_metrics_chart = {
  keeper : string;
  kind : merge_chart_kind;
  categories : category_metric list;
  event_counts : (event_kind * int) list;
  buckets : revision_merge_bucket list;
}

type world_edge_kind =
  | World_supersedes
  | World_refines
  | World_contradicts
  | World_synthesizes_from

type world_claim_stage =
  | World_canonical
  | World_consolidated
  | World_working
  | World_crystallized
  | World_observed
  | World_stage_unknown of string

type world_claim_node = {
  claim_id : string;
  claim : string;
  category : string;
  scope : string;
  stage : world_claim_stage;
  supporting_keepers : string list;
  support_count : int;
  has_source_bound : bool;
}

type world_graph_edge = {
  from_id : string;
  to_id : string;
  kind : world_edge_kind;
  reason : string;
}

type world_graph = {
  claims : world_claim_node list;
  edges : world_graph_edge list;
  conflict_count : int;
}

type multi_diagram =
  | Single_lineage of chart
  | Category_graph of category_graph
  | Merge_pipeline of merge_graph
  | Merge_metrics_chart of merge_metrics_chart
  | World_graph of world_graph

let world_edge_kind_rank = function
  | World_supersedes -> 0
  | World_refines -> 1
  | World_contradicts -> 2
  | World_synthesizes_from -> 3

let equal_world_edge_kind a b =
  Int.equal (world_edge_kind_rank a) (world_edge_kind_rank b)

let world_edge_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "supersedes" -> Some World_supersedes
  | "refines" -> Some World_refines
  | "contradicts" -> Some World_contradicts
  | "synthesizes_from" -> Some World_synthesizes_from
  | _ -> None

let world_edge_kind_label ~ko = function
  | World_supersedes -> if ko then "대체" else "supersedes"
  | World_refines -> if ko then "구체화" else "refines"
  | World_contradicts -> if ko then "충돌" else "contradicts"
  | World_synthesizes_from -> if ko then "종합" else "synthesizes"

let equal_world_claim_stage a b =
  match a, b with
  | World_canonical, World_canonical
  | World_consolidated, World_consolidated
  | World_working, World_working
  | World_crystallized, World_crystallized
  | World_observed, World_observed ->
      true
  | World_stage_unknown x, World_stage_unknown y -> String.equal x y
  | ( ( World_canonical
      | World_consolidated
      | World_working
      | World_crystallized
      | World_observed
      | World_stage_unknown _ )
    , ( World_canonical
      | World_consolidated
      | World_working
      | World_crystallized
      | World_observed
      | World_stage_unknown _ ) ) ->
      false

let world_claim_stage_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "canonical" -> Some World_canonical
  | "consolidated" -> Some World_consolidated
  | "working" -> Some World_working
  | "crystallized" -> Some World_crystallized
  | "observed" -> Some World_observed
  | _ -> None

let world_claim_stage_to_string = function
  | World_canonical -> "canonical"
  | World_consolidated -> "consolidated"
  | World_working -> "working"
  | World_crystallized -> "crystallized"
  | World_observed -> "observed"
  | World_stage_unknown s ->
      let clean = String.trim (sanitize_single_line s) in
      if String.equal clean "" then "unknown" else clean

let normalize_category raw =
  let clean = String.trim (sanitize_single_line raw) in
  if String.equal clean "" then "fact" else clean

let category_edge_kind_label ~ko = function
  | Edge_derives rule ->
      let clean = String.trim (sanitize_single_line rule) in
      if String.equal clean "" then (if ko then "유도" else "derives")
      else (if ko then "유도: " else "derives: ") ^ clean
  | Edge_revises -> if ko then "수정 계승" else "revises"
  | Edge_merges -> if ko then "병합 흡수" else "merges"
  | Edge_invalidated_premise -> if ko then "근거 상실" else "missing premise"

let category_edge_kind_short = function
  | Edge_derives _ -> "derives"
  | Edge_revises -> "revises"
  | Edge_merges -> "merges"
  | Edge_invalidated_premise -> "missing_premise"

let build_category_graph ~keeper ~revision ?focus_id
    ?(pending_molt_categories = []) ?(invalidations = [])
    (facts : category_fact list) : category_graph =
  let pending_set =
    List.fold_left
      (fun acc cat -> Ids.add (normalize_category cat) acc)
      Ids.empty pending_molt_categories
  in
  let by_cat : (string, category_fact list) Hashtbl.t = Hashtbl.create 12 in
  List.iter
    (fun (f : category_fact) ->
      let cat = normalize_category f.category in
      let normalized = { f with category = cat } in
      let prev = Option.value ~default:[] (Hashtbl.find_opt by_cat cat) in
      Hashtbl.replace by_cat cat (normalized :: prev))
    facts;
  let clusters =
    Hashtbl.fold
      (fun category rev_facts acc ->
        ({
           category;
           pending_molt = Ids.mem category pending_set;
           facts = List.rev rev_facts;
         }
          : category_cluster)
        :: acc)
      by_cat []
    |> List.sort (fun (a : category_cluster) (b : category_cluster) ->
           String.compare a.category b.category)
  in
  let seen_edge = Hashtbl.create 32 in
  let edges_rev : category_edge list ref = ref [] in
  let add_edge from_id to_id kind =
    if
      (not (String.equal from_id ""))
      && (not (String.equal to_id ""))
      && not (String.equal from_id to_id)
    then begin
      let key =
        from_id ^ "\x00" ^ to_id ^ "\x00" ^ category_edge_kind_short kind
      in
      if not (Hashtbl.mem seen_edge key) then begin
        Hashtbl.add seen_edge key ();
        edges_rev := ({ from_id; to_id; kind } : category_edge) :: !edges_rev
      end
    end
  in
  List.iter
    (fun (c : category_cluster) ->
      List.iter
        (fun (f : category_fact) ->
          (match f.basis with
          | Basis_observed | Basis_observed_board _ -> ()
          | Basis_derived derivs ->
              List.iter
                (fun (d : derivation_link) ->
                  List.iter
                    (fun pid -> add_edge pid f.memory_id (Edge_derives d.rule_id))
                    d.premise_ids)
                derivs);
          List.iter (fun prev -> add_edge prev f.memory_id Edge_revises)
            f.revised_from;
          List.iter (fun prev -> add_edge prev f.memory_id Edge_merges)
            f.merged_from)
        c.facts)
    clusters;
  List.iter
    (fun (inv : support_invalidation) ->
      List.iter
        (fun pid -> add_edge pid inv.memory_id Edge_invalidated_premise)
        inv.missing_premise_ids)
    invalidations;
  {
    keeper;
    revision;
    focus_id;
    clusters;
    invalidations;
    edges = List.rev !edges_rev;
  }

let build_merge_pipeline ~keeper ?selected_event_id ?(fact_categories = [])
    (act : activity) : merge_graph =
  {
    keeper;
    events = act.events;
    facts = observed_facts act.events;
    fact_categories;
    selected_event_id;
    journal_lines = act.journal_lines;
    limit = act.limit;
    notes = act.notes;
  }

let all_event_kinds =
  [
    Created;
    Reobserved;
    Revised;
    Absorbed;
    Retracted;
    Removed;
    Invalidated;
    Relation_unavailable;
  ]

let build_merge_metrics_chart ~keeper ~kind ~(facts : category_fact list)
    ~(activity : activity option) : merge_metrics_chart =
  let cat_tbl : (string, int * int) Hashtbl.t = Hashtbl.create 12 in
  List.iter
    (fun (f : category_fact) ->
      let cat = normalize_category f.category in
      let obs, drv = Option.value ~default:(0, 0) (Hashtbl.find_opt cat_tbl cat) in
      match f.basis with
      | Basis_observed | Basis_observed_board _ ->
          Hashtbl.replace cat_tbl cat (obs + 1, drv)
      | Basis_derived _ -> Hashtbl.replace cat_tbl cat (obs, drv + 1))
    facts;
  let categories =
    Hashtbl.fold
      (fun category (observed, derived) acc ->
        { category; observed; derived } :: acc)
      cat_tbl []
    |> List.sort (fun (a : category_metric) (b : category_metric) ->
           let c =
             Int.compare (b.observed + b.derived) (a.observed + a.derived)
           in
           if c <> 0 then c else String.compare a.category b.category)
  in
  let events = match activity with Some a -> a.events | None -> [] in
  let kind_count target =
    List.fold_left
      (fun n (ev : event) -> if equal_event_kind ev.kind target then n + 1 else n)
      0 events
  in
  let event_counts = List.map (fun k -> (k, kind_count k)) all_event_kinds in
  let rev_tbl : (int, int * int * int) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (ev : event) ->
      let cr, mr, rm =
        Option.value ~default:(0, 0, 0) (Hashtbl.find_opt rev_tbl ev.revision)
      in
      let next =
        match ev.kind with
        | Created | Reobserved -> (cr + 1, mr, rm)
        | Revised | Absorbed -> (cr, mr + 1, rm)
        | Retracted | Removed | Invalidated -> (cr, mr, rm + 1)
        | Relation_unavailable -> (cr, mr, rm)
      in
      Hashtbl.replace rev_tbl ev.revision next)
    events;
  let buckets =
    Hashtbl.fold (fun rev counts acc -> (rev, counts) :: acc) rev_tbl []
    |> List.sort (fun (r1, _) (r2, _) -> Int.compare r1 r2)
    |> List.map (fun (rev, (created, merged_or_revised, removed_or_invalidated)) ->
           {
             label = Printf.sprintf "r%d" rev;
             created;
             merged_or_revised;
             removed_or_invalidated;
           })
  in
  { keeper; kind; categories; event_counts; buckets }

let build_world_graph ~(claims : world_claim_node list)
    ~(edges : world_graph_edge list) : world_graph =
  let claim_ids =
    List.fold_left
      (fun set (c : world_claim_node) -> Ids.add c.claim_id set)
      Ids.empty claims
  in
  let valid_edges =
    List.filter
      (fun (e : world_graph_edge) ->
        Ids.mem e.from_id claim_ids
        && Ids.mem e.to_id claim_ids
        && not (String.equal e.from_id e.to_id))
      edges
  in
  let conflict_count =
    List.fold_left
      (fun acc (e : world_graph_edge) ->
        match e.kind with
        | World_contradicts -> acc + 1
        | World_supersedes | World_refines | World_synthesizes_from -> acc)
      0 valid_edges
  in
  { claims; edges = valid_edges; conflict_count }

let cluster_tone_of_category = function
  | "blocker" -> "bad"
  | "constraint" -> "warn"
  | "validated_approach" | "goal" -> "ok"
  | "code_change" | "lesson" -> "cyan"
  | _ -> "info"

let short_memory_tag memory_id =
  let clean = sanitize_single_line memory_id in
  let body =
    match String.index_opt clean ':' with
    | Some i when i + 1 < String.length clean ->
        String.sub clean (i + 1) (String.length clean - i - 1)
    | Some _ | None -> clean
  in
  if String.length body <= 10 then body else String.sub body 0 10

type external_category_ref_kind =
  | External_prior_predecessor
  | External_missing_premise

let classify_external_category_refs ~is_known (edges : category_edge list) :
    (string * external_category_ref_kind) list =
  let kinds : (string, external_category_ref_kind) Hashtbl.t = Hashtbl.create 16 in
  let order = ref [] in
  let record mem_id proposed =
    if not (is_known mem_id) then
      match Hashtbl.find_opt kinds mem_id with
      | None ->
          Hashtbl.add kinds mem_id proposed;
          order := mem_id :: !order
      | Some External_missing_premise -> ()
      | Some External_prior_predecessor -> (
          match proposed with
          | External_missing_premise ->
              Hashtbl.replace kinds mem_id External_missing_premise
          | External_prior_predecessor -> ())
  in
  List.iter
    (fun (e : category_edge) ->
      (match e.kind with
      | Edge_merges | Edge_revises ->
          record e.from_id External_prior_predecessor
      | Edge_invalidated_premise | Edge_derives _ ->
          record e.from_id External_missing_premise);
      record e.to_id External_missing_premise)
    edges;
  List.rev_map (fun mem_id -> (mem_id, Hashtbl.find kinds mem_id)) !order

let category_graph_json ?(tz_offset_sec = 0) ~ko ?now ?palette
    (graph : category_graph) =
  let text korean english = if ko then korean else english in
  let now =
    match now with
    | Some ts -> ts
    | None ->
        List.fold_left
          (fun acc (c : category_cluster) ->
            List.fold_left
              (fun a (f : category_fact) -> Float.max a f.last_seen)
              acc c.facts)
          0.0 graph.clusters
  in
  let fact_id_to_node : (string, string) Hashtbl.t = Hashtbl.create 32 in
  let clusters_json = ref [] in
  let nodes_json = ref [] in
  let node_seq = ref 0 in
  let next_node_id () =
    let id = Printf.sprintf "F%d" !node_seq in
    incr node_seq;
    id
  in
  List.iteri
    (fun ci (c : category_cluster) ->
      let cid = Printf.sprintf "C%d" ci in
      let drv_n =
        List.fold_left
          (fun acc (f : category_fact) ->
            match f.basis with
            | Basis_derived _ -> acc + 1
            | Basis_observed | Basis_observed_board _ -> acc)
          0 c.facts
      in
      let molt_suffix =
        if c.pending_molt then text " · 정리 대기" " · pending molt" else ""
      in
      let sub =
        Printf.sprintf
          (if ko then "%d건 (유도 %d)%s" else "%d facts (%d derived)%s")
          (List.length c.facts) drv_n molt_suffix
      in
      clusters_json :=
        `Assoc
          [
            ("id", `String cid);
            ("label", `String c.category);
            ("subtitle", `String sub);
            ( "tone",
              `String
                (if c.pending_molt then "warn"
                 else cluster_tone_of_category c.category) );
          ]
        :: !clusters_json;
      List.iter
        (fun (f : category_fact) ->
          let nid = next_node_id () in
          Hashtbl.replace fact_id_to_node f.memory_id nid;
          let is_focus =
            match graph.focus_id with
            | Some fid -> String.equal fid f.memory_id
            | None -> false
          in
          let badge =
            let basis_lbl =
              match f.basis with
              | Basis_observed -> text "관측" "Observed"
              | Basis_observed_board _ -> text "보드 관측" "Board"
              | Basis_derived d ->
                  Printf.sprintf
                    (if ko then "유도 (%d)" else "Derived (%d)")
                    (List.length d)
            in
            let ret_lbl =
              if f.retrieved_count > 0 then
                Printf.sprintf " · %dx" f.retrieved_count
              else ""
            in
            (if is_focus then "★ " else "") ^ basis_lbl ^ ret_lbl
          in
          let meta_line =
            Printf.sprintf "%s · %s" f.origin
              (format_instant ~tz_offset_sec ~now f.last_seen)
          in
          let lines =
            wrap_full_lines ~max_cells:46 f.claim @ [ meta_line ]
          in
          nodes_json :=
            `Assoc
              [
                ("id", `String nid);
                ("kind", `String "fact");
                ("cluster", `String cid);
                ("category", `String f.category);
                ("tag", `String (Printf.sprintf "F%d" !node_seq));
                ("memoryId", `String (short_memory_tag f.memory_id));
                ("status", `String "retained");
                ("selected", `Bool is_focus);
                ("badge", `String badge);
                ("lines", `List (List.map (fun l -> `String l) lines));
              ]
            :: !nodes_json)
        c.facts)
    graph.clusters;
  (* Add invalidated fact cards strictly not already owned by a category cluster *)
  let standalone_invalidations =
    let seen_inv = Hashtbl.create 8 in
    List.filter
      (fun (inv : support_invalidation) ->
        if Hashtbl.mem fact_id_to_node inv.memory_id || Hashtbl.mem seen_inv inv.memory_id then
          false
        else begin
          Hashtbl.add seen_inv inv.memory_id ();
          true
        end)
      graph.invalidations
  in
  if standalone_invalidations <> [] then begin
    let inv_cid = "C_invalidated" in
    clusters_json :=
      `Assoc
        [
          ("id", `String inv_cid);
          ("label", `String (text "근거 상실" "Support Invalidated"));
          ("subtitle", `String (Printf.sprintf "%d" (List.length standalone_invalidations)));
          ("tone", `String "bad");
        ]
      :: !clusters_json;
    List.iter
      (fun (inv : support_invalidation) ->
        let nid = next_node_id () in
        Hashtbl.replace fact_id_to_node inv.memory_id nid;
        let lines = wrap_full_lines ~max_cells:46 inv.claim in
        nodes_json :=
          `Assoc
            [
              ("id", `String nid);
              ("kind", `String "fact");
              ("cluster", `String inv_cid);
              ("category", `String (text "무효화" "invalidated"));
              ("tag", `String (Printf.sprintf "I%d" !node_seq));
              ("memoryId", `String (short_memory_tag inv.memory_id));
              ("status", `String "unconfirmed");
              ("badge", `String (text "근거 상실" "Invalidated"));
              ("lines", `List (List.map (fun l -> `String l) lines));
            ]
          :: !nodes_json)
      standalone_invalidations
  end;
  (* Classify unseen edge endpoints strictly by edge provenance:
     only [Edge_merges]/[Edge_revises] sources are prior/absorbed predecessors;
     [Edge_invalidated_premise] and unseen [Edge_derives] premises stay
     unconfirmed missing premises (matching Formation Tree's "누락 전제"). *)
  let external_refs =
    classify_external_category_refs
      ~is_known:(Hashtbl.mem fact_id_to_node)
      graph.edges
  in
  let prior_nodes, missing_nodes =
    List.fold_left
      (fun (priors, missings) (mem_id, kind) ->
        let nid = next_node_id () in
        Hashtbl.replace fact_id_to_node mem_id nid;
        match kind with
        | External_prior_predecessor -> ((nid, mem_id) :: priors, missings)
        | External_missing_premise -> (priors, (nid, mem_id) :: missings))
      ([], []) external_refs
  in
  let prior_nodes = List.rev prior_nodes in
  let missing_nodes = List.rev missing_nodes in
  let edges_json =
    List.filter_map
      (fun (e : category_edge) ->
        match
          Hashtbl.find_opt fact_id_to_node e.from_id,
          Hashtbl.find_opt fact_id_to_node e.to_id
        with
        | Some src, Some dst ->
            let role, dashed =
              match e.kind with
              | Edge_derives _ -> ("derives", false)
              | Edge_revises -> ("output", false)
              | Edge_merges -> ("output", false)
              | Edge_invalidated_premise -> ("conflict", true)
            in
            Some
              (`Assoc
                [
                  ("from", `String src);
                  ("to", `String dst);
                  ("role", `String role);
                  ("label", `String (category_edge_kind_label ~ko e.kind));
                  ("dashed", `Bool dashed);
                ])
        | (Some _ | None), (Some _ | None) -> None)
      graph.edges
  in
  if prior_nodes <> [] then begin
    let prior_cid = "C_prior" in
    clusters_json :=
      `Assoc
        [
          ("id", `String prior_cid);
          ("label", `String (text "이전 · 흡수된 기억" "Prior / Absorbed"));
          ("subtitle", `String (Printf.sprintf "%d" (List.length prior_nodes)));
          ("tone", `String "cyan");
        ]
      :: !clusters_json;
    List.iter
      (fun (nid, mem_id) ->
        nodes_json :=
          `Assoc
            [
              ("id", `String nid);
              ("kind", `String "fact");
              ("cluster", `String prior_cid);
              ("tag", `String nid);
              ("memoryId", `String (short_memory_tag mem_id));
              ("status", `String "consumed");
              ("badge", `String (text "이전 기억" "Prior"));
              ( "lines",
                `List
                  [
                    `String
                      (Printf.sprintf "%s (%s)"
                         (text "병합·대체된 선행 기억" "Merged or superseded predecessor")
                         (short_memory_tag mem_id));
                  ] );
            ]
          :: !nodes_json)
      prior_nodes
  end;
  if missing_nodes <> [] then begin
    let missing_cid = "C_missing_premises" in
    clusters_json :=
      `Assoc
        [
          ("id", `String missing_cid);
          ("label", `String (text "누락 전제 · 미확인 기억" "Missing / Unconfirmed Premises"));
          ("subtitle", `String (Printf.sprintf "%d" (List.length missing_nodes)));
          ("tone", `String "warn");
        ]
      :: !clusters_json;
    List.iter
      (fun (nid, mem_id) ->
        nodes_json :=
          `Assoc
            [
              ("id", `String nid);
              ("kind", `String "fact");
              ("cluster", `String missing_cid);
              ("tag", `String nid);
              ("memoryId", `String (short_memory_tag mem_id));
              ("status", `String "unconfirmed");
              ("badge", `String (text "누락 전제" "Missing premise"));
              ( "lines",
                `List
                  [
                    `String
                      (Printf.sprintf "%s (%s)"
                         (text "누락 전제 · 본문 보고 안 됨" "Missing premise · claim not reported")
                         (short_memory_tag mem_id));
                  ] );
            ]
          :: !nodes_json)
      missing_nodes
  end;
  let total_facts =
    List.fold_left
      (fun acc (c : category_cluster) -> acc + List.length c.facts)
      0 graph.clusters
  in
  let clean_keeper = String.trim (sanitize_single_line graph.keeper) in
  let title =
    if String.equal clean_keeper "" then
      text "기억 카테고리 · 유도 그래프" "Memory Categories & Derivation Graph"
    else
      text "기억 카테고리 · 유도 그래프 · " "Memory Categories & Graph · "
      ^ clean_keeper
  in
  let subtitle =
    Printf.sprintf
      (if ko then "r%d · 카테고리 %d개 · 사실 %d건 · 연결 %d건"
       else "r%d · %d categories · %d facts · %d links")
      graph.revision (List.length graph.clusters) total_facts
      (List.length graph.edges)
  in
  let payload =
    `Assoc
      [
        ("title", `String title);
        ("subtitle", `String subtitle);
        ("palette", palette_json palette);
        ( "legend",
          `Assoc
            [
              ("retained", `String (text "현재 사실" "Current"));
              ("consumed", `String (text "이전 기억" "Prior"));
              ("unconfirmed", `String (text "누락 전제 · 근거 상실" "Missing premise / Invalidated"));
              ("solid", `String (text "유도·병합·수정" "Derives / Merges / Revises"));
              ("dashed", `String (text "근거 상실" "Missing premise"));
              ( "footer",
                `String
                  (text "[v] Pele/Mermaid/Tree · [y] 복사 · [Esc] 닫기"
                     "[v] Pele/Mermaid/Tree · [y] Copy · [Esc] Close") );
            ] );
        ("clusters", `List (List.rev !clusters_json));
        ("nodes", `List (List.rev !nodes_json));
        ("edges", `List edges_json);
      ]
  in
  Yojson.Safe.to_string payload

type pipeline_fact_status =
  | Pipeline_retained
  | Pipeline_consumed
  | Pipeline_unconfirmed

let pipeline_fact_status_to_string = function
  | Pipeline_retained -> "retained"
  | Pipeline_consumed -> "consumed"
  | Pipeline_unconfirmed -> "unconfirmed"

let merge_pipeline_fact_status ~ko (mg : merge_graph) (f : fact) =
  let touches =
    List.filter_map
      (fun (ev : event) ->
        let in_after =
          List.exists (fun (x : fact) -> String.equal x.memory_id f.memory_id)
            ev.after
        in
        let in_before =
          List.exists (fun (x : fact) -> String.equal x.memory_id f.memory_id)
            ev.before
        in
        if in_after then Some (`After ev)
        else if in_before then Some (`Before ev)
        else None)
      mg.events
  in
  let last_touch = List.fold_left (fun _ x -> Some x) None touches in
  match non_empty_claim f.claim, last_touch with
  | None, (Some _ | None) ->
      (Pipeline_unconfirmed, if ko then "본문 보고 안 됨" else "Claim not reported")
  | Some _, Some (`After ev | `Before ev)
    when equal_event_kind ev.kind Relation_unavailable ->
      (Pipeline_unconfirmed, if ko then "관계 보고 안 됨" else "Relation not reported")
  | Some _, Some (`After _) ->
      (Pipeline_retained, if ko then "유지됨" else "Retained")
  | Some _, Some (`Before ev) ->
      let badge =
        match ev.kind with
        | Retracted -> if ko then "삭제됨" else "Retracted"
        | Removed -> if ko then "제외됨" else "Removed"
        | Invalidated -> if ko then "무효화" else "Invalidated"
        | Absorbed -> if ko then "흡수됨" else "Absorbed"
        | Revised -> if ko then "수정 전" else "Prior"
        | Created | Reobserved | Relation_unavailable ->
            if ko then "이전 기억" else "Prior"
      in
      (Pipeline_consumed, badge)
  | Some _, None ->
      (Pipeline_unconfirmed, if ko then "변화 보고 안 됨" else "Change not reported")

let merge_pipeline_json ?(tz_offset_sec = 0) ~ko ?now ?palette
    (mg : merge_graph) =
  let text korean english = if ko then korean else english in
  let now =
    match now with
    | Some ts -> ts
    | None ->
        List.fold_left
          (fun acc (ev : event) -> Float.max acc ev.recorded_at)
          0.0 mg.events
  in
  let cat_tbl : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter (fun (id, cat) -> Hashtbl.replace cat_tbl id cat) mg.fact_categories;
  let index = Hashtbl.create (List.length mg.facts) in
  let fact_nodes =
    List.mapi
      (fun i (f : fact) ->
        Hashtbl.replace index f.memory_id i;
        let status, badge = merge_pipeline_fact_status ~ko mg f in
        let claim =
          match non_empty_claim f.claim with
          | Some c -> c
          | None -> text "? 본문 보고 안 됨" "? Claim not reported"
        in
        let lines = wrap_full_lines ~max_cells:46 claim in
        let cat_field =
          match Hashtbl.find_opt cat_tbl f.memory_id with
          | Some cat -> [ ("category", `String (normalize_category cat)) ]
          | None -> []
        in
        `Assoc
          ([
             ("id", `String (Printf.sprintf "F%d" i));
             ("kind", `String "fact");
             ("tag", `String (Printf.sprintf "F%d" (i + 1)));
             ("memoryId", `String (short_memory_tag f.memory_id));
             ("status", `String (pipeline_fact_status_to_string status));
             ("badge", `String badge);
             ("lines", `List (List.map (fun l -> `String l) lines));
           ]
          @ cat_field))
      mg.facts
  in
  let event_nodes_and_edges =
    List.mapi
      (fun i (ev : event) ->
        let eid = Printf.sprintf "E%d" i in
        let is_selected =
          match mg.selected_event_id with
          | Some sid -> String.equal ev.identity sid
          | None -> false
        in
        let timestamp = format_instant ~tz_offset_sec ~now ev.recorded_at in
        let reason_lines =
          match ev.reason with
          | Some r when not (String.equal (String.trim r) "") ->
              wrap_full_lines ~max_cells:42 (String.trim r)
          | Some _ | None -> []
        in
        let counts =
          Printf.sprintf "%d → %s" (List.length ev.before)
            (successor_count_text ev)
        in
        let node =
          `Assoc
            [
              ("id", `String eid);
              ("kind", `String "event");
              ("tag", `String (kind_label ~ko ev.kind));
              ("tone", `String (event_tone_name ev.kind));
              ("selected", `Bool is_selected);
              ("selectedLabel", `String (text "★ 선택됨" "★ Selected"));
              ("counts", `String counts);
              ("revision", `String (Printf.sprintf "r%d" ev.revision));
              ("timestamp", `String timestamp);
              ("reasonLines", `List (List.map (fun l -> `String l) reason_lines));
            ]
        in
        let is_unconfirmed = equal_event_kind ev.kind Relation_unavailable in
        let is_bad =
          match ev.kind with
          | Retracted | Removed | Invalidated -> true
          | Created | Reobserved | Revised | Absorbed | Relation_unavailable ->
              false
        in
        let before_role =
          if is_unconfirmed then "unconfirmed"
          else if is_bad then "conflict"
          else "input"
        in
        let after_role =
          if is_unconfirmed then "unconfirmed"
          else match ev.kind with
          | Absorbed -> "derives"
          | Created | Reobserved | Revised | Retracted | Removed | Invalidated
          | Relation_unavailable ->
              "output"
        in
        let before_edges =
          List.filter_map
            (fun (f : fact) ->
              Hashtbl.find_opt index f.memory_id
              |> Option.map (fun fi ->
                     `Assoc
                       [
                         ("from", `String (Printf.sprintf "F%d" fi));
                         ("to", `String eid);
                         ("role", `String before_role);
                         ("dashed", `Bool is_unconfirmed);
                       ]))
            ev.before
        in
        let after_edges =
          List.filter_map
            (fun (f : fact) ->
              Hashtbl.find_opt index f.memory_id
              |> Option.map (fun fi ->
                     `Assoc
                       [
                         ("from", `String eid);
                         ("to", `String (Printf.sprintf "F%d" fi));
                         ("role", `String after_role);
                         ("dashed", `Bool is_unconfirmed);
                       ]))
            ev.after
        in
        (node, before_edges @ after_edges))
      mg.events
  in
  let event_nodes = List.map fst event_nodes_and_edges in
  let edges = List.concat_map snd event_nodes_and_edges in
  let wrapped_notes =
    dedup_notes mg.notes
    |> List.concat_map (fun note -> wrap_full_lines ~max_cells:84 note)
  in
  let clean_keeper = String.trim (sanitize_single_line mg.keeper) in
  let title =
    if String.equal clean_keeper "" then
      text "기억 병합·변천 파이프라인" "Memory Merge & Consolidation Pipeline"
    else
      text "기억 병합·변천 파이프라인 · " "Memory Merge Pipeline · " ^ clean_keeper
  in
  let subtitle =
    Printf.sprintf
      (if ko then "관측 창: %d/%d 저널 줄 · 전체 이벤트 %d건 · 사실 %d건"
       else "Observed window: %d/%d journal lines · %d events · %d facts")
      mg.journal_lines mg.limit (List.length mg.events) (List.length mg.facts)
  in
  let payload =
    `Assoc
      [
        ("title", `String title);
        ("subtitle", `String subtitle);
        ("palette", palette_json palette);
        ( "legend",
          `Assoc
            [
              ("retained", `String (text "유지됨" "Retained"));
              ("consumed", `String (text "흡수·이전" "Prior / Absorbed"));
              ("unconfirmed", `String (text "관계 미확인" "Unconfirmed"));
              ("solid", `String (text "병합·수정 확정" "Confirmed merge/revise"));
              ("dashed", `String (text "관계 미확인" "Unconfirmed relation"));
              ( "footer",
                `String
                  (text "[v] Pele/Mermaid/Tree · [y] 복사 · [Esc] 닫기"
                     "[v] Pele/Mermaid/Tree · [y] Copy · [Esc] Close") );
            ] );
        ("notes", `List (List.map (fun n -> `String n) wrapped_notes));
        ("nodes", `List (fact_nodes @ event_nodes));
        ("edges", `List edges);
      ]
  in
  Yojson.Safe.to_string payload

let world_graph_json ~ko ?palette (wg : world_graph) =
  let text korean english = if ko then korean else english in
  let by_cat : (string, world_claim_node list) Hashtbl.t = Hashtbl.create 12 in
  List.iter
    (fun (c : world_claim_node) ->
      let cat = normalize_category c.category in
      let prev = Option.value ~default:[] (Hashtbl.find_opt by_cat cat) in
      Hashtbl.replace by_cat cat (c :: prev))
    wg.claims;
  let clusters_sorted =
    Hashtbl.fold (fun cat xs acc -> (cat, List.rev xs) :: acc) by_cat []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  let id_map : (string, string) Hashtbl.t = Hashtbl.create 32 in
  let clusters_json = ref [] in
  let nodes_json = ref [] in
  let seq = ref 0 in
  List.iteri
    (fun ci (cat, claims) ->
      let cid = Printf.sprintf "WC%d" ci in
      clusters_json :=
        `Assoc
          [
            ("id", `String cid);
            ("label", `String cat);
            ("subtitle", `String (Printf.sprintf "%d" (List.length claims)));
            ("tone", `String (cluster_tone_of_category cat));
          ]
        :: !clusters_json;
      List.iter
        (fun (c : world_claim_node) ->
          let nid = Printf.sprintf "W%d" !seq in
          incr seq;
          Hashtbl.replace id_map c.claim_id nid;
          let status =
            match c.stage with
            | World_canonical | World_crystallized -> "retained"
            | World_working | World_observed | World_stage_unknown _ ->
                "unconfirmed"
            | World_consolidated -> "consumed"
          in
          let keepers_str =
            match c.supporting_keepers with
            | [] -> text "키퍼 미지정" "no keepers"
            | ks -> String.concat ", " ks
          in
          let meta =
            Printf.sprintf "%s · %s (%d)%s" c.scope keepers_str c.support_count
              (if c.has_source_bound then " · source" else "")
          in
          let lines = wrap_full_lines ~max_cells:46 c.claim @ [ meta ] in
          nodes_json :=
            `Assoc
              [
                ("id", `String nid);
                ("kind", `String "fact");
                ("cluster", `String cid);
                ("category", `String cat);
                ("tag", `String (Printf.sprintf "W%d" !seq));
                ("memoryId", `String (short_memory_tag c.claim_id));
                ("status", `String status);
                ("badge", `String (world_claim_stage_to_string c.stage));
                ("lines", `List (List.map (fun l -> `String l) lines));
              ]
            :: !nodes_json)
        claims)
    clusters_sorted;
  let edges_json =
    List.filter_map
      (fun (e : world_graph_edge) ->
        match Hashtbl.find_opt id_map e.from_id, Hashtbl.find_opt id_map e.to_id with
        | Some src, Some dst ->
            let role, dashed =
              match e.kind with
              | World_contradicts -> ("conflict", true)
              | World_synthesizes_from -> ("derives", false)
              | World_supersedes | World_refines -> ("output", false)
            in
            let lbl =
              let base = world_edge_kind_label ~ko e.kind in
              let clean_reason = String.trim (sanitize_single_line e.reason) in
              if String.equal clean_reason "" then base
              else base ^ ": " ^ Grapheme.truncate_to_width ~max_width:28 clean_reason
            in
            Some
              (`Assoc
                [
                  ("from", `String src);
                  ("to", `String dst);
                  ("role", `String role);
                  ("label", `String lbl);
                  ("dashed", `Bool dashed);
                ])
        | (Some _ | None), (Some _ | None) -> None)
      wg.edges
  in
  let payload =
    `Assoc
      [
        ("title", `String (text "월드 메모리 종합·충돌 그래프" "World Memory Synthesis & Conflict Graph"));
        ( "subtitle",
          `String
            (Printf.sprintf
               (if ko then "주장 %d건 · 관계 %d건 · 충돌 %d건"
                else "%d claims · %d edges · %d conflicts")
               (List.length wg.claims) (List.length wg.edges) wg.conflict_count) );
        ("palette", palette_json palette);
        ( "legend",
          `Assoc
            [
              ("retained", `String (text "정본(Canonical)" "Canonical"));
              ("consumed", `String (text "통합(Consolidated)" "Consolidated"));
              ("unconfirmed", `String (text "작업(Working)" "Working"));
              ("solid", `String (text "종합·구체화·대체" "Synthesizes / Refines / Supersedes"));
              ("dashed", `String (text "충돌(Contradicts)" "Contradicts"));
              ( "footer",
                `String
                  (text "[v] Pele/Mermaid/Tree · [y] 복사 · [Esc] 닫기"
                     "[v] Pele/Mermaid/Tree · [y] Copy · [Esc] Close") );
            ] );
        ("clusters", `List (List.rev !clusters_json));
        ("nodes", `List (List.rev !nodes_json));
        ("edges", `List edges_json);
      ]
  in
  Yojson.Safe.to_string payload

let merge_metrics_chart_json ~ko (mc : merge_metrics_chart) =
  let text korean english = if ko then korean else english in
  let clean_keeper = String.trim (sanitize_single_line mc.keeper) in
  let suffix = if String.equal clean_keeper "" then "" else " · " ^ clean_keeper in
  match mc.kind with
  | Chart_categories ->
      let labels, obs_vals, drv_vals =
        match mc.categories with
        | [] -> ([ text "없음" "none" ], [ 0 ], [ 0 ])
        | xs ->
            ( List.map (fun (c : category_metric) -> c.category) xs
            , List.map (fun (c : category_metric) -> c.observed) xs
            , List.map (fun (c : category_metric) -> c.derived) xs )
      in
      Yojson.Safe.to_string
        (`Assoc
          [
            ("type", `String "bar");
            ("title", `String (text "카테고리별 기억 분포" "Memory Distribution by Category" ^ suffix));
            ("xLabel", `String (text "카테고리" "Category"));
            ("yLabel", `String (text "사실 수" "Facts"));
            ("labels", `List (List.map (fun l -> `String l) labels));
            ( "series",
              `List
                [
                  `Assoc
                    [
                      ("label", `String (text "관측 (Observed)" "Observed"));
                      ("values", `List (List.map (fun n -> `Int n) obs_vals));
                    ];
                  `Assoc
                    [
                      ("label", `String (text "유도 (Derived)" "Derived"));
                      ("values", `List (List.map (fun n -> `Int n) drv_vals));
                    ];
                ] );
          ])
  | Chart_merge_velocity ->
      let labels, cr_vals, mr_vals, rm_vals =
        match mc.buckets with
        | [] -> ([ text "없음" "none" ], [ 0 ], [ 0 ], [ 0 ])
        | xs ->
            ( List.map (fun (b : revision_merge_bucket) -> b.label) xs
            , List.map (fun (b : revision_merge_bucket) -> b.created) xs
            , List.map (fun (b : revision_merge_bucket) -> b.merged_or_revised) xs
            , List.map (fun (b : revision_merge_bucket) -> b.removed_or_invalidated) xs )
      in
      Yojson.Safe.to_string
        (`Assoc
          [
            ("type", `String "bar");
            ("title", `String (text "리비전별 기억 병합·정리 추이" "Memory Merge & Consolidation Velocity" ^ suffix));
            ("xLabel", `String (text "리비전" "Revision"));
            ("yLabel", `String (text "이벤트 수" "Events"));
            ("labels", `List (List.map (fun l -> `String l) labels));
            ( "series",
              `List
                [
                  `Assoc
                    [
                      ("label", `String (text "생성·재관측" "Created"));
                      ("values", `List (List.map (fun n -> `Int n) cr_vals));
                    ];
                  `Assoc
                    [
                      ("label", `String (text "병합·수정" "Merged/Revised"));
                      ("values", `List (List.map (fun n -> `Int n) mr_vals));
                    ];
                  `Assoc
                    [
                      ("label", `String (text "철회·무효화" "Removed/Invalidated"));
                      ("values", `List (List.map (fun n -> `Int n) rm_vals));
                    ];
                ] );
          ])

let category_mermaid ~ko (graph : category_graph) =
  let text korean english = if ko then korean else english in
  let buf = Buffer.create 2048 in
  let add fmt = Printf.bprintf buf fmt in
  add "flowchart TD\n";
  add "classDef current fill:#052e16,stroke:#22c55e,color:#dcfce7\n";
  add "classDef derived fill:#1e1b4b,stroke:#818cf8,color:#e0e7ff\n";
  add "classDef focus fill:#172554,stroke:#22d3ee,color:#ecfeff,stroke-width:2.5px\n";
  add "classDef prior fill:#082f49,stroke:#38bdf8,color:#e0f2fe\n";
  add "classDef missing fill:#451a03,stroke:#f59e0b,color:#fef3c7,stroke-dasharray: 5 4\n";
  add "classDef invalid fill:#450a0a,stroke:#f87171,color:#fee2e2,stroke-dasharray: 5 4\n";
  if graph.clusters = [] && graph.invalidations = [] then begin
    add "Empty[\"%s\"]\n"
      (escape_mermaid (text "저장된 일반 기억 없음" "No ordinary memory facts"));
    Buffer.contents buf
  end
  else begin
    let node_of_mem : (string, string * string) Hashtbl.t = Hashtbl.create 32 in
    let seq = ref 0 in
    let next_id () =
      let s = Printf.sprintf "F%d" !seq in
      incr seq;
      s
    in
    (* Assign each fact to its category subgraph ID *)
    List.iteri
      (fun ci (c : category_cluster) ->
        let sub_id = Printf.sprintf "Cat%d" ci in
        List.iter
          (fun (f : category_fact) ->
            let nid = next_id () in
            Hashtbl.replace node_of_mem f.memory_id (nid, sub_id))
          c.facts)
      graph.clusters;
    let inv_sub = "CatInvalid" in
    let standalone_invalidations =
      let seen_inv = Hashtbl.create 8 in
      List.filter
        (fun (inv : support_invalidation) ->
          if Hashtbl.mem node_of_mem inv.memory_id || Hashtbl.mem seen_inv inv.memory_id then
            false
          else begin
            Hashtbl.add seen_inv inv.memory_id ();
            true
          end)
        graph.invalidations
    in
    List.iter
      (fun (inv : support_invalidation) ->
        let nid = next_id () in
        Hashtbl.replace node_of_mem inv.memory_id (nid, inv_sub))
      standalone_invalidations;
    let prior_sub = "CatPrior" in
    let missing_sub = "CatMissing" in
    let external_refs =
      classify_external_category_refs
        ~is_known:(Hashtbl.mem node_of_mem)
        graph.edges
    in
    let prior_list, missing_list =
      List.fold_left
        (fun (priors, missings) (mid, kind) ->
          let nid = next_id () in
          match kind with
          | External_prior_predecessor ->
              Hashtbl.replace node_of_mem mid (nid, prior_sub);
              ((nid, mid) :: priors, missings)
          | External_missing_premise ->
              Hashtbl.replace node_of_mem mid (nid, missing_sub);
              (priors, (nid, mid) :: missings))
        ([], []) external_refs
    in
    let prior_list = List.rev prior_list in
    let missing_list = List.rev missing_list in
    (* Partition edges: same-subgraph stay inside; cross-subgraph aggregate to cluster-to-cluster *)
    let intra_edges : (string, (string * string * category_edge_kind) list) Hashtbl.t =
      Hashtbl.create 12
    in
    let cross_edges : (string * string * string * bool, int) Hashtbl.t =
      Hashtbl.create 12
    in
    List.iter
      (fun (e : category_edge) ->
        match
          Hashtbl.find_opt node_of_mem e.from_id,
          Hashtbl.find_opt node_of_mem e.to_id
        with
        | Some (n1, s1), Some (n2, s2) ->
            if String.equal s1 s2 then begin
              let prev = Option.value ~default:[] (Hashtbl.find_opt intra_edges s1) in
              Hashtbl.replace intra_edges s1 ((n1, n2, e.kind) :: prev)
            end
            else begin
              let lbl = category_edge_kind_label ~ko e.kind in
              let dashed =
                match e.kind with
                | Edge_invalidated_premise -> true
                | Edge_derives _ | Edge_revises | Edge_merges -> false
              in
              let key = (s1, s2, lbl, dashed) in
              let cnt = Option.value ~default:0 (Hashtbl.find_opt cross_edges key) in
              Hashtbl.replace cross_edges key (cnt + 1)
            end
        | (Some _ | None), (Some _ | None) -> ())
      graph.edges;
    (* Emit category subgraphs *)
    List.iteri
      (fun ci (c : category_cluster) ->
        let sub_id = Printf.sprintf "Cat%d" ci in
        let molt = if c.pending_molt then " [molt]" else "" in
        let title =
          Printf.sprintf "%s (%d)%s" c.category (List.length c.facts) molt
        in
        add "subgraph %s[\"%s\"]\n" sub_id (escape_mermaid title);
        List.iter
          (fun (f : category_fact) ->
            match Hashtbl.find_opt node_of_mem f.memory_id with
            | None -> ()
            | Some (nid, _) ->
                let is_focus =
                  match graph.focus_id with
                  | Some fid -> String.equal fid f.memory_id
                  | None -> false
                in
                let cls =
                  if is_focus then "focus"
                  else match f.basis with
                  | Basis_derived _ -> "derived"
                  | Basis_observed | Basis_observed_board _ -> "current"
                in
                let prefix = if is_focus then "★ " else "" in
                let hdr =
                  Printf.sprintf "%s[%s] %s" prefix (short_memory_tag f.memory_id)
                    (if f.retrieved_count > 0 then
                       Printf.sprintf "%dx" f.retrieved_count
                     else "")
                in
                add "  %s(\"%s<br/>%s\"):::%s\n" nid (escape_mermaid (String.trim hdr))
                  (mermaid_label ~max_cells:38 f.claim) cls)
          c.facts;
        List.iter
          (fun (n1, n2, kind) ->
            let arrow =
              match kind with
              | Edge_invalidated_premise -> "-.->"
              | Edge_derives _ | Edge_revises | Edge_merges -> "-->"
            in
            add "  %s %s|\"%s\"| %s\n" n1 arrow
              (escape_mermaid (category_edge_kind_label ~ko kind))
              n2)
          (List.rev (Option.value ~default:[] (Hashtbl.find_opt intra_edges sub_id)));
        add "end\n")
      graph.clusters;
    if standalone_invalidations <> [] then begin
      add "subgraph %s[\"%s\"]\n" inv_sub
        (escape_mermaid (text "근거 상실" "Support Invalidated"));
      List.iter
        (fun (inv : support_invalidation) ->
          match Hashtbl.find_opt node_of_mem inv.memory_id with
          | None -> ()
          | Some (nid, owner) when String.equal owner inv_sub ->
              add "  %s(\"! %s<br/>%s\"):::invalid\n" nid
                (escape_mermaid (short_memory_tag inv.memory_id))
                (mermaid_label ~max_cells:38 inv.claim)
          | Some _ -> ())
        standalone_invalidations;
      add "end\n"
    end;
    if prior_list <> [] then begin
      add "subgraph %s[\"%s\"]\n" prior_sub
        (escape_mermaid (text "선행·흡수 기억" "Prior / Absorbed"));
      List.iter
        (fun (nid, mid) ->
          add "  %s(\"%s\"):::prior\n" nid (escape_mermaid (short_memory_tag mid)))
        prior_list;
      add "end\n"
    end;
    if missing_list <> [] then begin
      add "subgraph %s[\"%s\"]\n" missing_sub
        (escape_mermaid (text "누락 전제 · 미확인" "Missing / Unconfirmed"));
      List.iter
        (fun (nid, mid) ->
          add "  %s(\"? %s · %s\"):::missing\n" nid
            (escape_mermaid (text "누락 전제" "Missing premise"))
            (escape_mermaid (short_memory_tag mid)))
        missing_list;
      add "end\n"
    end;
    (* Emit cluster-boundary edges cleanly (never crossing into a subgraph member) *)
    let sorted_cross =
      Hashtbl.fold (fun k v acc -> (k, v) :: acc) cross_edges []
      |> List.sort (fun ((a1, b1, l1, d1), _) ((a2, b2, l2, d2), _) ->
             let c = String.compare a1 a2 in
             if c <> 0 then c
             else
               let c2 = String.compare b1 b2 in
               if c2 <> 0 then c2
               else
                 let c3 = String.compare l1 l2 in
                 if c3 <> 0 then c3 else Bool.compare d1 d2)
    in
    List.iter
      (fun ((s1, s2, lbl, dashed), cnt) ->
        let arrow = if dashed then "-.->" else "-->" in
        let edge_lbl =
          if cnt > 1 then Printf.sprintf "%s (%d)" lbl cnt else lbl
        in
        add "%s %s|\"%s\"| %s\n" s1 arrow (escape_mermaid edge_lbl) s2)
      sorted_cross;
    Buffer.contents buf
  end

let merge_pipeline_mermaid ?(tz_offset_sec = 0) ~ko ?now (mg : merge_graph) =
  let text korean english = if ko then korean else english in
  let now =
    match now with
    | Some ts -> ts
    | None ->
        List.fold_left
          (fun acc (ev : event) -> Float.max acc ev.recorded_at)
          0.0 mg.events
  in
  let buf = Buffer.create 2048 in
  let add fmt = Printf.bprintf buf fmt in
  add "flowchart TD\n";
  add "classDef scope fill:#1e293b,stroke:#475569,color:#cbd5e1\n";
  add "classDef retained fill:#052e16,stroke:#22c55e,color:#dcfce7\n";
  add "classDef prior fill:#082f49,stroke:#38bdf8,color:#e0f2fe\n";
  add "classDef unconfirmed fill:#451a03,stroke:#f59e0b,color:#fef3c7,stroke-dasharray: 5 4\n";
  add "classDef evt fill:#1e1b4b,stroke:#818cf8,color:#e0e7ff\n";
  add "classDef selected fill:#172554,stroke:#22d3ee,color:#ecfeff,stroke-width:2.5px\n";
  let scope =
    Printf.sprintf
      (if ko then "병합 파이프라인 · 저널 %d/%d줄 · 이벤트 %d건 · 사실 %d건"
       else "Merge pipeline · %d/%d journal lines · %d events · %d facts")
      mg.journal_lines mg.limit (List.length mg.events) (List.length mg.facts)
  in
  add "Scope[\"%s\"]:::scope\n" (escape_mermaid scope);
  let cat_tbl : (string, string) Hashtbl.t = Hashtbl.create 32 in
  List.iter (fun (id, cat) -> Hashtbl.replace cat_tbl id cat) mg.fact_categories;
  let index = Hashtbl.create (List.length mg.facts) in
  List.iteri
    (fun i (f : fact) ->
      Hashtbl.replace index f.memory_id i;
      let status, badge = merge_pipeline_fact_status ~ko mg f in
      let cls =
        match status with
        | Pipeline_retained -> "retained"
        | Pipeline_consumed -> "prior"
        | Pipeline_unconfirmed -> "unconfirmed"
      in
      let cat_tag =
        match Hashtbl.find_opt cat_tbl f.memory_id with
        | Some c -> " · " ^ normalize_category c
        | None -> ""
      in
      let header =
        Printf.sprintf "[F%d · %s%s · %s]" (i + 1) badge cat_tag
          (short_memory_tag f.memory_id)
      in
      let body =
        match non_empty_claim f.claim with
        | Some c -> c
        | None -> text "? 본문 보고 안 됨" "? Claim not reported"
      in
      add "F%d(\"%s<br/>%s\"):::%s\n" i (escape_mermaid header)
        (mermaid_label ~max_cells:42 body) cls)
    mg.facts;
  let edge_idx = ref 0 in
  let dotted_edges = ref [] in
  List.iteri
    (fun i (ev : event) ->
      let is_selected =
        match mg.selected_event_id with
        | Some sid -> String.equal ev.identity sid
        | None -> false
      in
      let star = if is_selected then "★ " else "" in
      let header =
        Printf.sprintf "%s%s · r%d · %s" star (kind_label ~ko ev.kind)
          ev.revision (format_instant ~tz_offset_sec ~now ev.recorded_at)
      in
      let reason_part =
        match ev.reason with
        | Some r when not (String.equal (String.trim r) "") ->
            "<br/>" ^ mermaid_label ~max_cells:38 (String.trim r)
        | Some _ | None -> ""
      in
      let cls = if is_selected then "selected" else "evt" in
      add "E%d[\"%s%s\"]:::%s\n" i (escape_mermaid header) reason_part cls;
      let is_unconfirmed = equal_event_kind ev.kind Relation_unavailable in
      let arrow = if is_unconfirmed then "-.->" else "-->" in
      let emit src dst =
        add "%s %s %s\n" src arrow dst;
        if is_unconfirmed then dotted_edges := !edge_idx :: !dotted_edges;
        incr edge_idx
      in
      List.iter
        (fun (f : fact) ->
          Option.iter
            (fun fi -> emit (Printf.sprintf "F%d" fi) (Printf.sprintf "E%d" i))
            (Hashtbl.find_opt index f.memory_id))
        ev.before;
      List.iter
        (fun (f : fact) ->
          Option.iter
            (fun fi -> emit (Printf.sprintf "E%d" i) (Printf.sprintf "F%d" fi))
            (Hashtbl.find_opt index f.memory_id))
        ev.after)
    mg.events;
  List.iter
    (fun idx -> add "linkStyle %d stroke:#f59e0b,stroke-dasharray: 5 4\n" idx)
    (List.rev !dotted_edges);
  Buffer.contents buf

let world_graph_mermaid ~ko (wg : world_graph) =
  let text korean english = if ko then korean else english in
  let buf = Buffer.create 2048 in
  let add fmt = Printf.bprintf buf fmt in
  add "flowchart TD\n";
  add "classDef canonical fill:#052e16,stroke:#22c55e,color:#dcfce7\n";
  add "classDef consolidated fill:#082f49,stroke:#38bdf8,color:#e0f2fe\n";
  add "classDef working fill:#422006,stroke:#f59e0b,color:#fef3c7\n";
  if wg.claims = [] then begin
    add "Empty[\"%s\"]\n"
      (escape_mermaid (text "월드 메모리 주장 없음" "No world memory claims"));
    Buffer.contents buf
  end
  else begin
    let id_map = Hashtbl.create (List.length wg.claims) in
    List.iteri
      (fun i (c : world_claim_node) ->
        let nid = Printf.sprintf "W%d" i in
        Hashtbl.replace id_map c.claim_id nid;
        let cls =
          match c.stage with
          | World_canonical | World_crystallized -> "canonical"
          | World_working | World_observed | World_stage_unknown _ -> "working"
          | World_consolidated -> "consolidated"
        in
        let keepers =
          match c.supporting_keepers with
          | [] -> ""
          | ks -> " · " ^ String.concat "," ks
        in
        let hdr =
          Printf.sprintf "[%s · %s%s]" (normalize_category c.category)
            (world_claim_stage_to_string c.stage)
            keepers
        in
        add "%s(\"%s<br/>%s\"):::%s\n" nid (escape_mermaid hdr)
          (mermaid_label ~max_cells:42 c.claim) cls)
      wg.claims;
    List.iter
      (fun (e : world_graph_edge) ->
        match Hashtbl.find_opt id_map e.from_id, Hashtbl.find_opt id_map e.to_id with
        | Some src, Some dst ->
            let arrow =
              match e.kind with
              | World_contradicts -> "-.->"
              | World_supersedes | World_refines | World_synthesizes_from ->
                  "-->"
            in
            add "%s %s|\"%s\"| %s\n" src arrow
              (escape_mermaid (world_edge_kind_label ~ko e.kind))
              dst
        | (Some _ | None), (Some _ | None) -> ())
      wg.edges;
    Buffer.contents buf
  end

let multi_mermaid ?tz_offset_sec ~ko ?now = function
  | Single_lineage chart -> mermaid ?tz_offset_sec ~ko ?now chart
  | Category_graph graph -> category_mermaid ~ko graph
  | Merge_pipeline mg -> merge_pipeline_mermaid ?tz_offset_sec ~ko ?now mg
  | World_graph wg -> world_graph_mermaid ~ko wg
  | Merge_metrics_chart mc ->
      let buf = Buffer.create 512 in
      let add fmt = Printf.bprintf buf fmt in
      add "flowchart TD\n";
      (match mc.kind with
      | Chart_categories ->
          if mc.categories = [] then
            add "Empty[\"%s\"]\n"
              (escape_mermaid (if ko then "카테고리 없음" else "No categories"))
          else
            List.iteri
              (fun i (c : category_metric) ->
                add "M%d[\"%s: %d (%s %d · %s %d)\"]\n" i
                  (escape_mermaid c.category)
                  (c.observed + c.derived)
                  (if ko then "관측" else "obs")
                  c.observed
                  (if ko then "유도" else "drv")
                  c.derived)
              mc.categories
      | Chart_merge_velocity ->
          if mc.buckets = [] then
            add "Empty[\"%s\"]\n"
              (escape_mermaid (if ko then "리비전 이력 없음" else "No revision history"))
          else
            List.iteri
              (fun i (b : revision_merge_bucket) ->
                add "B%d[\"%s · +%d ~%d -%d\"]\n" i
                  (escape_mermaid b.label) b.created b.merged_or_revised
                  b.removed_or_invalidated;
                if i > 0 then add "B%d --> B%d\n" (i - 1) i)
              mc.buckets);
      Buffer.contents buf
