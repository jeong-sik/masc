open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers
module Inspection = Sandbox_inspection
module Sandbox = Masc_tui_screens_core.Render_util

let is_zoomed = Model.is_zoomed_active

(* ---------- The title band ---------- *)

let company_of (model : Model.t) keeper =
  match Fleet_state.find_keeper ~name:keeper model.fleet with
  | Some k when not (String.equal (String.trim k.company) "") -> k.company
  | Some _ | None -> "ungrouped"

let where = function
  | Wire_infra.Sandbox_microvm guest -> guest.guest_name ^ " · " ^ guest.backend
  | Wire_infra.Sandbox_ssh_keeper { pool; _ } -> pool.pool_name ^ " (" ^ pool.unix_user ^ ")"
  | Wire_infra.Sandbox_ssh_unbound unbound ->
      Option.value ~default:unbound.backend unbound.remote_endpoint
  | Wire_infra.Sandbox_docker docker ->
      docker.backend ^ " · " ^ Inspection.network_mode docker.network_mode

let draw_band ~grid ~(rect : Rect.t) ~theme ~bp ~(model : Model.t) ~row entry =
  let keeper = Wire_infra.sandbox_keeper entry in
  let status = Sandbox.sandbox_status ~lang:model.lang row in
  let glyph = Option.fold ~none:"" ~some:(fun g -> Glyph.to_utf8 g ^ " ") status.glyph in
  let subtitle =
    if rect.h >= 2 then Some (company_of model keeper ^ " · " ^ where entry) else None
  in
  Card.draw_section_band ~pad_x:(H.pad_x ~bp rect) grid ~rect ~theme ~left_title:keeper
    ~right_meta:(glyph ^ status.state ^ " · " ^ status.tag)
    ?subtitle ()

(* ---------- The lines of [Sandbox_sheet] ---------- *)

let value_style ~theme = function
  | Sandbox_sheet.Plain -> None
  | Sandbox_sheet.Toned tone -> Some (H.status_style ~theme tone)
  | Sandbox_sheet.Bold tone -> Some (H.status_style ~theme ~attrs:Attr.bold tone)

let draw_gauge ~grid ~(clip : Rect.t) ~(theme : Theme.t) ({ cells; ratio } : Sandbox_sheet.gauge)
    =
  ignore
    (Chart.draw_ratio_bar_run ~clip grid ~x:(Rect.right clip - cells) ~y:clip.y ~width:cells
       ~theme ~bg:(Color.of_rgb theme.surface_1) ~unicode:true
       ~gradient:Chart.Gradient.Thermal ~ratio)

(* The counts after their label, each in its own colour. *)
let draw_counts ~grid ~(clip : Rect.t) ~theme ~key_w ~key counts =
  let quiet = H.whisper_style ~theme ~italic:false () in
  let put x ~style text =
    let max_w = Rect.right clip - x in
    x + H.put_clipped ~grid ~clip ~x ~y:clip.y ~max_w ~style text
  in
  let draw_count x (label, count, tone) =
    let style = if count > 0 then H.status_style ~theme ~attrs:Attr.bold tone else quiet in
    put x ~style (Printf.sprintf "%s %d" label count)
  in
  ignore
    (H.put_clipped ~grid ~clip ~x:clip.x ~y:clip.y ~max_w:key_w
       ~style:(H.secondary_style ~theme ()) key);
  match counts with
  | [] -> ()
  | first :: rest ->
      let x = draw_count (clip.x + key_w + 1) first in
      ignore
        (List.fold_left
           (fun x count -> draw_count (put x ~style:quiet Typography.sep_dot) count)
           x rest)

let draw_line ~grid ~(clip : Rect.t) ~theme ~lang line =
  let key_w = if clip.w >= 34 then 10 else 8 in
  match line with
  | Sandbox_sheet.Blank -> ()
  | Sandbox_sheet.Divider label ->
      H.draw_divider ~grid ~rect:clip ~y:clip.y ~theme ~label:(Say.resolve lang label) ()
  | Sandbox_sheet.Counts { key; counts } ->
      draw_counts ~grid ~clip ~theme ~key_w ~key:(Say.resolve lang key) counts
  | Sandbox_sheet.Fact { key; value; tone; gauge } ->
      let fits (gauge : Sandbox_sheet.gauge) =
        key_w + 1 + Grapheme.display_width value + 1 + gauge.cells <= clip.w
      in
      let put_value ~max_w =
        H.put_kv ~grid ~clip ~x:clip.x ~y:clip.y ~max_w ~theme ~key_w
          ~key:(Say.resolve lang key) ?value_style:(value_style ~theme tone) value
      in
      (match gauge with
      | Some gauge when fits gauge ->
          put_value ~max_w:(clip.w - gauge.cells - 1);
          draw_gauge ~grid ~clip ~theme gauge
      | Some _ | None -> put_value ~max_w:clip.w)

(* ---------- The recent logs and events ---------- *)

let draw_no_records ~grid ~(box : Rect.t) ~(theme : Theme.t) ~(model : Model.t) =
  let hint =
    if is_zoomed model then
      Say.make ~ko:"[e] Keeper 설정 · [S] SSH 풀 · [p] 프로브"
        ~en:"[e] Keeper Cfg · [S] SSH Pools · [p] Probe"
    else Say.make ~ko:"[Enter/z] 확대 보기 · [e] 설정" ~en:"[Enter/z] Zoom · [e] Config"
  in
  let put y text =
    ignore
      (H.put_clipped ~grid ~clip:box ~x:(box.x + 2) ~y ~max_w:(box.w - 2)
         ~style:(H.whisper_style ~theme ()) (Say.resolve model.lang text))
  in
  Card.draw_left_rail ~color:theme.border_inactive grid ~x:box.x ~y:box.y
    ~h:(Int.min 2 box.h) ~theme;
  put box.y
    (Say.make ~ko:"이 Keeper의 기록이 없습니다" ~en:"No retained records for this Keeper");
  if box.h >= 2 then put (box.y + 1) hint

let draw_record ~grid ~(clip : Rect.t) ~(theme : Theme.t) ~(model : Model.t) entry =
  let bg = theme.surface_0 in
  let put x ~max_w style text =
    x + H.put_clipped ~grid ~clip ~x ~y:clip.y ~max_w ~style text
  in
  let quiet = H.whisper_style ~theme ~bg () in
  let start tone =
    Card.draw_left_rail ~bg:(Color.of_rgb bg) ~tone grid ~x:clip.x ~y:clip.y ~h:1 ~theme;
    clip.x + 2
  in
  let x, style =
    match entry with
    | Infra_store.Entry_log log ->
        let level, tone = Timeline_text.level_badge log.level in
        let time = Timeline_text.time_of_day ~tz_offset_sec:model.tz_offset_sec log.ts in
        let x = put (start tone) ~max_w:8 quiet time + 1 in
        let level_style = H.status_style ~theme ~bg ~attrs:Attr.bold tone in
        (put x ~max_w:4 level_style level + 1, H.text_style ~theme ~bg ())
    | Infra_store.Entry_event event ->
        let age = H.format_age ~now_unix:model.freshness.last_wall_unix event.at_unix in
        (put (start Theme.Status_active) ~max_w:7 quiet age + 1, H.secondary_style ~theme ~bg ())
  in
  ignore (put x ~max_w:(Rect.right clip - x - 1) style (Timeline_text.message entry))

let draw_records ~grid ~(box : Rect.t) ~(theme : Theme.t) ~model ~scroll records =
  match records with
  | [] -> draw_no_records ~grid ~box ~theme ~model
  | _ :: _ ->
      Cell_grid.fill_rect ~clip:box grid ~rect:box
        ~style:(H.whisper_style ~theme ~bg:theme.surface_0 ())
        ();
      let skipped = Int.min (Int.max 0 (List.length records - box.h)) (Int.max 0 scroll) in
      List.drop skipped records |> List.take box.h
      |> List.iteri (fun i entry ->
             let clip = Rect.make ~x:box.x ~y:(box.y + i) ~w:box.w ~h:1 in
             draw_record ~grid ~clip ~theme ~model entry)

(* ---------- One sandbox that was read ---------- *)

let draw_facts ~grid ~(rect : Rect.t) ~theme ~bp ~(model : Model.t) ~scroll ~row
    (layout : Inspection.layout) entry =
  let band, below = Rect.split_v rect ~top_h:layout.band_height in
  draw_band ~grid ~rect:band ~theme ~bp ~model ~row entry;
  let content = H.pad_content ~bp below in
  if not (Rect.is_empty content) then begin
    let retained =
      match row with
      | Infra_store.Retained _ -> true
      | Infra_store.Reported _ | Infra_store.Declared _ -> false
    in
    let lang = model.lang in
    let now_unix = model.freshness.last_wall_unix in
    List.take content.h layout.rows
    |> List.iteri (fun i row ->
           let clip = Rect.make ~x:content.x ~y:(content.y + i) ~w:content.w ~h:1 in
           draw_line ~grid ~clip ~theme ~lang
             (Sandbox_sheet.line ~lang ~now_unix ~retained row));
    if layout.event_capacity > 0 then
      let box =
        Rect.make ~x:content.x
          ~y:(content.y + List.length layout.rows)
          ~w:content.w ~h:layout.event_capacity
      in
      Infra_store.sandbox_inspector_events ~keeper:(Wire_infra.sandbox_keeper entry) model.infra
      |> draw_records ~grid ~box ~theme ~model ~scroll
  end

let draw_failure_chart ~grid ~rect ~theme ~lang measurement =
  let title = Say.make ~ko:"24시간 도구 실패 원인" ~en:"Tool failures in 24 hours" in
  ignore
    (Chart.draw grid ~rect ~theme ~caps:H.default_caps ~lang ~show_title:false
       (Tool_failure_display.chart ~title (Tool_failure_display.of_sandbox measurement)))

let draw_read ~grid ~(rect : Rect.t) ~theme ~bp ~(model : Model.t) ~scroll ~row entry =
  if model.infra.show_raw_json then
    ignore
      (Json_tree.draw grid ~rect:(H.pad_content ~bp rect) ~theme ~scroll
         (Inspection.json_lines entry))
  else
    let layout =
      Inspection.layout ~zoomed:(is_zoomed model) ~height:rect.h ~infra:model.infra entry
    in
    let rect =
      match layout.chart with
      | None -> rect
      | Some (top_h, measurement) ->
          let top, below = Rect.split_v rect ~top_h in
          draw_failure_chart ~grid ~rect:(H.pad_content ~bp top) ~theme ~lang:model.lang
            measurement;
          below
    in
    if not (Rect.is_empty rect) then
      draw_facts ~grid ~rect ~theme ~bp ~model ~scroll ~row layout entry

(* ---------- The card ---------- *)

let card_spec (model : Model.t) ~selected ~focused =
  let infra = model.infra in
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let subtitle =
    match (selected, infra.sandbox_target) with
    | Some row, _ -> Some (Infra_store.sandbox_row_keeper row)
    | None, Infra_store.Target_keeper keeper -> Some keeper
    | None, Infra_store.Browse_sandboxes -> None
  in
  let badge =
    match selected with
    | Some (Infra_store.Reported _ | Infra_store.Retained _) when infra.show_raw_json ->
        Some (H.make_badge ~tone:Theme.Status_active "[Space] Json_tree ON")
    | Some (Infra_store.Reported _ | Infra_store.Retained _) when focused ->
        Some (H.make_badge ~tone:Theme.Status_historical "[Space] Json_tree")
    | Some (Infra_store.Reported _ | Infra_store.Retained _ | Infra_store.Declared _) | None ->
        None
  in
  let hotkey =
    match selected with
    | None -> None
    | Some _ when is_zoomed model ->
        Some
          (say ~ko:"[e] Keeper 설정 · [o] Keeper · [S] SSH 풀 · [p] 프로브"
             ~en:"[e] Keeper Cfg · [o] Keeper · [S] SSH Pools · [p] Probe")
    | Some _ ->
        Some
          (say ~ko:"[Enter/z] 확대 · [e] 설정 · [p] 프로브"
             ~en:"[Enter/z] Zoom · [e] Config · [p] Probe")
  in
  H.card_spec ?subtitle ?badge ~focused ?hotkey
    (say ~ko:"샌드박스 인스펙터" ~en:"Sandbox Inspector")

let draw_nothing_selected ~grid ~rect ~theme ~(model : Model.t) observed =
  match (model.infra.sandbox_target, observed) with
  | Infra_store.Target_keeper _, Observed.Value _ ->
      H.draw_empty_notice ~grid ~rect ~theme
        (Say.resolve model.lang
           (Say.make ~ko:"목록에 이 Keeper의 샌드박스가 없습니다"
              ~en:"No sandbox row for this Keeper"))
  | Infra_store.Browse_sandboxes, _
  | ( Infra_store.Target_keeper _,
      (Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _) ) ->
      H.draw_observed_placeholder ~grid ~rect ~theme ~lang:model.lang observed

(* How the row was read stands above it. *)
let draw_selected ~grid ~(inner : Rect.t) ~theme ~bp ~(model : Model.t) ~scroll row =
  let infra = model.infra in
  let keeper = Infra_store.sandbox_row_keeper row in
  let fallback =
    match Infra_store.resolve_sandbox ~keeper infra with
    | Some (_, source) -> source
    | None -> Some Infra_store.Keeper_roster
  in
  let top_h =
    Sandbox.draw_sandbox_detail_notice grid ~rect:(H.pad_content ~bp inner) ~theme
      ~lang:model.lang ~keeper ~infra ~fallback
  in
  let _, rect = Rect.split_v inner ~top_h in
  match row with
  | Infra_store.Declared { profile; _ } ->
      let profile = Wire_keepers_roster.sandbox_profile_label profile in
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp rect) ~theme
        (Say.resolve model.lang
           (Say.make ~ko:("등록 프로필 · " ^ profile) ~en:("Declared profile · " ^ profile)))
  | Infra_store.Reported entry | Infra_store.Retained entry ->
      draw_read ~grid ~rect ~theme ~bp ~model ~scroll ~row entry

let draw_sandbox_inspector ?(scroll = 0) ~grid ~cache ~rect ~theme ~bp ~(model : Model.t)
    selected observed ~focused =
  let inner = Card.draw ~cache grid ~rect ~theme (card_spec model ~selected ~focused) in
  if not (Rect.is_empty inner) then
    match selected with
    | None -> draw_nothing_selected ~grid ~rect:(H.pad_content ~bp inner) ~theme ~model observed
    | Some row -> draw_selected ~grid ~inner ~theme ~bp ~model ~scroll row
