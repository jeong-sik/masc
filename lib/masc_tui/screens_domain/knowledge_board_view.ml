open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* --- 1. Board Helpers --- *)

(* The Board has no playback key: [/play] only collects chat attachments. An
   audio row (MIDI is [audio/midi]) says so instead of looking playable. *)
let board_attachment_chip ~lang (a : Wire_attachment.t) =
  let chip = Wire_attachment.format_chip a in
  match a.kind with
  | Wire_attachment.Kind_audio ->
      chip ^ " · "
      ^ Say.resolve lang
          (Say.make ~ko:"Board에서 재생 불가, 대시보드에서 열기"
             ~en:"No playback on Board, open in dashboard")
  | Wire_attachment.Kind_image | Wire_attachment.Kind_video
  | Wire_attachment.Kind_document ->
      chip

(* A file the post or comment names and the server cannot give. The reason
   comes before the id: a narrow pane clips the tail. *)
let board_attachment_not_given ~lang ~attachment_id ~detail =
  Printf.sprintf "%s %s: %s (%s)"
    (Glyph.to_utf8 Glyph.Warning_triangle)
    (Say.resolve lang
       (Say.make ~ko:"첨부 파일을 읽지 못함"
          ~en:"This attachment cannot be read"))
    (H.sanitize_single_line detail)
    (H.sanitize_single_line attachment_id)

let board_typed_media_chip ~lang (m : Wire_board.board_typed_media) =
  let prefix =
    match m.media_kind with
    | Wire_board.Media_audio -> "audio"
    | Wire_board.Media_midi -> "midi"
  in
  let size =
    match m.bytes with
    | None -> ""
    | Some n -> (
        match Wire_attachment.format_bytes_short n with
        | "" -> ""
        | text -> " " ^ text)
  in
  (* The note comes before the label: a narrow pane clips the tail, and a
     label without a [name] is a whole URL. *)
  Printf.sprintf "[%s] %s · %s%s" prefix
    (Say.resolve lang
       (Say.make ~ko:"Board에서 재생 불가" ~en:"No playback on Board"))
    (H.sanitize_single_line m.label)
    size

let post_visibility_label ~lang = function
  | None -> ""
  | Some Wire_board.Vis_public ->
      Say.resolve lang (Say.make ~ko:"공개" ~en:"Public")
  | Some Wire_board.Vis_unlisted ->
      Say.resolve lang (Say.make ~ko:"미등재" ~en:"Unlisted")
  | Some Wire_board.Vis_internal ->
      Say.resolve lang (Say.make ~ko:"내부" ~en:"Internal")
  | Some Wire_board.Vis_direct ->
      Say.resolve lang (Say.make ~ko:"직접" ~en:"Direct")

let entry_vote_score score =
  Printf.sprintf "%s%+d" (Glyph.to_utf8 Glyph.Delta_up) score

let entry_scores ~lang score author_karma =
  let score_part = entry_vote_score score in
  let karma_part =
    match author_karma with
    | Observed.Value { data; freshness = _; observed_at = _; reading = _ } as obs ->
        let prefix =
          if Observed.is_stale obs then Glyph.to_utf8 Glyph.Transport_stale ^ " " else ""
        in
        Printf.sprintf "%sKarma %s%d" prefix (if data >= 0 then "+" else "") data
    | Observed.Loading _ -> "Karma " ^ Glyph.to_utf8 Glyph.Ellipsis
    | Observed.Absent -> ""
    | Observed.Unreported ->
        Say.resolve lang
          (Say.make ~ko:"Karma ? 미보고" ~en:"Karma ? Unreported")
    | Observed.Failed _ ->
        Say.resolve lang (Say.make ~ko:"Karma ✕" ~en:"Karma ✕")
  in
  if String.equal karma_part "" then score_part
  else score_part ^ Typography.sep_dot ^ karma_part

let board_keys (model : Model.t) (post : Wire_board.board_post option) =
  let reply, vote =
    match post with
    | Some p when Rbac.is_allowed model.auth_session Rbac.Workspace_write ->
        let reply =
          match Knowledge_board_store.comment_refusal ~post_id:p.id model.knowledge with
          | Some _ -> None
          | None -> Some (Say.make ~ko:"[c] 답글" ~en:"[c] Reply")
        in
        (reply, Some (Say.make ~ko:"+ / - 투표(2회)" ~en:"+ / - Vote (2x)"))
    | Some _ | None -> (None, None)
  in
  let author =
    if not (Rbac.is_allowed model.auth_session Rbac.Workspace_write)
       || (Pane_focus.is_board_detail_active model
           && model.knowledge.thread_view = Knowledge_state.Thread_comments)
    then None
    else
      match Knowledge_board_store.author_read model.knowledge with
      | Reader_post | Needs_thread -> None
      | Author_post (current, _) ->
          match Option.bind current.extras (fun extras -> extras.closed_by) with
          | Some _ -> Some (Say.make ~ko:"[e] 수정 · [x] 다시 열기" ~en:"[e] Edit · [x] Reopen")
          | None -> Some (Say.make ~ko:"[e] 수정 · [x] 닫기" ~en:"[e] Edit · [x] Close")
  in
  let number =
    Option.map (fun _ ->
      let label = "[" ^ Masc_tui_keymap.Keymap.board_number_key ^ "] " in
      Say.make ~ko:(label ^ "글 번호 복사") ~en:(label ^ "Copy post number")) post
  in
  let with_actions navigation =
    Say.concat ~sep:Typography.sep_dot
      (List.filter_map Fun.id [ author; number; Some navigation; reply; vote ])
  in
  (reply, with_actions)

let draw_board_preview ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    ~lang ~now_unix ~(model : Model.t) ~(k : Knowledge_state.t)
    (post_opt : Wire_board.board_post option) ~focused =
  let reply, with_actions = board_keys model post_opt in
  let chain_subtitle (p : Wire_board.board_post) =
    let hearth_s =
      match p.hearth with Some h -> "#" ^ h | None -> "#general"
    in
    match p.line with
    | Some { Wire_board.position; length; _ } ->
        Printf.sprintf "Chain #%d/%d · %s" position length hearth_s
    | None -> hearth_s
  in
  let reading_comments =
    match k.thread_view, post_opt with
    | Knowledge_state.Thread_comments, Some _ -> true
    | Knowledge_state.Thread_comments, None
    | Knowledge_state.Thread_post, _ ->
        false
  in
  if reading_comments then begin
    match post_opt with
    | None -> ()
    | Some p ->
        let post_id = p.id in
        let selected = Knowledge_board_store.selected_thread_comment_at ~post_id k in
        let thread =
          match k.active_thread with
          | Observed.Value { data = post, _; _ } as slot
            when String.equal post.id post_id ->
              slot
          | (Observed.Loading _ | Observed.Failed _) as slot
            when Knowledge_state.targets_post ~post_id k ->
              slot
          | Observed.Value _
          | Observed.Loading _
          | Observed.Failed _
          | Observed.Absent
          | Observed.Unreported ->
              (* No read is out for this post yet; the planner sends it. *)
              Observed.unreported
        in
        let karma_b =
          H.make_badge ~glyph:Glyph.Delta_up ~tone:Theme.Status_ok
            (entry_scores ~lang p.score p.author_karma)
        in
        let has_loaded_comments =
          match Observed.to_option thread with
          | Some (_, comments) -> comments <> []
          | None -> false
        in
        let hotkey =
          match selected with
          | Some _ ->
              with_actions
                (Say.make ~ko:"[v] 본문 · < / > 댓글 이동"
                   ~en:"[v] Post · < / > Comment")
          | None when has_loaded_comments ->
              Say.make ~ko:"[v] 본문 · < / > 댓글 이동"
                ~en:"[v] Post · < / > Comment"
          | None -> Say.make ~ko:"[v] 본문" ~en:"[v] Post"
        in
        let inner =
          Card.draw ~cache grid ~rect ~theme
            (H.card_spec ~subtitle:(chain_subtitle p) ~badge:karma_b ~focused
               ~hotkey:(Say.resolve lang hotkey) p.title)
        in
        if not (Rect.is_empty inner) then
          match selected, Observed.to_option thread with
          | Some (index, tc), Some (post, comments) ->
              let c = tc.comment in
              let age = H.format_age ~now_unix c.created_at_unix in
              let aud_s =
                match c.audience_label with Some a -> " · " ^ a | None -> ""
              in
              let pos_s =
                let shown = List.length comments in
                if post.comment_count > shown then
                  Printf.sprintf "%d/%d (%d/%d+)" (index + 1) shown shown
                    post.comment_count
                else Printf.sprintf "%d/%d" (index + 1) shown
              in
              let author =
                Printf.sprintf "%s · %s@%s%s" pos_s
                  (if Option.is_some c.parent_id then "↳ " else "")
                  c.author aud_s
              in
              let header = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
              let pad_x = H.pad_x ~bp inner in
              let meta =
                let with_age score = score ^ Typography.sep_dot ^ age in
                let full = with_age (entry_scores ~lang c.score c.author_karma) in
                (* The section band reserves its right column before the
                   author. Do not shorten a name to make room for karma. *)
                let column_gap = 2 in
                let width text = Grapheme.display_width (H.sanitize_single_line text) in
                if width author + column_gap + width full <= header.w - (2 * pad_x)
                then full
                else with_age (entry_vote_score c.score)
              in
              Card.draw_section_band ~pad_x grid
                ~rect:header ~theme ~left_title:author ~right_meta:meta ();
              let content =
                Knowledge_memory_reading.board_comment_reading_rect ~bp k rect
              in
              (match k.armed_vote with
              | Some (Knowledge_state.Vote_comment _, dir)
                when content.w > 0 && content.y - 1 >= inner.y
                     && content.y - 1 < Rect.bottom inner ->
                  let y = content.y - 1 in
                  let key = match dir with `Up -> "[+]" | `Down -> "[-]" in
                  Card.draw_left_rail ~tone:Theme.Status_attention grid
                    ~x:content.x ~y ~h:1 ~theme;
                  ignore
                    (H.put_clipped ~grid ~clip:inner ~x:(content.x + 2) ~y
                       ~max_w:(Int.max 0 (content.w - 2))
                       ~style:
                         (H.status_style ~theme ~attrs:Attr.bold
                            Theme.Status_attention)
                       (key ^ " "
                        ^ Say.resolve lang
                            (Say.make ~ko:"한 번 더 눌러 댓글 투표 확정"
                               ~en:"Press again to confirm the comment vote")))
              | Some ((Knowledge_state.Vote_post _ | Knowledge_state.Vote_comment _), _)
              | None ->
                  ());
              let comment_md =
                let chips, not_given =
                  List.partition_map
                    (function
                      | Wire_board.Given file ->
                          Either.Left (board_attachment_chip ~lang file)
                      | Wire_board.Not_given { attachment_id; detail } ->
                          Either.Right
                            (board_attachment_not_given ~lang ~attachment_id
                               ~detail))
                    c.attachments
                in
                let chips_row =
                  if chips = [] then [] else [ String.concat " " chips ]
                in
                String.concat "\n\n" ((c.body :: chips_row) @ not_given)
              in
              ignore
                (Markdown.draw grid ~rect:content ~theme ~osc8:true
                   ~scroll:k.thread_comment_scroll comment_md)
          | None, Some (post, comments) ->
              let content = H.pad_content ~bp inner in
              let is_pending_jump, is_missing_jump =
                match k.thread_comment_jump with
                | Some (Knowledge_state.Comment_jump_pending { post_id = jp; _ })
                  when String.equal jp post_id ->
                    (true, false)
                | Some (Knowledge_state.Comment_jump_missing { post_id = jp; _ })
                  when String.equal jp post_id ->
                    (false, true)
                | Some
                    ( Knowledge_state.Comment_jump_pending _
                    | Knowledge_state.Comment_jump_missing _ )
                | None ->
                    (false, false)
              in
              if is_pending_jump then
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                     ~max_w:content.w ~style:(H.secondary_style ~theme ())
                     (Say.resolve lang
                        (Say.make ~ko:"찾은 댓글을 불러오는 중…"
                           ~en:"Loading target comment...")))
              else if is_missing_jump then
                let shown = List.length comments in
                let msg =
                  if post.comment_count > shown then
                    Say.make
                      ~ko:
                        (Printf.sprintf
                           "찾은 댓글을 불러오지 못했습니다 (최근 댓글 %d/%d개만 표시 중 — < / > 로 이동)"
                           shown post.comment_count)
                      ~en:
                        (Printf.sprintf
                           "Target comment could not be loaded (showing latest %d/%d — press < / > to browse)"
                           shown post.comment_count)
                  else
                    Say.make
                      ~ko:"찾은 댓글을 불러오지 못했습니다 (삭제되었거나 현재 스레드에 없습니다)"
                      ~en:"Target comment could not be loaded (deleted or absent from thread)"
                in
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                     ~max_w:content.w
                     ~style:(H.status_style ~theme Theme.Status_attention)
                     (Say.resolve lang msg))
              else
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                     ~max_w:content.w ~style:(H.secondary_style ~theme ())
                     (Say.resolve lang (Say.make ~ko:"댓글 없음" ~en:"No comments")))
          | (Some _ | None), None ->
              H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp inner)
                ~theme ~lang thread
  end
  else
  let zoomed = Model.is_zoomed_active model in
  let preview_title =
    if zoomed then Say.resolve lang (Say.make ~ko:"타래 읽기" ~en:"Thread Reader")
    else Say.resolve lang (Say.make ~ko:"타래 미리보기" ~en:"Thread Preview")
  in
  let title, subtitle, badge =
    match post_opt with
    | None -> (preview_title, None, None)
    | Some p ->
        let karma_b =
          H.make_badge ~glyph:Glyph.Delta_up ~tone:Theme.Status_ok
            (entry_scores ~lang p.score p.author_karma)
        in
        (preview_title, Some (chain_subtitle p), Some karma_b)
  in
  let has_board_images =
    match post_opt with
    | Some p ->
        List.exists
          (fun (a : Wire_attachment.t) ->
            Wire_attachment.is_raster_image_mime a.mime_type)
          (Wire_board.given_attachments p.attachments)
    | None -> false
  in
  let inner =
    let img_hint_ko = if has_board_images then " · [M] 이미지" else "" in
    let img_hint_en = if has_board_images then " · [M] Image" else "" in
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle ?badge
         ~hotkey:
           (Say.resolve lang
              (if zoomed then
                 with_actions
                   (Say.make ~ko:("[v] 댓글 전문 · < / > 댓글" ^ img_hint_ko)
                      ~en:("[v] Comments · < / > Step" ^ img_hint_en))
               else
                 Say.make
                   ~ko:("[Enter/z] 확대 · [v] 댓글 전문 · < / > 댓글" ^ img_hint_ko)
                   ~en:("[Enter/z] Zoom · [v] Comments · < / > Step" ^ img_hint_en)))
         ~focused title)
  in
  if Rect.is_empty inner then ()
  else
    match post_opt with
    | None -> (
        let rect = H.pad_content ~bp inner in
        (* A post the list does not show comes from its thread alone, so the
           pane says what the read of that thread is doing. *)
        match Knowledge_board_store.uncached_thread_target k with
        | Some _ ->
            H.draw_observed_placeholder ~grid ~rect ~theme ~lang k.active_thread
        | None -> H.draw_observed_placeholder ~grid ~rect ~theme ~lang k.board)
    | Some p ->
        let pad_x = H.pad_x ~bp inner in
        let eff_ts =
          match p.updated_at_unix with
          | Some u when u > p.created_at_unix -> u
          | Some _ | None -> p.created_at_unix
        in
        let age = H.format_age ~now_unix eff_ts in
        let vis = post_visibility_label ~lang p.visibility in
        let vis_part =
          if String.equal vis "" then "" else Typography.sep_dot ^ vis
        in
        let extras = Knowledge_board_store.post_extras p k in
        let closed_tag =
          match extras with
          | Some
              { Wire_board.closed_by = Some _; closed_successor = Some title; _ }
            ->
              Some
                (Printf.sprintf "[CLOSED → %s]" (H.sanitize_single_line title))
          | Some { Wire_board.closed_by = Some _; closed_successor = None; _ } ->
              Some "[CLOSED]"
          | Some { Wire_board.closed_by = None; _ } | None -> None
        in
        let extra_tags =
          match extras with
          | None -> ""
          | Some ex ->
              let items =
                List.filter_map Fun.id
                  [
                    closed_tag;
                    ex.flair_label;
                    ex.audience_label;
                    Option.map
                      (function
                        | Wire_board.Reactions chips -> chips
                        | Wire_board.Reactions_unread ->
                            Say.resolve lang
                              (Say.make ~ko:"반응을 읽지 못함"
                                 ~en:"Reactions not read"))
                      ex.reactions;
                  ]
              in
              if items = [] then ""
              else Typography.sep_dot ^ String.concat Typography.sep_dot items
        in
        let meta =
          "@" ^ p.author ^ Typography.sep_dot
          ^ Int.to_string p.comment_count ^ " "
          ^ (match lang with Say.Lang_ko -> "댓글" | Say.Lang_en -> "comments")
          ^ vis_part ^ extra_tags ^ Typography.sep_dot ^ H.sanitize_single_line p.id
        in
        let band_h = if inner.h >= 7 then 2 else 1 in
        Card.draw_section_band ~pad_x grid
          ~rect:(Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:band_h)
          ~theme ~left_title:p.title ~right_meta:age
          ?subtitle:(if band_h >= 2 then Some meta else None)
          ();
        let content =
          Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
            ~h:(Int.max 0 (inner.h - band_h))
          |> H.pad_content ~bp
        in
        if Rect.is_empty content then ()
        else
          let y = ref content.y in
          let bottom = Rect.bottom content in
          (match k.armed_vote with
           | Some (Knowledge_state.Vote_post pid, dir)
             when String.equal pid p.id && !y < bottom ->
               let key_s = match dir with `Up -> "[+]" | `Down -> "[-]" in
               let verb =
                 match dir with
                 | `Up -> Say.resolve lang (Say.make ~ko:"추천" ~en:"upvote")
                 | `Down -> Say.resolve lang (Say.make ~ko:"비추천" ~en:"downvote")
               in
               Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:content.x
                 ~y:!y ~h:1 ~theme;
               ignore
                 (H.put_clipped ~grid ~clip:content ~x:(content.x + 2) ~y:!y
                    ~max_w:(Int.max 0 (content.w - 2))
                    ~style:
                      (H.status_style ~theme ~attrs:Attr.bold
                         Theme.Status_attention)
                    (Printf.sprintf "%s %s" key_s
                       (Say.resolve lang
                          (Say.make
                             ~ko:(Printf.sprintf "한 번 더 눌러 %s 확정" verb)
                             ~en:(Printf.sprintf "Press again to confirm %s" verb)))));
               incr y
           | Some ((Knowledge_state.Vote_post _ | Knowledge_state.Vote_comment _), _)
           | None ->
               ());
          (* Succession chain strip when post belongs to a chain *)
          (match p.line with
           | Some { Wire_board.position; _ } when position > 1 && !y < bottom ->
               let strip =
                 Printf.sprintf "%s %s #%d %s #%d%s"
                   (Glyph.to_utf8 Glyph.Flow_down)
                   (Say.resolve lang (Say.make ~ko:"계승 체인" ~en:"Chain"))
                   (position - 1) "→" position
                   (if focused then "" else " · [Enter]")
               in
               ignore
                 (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                    ~max_w:content.w ~style:(H.accent_style ~theme ()) strip);
               incr y;
               if !y < bottom then begin
                 H.draw_divider ~grid ~rect:content ~y:!y ~theme ();
                 incr y
               end
           | Some _ | None ->
               if bottom - !y >= 6 then incr y);
          let thread_status, comments, comment_total =
            match k.active_thread with
            | Observed.Value { data = tp, cs; _ } when String.equal tp.id p.id ->
                (`Ready, cs, tp.comment_count)
            | Observed.Loading _
              when Knowledge_state.targets_post ~post_id:p.id k ->
                (`Loading, [], 0)
            | Observed.Failed { reason; _ }
              when Knowledge_state.targets_post ~post_id:p.id k ->
                (`Failed reason, [], 0)
            | Observed.Value _ | Observed.Loading _ | Observed.Failed _
            | Observed.Absent | Observed.Unreported ->
                (`Empty, [], 0)
          in
          let threaded = Knowledge_board_store.order_comments_threaded comments in
          let body_lines =
            Knowledge_board_store.post_lines ~width:content.w ~theme ~lang p k
          in
          let body_count = List.length body_lines in
          let comment_rows_list =
            match thread_status with
            | `Loading ->
                [
                  `Divider;
                  `Status
                    ( Theme.Status_active
                    , Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
                      ^ Say.resolve lang
                          (Say.make ~ko:"댓글 불러오는 중..."
                             ~en:"Loading comments...") );
                ]
            | `Failed reason ->
                [
                  `Divider;
                  `Status
                    ( Theme.Status_critical
                    , Glyph.to_utf8 Glyph.Live_failing ^ " "
                      ^ Say.resolve lang
                          (Say.make ~ko:("댓글 조회 실패: " ^ reason)
                             ~en:("Failed to load comments: " ^ reason)) );
                ]
            | `Ready | `Empty ->
                if threaded = [] then []
                else
                  `Divider
                  :: List.concat
                       (List.map
                          (fun (tc : Knowledge_state.threaded_comment) ->
                            let c = tc.comment in
                            let indent =
                              if tc.depth <= 0 then ""
                              else
                                String.concat ""
                                  (List.init (tc.depth - 1) (fun _ -> "│ "))
                                ^ "└─ "
                            in
                            let c_age = H.format_age ~now_unix c.created_at_unix in
                            let aud_s =
                              match c.audience_label with
                              | Some a -> " · " ^ a
                              | None -> ""
                            in
                            let hdr =
                              Printf.sprintf "%s@%s%s · %s" indent c.author
                                aud_s (entry_scores ~lang c.score c.author_karma)
                            in
                            let body_indent = tc.depth * 2 in
                            let wrap_w = Int.max 8 (content.w - 2 - body_indent) in
                            let all_wrapped =
                              Markdown.render_lines ~width:wrap_w ~theme c.body
                            in
                            let total_wrapped = List.length all_wrapped in
                            let body_rows =
                              match all_wrapped with
                              | [] ->
                                  [
                                    `Body
                                      (body_indent, `Plain (H.sanitize_single_line c.body));
                                  ]
                              | lines ->
                                  let render_one line =
                                    `Body (body_indent, `Markdown line)
                                  in
                                  if total_wrapped > 12 then
                                    let shown_lines = List.take 11 lines in
                                    let more =
                                      Say.resolve lang
                                        (Say.make
                                           ~ko:(Printf.sprintf "… (+%d줄)" (total_wrapped - 11))
                                           ~en:(Printf.sprintf "… (+%d lines)" (total_wrapped - 11)))
                                    in
                                    List.map render_one shown_lines
                                    @ [ `Body (body_indent, `Plain more) ]
                                  else List.map render_one lines
                            in
                            let att_rows =
                              List.map
                                (fun att ->
                                  let line =
                                    match att with
                                    | Wire_board.Given file ->
                                        board_attachment_chip ~lang file
                                    | Wire_board.Not_given
                                        { attachment_id; detail } ->
                                        board_attachment_not_given ~lang
                                          ~attachment_id ~detail
                                  in
                                  `Body (body_indent, `Plain line))
                                c.attachments
                            in
                            `Hdr (hdr, c_age) :: (body_rows @ att_rows))
                          threaded)
          in
          let ref_attachment_rows =
            if p.attachments = [] then []
            else
              let img_h = if content.w >= 16 then 6 else 0 in
              let img_rows_of (att : Wire_attachment.t) count =
                {
                  Cell_grid.source =
                    Cell_grid.Retained_image
                      { path = att.url; mime_type = Some att.mime_type };
                  count;
                }
              in
              let doc_page_rows_of (att : Wire_attachment.t) count =
                {
                  Cell_grid.source =
                    Cell_grid.Retained_image
                      {
                        path = Wire_attachment.attachment_page_path ~page:1 att.url;
                        mime_type = Some "image/png";
                      };
                  count;
                }
              in
              List.concat
                (List.map
                   (function
                   | Wire_board.Not_given { attachment_id; detail } ->
                     [
                       `Status
                         ( Theme.Status_attention
                         , board_attachment_not_given ~lang ~attachment_id
                             ~detail );
                     ]
                   | Wire_board.Given att ->
                     if
                       img_h > 0
                       && Wire_attachment.is_raster_image_mime att.mime_type
                     then
                       let rows = img_rows_of att img_h in
                       let slots =
                         List.init img_h (fun row_off -> `Img_slot (rows, row_off))
                       in
                       slots @ [ `Img_caption att ]
                     else if
                       img_h > 0
                       && Wire_attachment.is_document_mime att.mime_type
                       && Wire_attachment.is_attachment_store_path att.url
                     then
                       let rows = doc_page_rows_of att img_h in
                       let slots =
                         List.init img_h (fun row_off -> `Img_slot (rows, row_off))
                       in
                       slots @ [ `Att_chip att ]
                     else [ `Att_chip att ])
                   p.attachments)
          in
          let post_attachment_rows =
            ref_attachment_rows
            @ List.map (fun media -> `Typed_media media) p.typed_media
          in
          let combined_rows = post_attachment_rows @ comment_rows_list in
          let extra_count = List.length combined_rows in
          let total_lines = body_count + extra_count in
          let rem_h = Int.max 0 (bottom - !y) in
          let has_indicator = total_lines > rem_h && rem_h >= 2 in
          let eff_h = if has_indicator then rem_h - 1 else rem_h in
          let max_s = Int.max 0 (total_lines - Int.max 1 eff_h) in
          let scroll = Int.min max_s (Int.max 0 k.detail_scroll_offset) in
          if has_indicator then begin
            let vis_start = scroll + 1 in
            let vis_end = Int.min total_lines (scroll + eff_h) in
            let below = Int.max 0 (total_lines - vis_end) in
            let ind =
              let span_s =
                "L" ^ Int.to_string vis_start ^ "-" ^ Int.to_string vis_end
                ^ "/" ^ Int.to_string total_lines
              in
              if below > 0 then
                match lang with
                | Say.Lang_ko ->
                    span_s ^ " · ↓ +" ^ Int.to_string below
                    ^ "줄 ([↑↓/PgDn] 스크롤)"
                | Say.Lang_en ->
                    span_s ^ " · ↓ +" ^ Int.to_string below
                    ^ "L ([↑↓/PgDn] scroll)"
              else span_s
            in
            ignore
              (H.put_right ~grid ~clip:content
                 ~right_x:(Rect.right content) ~y:!y ~max_w:content.w
                 ~style:(H.whisper_style ~theme ()) ind);
            incr y
          end;
          let avail_h = Int.max 0 (bottom - !y) in
          if avail_h > 0 then begin
            let body_vis =
              if scroll < body_count then
                Int.min avail_h (body_count - scroll)
              else 0
            in
            if body_vis > 0 then begin
              let rec paint_lines i = function
                | [] -> ()
                | _ when i >= body_vis -> ()
                | line :: rest ->
                    let row_rect =
                      Rect.make ~x:content.x ~y:(!y + i) ~w:content.w ~h:1
                    in
                    Markdown.draw_line grid ~rect:row_rect ~osc8:true line;
                    paint_lines (i + 1) rest
              in
              paint_lines 0 (List.drop scroll body_lines);
              y := !y + body_vis
            end;
            let c_skip = Int.max 0 (scroll - body_count) in
            let c_avail = Int.max 0 (bottom - !y) in
            if c_avail > 0 && extra_count > 0 then begin
              let visible_rows =
                List.drop c_skip combined_rows |> List.take c_avail
              in
              List.iter
                (function
                  | `Img_slot (rows, row_off) ->
                      if !y < bottom then begin
                        let row_rect =
                          Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1
                        in
                        Cell_grid.register_document_image_part grid
                          ~rect:row_rect
                          { Cell_grid.rows; index = row_off; left_inset = 0 };
                        incr y
                      end
                  | `Img_caption (att : Wire_attachment.t) ->
                      if !y < bottom then begin
                        let cap =
                          Wire_attachment.format_chip att ^ " · [M] "
                          ^ Say.resolve lang (Say.make ~ko:"확대" ~en:"Inspect")
                        in
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                             ~max_w:content.w ~style:(H.whisper_style ~theme ())
                             cap);
                        incr y
                      end
                  | `Att_chip (att : Wire_attachment.t) ->
                      if !y < bottom then begin
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                             ~max_w:content.w ~style:(H.accent_style ~theme ())
                             (board_attachment_chip ~lang att));
                        incr y
                      end
                  | `Typed_media (media : Wire_board.board_typed_media) ->
                      if !y < bottom then begin
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                             ~max_w:content.w ~style:(H.accent_style ~theme ())
                             (board_typed_media_chip ~lang media));
                        incr y
                      end
                  | `Divider ->
                      if !y < bottom then begin
                        let page_s =
                          match thread_status with
                          | `Loading | `Failed _ ->
                              if p.comment_count > 0 then
                                Int.to_string p.comment_count
                              else "?"
                          | `Ready | `Empty ->
                              let shown = List.length threaded in
                              if comment_total > shown then
                                Printf.sprintf "%d/%d+" shown comment_total
                              else Int.to_string shown
                        in
                        H.draw_divider ~grid ~rect:content ~y:!y ~theme
                          ~label:
                            (Printf.sprintf "%s (%s)%s"
                               (Say.resolve lang (Say.make ~ko:"댓글" ~en:"Comments"))
                               page_s
                               (match reply with
                                | Some key -> Typography.sep_dot ^ Say.resolve lang key
                                | None -> ""))
                          ();
                        incr y
                      end
                  | `Status (tone, msg) ->
                      if !y < bottom then begin
                        Card.draw_left_rail ~tone grid ~x:content.x ~y:!y ~h:1
                          ~theme;
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:(content.x + 2)
                             ~y:!y ~max_w:(Int.max 6 (content.w - 2))
                             ~style:(H.status_style ~theme tone) msg);
                        incr y
                      end
                  | `Hdr (hdr, c_age) ->
                      if !y < bottom then begin
                        Card.draw_left_rail ~color:theme.border_inactive grid
                          ~x:content.x ~y:!y ~h:1 ~theme;
                        H.put_left_right ~grid ~clip:content ~x:(content.x + 2)
                          ~right_x:(Rect.right content) ~y:!y ~min_left:6
                          ~left_style:(H.accent_style ~theme ~attrs:Attr.bold ())
                          ~right_style:(H.whisper_style ~theme ()) ~left:hdr
                          ~right:c_age ();
                        incr y
                      end
                  | `Body (indent, body) ->
                      if !y < bottom then begin
                        Card.draw_left_rail ~color:theme.border_inactive grid
                          ~x:content.x ~y:!y ~h:1 ~theme;
                        let x = content.x + 2 + indent in
                        let w = Int.max 0 (Rect.right content - x) in
                        let row = Rect.make ~x ~y:!y ~w ~h:1 in
                        (match body with
                        | `Markdown line -> Markdown.draw_line grid ~rect:row line
                        | `Plain text ->
                            ignore
                              (H.put_clipped ~grid ~clip:row ~x ~y:!y ~max_w:w
                                 ~style:(H.secondary_style ~theme ()) text));
                        incr y
                      end)
                visible_rows
            end
          end

let render_board ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let now_unix = model.freshness.last_wall_unix in
  let all_posts =
    match Observed.to_option k.board with Some f -> f.posts | None -> []
  in
  let { Knowledge_board_store.filtered; groups; highlighted = selected_list_post;
        detail = selected_post } = Knowledge_board_store.board_selection k in
  let filtered_len = List.length filtered in
  let all_posts_len, verify_count, direct_count =
    let total = ref 0
    and ver = ref 0
    and dir = ref 0 in
    List.iter
      (fun (p : Wire_board.board_post) ->
        incr total;
        if not (Wire_board.is_signal p) then incr ver;
        match p.visibility with
        | Some Wire_board.Vis_direct -> incr dir
        | Some
            ( Wire_board.Vis_public
            | Wire_board.Vis_unlisted
            | Wire_board.Vis_internal )
        | None ->
            ())
      all_posts;
    (!total, !ver, !dir)
  in
  let panes = Knowledge_panes.board ~bp rect model in
  let signal_lbl = Say.resolve lang (Say.make ~ko:"신호만" ~en:"Signal Only") in
  let sort_lbl =
    "[S] " ^ Wire_board.board_sort_to_string k.board_sort_by
  in
  let hearth_pill_lbl =
    match k.board_hearth with
    | Some h -> "[h] #" ^ h
    | None -> Say.resolve lang (Say.make ~ko:"[h] 전체 하스" ~en:"[h] All Hearths")
  in
  let counted label n =
    Format_val.title_with_count label (Observed.map (fun _ -> n) k.board)
  in
  let pills =
    [
      {
        H.label = "[s] " ^ signal_lbl;
        active = k.board_signal_only;
        tone = Some Theme.Status_ok;
        glyph = Some Glyph.Live_healthy;
      };
      {
        H.label =
          counted (Say.resolve lang (Say.make ~ko:"전체" ~en:"All")) all_posts_len;
        active = not k.board_signal_only;
        tone = None;
        glyph = None;
      };
      {
        H.label = sort_lbl;
        active =
          not
            (Wire_board.equal_board_sort k.board_sort_by
               Wire_board.Sort_recent);
        tone = Some Theme.Status_active;
        glyph = None;
      };
      {
        H.label = hearth_pill_lbl;
        active = Option.is_some k.board_hearth;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
    ]
    (* A signal-only list has no Verify posts to count. *)
    @ (if k.board_signal_only then []
       else
         [
           {
             H.label = counted "Verify" verify_count;
             active = false;
             tone = Some Theme.Status_historical;
             glyph = None;
           };
         ])
    @ [
      {
        H.label =
          counted (Say.resolve lang (Say.make ~ko:"직접" ~en:"Direct")) direct_count;
        active = false;
        tone = Some Theme.Status_active;
        glyph = None;
      };
    ]
    @
    if String.equal (String.trim k.filter_query) "" then []
    else
      [
        {
          H.label = "/" ^ k.filter_query;
          active = true;
          tone = Some Theme.Status_active;
          glyph = None;
        };
      ]
  in
  ignore (H.draw_pills ~grid ~rect:panes.bar ~theme pills);
  if Model.is_zoomed_active model then
    draw_board_preview ~grid ~cache ~rect:panes.detail ~theme ~bp ~lang ~now_unix
      ~model ~k selected_post ~focused:(Pane_focus.body_has_focus model)
  else
    let list_title =
      let n_s = Int.to_string filtered_len in
      if k.board_signal_only then
        match lang with
        | Say.Lang_ko -> "신호 타래 · " ^ n_s ^ "건"
        | Say.Lang_en -> "Signal Threads · " ^ n_s
      else
        match lang with
        | Say.Lang_ko -> "전체 Board · " ^ n_s ^ "건"
        | Say.Lang_en -> "All Board · " ^ n_s
    in
    let has_expandable_chain =
      match selected_list_post with
      | Some { Wire_board.line = Some { Wire_board.root_id; _ }; _ } ->
          List.exists
            (fun (grp : Knowledge_board_store.succession_group) ->
              Option.equal String.equal grp.chain_root_id (Some root_id)
              && List.length grp.members > 1)
            groups
      | Some { Wire_board.line = None; _ } | None ->
          false
    in
    let _, with_actions = board_keys model selected_post in
    let space_hint =
      if has_expandable_chain then
        Say.make ~ko:"[→/Tab] 댓글 · [Space] 계승" ~en:"[→/Tab] Comments · [Space] Chain"
      else if k.board_signal_only then
        Say.make ~ko:"[→/Tab] 댓글 · [s] 전체" ~en:"[→/Tab] Comments · [s] All"
      else
        Say.make ~ko:"[→/Tab] 댓글 · [s] 신호만" ~en:"[→/Tab] Comments · [s] Signal"
    in
    let more_sub =
      match Observed.to_option k.board with
      | Some { Wire_board.has_more = true; _ } ->
          Some (Say.resolve lang (Say.make ~ko:"+더 있음" ~en:"+more"))
      | Some { Wire_board.has_more = false; _ } | None -> None
    in
    let list_inner =
      Card.draw ~cache grid ~rect:panes.list ~theme
        (H.card_spec ?subtitle:more_sub ~focused:(Pane_focus.pane_focused model 0)
           ~hotkey:(Say.resolve lang (with_actions space_hint))
           list_title)
    in
    if not (Rect.is_empty list_inner) then begin
      let pad_x = H.pad_x ~bp list_inner in
      let live_hearths =
        match Observed.to_option k.board_hearths with
        | Some hs when hs <> [] ->
            hs |> List.take 8
            |> List.map (fun (h : Wire_board.board_hearth_entry) ->
                   (h.name, Some h.count))
        | Some _ | None ->
            all_posts
            |> List.filter_map (fun (p : Wire_board.board_post) -> p.hearth)
            |> Text_util.unique_strings |> List.take 8
            |> List.map (fun h -> (h, None))
      in
      let card = Knowledge_panes.board_feed list_inner k in
      if not (Rect.is_empty card.hearths) then begin
        let h_pills =
          {
            H.label = Say.resolve lang (Say.make ~ko:"전체" ~en:"All");
            active = Option.is_none k.board_hearth;
            tone = None;
            glyph = None;
          }
          :: List.map
               (fun (h, cnt_opt) ->
                 let is_sel =
                   match k.board_hearth with
                   | Some cur -> String.equal cur h
                   | None -> false
                 in
                 let lbl =
                   match cnt_opt with
                   | Some c -> Printf.sprintf "#%s(%d)" h c
                   | None -> "#" ^ h
                 in
                 {
                   H.label = lbl;
                   active = is_sel;
                   tone = None;
                   glyph = None;
                 })
               live_hearths
        in
        ignore
          (H.draw_pills ~grid
             ~rect:
               (Rect.make
                  ~x:(card.hearths.x + pad_x)
                  ~y:card.hearths.y
                  ~w:(Int.max 0 (card.hearths.w - (2 * pad_x)))
                  ~h:1)
             ~theme ~bg:theme.surface_1 h_pills)
      end;
      if not (Rect.is_empty card.rule) then
        H.draw_divider ~grid ~rect:card.rule ~y:card.rule.y ~theme ();
      (match Masc_tui_screens_core.Render_util.unread_board_note k.board with
       | Some note when not (Rect.is_empty card.unread) ->
           let row = card.unread in
           Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:row.x
             ~y:row.y ~h:1 ~theme;
           ignore
             (H.put_clipped ~grid ~clip:row ~x:(row.x + 2) ~y:row.y
                ~max_w:(Int.max 0 (row.w - 2 - pad_x))
                ~style:(H.status_style ~theme Theme.Status_attention)
                (Glyph.to_utf8 Glyph.Warning_triangle ^ " "
                 ^ Say.resolve lang note))
       | Some _ | None -> ());
      let pad_r = if list_inner.w >= 24 then 2 else 1 in
      (match k.board with
       | Observed.Value _ when filtered <> [] ->
           let sel_id =
             match selected_list_post with
             | Some p -> Some p.id
             | None -> None
           in
           let visual_rows = ref [] in
           List.iter
             (fun (grp : Knowledge_board_store.succession_group) ->
               let is_expanded =
                 match grp.chain_root_id with
                 | Some root_id ->
                     Knowledge_board_store.is_succession_chain_expanded ~root_id k
                 | None -> false
               in
               let group_has_sel =
                 match sel_id with
                 | None -> false
                 | Some sid ->
                     List.exists
                       (fun (m : Wire_board.board_post) ->
                         String.equal m.id sid)
                       grp.members
               in
               let is_multi = List.length grp.members > 1 in
               let group_is_sel = group_has_sel && not (is_expanded && is_multi) in
               visual_rows :=
                 (`Group (grp, is_expanded, group_is_sel)) :: !visual_rows;
               if is_expanded && is_multi then
                 let total_m = List.length grp.members in
                 List.iteri
                   (fun idx (m : Wire_board.board_post) ->
                     let is_last = Int.equal idx (total_m - 1) in
                     let is_sel =
                       match sel_id with
                       | Some sid -> String.equal m.id sid
                       | None -> false
                     in
                     visual_rows :=
                       (`Member (m, is_last, is_sel)) :: !visual_rows)
                   grp.members)
             groups;
           let v_arr = Array.of_list (List.rev !visual_rows) in
           let total_v = Array.length v_arr in
           let sel_v_idx =
             let found = ref None in
             for i = 0 to total_v - 1 do
               match v_arr.(i) with
               | `Member (_, _, true) -> found := Some i
               | `Group (_, false, true) ->
                   if Option.is_none !found then found := Some i
               | `Group (_, true, true) ->
                   if Option.is_none !found then found := Some i
               | `Group (_, _, false) | `Member (_, _, false) -> ()
             done;
             !found
           in
           let start_v, _ =
             Table.compute_viewport ~total_rows:total_v
               ~viewport_rows:card.posts.h ~scroll:k.scroll_offset
               ~selected:sel_v_idx
           in
           let left_focused = Pane_focus.pane_focused model 0 in
           let base_bg_rgb = theme.surface_1 in
           let base_whisper_st = H.whisper_style ~theme ~bg:base_bg_rgb () in
           let base_sec_st = H.secondary_style ~theme ~bg:base_bg_rgb () in
           let base_accent_bold_st =
             H.accent_style ~theme ~bg:base_bg_rgb ~attrs:Attr.bold ()
           in
           let base_pri_st = H.text_style ~theme ~bg:base_bg_rgb () in
           for row_i = 0 to card.posts.h - 1 do
             let idx = start_v + row_i in
             if idx < total_v then begin
               let py = card.posts.y + row_i in
               let r_rect =
                 Rect.make ~x:card.posts.x ~y:py ~w:card.posts.w ~h:1
               in
               let tx = card.posts.x + 2 in
               let right_edge = Rect.right card.posts - pad_r in
               match v_arr.(idx) with
               | `Group (grp, is_expanded, is_sel) ->
                   let p = grp.lead in
                   let whisper_st, sec_st, accent_bold_st, title_style =
                     if is_sel then begin
                       let row_bg =
                         H.selected_row_bg ~theme ~focused:left_focused
                       in
                       H.paint_selected_row_bg ~grid ~clip:card.posts
                         ~row_rect:r_rect ~theme ~focused:left_focused ();
                       ( H.whisper_style ~theme ~bg:row_bg (),
                         H.secondary_style ~theme ~bg:row_bg (),
                         H.accent_style ~theme ~bg:row_bg ~attrs:Attr.bold (),
                         H.row_text_style ~theme ~selected:true
                           ~focused:left_focused ~bg:row_bg )
                     end
                     else
                       ( base_whisper_st,
                         base_sec_st,
                         base_accent_bold_st,
                         base_pri_st )
                   in
                   let p_eff_ts =
                     match p.updated_at_unix with
                     | Some u when u > p.created_at_unix -> u
                     | Some _ | None -> p.created_at_unix
                   in
                   let age = H.format_age ~now_unix p_eff_ts in
                   let replies_s = Int.to_string p.comment_count ^ "c" in
                   let age_w = Grapheme.display_width age in
                   let rep_w = String.length replies_s in
                   let right_total = rep_w + 2 + age_w in
                   if age_w > 0 then
                     ignore
                       (Cell_grid.put_text ~clip:r_rect grid
                          ~x:(Int.max r_rect.x (right_edge - age_w))
                          ~y:py ~style:whisper_st age);
                   if rep_w > 0 then
                     ignore
                       (Cell_grid.put_text ~clip:r_rect grid
                          ~x:(Int.max r_rect.x (right_edge - age_w - 2 - rep_w))
                          ~y:py ~style:sec_st replies_s);
                   let left_limit = right_edge - right_total - 2 in
                   let cx = ref tx in
                   if grp.chain_count > 1 then begin
                     let caret =
                       if is_expanded then Glyph.Expand_open
                       else Glyph.Expand_closed
                     in
                     let tag =
                       if grp.unique_keepers > 1 then
                         Glyph.to_utf8 caret ^ " [x"
                         ^ Int.to_string grp.chain_count ^ "] "
                         ^ Int.to_string grp.unique_keepers ^ "k "
                       else
                         Glyph.to_utf8 caret ^ " [x"
                         ^ Int.to_string grp.chain_count ^ "] "
                     in
                     let adv =
                       H.put_clipped ~grid ~clip:r_rect ~x:!cx ~y:py
                         ~max_w:(Int.max 0 (left_limit - !cx))
                         ~style:accent_bold_st tag
                     in
                     cx := !cx + adv
                   end
                   else begin
                     match p.hearth with
                     | Some h when left_limit - !cx > 18 ->
                         let h_s =
                           Grapheme.truncate_to_width ~max_width:10 ("#" ^ h)
                         in
                         let adv =
                           Cell_grid.put_text ~clip:r_rect grid ~x:!cx ~y:py
                             ~style:sec_st h_s
                         in
                         cx := !cx + adv + 2
                     | Some _ | None -> ()
                   end;
                   let p = Knowledge_board_store.current_post p k in
                   let closed_prefix =
                     match p.extras with
                     | Some { Wire_board.closed_by = Some _; _ } -> "[CLOSED] "
                     | Some { Wire_board.closed_by = None; _ } | None -> ""
                   in
                   let title_txt =
                     if String.length closed_prefix = 0 then p.title
                     else closed_prefix ^ p.title
                   in
                   ignore
                     (H.put_clipped ~grid ~clip:r_rect ~x:!cx ~y:py
                        ~max_w:(Int.max 0 (left_limit - !cx))
                        ~style:title_style title_txt)
               | `Member (m, is_last, is_sel) ->
                   let row_bg =
                     if is_sel then
                       H.selected_row_bg ~theme ~focused:left_focused
                     else base_bg_rgb
                   in
                   if is_sel then
                     H.paint_selected_row_bg ~grid ~clip:card.posts
                       ~row_rect:r_rect ~theme ~focused:left_focused ();
                   let branch =
                     if is_last then Glyph.Tree_corner else Glyph.Tree_tee
                   in
                   let m_eff_ts =
                     match m.updated_at_unix with
                     | Some u when u > m.created_at_unix -> u
                     | Some _ | None -> m.created_at_unix
                   in
                   let age = H.format_age ~now_unix m_eff_ts in
                   let aw = Grapheme.display_width age in
                   let left_s =
                     Printf.sprintf "  %s @%s  %s" (Glyph.to_utf8 branch)
                       m.author m.title
                   in
                   ignore
                     (H.put_clipped ~grid ~clip:r_rect ~x:tx ~y:py
                        ~max_w:(Int.max 0 (right_edge - tx - aw - 2))
                        ~style:
                          (if is_sel then
                             H.row_text_style ~theme ~selected:true
                               ~focused:left_focused ~bg:row_bg
                           else H.secondary_style ~theme ~bg:row_bg ())
                        left_s);
                   ignore
                     (H.put_right ~grid ~clip:r_rect ~right_x:right_edge ~y:py
                        ~max_w:aw ~style:(H.whisper_style ~theme ~bg:row_bg ())
                        age)
             end
           done
       | Observed.Value _ ->
           H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp card.posts) ~theme
             (Say.resolve lang
                (Say.make ~ko:"조건에 맞는 Board 글이 없습니다"
                   ~en:"No board posts match the current filter"))
       | ( Observed.Loading _
         | Observed.Absent
         | Observed.Unreported
         | Observed.Failed _ ) as obs ->
           H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp card.posts)
             ~theme ~lang obs)
    end;
    draw_board_preview ~grid ~cache ~rect:panes.detail ~theme ~bp ~lang
      ~now_unix ~model ~k selected_post ~focused:(Pane_focus.pane_focused model 1)
