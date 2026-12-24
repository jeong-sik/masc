open Masc_tui_core
open Masc_tui_protocol

let infra_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let zoomed = Model.is_zoomed_active m in
  match m.infra.active_tab with
  | Nav.Infra_sandboxes -> (
      match Model.selected_sandbox_keeper m with
      | None -> 0
      | Some kp -> (
          let right_rect =
            if zoomed then br
            else
              let top_h =
                Sandbox_inspection.summary_height ~wide:(br.w >= 100) m.infra
              in
              let body_rect =
                match
                  Masc_tui_ui.Layout.split_v_bp bp br
                    [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; b ] -> b
                | _ -> br
              in
              if body_rect.w < 100 then Rect.empty
              else
                let ratio =
                  Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
                    ~base:0.60 m
                in
                match
                  Masc_tui_ui.Layout.split_h_bp bp body_rect
                    [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
                with
                | [ _; r ] -> r
                | _ -> Rect.empty
          in
          let inner = Surface_frame.ui_card_inner right_rect in
          if Rect.is_empty inner then 0
          else
            match Infra_store.resolve_sandbox ~keeper:kp m.infra with
            | None -> 0
            | Some (entry, fallback) ->
                let content = Surface_frame.ui_pad_content ~bp inner in
                let notice_h =
                  if Rect.is_empty content then 0
                  else
                    min content.h
                      (List.length (Sandbox_inspection.notices ~keeper:kp ~fallback m.infra))
                in
                let _, inner = Rect.split_v inner ~top_h:notice_h in
                if m.infra.show_raw_json then
                  let content = Surface_frame.ui_pad_content ~bp inner in
                  if Rect.is_empty content then 0
                  else
                    let lines =
                      Sandbox_inspection.json_lines entry
                    in
                    max 0 (List.length lines - content.h)
                else
                  let layout =
                    Sandbox_inspection.layout ~zoomed ~height:inner.h
                      ~infra:m.infra entry
                  in
                  let rem_rows = layout.event_capacity in
                  if rem_rows <= 0 then 0
                  else
                    max 0
                      (Infra_store.sandbox_inspector_event_count ~keeper:kp
                         m.infra
                      - rem_rows)))
  | Nav.Infra_repos_changes -> (
      match Infra_store.selected_change m.infra with
      | Some fc -> (
          match Infra_store.change_preview_rows fc with
          | [] -> 0
          | rows ->
              let _, right_rect =
                if zoomed then (Rect.empty, br)
                else
                  let left_ratio =
                    Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w
                      ~base:0.42 m
                  in
                  Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                    ~left_ratio ~top_ratio:0.46 bp br
              in
              let inner = Surface_frame.ui_card_inner right_rect in
              if Rect.is_empty inner then 0
              else
                let band_h = if inner.h >= 5 then 2 else 1 in
                let link_h, meta_rows =
                  match Infra_store.selected_repository m.infra with
                  | None -> (0, 0)
                  | Some r ->
                      let git_h =
                        match
                          Infra_store.repository_detail_for ~repo_id:r.id
                            m.infra
                        with
                        | Observed.Value { data = obs; _ }
                          when Option.is_some obs.git_status
                               || Option.is_some obs.sync_currency ->
                            1
                        | Observed.Failed _ -> 1
                        | Observed.Value _ | Observed.Loading _
                        | Observed.Absent | Observed.Unreported ->
                            0
                      in
                      let pr_h =
                        match m.infra.repository_pulls with
                        | Observed.Value { data = snap; _ } -> (
                            if Option.is_some snap.repositories_error then 1
                            else
                              match
                                Infra_store.pulls_entry_for ~repo_id:r.id
                                  m.infra
                              with
                              | Some entry -> (
                                  match
                                    Wire_infra.classify_pr_entry_state
                                      entry.state
                                  with
                                  | Wire_infra.Pr_entry_read ->
                                      if not zoomed then 1
                                      else
                                        let pr_n = List.length entry.pulls in
                                        let avail =
                                          max 0 (inner.h - band_h - 1 - git_h - 3)
                                        in
                                        if avail <= 0 || pr_n = 0 then 1
                                        else if pr_n <= min 3 avail then 1 + pr_n
                                        else if avail = 1 then 2
                                        else 2 + min 3 (avail - 1)
                                  | Wire_infra.Pr_entry_failed -> 1
                                  | Wire_infra.Pr_entry_other _ -> (
                                      match
                                        Wire_infra.classify_pulls_reader_state
                                          snap.reader_state
                                      with
                                      | Wire_infra.Reader_ready -> 0
                                      | Wire_infra.Reader_other _ -> 1))
                              | None -> (
                                  match
                                    Wire_infra.classify_pulls_reader_state
                                      snap.reader_state
                                  with
                                  | Wire_infra.Reader_ready -> 0
                                  | Wire_infra.Reader_other _ -> 1))
                        | Observed.Failed _ -> 1
                        | Observed.Loading _ | Observed.Absent
                        | Observed.Unreported ->
                            0
                      in
                      (1, git_h + pr_h)
                in
                let diff_h =
                  max 1 (inner.h - band_h - link_h - meta_rows - 1)
                in
                max 0 (List.length rows - diff_h))
      | None -> 0)
  | Nav.Infra_code ->
      let body_rect =
        match
          Masc_tui_ui.Layout.split_v br
            [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
        with
        | [ _; b ] -> b
        | _ -> br
      in
      let _, right_rect =
        if zoomed then (Rect.empty, body_rect)
        else
          let left_ratio =
            Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
              ~base:0.32 m
          in
          Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
            ~left_ratio ~top_ratio:0.42 bp body_rect
      in
      let rc = Surface_frame.ui_card_inner right_rect |> Surface_frame.ui_pad_content ~bp in
      if Rect.is_empty rc then 0
      else
        let vis_h = max 1 (rc.h - 1) in
        max 0 (Knowledge_scroll_limits.code_right_pane_line_count m - vis_h)
  | Nav.Infra_activity_logs -> (
      match Infra_store.selected_timeline_entry m.infra with
      | None -> 0
      | Some entry ->
          let body_rect =
            match
              Masc_tui_ui.Layout.split_v br
                [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> br
          in
          let _, right_rect =
            if zoomed then (Rect.empty, body_rect)
            else if m.infra.acting_rail_open && body_rect.w >= 104 then
              let left_r, mid_r =
                Sidebar_layout.activity_logs_three_pane_ratios ~total_w:body_rect.w m
              in
              match
                Masc_tui_ui.Layout.split_h_bp bp body_rect
                  [
                    Masc_tui_ui.Layout.Ratio left_r;
                    Masc_tui_ui.Layout.Ratio mid_r;
                    Masc_tui_ui.Layout.Flex 1;
                  ]
              with
              | [ l; r; _ ] -> (l, r)
              | _ ->
                  let left_ratio =
                    Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
                      ~base:0.62 m
                  in
                  Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                    ~left_ratio ~top_ratio:0.56 bp body_rect
            else
              let left_ratio =
                Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
                  ~base:0.62 m
              in
              Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                ~left_ratio ~top_ratio:0.56 bp body_rect
          in
          let inner = Surface_frame.ui_card_inner right_rect in
          if Rect.is_empty inner then 0
          else
            let band_h = if inner.h >= 6 then 2 else 1 in
            let content =
              Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
                ~h:(max 0 (inner.h - band_h))
              |> Surface_frame.ui_pad_content ~bp
            in
            if Rect.is_empty content then 0
            else (
              match entry with
              | Infra_store.Entry_log e ->
                  let msg_lines =
                    Chat_tool_output.wrap_plain_lines
                      ~width:(max 1 (content.w - 2))
                      e.message
                  in
                  let tree_lines =
                    Masc_tui_ui.Json_tree.flatten ~max_depth:5
                      ~redact_secrets:true e.details
                  in
                  let vis_tree, hidden_tree =
                    Inspector_lines.log_detail_visible_tree_lines ~fold:m.nav.detail_payload_fold
                      tree_lines
                  in
                  let tree_rows =
                    List.length vis_tree + if hidden_tree > 0 then 1 else 0
                  in
                  let total = List.length msg_lines + 2 + tree_rows in
                  max 0 (total - max 1 content.h)
              | Infra_store.Entry_event ev ->
                  let detail_lines =
                    match ev.detail with
                    | Some d when not (String.equal (String.trim d) "") ->
                        Chat_tool_output.wrap_plain_lines
                          ~width:(max 1 (content.w - 2))
                          d
                    | Some _ | None -> []
                  in
                  let sum_lines =
                    Chat_tool_output.wrap_plain_lines
                      ~width:(max 1 (content.w - 2))
                      ev.summary
                  in
                  let total =
                    List.length sum_lines + 4 + List.length detail_lines
                  in
                  max 0 (total - max 1 content.h)))

let incidents_detail_max_scroll (m : Model.t) =
  match Incidents.selected_entry m.incidents with
  | None -> 0
  | Some inc ->
      let overlay_w = max 0 m.viewport.cols in
      let overlay_h = max 0 (m.viewport.rows - 2) in
      let drawer_w =
        if overlay_w >= 110 then min 94 (overlay_w * 2 / 3)
        else max 0 (overlay_w - 2)
      in
      let drawer_h = max 0 (overlay_h - 2) in
      let inner_w = if drawer_w >= 2 && drawer_h >= 2 then drawer_w - 2 else 0 in
      let inner_h = if drawer_w >= 2 && drawer_h >= 2 then drawer_h - 2 else 0 in
      let content_r =
        Rect.make ~x:0 ~y:0 ~w:inner_w ~h:(max 0 (inner_h - 1))
      in
      let pad_x = if inner_w >= 56 then 2 else 1 in
      let theme = Theme.of_preset m.theme_preset in
      if m.incidents.zoomed then
        let d_pad = Masc_tui_ui.Card.pad_inner ~pad_x content_r in
        if Rect.is_empty d_pad then 0
        else if m.incidents.show_raw_json then
          let detail_lines =
            match Detail_text.extract_embedded_json_store inc.detail with
            | Some (prefix, json) ->
                let pref = if String.equal prefix "" then 0 else 1 in
                pref
                + List.length
                    (Masc_tui_ui.Json_tree.flatten ~max_depth:4
                       ~redact_secrets:true json)
            | None -> 1
          in
          max 0 (6 + detail_lines - max 1 d_pad.h)
        else
          let payload_w = max 0 d_pad.w in
          let payload_h = max 0 (d_pad.h - 1) in
          if payload_w <= 0 || payload_h <= 0 then 0
          else
            let detail_h = max 0 (payload_h / 2) in
            let detail_max =
              if detail_h <= 0 then 0
              else
                match Detail_text.extract_embedded_json_store inc.detail with
                | Some (prefix, parsed_json) ->
                    let used =
                      if (not (String.equal prefix "")) && detail_h >= 2 then 1
                      else 0
                    in
                    let tree_h = max 1 (detail_h - used) in
                    let lines =
                      Masc_tui_ui.Json_tree.flatten ~max_depth:4
                        ~redact_secrets:true parsed_json
                    in
                    max 0 (List.length lines - tree_h)
                | None ->
                    Detail_text.markdown_max_scroll ~theme ~width:payload_w ~height:detail_h
                      inc.detail
            in
            let filter_opt =
              match inc.source with
              | Health.Source_keeper k -> Some k
              | Health.Source_sandbox s -> Some s
              | Health.Source_runtime _
              | Health.Source_client_http
              | Health.Source_stream ->
                  None
            in
            let filtered_logs =
              match filter_opt with
              | None -> m.infra.logs
              | Some kp ->
                  List.filter
                    (fun (e : Wire_infra.system_log_entry) ->
                      Option.equal String.equal e.keeper (Some kp)
                      || String.equal e.module_name kp)
                    m.infra.logs
            in
            let log_h = max 0 (payload_h - detail_h - 1) in
            let log_max =
              if log_h > 0 then max 0 (List.length filtered_logs - log_h)
              else 0
            in
            detail_max + log_max
      else if content_r.h < 10 then 0
      else
        let detail_r =
          match
            Masc_tui_ui.Layout.split_v ~gap:1 content_r
              [ Masc_tui_ui.Layout.Ratio 0.45; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; d ] -> d
          | _ -> Rect.empty
        in
        let d_pad = Masc_tui_ui.Card.pad_inner ~pad_x detail_r in
        let payload_w = max 0 d_pad.w in
        let payload_h = max 0 (d_pad.h - 1) in
        if payload_w <= 0 || payload_h <= 0 then 0
        else
          match Detail_text.extract_embedded_json_store inc.detail with
          | Some (prefix, json) ->
              let tree_h =
                if (not (String.equal prefix "")) && payload_h >= 2 then
                  payload_h - 1
                else payload_h
              in
              let lines =
                Masc_tui_ui.Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                  json
              in
              max 0 (List.length lines - tree_h)
          | None ->
              Detail_text.markdown_max_scroll ~theme ~width:payload_w ~height:payload_h
                inc.detail
