open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let repo_status_display ~lang = function
  | Wire_infra.Repo_active ->
      ( Glyph.Live_healthy
      , Theme.Status_ok
      , Say.resolve lang (Say.make ~ko:"활성" ~en:"active") )
  | Wire_infra.Repo_paused ->
      ( Glyph.Live_paused
      , Theme.Status_historical
      , Say.resolve lang (Say.make ~ko:"일시정지" ~en:"paused") )
  | Wire_infra.Repo_cloning ->
      ( Glyph.Live_working
      , Theme.Status_active
      , Say.resolve lang (Say.make ~ko:"복제 중" ~en:"cloning") )
  | Wire_infra.Repo_error e -> (Glyph.Live_failing, Theme.Status_critical, e)

let file_change_badge (fc : Wire_infra.file_change) =
  if not fc.succeeded then ("!", Theme.Status_critical)
  else
    match fc.change with
    | Wire_infra.Change_edit _ -> ("~", Theme.Status_active)
    | Wire_infra.Change_write _ -> ("=", Theme.Status_attention)
    | Wire_infra.Change_insert _ -> ("+", Theme.Status_ok)
    | Wire_infra.Change_from_host | Wire_infra.Change_materialize _ -> ("*", Theme.Status_historical)

let change_kind_label = function
  | Wire_infra.Change_edit { replace_all = true; _ } -> "edit replace_all"
  | Wire_infra.Change_edit { replace_all = false; _ } -> "edit"
  | Wire_infra.Change_write _ -> "write"
  | Wire_infra.Change_insert _ -> "insert"
  | Wire_infra.Change_from_host -> "from host"
  | Wire_infra.Change_materialize _ -> "materialize"

let line_counts_text (counts : Wire_infra.line_counts) =
  let side sign = function
    | Some n -> Printf.sprintf "%s%d" sign n
    | None -> ""
  in
  String.trim
    (Printf.sprintf "%s %s" (side "+" counts.added) (side "-" counts.removed))

(* Calls the server could not read or place. [incomplete] belongs to this
   repository; [unattributed] is fleet-wide because its target is unknown. *)
let activity_gap_note ~lang (activity : Wire_infra.repository_activity) =
  let incomplete =
    if activity.incomplete > 0 then
      [
        Say.resolve lang
          (Say.make
             ~ko:(Printf.sprintf "+%d건 표시 못 함" activity.incomplete)
             ~en:(Printf.sprintf "+%d not shown" activity.incomplete));
      ]
    else []
  in
  let unattributed =
    if activity.unattributed > 0 then
      [
        Say.resolve lang
          (Say.make
             ~ko:(Printf.sprintf "대상 모르는 호출 %d건" activity.unattributed)
             ~en:
               (Printf.sprintf "%d calls with unknown target"
                  activity.unattributed));
      ]
    else []
  in
  match incomplete @ unattributed with
  | [] -> None
  | parts -> Some (String.concat " · " parts)

let draw_changes_empty_state ~grid ~rect ~theme ~lang (inf : Infra_store.t) =
  match Infra_store.selected_repo_activity inf with
  | None ->
      H.draw_empty_notice ~grid ~rect ~theme
        (Say.resolve lang
           (Say.make ~ko:"선택한 저장소 없음" ~en:"No repository selected"))
  | Some (_, Observed.Value { data = activity; _ }) ->
      H.draw_empty_notice ~grid ~rect ~theme
        (Say.resolve lang
           (if activity.changes = [] then
              Say.make
                ~ko:
                  (Printf.sprintf "%g시간 동안 이 저장소 파일을 바꾼 도구 호출 없음"
                     activity.window_hours)
                ~en:
                  (Printf.sprintf
                     "No file-writing tool calls in this repo in the last %gh"
                     activity.window_hours)
            else
              Say.make ~ko:"필터에 일치하는 파일 변경 없음"
                ~en:"No file changes match filter"))
  | Some
      ( _,
        (( Observed.Loading _
         | Observed.Absent
         | Observed.Unreported
         | Observed.Failed _ ) as activity) ) ->
      H.draw_observed_placeholder ~grid ~rect ~theme ~lang activity

let empty_preview_text ~lang (fc : Wire_infra.file_change) =
  match fc.change with
  | Wire_infra.Change_from_host ->
      Say.resolve lang (Say.make ~ko:"호스트에서 받은 파일" ~en:"Received from host")
  | Wire_infra.Change_materialize { sha256 } ->
      Say.resolve lang
        (Say.make
           ~ko:("blob 내용은 기록에 없음 · sha256:" ^ sha256)
           ~en:("Blob content is not in the log · sha256:" ^ sha256))
  | Wire_infra.Change_edit _ | Wire_infra.Change_write _
  | Wire_infra.Change_insert _ ->
      Say.resolve lang
        (Say.make ~ko:"기록된 내용이 비어 있음" ~en:"The recorded text is empty")

let render_repos_changes ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let inf = model.infra in
  let zoomed = Model.is_zoomed_active model in
  let left_rect, right_rect =
    if zoomed then (Rect.empty, rect)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.42 model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.46 bp rect
  in
  let repos_rect, changes_rect =
    match
      Layout.split_v_bp bp left_rect [ Layout.Ratio 0.50; Layout.Flex 1 ]
    with
    | [ a; b ] -> (a, b)
    | _ -> (left_rect, Rect.empty)
  in
  let repos_inner =
    Card.draw ~cache grid ~rect:repos_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~hotkey:(Say.resolve lang (Say.make ~ko:"[n] 추가" ~en:"[n] Add"))
         (Say.resolve lang (Say.make ~ko:"등록된 Git 저장소" ~en:"Registered Repos")))
  in
  if not (Rect.is_empty repos_inner) then begin
    let repos = Infra_store.filtered_repositories inf in
    match inf.repositories with
    | Observed.Value _ when repos <> [] ->
        let columns : Table.column list =
          [
            {
              id = "name";
              header = Say.make ~ko:"저장소" ~en:"Repository";
              priority = 0;
              min_width = 14;
              max_width = None;
              weight = 3;
              align = Table.Left;
            };
            {
              id = "branch";
              header = Say.make ~ko:"브랜치" ~en:"Branch";
              priority = 2;
              min_width = 10;
              max_width = Some 20;
              weight = 1;
              align = Table.Left;
            };
            {
              id = "status";
              header = Say.make ~ko:"상태" ~en:"Status";
              priority = 1;
              min_width = 8;
              max_width = Some 12;
              weight = 1;
              align = Table.Left;
            };
          ]
        in
        let rows =
          List.map
            (fun (r : Wire_infra.repository) ->
              let g, tone, st = repo_status_display ~lang r.status in
              let pr_suffix =
                match Infra_store.pulls_entry_for ~repo_id:r.id inf with
                | Some e -> (
                    match Wire_infra.classify_pr_entry_state e.state with
                    | Wire_infra.Pr_entry_read when e.pulls <> [] ->
                        Printf.sprintf " · %dPR" (List.length e.pulls)
                    | Wire_infra.Pr_entry_failed -> " · PR!"
                    | Wire_infra.Pr_entry_read | Wire_infra.Pr_entry_other _ ->
                        "")
                | None -> ""
              in
              let dirty_suffix =
                match
                  Observed.to_option
                    (Infra_store.repository_detail_for ~repo_id:r.id inf)
                with
                | Some obs -> (
                    match obs.git_status with
                    | Some gs when gs.available && gs.conflicted_files > 0 ->
                        " !"
                    | Some gs when gs.available && gs.dirty -> " *"
                    | Some _ | None -> "")
                | None -> ""
              in
              {
                Table.id = r.id;
                cells =
                  [
                    ("name", Table.text_cell (r.name ^ dirty_suffix));
                    ( "branch"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                        (r.default_branch ^ pr_suffix) );
                    ("status", Table.Badge { glyph = Some g; text = st; tone });
                  ];
              })
            repos
        in
        ignore
          (Table.draw grid ~rect:repos_inner ~theme ~caps:H.default_caps ~lang
             ~col_gap:(Layout.table_col_gap bp) ~scroll:inf.scroll_offset
             ~selected:inf.selected_index ~focused:(Pane_focus.pane_focused model 0)
             ~columns rows)
    | Observed.Value _ ->
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp repos_inner) ~theme
          (Say.resolve lang
             (if String.equal (String.trim inf.filter_query) "" then
                Say.make ~ko:"등록된 저장소가 없습니다 · [n] 추가"
                  ~en:"No registered repos · [n] Add"
              else
                Say.make ~ko:"필터에 일치하는 저장소 없음"
                  ~en:"No repositories match filter"))
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp repos_inner)
          ~theme ~lang obs
  end;
  let sel_repo = Infra_store.selected_repository inf in
  let changes = Infra_store.repo_changes inf in
  let active_change = Infra_store.selected_change inf in
  let gap_note =
    match Infra_store.selected_repo_activity inf with
    | Some (_, activity) ->
        Option.bind (Observed.to_option activity) (activity_gap_note ~lang)
    | None -> None
  in
  let ch_focused = changes <> [] && Pane_focus.pane_focused model 1 in
  let ch_inner =
    Card.draw ~cache grid ~rect:changes_rect ~theme
      (H.card_spec ?subtitle:gap_note ~focused:ch_focused
         (Format_val.title_with_count
            (Say.resolve lang (Say.make ~ko:"Keeper 파일 변경" ~en:"Keeper File Changes"))
            (match Infra_store.selected_repo_activity inf with
             | Some (_, activity) -> Observed.map (fun _ -> List.length changes) activity
             | None -> Observed.unreported)))
  in
  if not (Rect.is_empty ch_inner) then begin
    if changes = [] then
      draw_changes_empty_state ~grid ~rect:(H.pad_content ~bp ch_inner) ~theme
        ~lang inf
    else
      let total_ch = List.length changes in
      let sel_ch_idx = Text_util.clamp_index total_ch inf.change_selected_index in
      let start_ch, _ =
        Table.compute_viewport ~total_rows:total_ch ~viewport_rows:ch_inner.h
          ~scroll:inf.change_scroll_offset ~selected:(Some sel_ch_idx)
      in
      let y = ref ch_inner.y and bot = Rect.bottom ch_inner in
      let pad_r = if ch_inner.w >= 24 then 2 else 1 in
      List.iteri
        (fun local_i (fc : Wire_infra.file_change) ->
          let idx = start_ch + local_i in
          if !y < bot then begin
            (* Rows repeat per call, so one path can sit on several rows;
               the cursor is the row index. *)
            let is_active = Int.equal idx sel_ch_idx in
            let row_rect = Rect.make ~x:ch_inner.x ~y:!y ~w:ch_inner.w ~h:1 in
            let row_bg =
              if is_active then H.selected_row_bg ~theme ~focused:ch_focused
              else theme.surface_1
            in
            if is_active then
              H.paint_selected_row_bg ~grid ~clip:ch_inner ~row_rect ~theme
                ~focused:ch_focused ();
            let sign, tone = file_change_badge fc in
            let stats_s =
              line_counts_text (Wire_infra.file_change_line_counts fc)
            in
            let kp_s = "@" ^ fc.keeper in
            let right_edge = Rect.right ch_inner - pad_r in
            let tx = ch_inner.x + 2 in
            let r_meta =
              String.trim (Printf.sprintf "%s %s" stats_s kp_s)
            in
            ignore
              (H.put_clipped ~grid ~clip:row_rect ~x:tx ~y:!y ~max_w:2
                 ~style:(H.status_style ~theme ~bg:row_bg ~attrs:Attr.bold tone)
                 sign);
            let path_style =
              H.row_text_style ~theme ~selected:is_active ~focused:ch_focused
                ~bg:row_bg
            in
            H.put_left_right ~grid ~clip:row_rect ~x:(tx + 2)
              ~right_x:right_edge ~y:!y ~min_left:6 ~left_style:path_style
              ~right_style:(H.whisper_style ~theme ~bg:row_bg ()) ~left:fc.path
              ~right:r_meta ();
            incr y
          end)
        (List.drop start_ch changes)
  end;
  (* Right Card: the selected call's recorded text, syntax-highlighted *)
  let diff_subtitle =
    match active_change, sel_repo with
    | Some fc, _ ->
        let outcome =
          if fc.succeeded then []
          else [ Say.resolve lang (Say.make ~ko:"실패한 호출" ~en:"failed call") ]
        in
        Some
          (String.concat " · "
             ([ fc.path; change_kind_label fc.change; "@" ^ fc.keeper ] @ outcome))
    | None, Some r -> Some r.default_branch
    | None, None -> None
  in
  let diff_pane_idx = if changes <> [] then 2 else 1 in
  let diff_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ?subtitle:diff_subtitle
         ~focused:(Pane_focus.detail_pane_focused ~detail_index:diff_pane_idx model)
         ~hotkey:(Say.resolve lang (Say.make ~ko:"[o] URL 열기" ~en:"[o] Open URL"))
         (Say.resolve lang (Say.make ~ko:"변경 미리보기" ~en:"Change Preview")))
  in
  if not (Rect.is_empty diff_inner) then begin
    let y = ref diff_inner.y and bot = Rect.bottom diff_inner in
    let pad_x = H.pad_x ~bp diff_inner in
    (match sel_repo with
     | Some r when !y < bot ->
         let g, _tone, st = repo_status_display ~lang r.status in
         let band_h = if bot - !y >= 5 then 2 else 1 in
         Card.draw_section_band ~pad_x grid
           ~rect:(Rect.make ~x:diff_inner.x ~y:!y ~w:diff_inner.w ~h:band_h)
           ~theme
           ~left_title:(Printf.sprintf "%s %s" (Glyph.to_utf8 g) r.name)
           ~right_meta:(Printf.sprintf "%s · %s" r.default_branch st)
           ?subtitle:
             (if band_h >= 2 then
                Some
                  (Printf.sprintf "auto_sync=%b · %s" r.auto_sync
                     (if r.keepers = [] then Glyph.to_utf8 Glyph.Missing_absent
                      else String.concat ", " r.keepers))
              else None)
           ();
         y := !y + band_h;
         if !y < bot then begin
           let link_rect =
             Rect.make ~x:(diff_inner.x + pad_x) ~y:!y
               ~w:(Int.max 0 (diff_inner.w - (2 * pad_x)))
               ~h:1
           in
           let adv =
             if String.equal r.resolved_local_path "" then 0
             else
               let file_uri = "file://" ^ r.resolved_local_path in
               H.put_link ~grid ~clip:link_rect ~x:link_rect.x ~y:!y
                 ~max_w:link_rect.w ~style:(H.accent_style ~theme ())
                 ~uri:file_uri file_uri
           in
           let rem = link_rect.w - adv - 3 in
           if rem > 6 && not (String.equal r.url "") then
             ignore
               (H.put_link ~grid ~clip:link_rect ~x:(link_rect.x + adv + 2)
                  ~y:!y ~max_w:rem ~style:(H.secondary_style ~theme ())
                  ~uri:r.url r.url);
           incr y
         end;
         (* Per-repo git status & sync currency (from GET /api/v1/repositories/:id) *)
         let obs_rect =
           Rect.make ~x:(diff_inner.x + pad_x) ~y:!y
             ~w:(Int.max 0 (diff_inner.w - (2 * pad_x)))
             ~h:1
         in
         (match Infra_store.repository_detail_for ~repo_id:r.id inf with
          | Observed.Value { data = obs; _ } when !y < bot ->
              let git_part, git_tone =
                match obs.git_status with
                | Some gs when gs.available ->
                    if gs.conflicted_files > 0 then
                      ( Say.resolve lang
                          (Say.make
                             ~ko:(Printf.sprintf "충돌 %d · 변경 %d" gs.conflicted_files gs.changed_files)
                             ~en:(Printf.sprintf "%d conflicts · %d changed" gs.conflicted_files gs.changed_files))
                      , Theme.Status_critical )
                    else if gs.dirty then
                      ( Say.resolve lang
                          (Say.make
                             ~ko:(Printf.sprintf "작업트리 변경 %d파일" gs.changed_files)
                             ~en:(Printf.sprintf "dirty (%d files)" gs.changed_files))
                      , Theme.Status_attention )
                    else
                      ( Say.resolve lang (Say.make ~ko:"작업트리 깨끗함" ~en:"clean")
                      , Theme.Status_ok )
                | Some gs ->
                    ( Printf.sprintf "git %s"
                        (Option.value gs.error ~default:"unavailable")
                    , Theme.Status_attention )
                | None -> ("", Theme.Status_historical)
              in
              let sync_part, sync_tone =
                match obs.sync_currency with
                | Some sc when sc.available ->
                    let ref_s = Option.value sc.target_ref ~default:r.default_branch in
                    if sc.behind > 0 || sc.ahead > 0 then
                      ( Printf.sprintf "%s ↓%d ↑%d" ref_s sc.behind sc.ahead
                      , if sc.behind > 0 then Theme.Status_attention
                        else Theme.Status_active )
                    else
                      ( Printf.sprintf "%s %s" ref_s
                          (Say.resolve lang (Say.make ~ko:"최신" ~en:"up to date"))
                      , Theme.Status_ok )
                | Some sc ->
                    ( Printf.sprintf "sync %s"
                        (Option.value sc.error ~default:"unavailable")
                    , Theme.Status_attention )
                | None -> ("", Theme.Status_historical)
              in
              let parts =
                List.filter (fun s -> not (String.equal s "")) [ git_part; sync_part ]
              in
              if parts <> [] then begin
                let tone_rank = function
                  | Theme.Status_critical -> 4
                  | Theme.Status_attention -> 3
                  | Theme.Status_active | Theme.Status_ai -> 2
                  | Theme.Status_ok -> 1
                  | Theme.Status_historical -> 0
                in
                let line_tone =
                  if tone_rank git_tone >= tone_rank sync_tone then git_tone
                  else sync_tone
                in
                ignore
                  (H.put_clipped ~grid ~clip:obs_rect ~x:obs_rect.x ~y:!y
                     ~max_w:obs_rect.w ~style:(H.status_style ~theme line_tone)
                     ("Git: " ^ String.concat " · " parts));
                incr y
              end
          | Observed.Failed { reason; _ } when !y < bot ->
              ignore
                (H.put_clipped ~grid ~clip:obs_rect ~x:obs_rect.x ~y:!y
                   ~max_w:obs_rect.w
                   ~style:(H.status_style ~theme Theme.Status_critical)
                   (Printf.sprintf "%s Git: %s"
                      (Glyph.to_utf8 Glyph.Live_failing) reason));
              incr y
          | Observed.Value _ | Observed.Loading _ | Observed.Absent
          | Observed.Unreported | Observed.Failed _ ->
              ());
         (* Open GitHub Pull Requests (from Query.repositoryPulls) *)
         (match inf.repository_pulls with
          | Observed.Value { data = snap; _ } when !y < bot ->
              let pr_clip =
                Rect.make ~x:(diff_inner.x + pad_x) ~y:!y
                  ~w:(Int.max 0 (diff_inner.w - (2 * pad_x)))
                  ~h:(Int.max 0 (bot - !y))
              in
              (match snap.repositories_error with
               | Some err ->
                   ignore
                     (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                        ~max_w:pr_clip.w
                        ~style:(H.status_style ~theme Theme.Status_critical)
                        (Printf.sprintf "%s PRs: %s"
                           (Glyph.to_utf8 Glyph.Live_failing) err));
                   incr y
               | None -> (
                   let draw_reader_state () =
                     match Wire_infra.classify_pulls_reader_state snap.reader_state with
                     | Wire_infra.Reader_ready -> ()
                     | Wire_infra.Reader_other _ ->
                         let detail =
                           match snap.reader_detail with
                           | Some d -> " (" ^ d ^ ")"
                           | None -> ""
                         in
                         ignore
                           (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                              ~max_w:pr_clip.w
                              ~style:(H.whisper_style ~theme ())
                              (Printf.sprintf "%s: %s%s"
                                 (Say.resolve lang
                                    (Say.make ~ko:"PR 조회기" ~en:"PR reader"))
                                 snap.reader_state detail));
                         incr y
                   in
                   match Infra_store.pulls_entry_for ~repo_id:r.id inf with
                   | Some entry -> (
                       match Wire_infra.classify_pr_entry_state entry.state with
                       | Wire_infra.Pr_entry_failed ->
                           let detail =
                             Option.value entry.failure_summary
                               ~default:
                                 (Say.resolve lang
                                    (Say.make ~ko:"조회 실패" ~en:"fetch failed"))
                           in
                           ignore
                             (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x
                                ~y:!y ~max_w:pr_clip.w
                                ~style:(H.status_style ~theme Theme.Status_critical)
                                (Printf.sprintf "%s PRs: %s"
                                   (Glyph.to_utf8 Glyph.Live_failing) detail));
                           incr y
                       | Wire_infra.Pr_entry_read ->
                           let n_prs = List.length entry.pulls in
                           let undec_s =
                             if entry.undecodable > 0 then
                               Say.resolve lang
                                 (Say.make
                                    ~ko:
                                      (Printf.sprintf " (+해석 불가 %d건)"
                                         entry.undecodable)
                                    ~en:
                                      (Printf.sprintf " (+%d undecodable)"
                                         entry.undecodable))
                             else ""
                           in
                           let pr_tone (pr : Wire_infra.repository_pull_row) =
                             let checks =
                               Wire_infra.classify_pr_checks_state pr.checks
                             in
                             let mergeable =
                               Wire_infra.classify_pr_mergeable_state pr.mergeable
                             in
                             let review =
                               Wire_infra.classify_pr_review_state pr.review
                             in
                             match (checks, mergeable) with
                             | ( Wire_infra.Checks_failing
                               , ( Wire_infra.Mergeable_conflicting
                                 | Wire_infra.Mergeable_other _ ) )
                             | ( ( Wire_infra.Checks_passing
                                 | Wire_infra.Checks_running
                                 | Wire_infra.Checks_other _ )
                               , Wire_infra.Mergeable_conflicting ) ->
                                 Theme.Status_critical
                             | Wire_infra.Checks_running, Wire_infra.Mergeable_other _ ->
                                 Theme.Status_attention
                             | Wire_infra.Checks_passing, Wire_infra.Mergeable_other _ -> (
                                 match review with
                                 | Wire_infra.Review_changes_requested ->
                                     Theme.Status_attention
                                 | Wire_infra.Review_approved -> Theme.Status_ok
                                 | Wire_infra.Review_other _ ->
                                     Theme.Status_active)
                             | Wire_infra.Checks_other _, Wire_infra.Mergeable_other _ -> (
                                 match review with
                                 | Wire_infra.Review_changes_requested ->
                                     Theme.Status_attention
                                 | Wire_infra.Review_approved
                                 | Wire_infra.Review_other _ ->
                                     Theme.Status_active)
                           in
                           let head_rev_tag (pr : Wire_infra.repository_pull_row) =
                             match
                               Wire_infra.classify_pr_head_review_state
                                 pr.head_review
                             with
                             | Wire_infra.Head_not_reviewed -> " !head-rev"
                             | Wire_infra.Head_review_other _ -> ""
                           in
                           if not (Model.is_zoomed_active model) then begin
                             (* Split view: default-collapse Open PRs to a crisp 1-line summary
                                so the working-tree diff stays visible above the fold. *)
                             let summary_line, tone_opt =
                               match entry.pulls with
                               | [] ->
                                   ( Say.resolve lang
                                       (Say.make
                                          ~ko:(Printf.sprintf "GitHub PR: 0건%s" undec_s)
                                          ~en:(Printf.sprintf "Open PRs: 0%s" undec_s))
                                   , None )
                               | pr :: rest ->
                                   let extra_n = List.length rest in
                                   let extra_s =
                                     if extra_n > 0 then Printf.sprintf " (+%d)" extra_n
                                     else ""
                                   in
                                   let draft_tag = if pr.draft then "[DRAFT] " else "" in
                                   let head_rev_s = head_rev_tag pr in
                                   let title_s =
                                     match pr.title with
                                     | Some t when not (String.equal (String.trim t) "") ->
                                         " " ^ t
                                     | Some _ | None -> ""
                                   in
                                   let prefix =
                                     Say.resolve lang
                                       (Say.make
                                          ~ko:(Printf.sprintf "PR %d건%s" n_prs undec_s)
                                          ~en:(Printf.sprintf "Open PRs: %d%s" n_prs undec_s))
                                   in
                                   ( Printf.sprintf "%s · #%d %s[%s/%s/%s]%s%s%s"
                                       prefix pr.number draft_tag pr.checks pr.review
                                       pr.mergeable head_rev_s extra_s title_s
                                   , Some (pr_tone pr) )
                             in
                             let st =
                               match tone_opt with
                               | Some tone -> H.status_style ~theme tone
                               | None -> H.secondary_style ~theme ()
                             in
                             ignore
                               (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                                  ~max_w:pr_clip.w ~style:st summary_line);
                             incr y
                           end
                           else begin
                             let hdr =
                               Say.resolve lang
                                 (Say.make
                                    ~ko:(Printf.sprintf "GitHub PR (%d건)%s" n_prs undec_s)
                                    ~en:(Printf.sprintf "Open PRs (%d)%s" n_prs undec_s))
                             in
                             ignore
                               (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                                  ~max_w:pr_clip.w
                                  ~style:(H.secondary_style ~theme ()) hdr);
                             incr y;
                             let avail = Int.max 0 (bot - !y - 2) in
                             let max_pr_rows, show_more =
                               if avail <= 0 || n_prs = 0 then (0, false)
                               else if n_prs <= Int.min 3 avail then (n_prs, false)
                               else if avail = 1 then (1, false)
                               else (Int.min 3 (avail - 1), true)
                             in
                             List.iteri
                               (fun idx (pr : Wire_infra.repository_pull_row) ->
                                 if idx < max_pr_rows && !y < bot then begin
                                   let tone = pr_tone pr in
                                   let draft_tag = if pr.draft then "[DRAFT] " else "" in
                                   let author_s =
                                     match pr.keeper, pr.author with
                                     | Some k, _ -> "@" ^ k
                                     | None, Some a -> "@" ^ a
                                     | None, None -> ""
                                   in
                                   let title_s = Option.value pr.title ~default:"" in
                                   let head_rev_s = head_rev_tag pr in
                                   let row_txt =
                                     Printf.sprintf "  #%d %s[%s/%s/%s]%s %s %s"
                                       pr.number draft_tag pr.checks pr.review
                                       pr.mergeable head_rev_s author_s title_s
                                   in
                                   ignore
                                     (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x
                                        ~y:!y ~max_w:pr_clip.w
                                        ~style:(H.status_style ~theme tone) row_txt);
                                   incr y
                                 end)
                               entry.pulls;
                             let hidden_prs = n_prs - max_pr_rows in
                             if show_more && hidden_prs > 0 && !y < bot then begin
                               ignore
                                 (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                                    ~max_w:pr_clip.w ~style:(H.whisper_style ~theme ())
                                    (Say.resolve lang
                                       (Say.make
                                          ~ko:(Printf.sprintf "  … 외 PR %d건 더" hidden_prs)
                                          ~en:(Printf.sprintf "  … +%d more PRs" hidden_prs))));
                               incr y
                             end
                           end
                       | Wire_infra.Pr_entry_other _ -> draw_reader_state ())
                   | None -> draw_reader_state ()))
          | Observed.Failed { reason; _ } when !y < bot ->
              let pr_clip =
                Rect.make ~x:(diff_inner.x + pad_x) ~y:!y
                  ~w:(Int.max 0 (diff_inner.w - (2 * pad_x)))
                  ~h:1
              in
              ignore
                (H.put_clipped ~grid ~clip:pr_clip ~x:pr_clip.x ~y:!y
                   ~max_w:pr_clip.w
                   ~style:(H.status_style ~theme Theme.Status_critical)
                   (Printf.sprintf "%s PRs: %s"
                      (Glyph.to_utf8 Glyph.Live_failing) reason));
              incr y
          | Observed.Value _ | Observed.Loading _ | Observed.Absent
          | Observed.Unreported | Observed.Failed _ ->
              ())
     | Some _ | None -> ());
    if !y < bot then begin
      H.draw_divider ~grid ~rect:diff_inner ~y:!y ~theme ~pad_x ();
      incr y
    end;
    let diff_content =
      Rect.make ~x:diff_inner.x ~y:!y ~w:diff_inner.w ~h:(Int.max 0 (bot - !y))
      |> H.pad_content ~bp
    in
    match active_change with
    | Some fc -> (
        match Infra_store.change_preview_rows fc with
        | [] ->
            H.draw_empty_notice ~grid ~rect:diff_content ~theme
              (empty_preview_text ~lang fc)
        | numbered ->
            let language = Code_lexer.language_of_path fc.path in
            if not (Rect.is_empty diff_content) then begin
              ignore
                (Diff.draw grid ~rect:diff_content ~theme ?language
                   ~scroll:inf.diff_scroll_offset numbered)
            end)
    | None -> (
        match sel_repo with
        | Some _ ->
            draw_changes_empty_state ~grid ~rect:diff_content ~theme ~lang inf
        | None ->
            H.draw_observed_placeholder ~grid ~rect:diff_content ~theme ~lang
              inf.repositories)
  end
