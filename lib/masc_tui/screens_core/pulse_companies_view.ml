open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
let caps = Presenter.default_capabilities

let small_pad2_lut =
  Array.init 100 (fun n ->
      if n < 10 then Int.to_string n ^ " " else Int.to_string n)

let[@inline] int_pad2_s n =
  if n >= 0 && n < 100 then Array.unsafe_get small_pad2_lut n
  else Int.to_string n

let buckets_hdr_str =
  Glyph.to_utf8 Glyph.Action_required ^ "  " ^ Glyph.to_utf8 Glyph.Live_working
  ^ "  " ^ Glyph.to_utf8 Glyph.Live_healthy ^ "  "
  ^ Glyph.to_utf8 Glyph.Live_failing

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

let sparkline_samples_of_floats (xs : float list) =
  match xs with
  | [] -> [||]
  | _ ->
      let arr = Array.of_list xs in
      Array.map
        (fun v ->
          if not (Float.is_finite v) then Chart.Series.Unread
          else if v <= 0.0 then Chart.Series.Zero
          else Chart.Series.Value v)
        arr

(* ---------- Panel B: Autonomous Companies (0 ungrouped, sparklines, infra & spend) ---------- *)

let build_sandbox_sets (model : Model.t) =
  match Infra_store.sandbox_snapshot model.infra with
  | None -> None
  | Some sb ->
      let vm_tbl : (string, unit) Hashtbl.t =
        Hashtbl.create (Int.max 8 (List.length sb.microvm_guests))
      in
      List.iter
        (fun (x : Wire_infra.microvm_guest) -> Hashtbl.replace vm_tbl x.keeper ())
        sb.microvm_guests;
      let ssh_tbl : (string, unit) Hashtbl.t = Hashtbl.create 16 in
      List.iter
        (fun (p : Wire_infra.ssh_pool) ->
          List.iter
            (fun (s : Wire_infra.ssh_keeper_session) ->
              Hashtbl.replace ssh_tbl s.keeper ())
            p.keeper_sessions)
        sb.ssh_pools;
      List.iter
        (fun (u : Wire_infra.ssh_unbound_keeper) ->
          Hashtbl.replace ssh_tbl u.keeper ())
        sb.ssh_unbound_keepers;
      Some (vm_tbl, ssh_tbl)

let company_infra_tag ~sandbox_sets (g : Keeper_companies.company_group) =
  let vm_n, ssh_n, dk_n = (g.microvm_count, g.ssh_count, g.docker_count) in
  if vm_n + ssh_n + dk_n > 0 then
    if vm_n > 0 && ssh_n > 0 then Render_util.int_s vm_n ^ "vm·" ^ Render_util.int_s ssh_n ^ "ssh"
    else if vm_n > 0 then Render_util.int_s vm_n ^ "vm"
    else if ssh_n > 0 then Render_util.int_s ssh_n ^ "ssh"
    else Render_util.int_s dk_n ^ "dk"
  else
    match Lazy.force sandbox_sets with
    | None -> ""
    | Some (vm_tbl, ssh_tbl) ->
        let v = ref 0 and s = ref 0 in
        List.iter
          (fun (k : Wire_keepers_roster.keeper_summary) ->
            if Hashtbl.mem vm_tbl k.name then incr v;
            if Hashtbl.mem ssh_tbl k.name then incr s)
          g.keepers;
        if !v > 0 && !s > 0 then Render_util.int_s !v ^ "vm·" ^ Render_util.int_s !s ^ "ssh"
        else if !v > 0 then Render_util.int_s !v ^ "vm"
        else if !s > 0 then Render_util.int_s !s ^ "ssh"
        else ""

let build_done_tasks_by_assignee (model : Model.t) =
  let tbl : (string, int) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (t : Wire_tasks.task) ->
      match t.status with
      | Wire_tasks.Done { assignee; _ } ->
          let prev = match Hashtbl.find_opt tbl assignee with Some n -> n | None -> 0 in
          Hashtbl.replace tbl assignee (prev + 1)
      | Wire_tasks.Todo
      | Wire_tasks.Claimed _
      | Wire_tasks.InProgress _
      | Wire_tasks.AwaitingVerification _
      | Wire_tasks.Cancelled _ ->
          ())
    (Work_store.tasks model.work);
  tbl

let company_spend_or_turns ~done_by_assignee (g : Keeper_companies.company_group) =
  if g.cost_24h_usd > 0.005 then
    Format_val.format_value Format_val.Usd g.cost_24h_usd
  else if g.turns_24h > 0 then
    Format_val.format_value Format_val.Count (float_of_int g.turns_24h) ^ "t"
  else
    let tbl = Lazy.force done_by_assignee in
    let done_tasks =
      List.fold_left
        (fun acc (k : Wire_keepers_roster.keeper_summary) ->
          match Hashtbl.find_opt tbl k.name with
          | Some n -> acc + n
          | None -> acc)
        0 g.keepers
    in
    if done_tasks > 0 then "+" ^ Render_util.int_s done_tasks ^ "t"
    else
      let total_t =
        List.fold_left
          (fun acc (k : Wire_keepers_roster.keeper_summary) ->
            match Observed.to_option k.total_turns with
            | Some n -> acc + n
            | None -> acc)
          0 g.keepers
      in
      if total_t > 0 then
        Format_val.format_value Format_val.Count (float_of_int total_t) ^ "t"
      else Glyph.to_utf8 Glyph.Missing_absent

let live_failing_keepers_of_groups (groups : Keeper_companies.company_group list) =
  List.concat_map
    (fun (g : Keeper_companies.company_group) ->
      List.filter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          match k.health with
          | Wire_keepers_roster.Keeper_failing -> true
          | Wire_keepers_roster.Keeper_healthy
          | Wire_keepers_roster.Keeper_working
          | Wire_keepers_roster.Keeper_idle
          | Wire_keepers_roster.Keeper_degraded
          | Wire_keepers_roster.Keeper_recovering
          | Wire_keepers_roster.Keeper_paused
          | Wire_keepers_roster.Keeper_offline
          | Wire_keepers_roster.Keeper_booting ->
              false)
        g.keepers)
    groups

let resting_keepers_of_groups ~(fleet : Fleet_state.t)
    (groups : Keeper_companies.company_group list) =
  List.concat_map
    (fun (g : Keeper_companies.company_group) ->
      List.filter
        (fun (k : Wire_keepers_roster.keeper_summary) ->
          Option.is_some (Fleet_roster.path_rest_for ~keeper:k fleet))
        g.keepers)
    groups

let companies_panel_height ~(model : Model.t) ~live_failing_keepers
    ~resting_keepers (groups : Keeper_companies.company_group list) ~bp =
  let n = Int.max 1 (List.length groups) in
  let has_fail_banner =
    live_failing_keepers <> []
    || resting_keepers <> []
    || model.fleet.unreadable_keepers <> []
  in
  let fail_rows = if has_fail_banner then 1 else 0 in
  match bp with
  | Layout.Compact | Layout.Micro ->
      (* 2 card borders + 1 table header + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(3 + fail_rows) ~min_h:6
        ~max_h:(9 + fail_rows) ()
  | Layout.Wide | Layout.Standard ->
      (* 2 card borders + 1 table header + 1 hairline sep + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(4 + fail_rows) ~min_h:8
        ~max_h:(12 + fail_rows) ()

let render_companies_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~(groups : Keeper_companies.company_group list)
    ~live_failing_keepers ~resting_keepers ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let total_keepers =
      List.fold_left
        (fun acc (g : Keeper_companies.company_group) -> acc + List.length g.keepers)
        0 groups
    in
    let title, subtitle =
      match model.fleet.keepers with
      | Observed.Value _ ->
          let organizations = List.length groups in
          let label =
            match lang with
            | Say.Lang_ko -> Render_util.int_s organizations ^ "개 자율 조직"
            | Say.Lang_en -> Render_util.int_s organizations ^ " Autonomous Companies"
          in
          let keepers =
            match lang with
            | Say.Lang_ko -> Render_util.int_s total_keepers ^ " Keeper"
            | Say.Lang_en -> Render_util.int_s total_keepers ^ " Keepers"
          in
          let spend = Runtime_spend_store.spend_24h_breakdown model.runtime in
          let subtitle =
            match spend.system_unattributed_usd with
            | None -> keepers
            | Some usd ->
                let system =
                  match lang with Say.Lang_ko -> "시스템" | Say.Lang_en -> "Sys"
                in
                keepers ^ " · " ^ system ^ " "
                ^ Format_val.format_value Format_val.Usd usd
          in
          (label, Some subtitle)
      | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
          ( (match lang with
             | Say.Lang_ko -> "자율 조직"
             | Say.Lang_en -> "Autonomous Companies"),
            None )
    in
    let hotkey =
      Say.resolve lang
        (Say.make ~ko:"[4] Keepers · [Enter] 상세" ~en:"[4] Keepers · [Enter]")
    in
    let pane_focused =
      Pane_focus.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model)
           Model.Pulse_companies
    in
    let comp_badge =
      if Observed.is_stale model.fleet.keepers then
        Some
          {
            Card.glyph = Some Glyph.Transport_stale;
            text = Say.resolve lang (Say.make ~ko:"지연" ~en:"Stale");
            tone = Some Theme.Status_attention;
          }
      else if model.fleet.roster_truncated then
        let tot = Option.value model.fleet.roster_total ~default:total_keepers in
        Some
          {
            Card.glyph = Some Glyph.Warning_triangle;
            text = Render_util.int_s total_keepers ^ "/" ^ Render_util.int_s tot;
            tone = Some Theme.Status_attention;
          }
      else None
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          subtitle;
          badge = comp_badge;
          hotkey = (if pane_focused then Some hotkey else None);
          focused = pane_focused;
        }
    in
    if not (Rect.is_empty inner) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let hdr_bg = Color.of_rgb theme.surface_2 in
      let pad_x = Layout.card_pad_x_for_width bp inner.w in
      let whisper_st = Typography.whisper ~bg theme in
      let hdr_st = Typography.structure ~bg:hdr_bg ~bold:true theme in
      let crit_st = Typography.status ~bg ~bold:true theme Theme.Status_critical in
      match model.fleet.keepers with
      | Observed.Loading _ ->
          let msg =
            Say.resolve lang
              (Say.make
                 ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Keeper 조직 불러오는 중...")
                 ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Loading organizations & fleet..."))
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:whisper_st msg)
      | Observed.Failed { reason; _ } ->
          let msg =
            Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Live_failing) reason
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:crit_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (inner.w - (2 * pad_x)))
                  msg))
      | Observed.Absent | Observed.Unreported ->
          let msg =
            Say.resolve lang
              (Say.make
                 ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 조직 데이터 대기 중")
                 ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " Awaiting fleet snapshot"))
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:whisper_st msg)
      | Observed.Value _ -> (
          if groups = [] then
            let unreadable_count = List.length model.fleet.unreadable_keepers in
            if unreadable_count > 0 then
              let msg =
                Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "%s 설정을 읽지 못한 Keeper %d개"
                            (Glyph.to_utf8 Glyph.Live_failing) unreadable_count)
                     ~en:(Printf.sprintf "%s %d Keepers with unreadable meta"
                            (Glyph.to_utf8 Glyph.Live_failing) unreadable_count))
              in
              ignore
                (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x)
                   ~y:inner.y ~style:crit_st msg)
            else
              let msg =
                Say.resolve lang
                  (Say.make
                     ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 등록된 Keeper 없음")
                     ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " No Keepers registered"))
              in
              ignore
                (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x)
                   ~y:inner.y ~style:whisper_st msg)
          else
            let unreadable_count = List.length model.fleet.unreadable_keepers in
            let show_fail_footer =
              (live_failing_keepers <> [] || resting_keepers <> []
              || unreadable_count > 0)
              && inner.h >= 4
            in
            let table_h =
              Int.max 1 (inner.h - (if show_fail_footer then 1 else 0))
            in
            let compact =
              Layout.equal_breakpoint bp Layout.Compact
              || Layout.equal_breakpoint bp Layout.Micro
            in
            let show_hdr = table_h >= 2 in
            let show_hdr_sep = (not compact) && show_hdr && table_h >= 4 in
            let hdr_rows =
              (if show_hdr then 1 else 0) + (if show_hdr_sep then 1 else 0)
            in
            let start_y = inner.y + hdr_rows in
            let show_infra = inner.w >= 66 in
            let show_spark = inner.w >= 44 in
            let spark_w =
              if compact || inner.w < 58 then 8 else Int.min 12 (inner.w / 6)
            in
            let out_w = 7 in
            let infra_w = if show_infra then 9 else 0 in
            let act_w = 5 in
            let buckets_w = if inner.w >= 54 then 12 else 0 in
            let right_pad = pad_x in
            let left_gutter = Int.max 2 pad_x in
            let fixed_w =
              left_gutter + right_pad + act_w + 1
              + (if buckets_w > 0 then buckets_w + 2 else 0)
              + (if show_spark then spark_w + 2 else 0)
              + out_w + 1
              + (if show_infra then infra_w + 1 else 0)
            in
            let name_w = Int.max 12 (inner.w - fixed_w) in
            if show_hdr then begin
              let hdr_r = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
              Cell_grid.fill_rect ~clip:inner grid ~rect:hdr_r ~style:hdr_st ();
              let hx = ref (inner.x + left_gutter) in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                   ~style:hdr_st
                   (Grapheme.truncate_to_width ~max_width:name_w
                      (Say.resolve lang (Say.make ~ko:"조직" ~en:"Company"))));
              hx := !hx + name_w + 1;
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                   ~style:hdr_st
                   (Grapheme.truncate_to_width ~max_width:act_w
                      (Say.resolve lang (Say.make ~ko:"활성" ~en:"Act"))));
              hx := !hx + act_w + 1;
              if buckets_w > 0 then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st buckets_hdr_str);
                hx := !hx + buckets_w + 2
              end;
              if show_spark then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st
                     (Grapheme.truncate_to_width ~max_width:spark_w "24h"));
                hx := !hx + spark_w + 2
              end;
              if show_infra then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st
                     (Grapheme.truncate_to_width ~max_width:infra_w
                        (Say.resolve lang (Say.make ~ko:"인프라" ~en:"Infra"))));
                hx := !hx + infra_w + 1
              end;
              let out_hdr =
                Say.resolve lang (Say.make ~ko:"성과" ~en:"Output")
              in
              let oh_w = Grapheme.display_width out_hdr in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid
                   ~x:(Rect.right inner - right_pad - oh_w)
                   ~y:inner.y ~style:hdr_st out_hdr)
            end;
            if show_hdr_sep then
              Card.draw_hairline ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
            let groups_arr = Array.of_list groups in
            let total_groups = Array.length groups_arr in
            let sel_group_idx =
              let by_selected_keeper =
                match model.fleet.selected_keeper with
                | None -> None
                | Some name ->
                    let rec find i =
                      if i >= total_groups then None
                      else if
                        List.exists
                          (fun (m : Wire_keepers_roster.keeper_summary) ->
                            String.equal m.name name)
                          groups_arr.(i).keepers
                      then Some i
                      else find (i + 1)
                    in
                    find 0
              in
              match by_selected_keeper with
              | Some idx -> idx
              | None ->
                  if total_groups <= 0 then 0
                  else
                    Int.max 0
                      (Int.min (total_groups - 1) model.fleet.selected_index)
            in
            let sandbox_sets = lazy (build_sandbox_sets model) in
            let done_by_assignee = lazy (build_done_tasks_by_assignee model) in
            let viewport_rows = Int.max 0 (table_h - hdr_rows) in
            let start_group, _ =
              Table.compute_viewport ~total_rows:total_groups ~viewport_rows
                ~scroll:model.fleet.pulse_scroll_offset
                ~selected:(Some sel_group_idx)
            in
            let max_rows =
              Int.min viewport_rows (Int.max 0 (total_groups - start_group))
            in
            let attn_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_attention)
            in
            let work_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_active)
            in
            let ok_fg = Color.of_rgb (Theme.status_color theme Theme.Status_ok) in
            let crit_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_critical)
            in
            let mut_fg = Color.of_rgb theme.text_muted in
            let base_pri_st = Typography.primary ~bg theme in
            let base_struct_st = Typography.structure ~bg theme in
            let base_whisper_ni_st = Typography.whisper ~bg ~italic:false theme in
            let base_ok_st = Typography.status ~bg theme Theme.Status_ok in
            let base_attn_bold_st =
              Style.make ~fg:attn_fg ~bg ~attrs:Attr.bold ()
            in
            let base_work_bold_st =
              Style.make ~fg:work_fg ~bg ~attrs:Attr.bold ()
            in
            let base_ok_bold_st = Style.make ~fg:ok_fg ~bg ~attrs:Attr.bold () in
            let base_crit_bold_st =
              Style.make ~fg:crit_fg ~bg ~attrs:Attr.bold ()
            in
            let base_mut_st = Style.make ~fg:mut_fg ~bg () in
            for i = 0 to max_rows - 1 do
              let idx = start_group + i in
              let g = groups_arr.(idx) in
              let py = start_y + i in
              let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
              let is_row_selected = Int.equal idx sel_group_idx in
              let is_sel = pane_focused && is_row_selected in
              let rbg, name_st, struct_st, row_whisper_st, row_whisper_ni_st,
                  row_ok_st, row_attn_st, row_pri_st, row_mut_st,
                  row_b_attn_st, row_b_work_st, row_b_ok_st, row_b_crit_st =
                if is_sel || is_row_selected then begin
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let pri = Typography.primary ~bg:rbg theme in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_r ~style:pri ();
                  if is_sel then
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                      Glyph.Left_rail
                  else
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:
                        (Style.make ~fg:(Color.of_rgb theme.border_inactive)
                           ~bg:rbg ())
                      Glyph.Left_rail;
                  ( rbg,
                    (if is_sel then Typography.anchor ~bg:rbg theme else pri),
                    Typography.structure ~bg:rbg theme,
                    Typography.whisper ~bg:rbg theme,
                    Typography.whisper ~bg:rbg ~italic:false theme,
                    Typography.status ~bg:rbg theme Theme.Status_ok,
                    Typography.status ~bg:rbg ~bold:true theme
                      Theme.Status_attention,
                    pri,
                    Style.make ~fg:mut_fg ~bg:rbg (),
                    Style.make ~fg:attn_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:work_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:ok_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:crit_fg ~bg:rbg ~attrs:Attr.bold () )
                end
                else
                  ( bg,
                    base_pri_st,
                    base_struct_st,
                    whisper_st,
                    base_whisper_ni_st,
                    base_ok_st,
                    base_attn_bold_st,
                    base_pri_st,
                    base_mut_st,
                    base_attn_bold_st,
                    base_work_bold_st,
                    base_ok_bold_st,
                    base_crit_bold_st )
              in
              let x = ref (inner.x + left_gutter) in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:name_st
                   (Grapheme.truncate_to_width ~max_width:name_w g.company));
              x := !x + name_w + 1;
              let hc = Fleet_roster.fleet_health_counts g.keepers in
              let act_s = Render_util.int_s hc.active ^ "/" ^ Render_util.int_s hc.total in
              let act_st =
                if hc.failing > 0 then row_attn_st
                else if hc.active > 0 then row_ok_st
                else row_whisper_ni_st
              in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:act_st
                   (Grapheme.truncate_to_width ~max_width:act_w act_s));
              x := !x + act_w + 1;
              if buckets_w > 0 then begin
                let put_count n bold_st =
                  let s, st =
                    if n > 0 then (int_pad2_s n, bold_st)
                    else (Render_util.sep_dot_space, row_mut_st)
                  in
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:st s);
                  x := !x + 3
                in
                put_count g.attention_count row_b_attn_st;
                put_count (hc.working + hc.degraded) row_b_work_st;
                put_count hc.healthy row_b_ok_st;
                put_count hc.failing row_b_crit_st;
                x := !x + 2
              end;
              if show_spark then begin
                let samples = sparkline_samples_of_floats g.sparkline_24h in
                if Array.length samples > 0 then
                  ignore
                    (Chart.draw_sparkline_run ~clip:row_r grid ~x:!x ~y:py
                       ~width:spark_w ~theme ~bg:rbg
                       ~unicode:caps.unicode_blocks
                       ~gradient:Chart.Gradient.Cool_flow samples)
                else
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                       ~style:row_whisper_st
                       (Glyph.to_utf8 Glyph.Missing_absent));
                x := !x + spark_w + 2
              end;
              if show_infra then begin
                let tag = company_infra_tag ~sandbox_sets g in
                if String.length tag > 0 then
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                       ~style:struct_st
                       (Grapheme.truncate_to_width ~max_width:infra_w tag));
                x := !x + infra_w + 1
              end;
              let out_txt = company_spend_or_turns ~done_by_assignee g in
              let fit_out =
                Grapheme.truncate_to_width ~max_width:out_w out_txt
              in
              let ow = Grapheme.display_width fit_out in
              let ox = Int.max !x (Rect.right inner - right_pad - ow) in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:ox ~y:py
                   ~style:(if g.cost_24h_usd > 0.005 then row_pri_st else struct_st)
                   fit_out)
            done;
            if show_fail_footer then begin
              let fy = Rect.bottom inner - 1 in
              let fail_r = Rect.make ~x:inner.x ~y:fy ~w:inner.w ~h:1 in
              let is_critical =
                live_failing_keepers <> [] || unreadable_count > 0
              in
              let footer_tone =
                if is_critical then Theme.Status_critical
                else Theme.Status_attention
              in
              let footer_st =
                if is_critical then crit_st
                else Typography.status ~bg ~bold:true theme Theme.Status_attention
              in
              Card.draw_left_rail ~bg ~tone:footer_tone grid ~x:inner.x ~y:fy
                ~h:1 ~theme;
              let fail_part =
                match live_failing_keepers with
                | [] -> None
                | first :: _ ->
                    let names =
                      live_failing_keepers
                      |> List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
                      |> String.concat ", "
                    in
                    let cause =
                      match
                        Fleet_roster.diagnostics_for ~keeper:first.name
                          model.fleet
                      with
                      | Some d -> (
                          match
                            (d.runtime_blocker_summary, d.last_failure_cause)
                          with
                          | Some s, _ -> " (" ^ s ^ ")"
                          | None, Some c -> " (" ^ c ^ ")"
                          | None, None -> "")
                      | None -> ""
                    in
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Printf.sprintf "%s 실시간 오류: %s%s"
                                   (Glyph.to_utf8 Glyph.Live_failing)
                                   names cause)
                            ~en:(Printf.sprintf "%s Live fault: %s%s"
                                   (Glyph.to_utf8 Glyph.Live_failing)
                                   names cause)))
              in
              let rest_part =
                match resting_keepers with
                | [] -> None
                | _ :: _ ->
                    let names =
                      resting_keepers
                      |> List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
                      |> String.concat ", "
                    in
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Printf.sprintf "%s 경로 휴식: %s"
                                   (Glyph.to_utf8 Glyph.Live_paused) names)
                            ~en:(Printf.sprintf "%s Path rest: %s"
                                   (Glyph.to_utf8 Glyph.Live_paused) names)))
              in
              let unread_part =
                if unreadable_count > 0 then
                  Some
                    (Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%d 메타 오류" unreadable_count)
                          ~en:(Printf.sprintf "%d unreadable" unreadable_count)))
                else None
              in
              let line =
                String.concat Typography.sep_dot
                  (List.filter_map Fun.id [ fail_part; rest_part; unread_part ])
              in
              ignore
                (Cell_grid.put_text ~clip:fail_r grid ~x:(inner.x + 2) ~y:fy
                   ~style:footer_st
                   (Grapheme.truncate_to_width
                      ~max_width:(Int.max 0 (inner.w - 3))
                      line))
            end)
    end
