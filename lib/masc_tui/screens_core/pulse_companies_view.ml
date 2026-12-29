open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
let caps = Presenter.default_capabilities

(* ---------- Shared Pulse Selectors & Formatters ---------- *)

let attention_items_for_grouping (m : Model.t) =
  List.map
    (fun (e : Attention.entry) : Keeper_companies.attention_item ->
      let bucket =
        match e.kind with
        | Health.Pending_ask _ -> Keeper_companies.Bucket_asks
        | Health.Held_tool_approval _ -> Keeper_companies.Bucket_approvals
        | Health.Goal_confirmation _ -> Keeper_companies.Bucket_confirmations
      in
      {
        Keeper_companies.id = e.id;
        bucket;
        kind = e.kind;
        title = e.title;
        summary = e.summary;
        created_at_unix = e.created_at_unix;
        keeper = e.keeper;
      })
    m.attention.items

let company_groups_for_pulse (m : Model.t) =
  let attn_items = attention_items_for_grouping m in
  let keeper_costs_24h = Runtime_spend_store.keeper_costs_24h_assoc m.runtime in
  Fleet_roster.company_groups_with_costs ~attention:attn_items
    ~now_unix:m.freshness.last_wall_unix ~keeper_costs_24h m.fleet

(* ---------- What the card says ---------- *)

let keepers_in groups =
  List.fold_left
    (fun total (g : Keeper_companies.company_group) -> total + List.length g.keepers)
    0 groups

let card_spec (model : Model.t) ~groups ~has_keys : Card.spec =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let keepers = keepers_in groups in
  let title, subtitle =
    match model.fleet.keepers with
    | Observed.Value _ ->
        let companies = Render_util.int_s (List.length groups) in
        let keepers = Render_util.int_s keepers in
        ( say ~ko:(companies ^ "개 자율 조직") ~en:(companies ^ " Autonomous Companies"),
          Some (say ~ko:(keepers ^ " Keeper") ~en:(keepers ^ " Keepers")) )
    | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
        (say ~ko:"자율 조직" ~en:"Autonomous Companies", None)
  in
  let warning glyph text =
    Some { Card.glyph = Some glyph; text; tone = Some Theme.Status_attention }
  in
  let badge =
    if Observed.is_stale model.fleet.keepers then
      warning Glyph.Transport_stale (say ~ko:"지연" ~en:"Stale")
    else if model.fleet.roster_truncated then
      let total = Option.value model.fleet.roster_total ~default:keepers in
      warning Glyph.Warning_triangle
        (Render_util.int_s keepers ^ "/" ^ Render_util.int_s total)
    else None
  in
  let hotkey =
    if has_keys then
      Some (say ~ko:"[4] Keepers · [Enter] 상세" ~en:"[4] Keepers · [Enter]")
    else None
  in
  { (Card.default_spec ~title) with subtitle; badge; hotkey; focused = has_keys }

let notice (model : Model.t) ~groups ~unreadable =
  let marked = Pulse_card.marked model in
  match model.fleet.keepers with
  | Observed.Loading _ ->
      Some
        (Pulse_card.Quiet
           (marked Glyph.Transport_reconnecting ~ko:"Keeper 조직 불러오는 중..."
              ~en:"Loading organizations & fleet..."))
  | Observed.Failed { reason; _ } ->
      Some (Pulse_card.Broken (marked Glyph.Live_failing ~ko:reason ~en:reason))
  | Observed.Absent | Observed.Unreported ->
      Some
        (Pulse_card.Quiet
           (marked Glyph.Live_idle ~ko:"조직 데이터 대기 중" ~en:"Awaiting fleet snapshot"))
  | Observed.Value _ when not (List.is_empty groups) -> None
  | Observed.Value _ when unreadable > 0 ->
      Some
        (Pulse_card.Broken
           (marked Glyph.Live_failing
              ~ko:(Printf.sprintf "설정을 읽지 못한 Keeper %d개" unreadable)
              ~en:(Printf.sprintf "%d Keepers with unreadable meta" unreadable)))
  | Observed.Value _ ->
      Some
        (Pulse_card.Quiet
           (marked Glyph.Live_idle ~ko:"등록된 Keeper 없음" ~en:"No Keepers registered"))

let names keepers =
  String.concat ", "
    (List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) keepers)

let failure_cause (model : Model.t) (keeper : Wire_keepers_roster.keeper_summary) =
  match Fleet_roster.diagnostics_for ~keeper:keeper.name model.fleet with
  | None -> ""
  | Some diagnostics -> (
      match (diagnostics.runtime_blocker_summary, diagnostics.last_failure_cause) with
      | Some cause, _ | None, Some cause -> " (" ^ cause ^ ")"
      | None, None -> "")

(* The Keepers that fail, rest or could not be read, in one line. The cause is
   that of the first one that fails. *)
let trouble (model : Model.t) ~failing ~resting ~unreadable =
  let marked = Pulse_card.marked model in
  let failing_part =
    match failing with
    | [] -> None
    | first :: _ ->
        let who = names failing ^ failure_cause model first in
        Some
          (marked Glyph.Live_failing ~ko:("실시간 오류: " ^ who) ~en:("Live fault: " ^ who))
  in
  let resting_part =
    match resting with
    | [] -> None
    | _ :: _ ->
        let who = names resting in
        Some (marked Glyph.Live_paused ~ko:("경로 휴식: " ^ who) ~en:("Path rest: " ^ who))
  in
  let unreadable_part =
    if unreadable = 0 then None
    else
      Some
        (Say.resolve model.lang
           (Say.make
              ~ko:(Printf.sprintf "%d 메타 오류" unreadable)
              ~en:(Printf.sprintf "%d unreadable" unreadable)))
  in
  match List.filter_map Fun.id [ failing_part; resting_part; unreadable_part ] with
  | [] -> None
  | parts ->
      let tone =
        if List.is_empty failing && unreadable = 0 then Theme.Status_attention
        else Theme.Status_critical
      in
      Some (tone, String.concat Typography.sep_dot parts)

(* ---------- What a row says ---------- *)

let sparkline_samples values =
  let sample v =
    if not (Float.is_finite v) then Chart.Series.Unread
    else if v <= 0.0 then Chart.Series.Zero
    else Chart.Series.Value v
  in
  Array.of_list (List.map sample values)

module Names = Set.Make (String)

(* The Keepers with a virtual machine of their own, and those reached by SSH. *)
type sandboxes = { vms : Names.t; sshs : Names.t }

let sandboxes_of (model : Model.t) =
  match Infra_store.sandbox_snapshot model.infra with
  | None -> { vms = Names.empty; sshs = Names.empty }
  | Some snapshot ->
      let guest (g : Wire_infra.microvm_guest) = g.keeper in
      let session (s : Wire_infra.ssh_keeper_session) = s.keeper in
      let unbound (u : Wire_infra.ssh_unbound_keeper) = u.keeper in
      let pooled (pool : Wire_infra.ssh_pool) = List.map session pool.keeper_sessions in
      {
        vms = Names.of_list (List.map guest snapshot.microvm_guests);
        sshs =
          Names.of_list
            (List.map unbound snapshot.ssh_unbound_keepers
            @ List.concat_map pooled snapshot.ssh_pools);
      }

let infra_tag ~sandboxes (g : Keeper_companies.company_group) =
  let count n unit = if n > 0 then [ Render_util.int_s n ^ unit ] else [] in
  let tag ~vm ~ssh ~docker =
    match count vm "vm" @ count ssh "ssh" with
    | [] -> String.concat "" (count docker "dk")
    | parts -> String.concat "·" parts
  in
  if g.microvm_count + g.ssh_count + g.docker_count > 0 then
    tag ~vm:g.microvm_count ~ssh:g.ssh_count ~docker:g.docker_count
  else
    let { vms; sshs } = Lazy.force sandboxes in
    let among names =
      List.length
        (List.filter
           (fun (k : Wire_keepers_roster.keeper_summary) -> Names.mem k.name names)
           g.keepers)
    in
    tag ~vm:(among vms) ~ssh:(among sshs) ~docker:0

(* What the company spent today, or else the turns or the Tasks it did. *)
let output ~lang ~done_24h (g : Keeper_companies.company_group) =
  let turns n = Format_val.format_value Format_val.Count (float_of_int n) ^ "t" in
  let total of_keeper = List.fold_left (fun n k -> n + of_keeper k) 0 g.keepers in
  let done_tasks (k : Wire_keepers_roster.keeper_summary) =
    match Lazy.force done_24h with None -> 0 | Some done_by -> done_by k.name
  in
  match Observed.to_option g.cost_24h_usd with
  | Some _ -> Format_val.format_observed Format_val.Usd g.cost_24h_usd ~lang
  | None when g.turns_24h > 0 ->
    let prefix = if g.turns_complete then "" else Say.resolve lang (Say.make ~ko:"부분 " ~en:"part ") in
    prefix ^ turns g.turns_24h
  | None ->
    let tasks = total done_tasks in
    if tasks > 0 then "+" ^ Render_util.int_s tasks ^ "t"
    else if g.turns_complete then turns 0
    else Glyph.to_utf8 Glyph.Missing_absent

(* ---------- Where the columns are ---------- *)

type column = { x : int; w : int }

type columns = {
  name : column;
  active : column;
  counts : column option;
  spark : column option;
  infra : column option;
  output : column;
}

let active_w = 5
let count_w = 3
let counts_w = 4 * count_w
let infra_w = 9
let name_min = 12

let output_label lang = Say.resolve lang (Say.make ~ko:"성과" ~en:"Output")

(* Spend the available cells on identity, activity and a complete reading
   before adding the optional columns. Only the rows in view need formatting. *)
let columns_of ~(inner : Rect.t) ~pad ~compact ~lang rows =
  let gutter = Int.max 2 pad in
  let available = Int.max 0 (inner.w - gutter - pad - active_w - 2) in
  let budget = Int.max 0 (available - name_min) in
  let wanted_name, output_w =
    List.fold_left (fun (name, width) ((group : Keeper_companies.company_group), text) ->
      let cells = Grapheme.display_width text in
      let width = if cells > budget then width else Int.max width cells in
      Int.max name (Grapheme.display_width group.company), width)
      (name_min, Int.min budget (Grapheme.display_width (output_label lang))) rows
  in
  let name_w = Int.min wanted_name (available - output_w) in
  let take left w gap =
    if left >= w + gap then Some w, left - w - gap else None, left
  in
  let spark_w = if compact then 8 else Int.max 8 (Int.min 12 (inner.w / 6)) in
  let spark, left = take (available - name_w - output_w) spark_w 2 in
  let counts, left = take left counts_w 2 in
  let infra, left = take left infra_w 1 in
  let place x gap = function
    | None -> (None, x)
    | Some w -> (Some { x; w }, x + w + gap)
  in
  let name = { x = inner.x + gutter; w = name_w + left } in
  let active = { x = name.x + name.w + 1; w = active_w } in
  let counts, x = place (active.x + active.w + 1) 2 counts in
  let spark, x = place x 2 spark in
  let infra, x = place x 1 infra in
  { name; active; counts; spark; infra; output = { x; w = output_w } }

let right_aligned (column : column) text =
  let w = Int.min column.w (Grapheme.display_width text) in
  { x = column.x + column.w - w; w }

(* ---------- Drawing ---------- *)

let counts_header =
  String.concat "  "
    (List.map Glyph.to_utf8
       [ Glyph.Action_required; Glyph.Live_working; Glyph.Live_healthy; Glyph.Live_failing ])

let draw_header grid ~(inner : Rect.t) ~(theme : Theme.t) ~(model : Model.t) ~columns =
  let clip = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
  let style = Typography.structure ~bg:(Color.of_rgb theme.surface_2) ~bold:true theme in
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let label text (column : column) =
    Pulse_card.put grid ~clip ~x:column.x ~w:column.w ~style text
  in
  let output = output_label model.lang in
  Cell_grid.fill_rect ~clip:inner grid ~rect:clip ~style ();
  label (say ~ko:"조직" ~en:"Company") columns.name;
  label (say ~ko:"활성" ~en:"Act") columns.active;
  Option.iter (label counts_header) columns.counts;
  Option.iter (label "24h") columns.spark;
  Option.iter (label (say ~ko:"인프라" ~en:"Infra")) columns.infra;
  label output (right_aligned columns.output output)

let draw_company grid ~(theme : Theme.t) ~columns ~sandboxes ~output (row : Pulse_card.row)
    (g : Keeper_companies.company_group) =
  let { Pulse_card.clip; bg; focused } = row in
  let status ~bold tone = Typography.status ~bg ~bold theme tone in
  let upright = Typography.whisper ~bg ~italic:false theme in
  let primary = Typography.primary ~bg theme in
  let structure = Typography.structure ~bg theme in
  let put style text (column : column) =
    Pulse_card.put grid ~clip ~x:column.x ~w:column.w ~style text
  in
  let health = Fleet_roster.fleet_health_counts g.keepers in
  let draw_count (column : column) i (count, tone) =
    let cell = { x = column.x + (i * count_w); w = count_w } in
    if count > 0 then put (status ~bold:true tone) (Render_util.int_s count) cell
    else put upright (Glyph.to_utf8 Glyph.Separator_dot) cell
  in
  let draw_counts column =
    List.iteri (draw_count column)
      [
        (g.attention_count, Theme.Status_attention);
        (health.working + health.degraded, Theme.Status_active);
        (health.healthy, Theme.Status_ok);
        (health.failing, Theme.Status_critical);
      ]
  in
  let draw_spark (column : column) =
    match sparkline_samples g.sparkline_24h with
    | [||] -> put (Typography.whisper ~bg theme) (Glyph.to_utf8 Glyph.Missing_absent) column
    | samples ->
        ignore
          (Chart.draw_sparkline_run ~clip grid ~x:column.x ~y:clip.y ~width:column.w ~theme
             ~bg ~unicode:caps.unicode_blocks ~gradient:Chart.Gradient.Cool_flow samples)
  in
  put (if focused then Typography.anchor ~bg theme else primary) g.company columns.name;
  put
    (if health.failing > 0 then status ~bold:true Theme.Status_attention
     else if health.active > 0 then status ~bold:false Theme.Status_ok
     else upright)
    (Render_util.int_s health.active ^ "/" ^ Render_util.int_s health.total)
    columns.active;
  Option.iter draw_counts columns.counts;
  Option.iter draw_spark columns.spark;
  Option.iter (put structure (infra_tag ~sandboxes g)) columns.infra;
  let output =
    if Grapheme.display_width output <= columns.output.w then output
    else if Observed.is_stale g.cost_24h_usd then
      Glyph.to_utf8 Glyph.Transport_stale ^ " " ^ Glyph.to_utf8 Glyph.Ellipsis
    else Glyph.to_utf8 Glyph.Ellipsis
  in
  put (if Observed.is_value g.cost_24h_usd then primary else structure)
    output (right_aligned columns.output output)

let chosen_company (model : Model.t) groups =
  let has name (g : Keeper_companies.company_group) =
    List.exists
      (fun (k : Wire_keepers_roster.keeper_summary) -> String.equal k.name name)
      g.keepers
  in
  match
    Option.bind model.fleet.selected_keeper (fun name -> List.find_index (has name) groups)
  with
  | Some index -> index
  | None -> Text_util.clamp_index (List.length groups) model.fleet.selected_index

let draw_companies grid ~(inner : Rect.t) ~theme ~(model : Model.t) ~groups ~has_keys ~bp =
  let compact =
    match bp with
    | Layout.Compact | Layout.Micro -> true
    | Layout.Wide | Layout.Standard -> false
  in
  let header = inner.h >= 2 in
  let rule = inner.h >= 4 && not compact in
  let above = Bool.to_int header + Bool.to_int rule in
  let room = Int.max 0 (inner.h - above) in
  let chosen = chosen_company model groups in
  let first, _ =
    Table.compute_viewport ~total_rows:(List.length groups) ~viewport_rows:room
      ~scroll:model.fleet.pulse_scroll_offset ~selected:(Some chosen)
  in
  let sandboxes = lazy (sandboxes_of model) in
  let done_24h = lazy (Fleet_roster.tasks_done_24h_by model.fleet) in
  let rows =
    List.drop first groups |> List.take room
    |> List.map (fun group -> group, output ~lang:model.lang ~done_24h group)
  in
  let columns =
    columns_of ~inner ~pad:(Layout.card_pad_x_for_width bp inner.w) ~compact
      ~lang:model.lang rows
  in
  if header then draw_header grid ~inner ~theme ~model ~columns;
  if rule then Card.draw_hairline grid ~rect:inner ~y:(inner.y + 1) ~theme;
  rows |> List.iteri (fun i (group, output) ->
         let row =
           Pulse_card.row grid ~inner ~theme ~y:(inner.y + above + i)
             ~chosen:(Int.equal (first + i) chosen) ~has_keys
         in
         draw_company grid ~theme ~columns ~sandboxes ~output row group)

let draw_trouble grid ~(inner : Rect.t) ~theme (tone, text) =
  let y = Rect.bottom inner - 1 in
  let clip = Rect.make ~x:inner.x ~y ~w:inner.w ~h:1 in
  Card.draw_left_rail ~tone grid ~x:inner.x ~y ~h:1 ~theme;
  Pulse_card.put grid ~clip ~x:(inner.x + 2) ~w:(inner.w - 3)
    ~style:(Typography.status ~bold:true theme tone) text

let render_companies_panel grid ~cache ~rect ~theme ~(model : Model.t) ~groups
    ~live_failing_keepers ~resting_keepers ~bp =
  if not (Rect.is_empty rect) then begin
    let has_keys = Pulse_card.has_keys model Model.Pulse_companies in
    let inner = Card.draw ~cache grid ~rect ~theme (card_spec model ~groups ~has_keys) in
    if not (Rect.is_empty inner) then
      let unreadable = List.length model.fleet.unreadable_keepers in
      match notice model ~groups ~unreadable with
      | Some notice ->
          let pad_x = Layout.card_pad_x_for_width bp inner.w in
          Pulse_card.put_notice grid ~area:(Card.pad_inner ~pad_x inner) ~theme notice
      | None -> (
          let draw_companies inner =
            draw_companies grid ~inner ~theme ~model ~groups ~has_keys ~bp
          in
          match
            trouble model ~failing:live_failing_keepers ~resting:resting_keepers ~unreadable
          with
          | Some trouble when inner.h >= 4 ->
              draw_companies (Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:(inner.h - 1));
              draw_trouble grid ~inner ~theme trouble
          | Some _ | None -> draw_companies inner)
  end
