open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let change_kind_badge ~(lang : Say.lang) :
    Wire_keeper_git_changes.change_kind -> string * Theme.status_token = function
  | Added -> (Say.resolve lang (Say.make ~ko:"추가" ~en:"A"), Theme.Status_ok)
  | Modified -> (Say.resolve lang (Say.make ~ko:"수정" ~en:"M"), Theme.Status_active)
  | Deleted -> (Say.resolve lang (Say.make ~ko:"삭제" ~en:"D"), Theme.Status_critical)
  | Type_changed ->
      (Say.resolve lang (Say.make ~ko:"유형" ~en:"T"), Theme.Status_attention)

let uncommitted_kind_badge ~(lang : Say.lang) :
    Wire_keeper_git_changes.uncommitted_kind -> string * Theme.status_token =
  function
  | Tracked kind -> change_kind_badge ~lang kind
  | New_file -> (Say.resolve lang (Say.make ~ko:"새파일" ~en:"?"), Theme.Status_ok)
  | Unmerged ->
      (Say.resolve lang (Say.make ~ko:"충돌" ~en:"!"), Theme.Status_critical)
  | Repository ->
      (Say.resolve lang (Say.make ~ko:"저장소" ~en:"R"), Theme.Status_historical)

let head_label ~(lang : Say.lang) :
    Wire_keeper_git_changes.work_folder_head -> string * Theme.status_token =
  function
  | Branch name -> (name, Theme.Status_ok)
  | Detached ->
      (Say.resolve lang (Say.make ~ko:"가지 없음" ~en:"detached"), Theme.Status_attention)
  | Unread ->
      ( Say.resolve lang (Say.make ~ko:"가지 미확인" ~en:"branch unread")
      , Theme.Status_critical )

let relative_to_root ~root path =
  if String.equal root "" then path
  else
    let prefix = root ^ "/" in
    if String.starts_with ~prefix path then
      String.sub path (String.length prefix)
        (String.length path - String.length prefix)
    else path

let short_hash hash =
  if String.length hash > 8 then String.sub hash 0 8 else hash

let pad_badge ~width label =
  let w = Grapheme.display_width label in
  if w >= width then label else label ^ String.make (width - w) ' '

type display_row =
  | Hairline of string
  | Note of Theme.rgb * Attr.t * string
  | Folder_row of {
      sel_idx : int;
      opened : bool;
      path_label : string;
      head_text : string;
      head_tone : Theme.status_token;
    }
  | File_row of {
      sel_idx : int;
      badge : string;
      badge_tone : Theme.status_token;
      path_label : string;
    }

let failure_note ~lang failure =
  match Observed.refusal_notice failure with
  | Some notice -> Theme.Status_attention, Say.resolve lang notice
  | None -> Theme.Status_critical, Ops_common.scrub_secrets_in_text failure.reason

(* The store deliberately retains rows, even a complete empty list, when
   a refresh fails. An old empty result cannot describe today's checkout. *)
let previous_notice (model : Model.t) = function
  | Observed.Value { reading = Read_failed failure; _ } ->
      let tone, detail = failure_note ~lang:model.lang failure in
      Some (tone,
        Ops_common.say model ~ko:"새로고침 실패 · 이전 조회" ~en:"Refresh failed · last read"
        ^ " · " ^ detail)
  | Observed.Value { reading = Reading _; _ } ->
      Some (Theme.Status_active,
        Ops_common.say model ~ko:"새로고침 중 · 이전 조회" ~en:"Refreshing · last read")
  | Observed.Value { freshness = Stale; reading = Idle; _ } ->
      Some (Theme.Status_attention,
        Ops_common.say model ~ko:"이전 조회 · r로 새로고침" ~en:"Last read · r to refresh")
  | Observed.Value { freshness = Fresh; reading = Idle; _ }
  | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
      None

let build_rows ~(model : Model.t) ~(theme : Theme.t) ~name ~prior_scan
    (wf : Wire_keeper_git_changes.work_folders) =
  let lang = model.lang in
  let say = Ops_common.say model in
  let rows = ref [] in
  let push r = rows := r :: !rows in
  let sel_counter = ref 0 in
  let next_sel () =
    let i = !sel_counter in
    incr sel_counter;
    i
  in
  let badge_w = match lang with Say.Lang_ko -> 6 | Say.Lang_en -> 2 in
  if not wf.complete then
    push
      (Note
         ( Theme.status_color theme Theme.Status_attention
         , Attr.italic
         , Glyph.to_utf8 Glyph.Warning_triangle ^ " "
           ^ say ~ko:"작업 폴더가 더 있을 수 있습니다"
               ~en:"More checkouts may exist" ));
  let push_truncation_notes ~listed ~total ~withheld =
    if total > listed then
      push
        (Note
           ( theme.text_muted
           , Attr.italic
           , Printf.sprintf "    %s %d / %d"
               (say ~ko:"표시됨" ~en:"Shown")
               listed total ));
    if withheld > 0 then
      push
        (Note
           ( Theme.status_color theme Theme.Status_attention
           , Attr.italic
           , Printf.sprintf "    %s %d"
               (say ~ko:"표시할 수 없는 파일" ~en:"Withheld file names")
               withheld ))
  in
  List.iter
    (fun (folder : Wire_keeper_git_changes.work_folder) ->
      let opened =
        Keeper_changes_store.is_folder_open ~keeper:name ~folder:folder.path
          model.keeper_changes
      in
      let sel_idx = next_sel () in
      let path_label =
        if String.equal folder.path "" then
          say ~ko:". (Keeper 루트)" ~en:". (Keeper root)"
        else folder.path
      in
      let head_text, head_tone = head_label ~lang folder.head in
      let head_tone = if prior_scan then Theme.Status_attention else head_tone in
      push (Folder_row { sel_idx; opened; path_label; head_text; head_tone });
      if opened then
        match Keeper_changes_store.changes_for ~keeper:name ~folder:folder.path
                model.keeper_changes with
        | Observed.Loading _ | Observed.Unreported ->
            push
              (Note
                 ( theme.text_muted
                 , Attr.italic
                 , "  " ^ Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
                   ^ say ~ko:"변경 파일을 읽는 중…" ~en:"Reading changed files…" ))
        | Observed.Absent ->
            push
              (Note
                 ( theme.text_muted
                 , Attr.italic
                 , "  "
                   ^ say ~ko:"이 폴더에 Git 저장소가 없습니다"
                       ~en:"No git repository in this folder" ))
        | Observed.Failed failure ->
            let tone, msg = failure_note ~lang failure in
            push
              (Note
                 ( Theme.status_color theme tone
                 , Attr.none
                 , "  " ^ Glyph.to_utf8 Glyph.Live_failing ^ " " ^ msg ))
        | Observed.Value { data = fc; _ } as answer -> (
            let notice = previous_notice model answer in
            Option.iter
              (fun (tone, label) ->
                push (Note (Theme.status_color theme tone, Attr.bold, "  " ^ label)))
              notice;
            let previous = Option.is_some notice || prior_scan in
            let mark label =
              if previous then say ~ko:"이전" ~en:"Prior" ^ " · " ^ label else label
            in
            let file_row badge tone path =
              push (File_row {
                  sel_idx = next_sel ();
                  badge = pad_badge ~width:badge_w badge;
                  badge_tone = if previous then Theme.Status_attention else tone;
                  path_label = mark (relative_to_root ~root:fc.root path);
                })
            in
            push
              (Hairline
                 (Printf.sprintf "%s (%d)"
                    (mark (say ~ko:"커밋하지 않음" ~en:"Uncommitted"))
                    fc.uncommitted.total));
            if
              fc.uncommitted.files = [] && fc.uncommitted.total = 0
              && fc.uncommitted.withheld = 0
            then
              push
                (Note
                   ( theme.text_muted
                   , Attr.italic
                   , "    " ^ (if previous then say ~ko:"이전 조회에선 변경이 없었습니다"
                                ~en:"No changes at last read"
                              else say ~ko:"변경 없음" ~en:"None") ))
            else
              List.iter
                (fun (file :
                       Wire_keeper_git_changes.uncommitted_kind
                       Wire_keeper_git_changes.changed_file) ->
                  let badge_raw, badge_tone =
                    uncommitted_kind_badge ~lang file.change
                  in
                  file_row badge_raw badge_tone file.path)
                fc.uncommitted.files;
            push_truncation_notes
              ~listed:(List.length fc.uncommitted.files)
              ~total:fc.uncommitted.total ~withheld:fc.uncommitted.withheld;
            match fc.committed with
            | Wire_keeper_git_changes.Since_unknown ->
                push
                  (Note
                     ( theme.text_muted
                     , Attr.italic
                     , "  "
                       ^ say
                           ~ko:"기본 가지를 모르거나 커밋이 없어 분기 이후 커밋을 나누지 못했습니다"
                           ~en:"Default branch or commits unknown; committed diff unavailable"
                     ))
            | Wire_keeper_git_changes.Nothing_shared { default_branch } ->
                push
                  (Note
                     ( theme.text_muted
                     , Attr.italic
                     , Printf.sprintf "  %s (%s)"
                         (say ~ko:"기본 가지와 공유 커밋이 없습니다"
                            ~en:"No shared commit with default branch")
                         default_branch ))
            | Wire_keeper_git_changes.Fork_not_fetched { default_branch } ->
                push
                  (Note
                     ( theme.text_muted
                     , Attr.italic
                     , Printf.sprintf "  %s (%s)"
                         (say ~ko:"최근 커밋만 받아 기본 가지와 갈라진 곳을 알 수 없습니다"
                            ~en:"Shallow checkout; where it left the default branch is not fetched")
                         default_branch ))
            | Wire_keeper_git_changes.Since_fork
                { default_branch; fork; changes } ->
                push
                  (Hairline
                     (Printf.sprintf "%s %s@%s (%d)"
                        (mark (say ~ko:"분기 이후 커밋" ~en:"Committed since"))
                        default_branch (short_hash fork) changes.total));
                if
                  changes.files = [] && changes.total = 0
                  && changes.withheld = 0
                then
                  push
                    (Note
                       ( theme.text_muted
                       , Attr.italic
                       , "    " ^ (if previous then say ~ko:"이전 조회에선 커밋된 변경이 없었습니다"
                                      ~en:"No committed changes at last read"
                                    else say ~ko:"커밋된 변경 없음" ~en:"None") ))
                else
                  List.iter
                    (fun (file :
                           Wire_keeper_git_changes.change_kind
                           Wire_keeper_git_changes.changed_file) ->
                      let badge_raw, badge_tone =
                        change_kind_badge ~lang file.change
                      in
                      file_row badge_raw badge_tone file.path)
                    changes.files;
                push_truncation_notes ~listed:(List.length changes.files)
                  ~total:changes.total ~withheld:changes.withheld))
    wf.folders;
  List.rev !rows

let render_files_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let inner = Card.pad_inner ~pad_x rect in
    if Rect.is_empty inner then ()
    else
      let checkouts =
        Keeper_changes_store.checkouts_for ~keeper:name model.keeper_changes
      in
      let notice = previous_notice model checkouts in
      let prior_scan = Option.is_some notice in
      let inner =
        match notice with
        | None -> inner
        | Some (tone, label) ->
            let scope = Ops_common.say model ~ko:"작업 폴더" ~en:"Checkouts" in
            ignore
              (Ops_common.put_line ~clip:inner grid ~x:inner.x ~y:inner.y ~max_w:inner.w
                 ~style:(Typography.status ~bg ~bold:true theme tone)
                 (scope ^ " · " ^ label));
            Rect.inset ~top:1 inner
      in
      if not (Rect.is_empty inner) then
      match
        Keeper_changes_store.checkouts_view_state ~keeper:name
          model.keeper_changes
      with
      | Keeper_changes_store.Checkouts_empty_complete
      | Keeper_changes_store.Checkouts_empty_incomplete when prior_scan -> ()
      | Keeper_changes_store.Checkouts_pending
      | Keeper_changes_store.Checkouts_absent
      | Keeper_changes_store.Checkouts_failed _
      | Keeper_changes_store.Checkouts_empty_complete ->
          Ops_common.draw_observed_empty grid ~rect:inner ~theme ~lang:model.lang
            ~empty_msg:
              (Say.make ~ko:"발견된 Git 작업 폴더가 없습니다"
                 ~en:"No git checkouts found")
            checkouts
      | Keeper_changes_store.Checkouts_empty_incomplete ->
          let style =
            Style.make
              ~fg:(Color.of_rgb (Theme.status_color theme Theme.Status_attention))
              ~bg ~attrs:Attr.italic ()
          in
          let msg =
            Glyph.to_utf8 Glyph.Warning_triangle ^ " "
            ^ Ops_common.say model
                ~ko:"작업 폴더를 모두 탐색하지 못했습니다. 발견되지 않은 작업 폴더가 더 있을 수 있습니다."
                ~en:"Checkout scan was incomplete; more checkouts may exist."
          in
          ignore
            (Ops_common.put_line ~clip:inner grid ~x:inner.x ~y:inner.y
               ~max_w:inner.w ~style msg)
      | Keeper_changes_store.Checkouts_listed wf ->
          let rows = build_rows ~model ~theme ~name ~prior_scan wf in
          let selected =
            Keeper_changes_store.selected_index_for ~keeper:name
              model.keeper_changes
          in
          let vis_h = Int.max 1 inner.h in
          let max_skip = Int.max 0 (List.length rows - vis_h) in
          let selected_line =
            List.find_index
              (function
                | Folder_row { sel_idx; _ } | File_row { sel_idx; _ } ->
                    Int.equal sel_idx selected
                | Hairline _ | Note _ -> false)
              rows
          in
          let base_skip =
            Int.min max_skip (Int.max 0 model.nav.keeper_detail_scroll_offset)
          in
          let skip =
            match selected_line with
            | None -> base_skip
            | Some line ->
                if line < base_skip then line
                else if line >= base_skip + vis_h then
                  Int.min max_skip (line - vis_h + 1)
                else base_skip
          in
          let focused =
            Pane_focus.body_has_focus model
            && (Model.is_zoomed_active model || model.nav.pane_index >= 1)
          in
          let y = ref inner.y in
          let bot = Rect.bottom inner in
          List.iter
            (fun row ->
              if !y < bot then begin
                (match row with
                | Hairline label ->
                    Card.draw_hairline ~pad_x:0 ~bg ~label grid ~rect:inner
                      ~y:!y ~theme
                | Note (fg, attrs, text) ->
                    let style = Style.make ~fg:(Color.of_rgb fg) ~bg ~attrs () in
                    ignore
                      (Ops_common.put_line ~clip:inner grid ~x:inner.x ~y:!y
                         ~max_w:inner.w ~style text)
                | Folder_row { sel_idx; opened; path_label; head_text; head_tone } ->
                    let is_sel = Int.equal sel_idx selected in
                    let row_bg =
                      if is_sel && focused then Color.of_rgb theme.selection_bg
                      else bg
                    in
                    let line_rect =
                      Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:1
                    in
                    if is_sel && focused then
                      Cell_grid.fill_rect ~clip:inner grid ~rect:line_rect
                        ~style:
                          (Style.make ~fg:(Color.of_rgb theme.selection_fg)
                             ~bg:row_bg ())
                        ();
                    let marker =
                      if is_sel then Glyph.to_utf8 Glyph.Focus_caret ^ " "
                      else "  "
                    in
                    let exp =
                      Glyph.to_utf8
                        (if opened then Glyph.Expand_open
                         else Glyph.Expand_closed)
                    in
                    let head_fg =
                      if is_sel && focused then theme.selection_fg
                      else Theme.status_color theme head_tone
                    in
                    let path_fg =
                      if is_sel && focused then theme.selection_fg
                      else theme.text_bright
                    in
                    let left_str = marker ^ exp ^ " " ^ path_label in
                    let adv =
                      Ops_common.put_line ~clip:line_rect grid ~x:inner.x ~y:!y
                        ~max_w:inner.w
                        ~style:
                          (Style.make ~fg:(Color.of_rgb path_fg) ~bg:row_bg
                             ~attrs:Attr.bold ())
                        left_str
                    in
                    let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
                    let rem = inner.w - adv in
                    if rem > Grapheme.display_width sep then
                      ignore
                        (Ops_common.put_line ~clip:line_rect grid
                           ~x:(inner.x + adv) ~y:!y ~max_w:rem
                           ~style:
                             (Style.make ~fg:(Color.of_rgb head_fg) ~bg:row_bg
                                ())
                           (sep ^ head_text))
                | File_row { sel_idx; badge; badge_tone; path_label } ->
                    let is_sel = Int.equal sel_idx selected in
                    let row_bg =
                      if is_sel && focused then Color.of_rgb theme.selection_bg
                      else bg
                    in
                    let line_rect =
                      Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:1
                    in
                    if is_sel && focused then
                      Cell_grid.fill_rect ~clip:inner grid ~rect:line_rect
                        ~style:
                          (Style.make ~fg:(Color.of_rgb theme.selection_fg)
                             ~bg:row_bg ())
                        ();
                    let prefix =
                      if is_sel then
                        "  " ^ Glyph.to_utf8 Glyph.Focus_caret ^ " "
                      else "    "
                    in
                    let badge_fg =
                      if is_sel && focused then theme.selection_fg
                      else Theme.status_color theme badge_tone
                    in
                    let path_fg =
                      if is_sel && focused then theme.selection_fg
                      else theme.text_primary
                    in
                    let adv =
                      Ops_common.put_line ~clip:line_rect grid ~x:inner.x ~y:!y
                        ~max_w:inner.w
                        ~style:
                          (Style.make ~fg:(Color.of_rgb badge_fg) ~bg:row_bg
                             ~attrs:Attr.bold ())
                        (prefix ^ badge ^ " ")
                    in
                    let rem = inner.w - adv in
                    if rem > 0 then
                      ignore
                        (Ops_common.put_line ~clip:line_rect grid
                           ~x:(inner.x + adv) ~y:!y ~max_w:rem
                           ~style:
                             (Style.make ~fg:(Color.of_rgb path_fg) ~bg:row_bg
                                ())
                           path_label));
                incr y
              end)
            (List.drop skip rows)
