open Masc_tui_core
open Masc_tui_protocol

let code_text_rect m =
  let bp = Surface_frame.ui_bp m in
  let panes = Infra_panes.code ~bp (Surface_frame.ui_body_rect m) m in
  snd (Infra_panes.code_text ~bp panes.detail)

(* How many rows the Code tab's detail has when its text is [cols] wide. *)
let code_rows ~cols (m : Model.t) =
  let c = m.infra.code in
  let length_of rows = Option.fold ~none:0 ~some:List.length rows in
  match c.right_mode with
  | Infra_store.Code_file -> (
      match Infra_store.open_file_for_current m.infra with
      | Some f -> List.length (String.split_on_char '\n' f.content)
      | None -> 0)
  | Infra_store.Code_search_results -> 0
  | Infra_store.Code_lsp_results -> List.length (Infra_store.lsp_hover_lines m.infra)
  | Infra_store.Code_git_status -> (
      match Infra_store.code_answer m.infra c.git_status with
      | Some status -> 2 + List.length status.changes
      | None -> 0)
  | Infra_store.Code_git_branches ->
      length_of (Infra_store.code_answer m.infra c.git_branches)
  | Infra_store.Code_git_worktrees ->
      length_of (Infra_store.code_answer m.infra c.git_worktrees)
  | Infra_store.Code_git_blame ->
      length_of
        (Option.map snd (Infra_store.code_file_answer m.infra c.git_blame))
  | Infra_store.Code_git_log ->
      length_of (Option.map snd (Infra_store.code_file_answer m.infra c.git_log))
  | Infra_store.Code_review ->
      List.length (Infra_store.review_diff_rows ~cols m.infra)

let infra_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let zoomed = Model.is_zoomed_active m in
  match m.infra.active_tab with
  | Nav.Infra_sandboxes -> (
      match Model.selected_sandbox_keeper m with
      | None -> 0
      | Some kp -> (
          let inner = Surface_frame.ui_card_inner (Infra_panes.sandboxes ~bp br m).detail in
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
      let text = code_text_rect m in
      if text.w = 0 then 0 else max 0 (code_rows ~cols:text.w m - max 1 text.h)
  | Nav.Infra_activity_logs -> (
      match Infra_store.selected_timeline_entry m.infra with
      | None -> 0
      | Some entry ->
          let panes = Activity_log_layout.panes ~bp br m in
          let _, rows =
            Activity_log_layout.detail_parts ~bp
              (Surface_frame.ui_card_inner panes.detail)
          in
          if Rect.is_empty rows then 0
          else
            Int.max 0
              (List.length
                 (Timeline_text.rows ~width:rows.w ~fold:m.nav.detail_payload_fold
                    entry)
              - rows.h))
