open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

(* --- 1. Board Helpers --- *)

let unique_strings xs =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun s ->
      if Hashtbl.mem seen s then false
      else begin
        Hashtbl.add seen s ();
        true
      end)
    xs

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

let board_typed_media_chip ~lang (m : Wire_knowledge.board_typed_media) =
  let prefix =
    match m.media_kind with
    | Wire_knowledge.Media_audio -> "audio"
    | Wire_knowledge.Media_midi -> "midi"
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
  | Some Wire_knowledge.Vis_public ->
      Say.resolve lang (Say.make ~ko:"공개" ~en:"Public")
  | Some Wire_knowledge.Vis_unlisted ->
      Say.resolve lang (Say.make ~ko:"미등재" ~en:"Unlisted")
  | Some Wire_knowledge.Vis_internal ->
      Say.resolve lang (Say.make ~ko:"내부" ~en:"Internal")
  | Some Wire_knowledge.Vis_direct ->
      Say.resolve lang (Say.make ~ko:"직접" ~en:"Direct")

let format_karma_badge ~lang (p : Wire_knowledge.board_post) =
  let score_part =
    Printf.sprintf "%s+%d" (Glyph.to_utf8 Glyph.Delta_up) p.score
  in
  let karma_part =
    match p.author_karma with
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

let draw_board_preview ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    ~lang ~now_unix ~(model : Model.t) ~(k : Knowledge_store.t)
    (post_opt : Wire_knowledge.board_post option) ~focused =
  let chain_subtitle (p : Wire_knowledge.board_post) =
    let hearth_s =
      match p.hearth with Some h -> "#" ^ h | None -> "#general"
    in
    let all_posts =
      match Observed.to_option k.board with Some f -> f.posts | None -> []
    in
    match p.succession_chain_root_id with
    | Some root ->
        let chain =
          List.filter
            (fun (bp : Wire_knowledge.board_post) ->
              match bp.succession_chain_root_id with
              | Some r -> String.equal r root
              | None -> false)
            all_posts
        in
        let n =
          Int.max (List.length chain)
            (match p.chain_depth with Some d -> d | None -> 1)
        in
        let cur = match p.chain_depth with Some d -> d | None -> n in
        if n > 1 then Printf.sprintf "Chain #%d/%d · %s" cur n hearth_s
        else hearth_s
    | None -> (
        match p.chain_depth with
        | Some d when d > 1 -> Printf.sprintf "[x%d] %s" d hearth_s
        | Some _ | None -> hearth_s)
  in
  let reading_comments =
    match k.thread_view, post_opt with
    | Knowledge_store.Thread_comments, Some _ -> true
    | Knowledge_store.Thread_comments, None
    | Knowledge_store.Thread_post, _ ->
        false
  in
  if reading_comments then begin
    match post_opt with
    | None -> ()
    | Some p ->
        let post_id = p.id in
        let selected = Knowledge_store.selected_thread_comment_at ~post_id k in
        let thread =
          match k.active_thread with
          | Observed.Value { data = post, _; _ } as slot
            when String.equal post.id post_id ->
              slot
          | (Observed.Loading _ | Observed.Failed _) as slot
            when Option.equal String.equal k.active_thread_target (Some post_id)
            ->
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
            (format_karma_badge ~lang p)
        in
        let can_board_write =
          Rbac.is_allowed model.auth_session Rbac.Workspace_write
        in
        let hotkey =
          match selected with
          | Some _ ->
              if can_board_write then
                Say.make
                  ~ko:"[v] 본문 · < / > 댓글 이동 · [c] 답글 · + / - 투표(2회)"
                  ~en:"[v] Post · < / > Comment · [c] Reply · + / - Vote (2x)"
              else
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
          | Some (index, tc), Some (_, comments) ->
              let c = tc.comment in
              let age = H.format_age ~now_unix c.created_at_unix in
              let aud_s =
                match
                  Knowledge_store.comment_audience_for ~post_id
                    ~comment_id:c.id k
                with
                | Some a -> " · " ^ a
                | None -> ""
              in
              let pos_s =
                match Knowledge_store.active_comment_page_for ~post_id k with
                | Some cp when cp.total > cp.returned ->
                    Printf.sprintf "%d/%d (%d/%d%s)" (index + 1)
                      (List.length comments) cp.returned cp.total
                      (if Option.is_some cp.next_offset || cp.offset > 0 then "+"
                       else "")
                | Some _ | None ->
                    Printf.sprintf "%d/%d" (index + 1) (List.length comments)
              in
              let author =
                Printf.sprintf "%s · %s@%s%s" pos_s
                  (if Option.is_some c.parent_id then "↳ " else "")
                  c.author aud_s
              in
              let meta =
                Printf.sprintf "%s%d · %s" (Glyph.to_utf8 Glyph.Delta_up) c.score
                  age
              in
              let header = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
              Card.draw_section_band ~pad_x:(H.pad_x ~bp inner) grid
                ~rect:header ~theme ~left_title:author ~right_meta:meta ();
              let content =
                Knowledge_store.board_comment_reading_rect ~bp k rect
              in
              (match k.armed_vote with
              | Some (Knowledge_store.Vote_comment _, dir)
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
              | Some ((Knowledge_store.Vote_post _ | Knowledge_store.Vote_comment _), _)
              | None ->
                  ());
              let comment_md =
                if c.attachments = [] then c.body
                else
                  let chips =
                    c.attachments
                    |> List.map (board_attachment_chip ~lang)
                    |> String.concat " "
                  in
                  c.body ^ "\n\n" ^ chips
              in
              ignore
                (Markdown.draw grid ~rect:content ~theme ~osc8:true
                   ~scroll:k.thread_comment_scroll comment_md)
          | None, Some _ ->
              let content = H.pad_content ~bp inner in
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
            (format_karma_badge ~lang p)
        in
        (preview_title, Some (chain_subtitle p), Some karma_b)
  in
  let has_board_images =
    match post_opt with
    | Some p ->
        List.exists
          (fun (a : Wire_attachment.t) ->
            Wire_attachment.is_raster_image_mime a.mime_type)
          p.attachments
    | None -> false
  in
  let inner =
    let can_board_write =
      Rbac.is_allowed model.auth_session Rbac.Workspace_write
    in
    let img_hint_ko = if has_board_images then " · [M] 이미지" else "" in
    let img_hint_en = if has_board_images then " · [M] Image" else "" in
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle ?badge
         ~hotkey:
           (Say.resolve lang
              (if zoomed then
                 if can_board_write then
                   Say.make
                     ~ko:("[v] 댓글 전문 · < / > 댓글 · [c] 답글 · +/- 투표" ^ img_hint_ko)
                     ~en:("[v] Comments · < / > Step · [c] Reply · +/- Vote" ^ img_hint_en)
                 else
                   Say.make ~ko:("[v] 댓글 전문 · < / > 댓글" ^ img_hint_ko)
                     ~en:("[v] Comments · < / > Step" ^ img_hint_en)
               else
                 Say.make
                   ~ko:("[Enter/z] 확대 · [v] 댓글 전문 · < / > 댓글" ^ img_hint_ko)
                   ~en:("[Enter/z] Zoom · [v] Comments · < / > Step" ^ img_hint_en)))
         ~focused title)
  in
  if Rect.is_empty inner then ()
  else
    match post_opt with
    | None ->
        H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp inner) ~theme
          ~lang k.board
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
        let extras = Knowledge_store.post_extras_for ~post_id:p.id k in
        let closed_tag =
          match extras with
          | Some ex when Option.is_some ex.closed_by || Option.is_some ex.closed_successor_id -> (
              match ex.closed_successor_id with
              | Some sid -> Some (Printf.sprintf "[CLOSED → %s]" sid)
              | None -> Some "[CLOSED]")
          | Some _ | None -> None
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
                    ex.reaction_summary;
                  ]
              in
              if items = [] then ""
              else Typography.sep_dot ^ String.concat Typography.sep_dot items
        in
        let meta =
          "@" ^ p.author ^ Typography.sep_dot ^ age ^ Typography.sep_dot
          ^ Int.to_string p.comment_count ^ " "
          ^ (match lang with Say.Lang_ko -> "댓글" | Say.Lang_en -> "comments")
          ^ vis_part ^ extra_tags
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
           | Some (Knowledge_store.Vote_post pid, dir)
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
           | Some ((Knowledge_store.Vote_post _ | Knowledge_store.Vote_comment _), _)
           | None ->
               ());
          (* Succession chain strip when post belongs to a chain *)
          (match p.succession_chain_root_id, p.chain_depth with
           | Some _, Some d when d > 1 && !y < bottom ->
               let strip =
                 Printf.sprintf "%s %s #%d %s #%d%s"
                   (Glyph.to_utf8 Glyph.Flow_down)
                   (Say.resolve lang (Say.make ~ko:"계승 체인" ~en:"Chain"))
                   (Int.max 1 (d - 1))
                   "→" d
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
           | _ ->
               if bottom - !y >= 6 then incr y);
          let thread_status, comments =
            match k.active_thread with
            | Observed.Value { data = tp, cs; _ } when String.equal tp.id p.id ->
                (`Ready, cs)
            | Observed.Loading _
              when Option.equal String.equal k.active_thread_target (Some p.id) ->
                (`Loading, [])
            | Observed.Failed { reason; _ }
              when Option.equal String.equal k.active_thread_target (Some p.id) ->
                (`Failed reason, [])
            | Observed.Value _ | Observed.Loading _ | Observed.Failed _
            | Observed.Absent | Observed.Unreported ->
                (`Empty, [])
          in
          let comment_page =
            Knowledge_store.active_comment_page_for ~post_id:p.id k
          in
          let threaded = Knowledge_store.order_comments_threaded comments in
          let body_lines =
            if content.w <= 0 then []
            else Markdown.render_lines ~width:content.w ~theme p.body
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
                          (fun (tc : Knowledge_store.threaded_comment) ->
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
                              match
                                Knowledge_store.comment_audience_for
                                  ~post_id:p.id ~comment_id:c.id k
                              with
                              | Some a -> " · " ^ a
                              | None -> ""
                            in
                            let hdr =
                              Printf.sprintf "%s@%s%s · %s%d" indent c.author
                                aud_s (Glyph.to_utf8 Glyph.Delta_up) c.score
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
                                    let shown_lines = H.safe_take 11 lines in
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
                                  `Body
                                    ( body_indent,
                                      `Plain (board_attachment_chip ~lang att) ))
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
                   (fun (att : Wire_attachment.t) ->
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
              paint_lines 0 (Store_scroll.drop scroll body_lines);
              y := !y + body_vis
            end;
            let c_skip = Int.max 0 (scroll - body_count) in
            let c_avail = Int.max 0 (bottom - !y) in
            if c_avail > 0 && extra_count > 0 then begin
              let visible_rows =
                Store_scroll.drop c_skip combined_rows |> H.safe_take c_avail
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
                  | `Typed_media (media : Wire_knowledge.board_typed_media) ->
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
                          | `Ready | `Empty -> (
                              match comment_page with
                              | Some cp when cp.total > cp.returned ->
                                  Printf.sprintf "%d/%d%s" cp.returned cp.total
                                    (if Option.is_some cp.next_offset || cp.offset > 0
                                     then "+"
                                     else "")
                              | Some _ | None -> Int.to_string (List.length threaded))
                        in
                        H.draw_divider ~grid ~rect:content ~y:!y ~theme
                          ~label:
                            (Printf.sprintf "%s (%s) · [c] %s"
                               (Say.resolve lang (Say.make ~ko:"댓글" ~en:"Comments"))
                               page_s
                               (Say.resolve lang (Say.make ~ko:"댓글" ~en:"Reply")))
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
  let filtered = Knowledge_store.filtered_posts k in
  let filtered_len = List.length filtered in
  let server_filtered_out =
    match k.board_feed_meta with
    | Some meta -> Int.max 0 meta.filtered_out_count
    | None -> 0
  in
  let all_posts_len, local_non_signal, verify_count_in_posts, direct_count =
    let total = ref 0
    and non_sig = ref 0
    and ver = ref 0
    and dir = ref 0 in
    List.iter
      (fun (p : Wire_knowledge.board_post) ->
        incr total;
        if not p.is_signal then incr non_sig;
        let is_verify =
          (not p.is_signal)
          ||
          match p.post_kind with
          | Some Wire_knowledge.System_post -> true
          | Some (Wire_knowledge.Human_post | Wire_knowledge.Automation_post)
          | None ->
              false
        in
        if is_verify then incr ver;
        match p.visibility with
        | Some Wire_knowledge.Vis_direct -> incr dir
        | Some
            ( Wire_knowledge.Vis_public
            | Wire_knowledge.Vis_unlisted
            | Wire_knowledge.Vis_internal )
        | None ->
            ())
      all_posts;
    (!total, !non_sig, !ver, !dir)
  in
  (* Count hidden verify/non-signal posts from server filtered_out_count plus
     any client-filtered non-signal rows, never mixing in `/` search exclusions. *)
  let hidden_verify = server_filtered_out + local_non_signal in
  let verify_count = server_filtered_out + verify_count_in_posts in
  let filter_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ f; b ] -> (f, b)
    | _ -> (Rect.empty, rect)
  in
  let signal_lbl =
    if k.board_signal_only && hidden_verify > 0 then
      let hv = Int.to_string hidden_verify in
      match lang with
      | Say.Lang_ko -> "신호만 (-" ^ hv ^ " Verify)"
      | Say.Lang_en -> "Signal Only (-" ^ hv ^ " Verify)"
    else Say.resolve lang (Say.make ~ko:"신호만" ~en:"Signal Only")
  in
  let sort_lbl =
    "[S] " ^ Wire_knowledge.board_sort_to_string k.board_sort_by
  in
  let hearth_pill_lbl =
    match k.board_hearth with
    | Some h -> "[h] #" ^ h
    | None -> Say.resolve lang (Say.make ~ko:"[h] 전체 하스" ~en:"[h] All Hearths")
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
          (match lang with Say.Lang_ko -> "전체 (" | Say.Lang_en -> "All (")
          ^ Int.to_string all_posts_len ^ ")";
        active = not k.board_signal_only;
        tone = None;
        glyph = None;
      };
      {
        H.label = sort_lbl;
        active =
          not
            (Wire_knowledge.equal_board_sort k.board_sort_by
               Wire_knowledge.Sort_recent);
        tone = Some Theme.Status_active;
        glyph = None;
      };
      {
        H.label = hearth_pill_lbl;
        active = Option.is_some k.board_hearth;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
      {
        H.label = "Verify (" ^ Int.to_string verify_count ^ ")";
        active = false;
        tone = Some Theme.Status_historical;
        glyph = None;
      };
      {
        H.label =
          (match lang with Say.Lang_ko -> "직접 (" | Say.Lang_en -> "Direct (")
          ^ Int.to_string direct_count ^ ")";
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
  ignore (H.draw_pills ~grid ~rect:filter_rect ~theme pills);
  let groups = Knowledge_store.group_succession_chains filtered in
  let display_posts =
    List.concat_map
      (fun (grp : Knowledge_store.succession_group) ->
        let is_expanded =
          match grp.chain_root_id with
          | Some root_id when not (String.equal (String.trim root_id) "") ->
              Knowledge_store.is_succession_chain_expanded ~root_id k
              && List.length grp.members > 1
          | Some _ | None -> false
        in
        if is_expanded then grp.members else [ grp.lead ])
      groups
  in
  let selected_list_post =
    List.nth_opt display_posts
      (H.clamp_index (List.length display_posts) k.selected_index)
  in
  let selected_post =
    match k.active_thread_target with
    | Some post_id
      when not
             (List.exists
                (fun (p : Wire_knowledge.board_post) -> String.equal p.id post_id)
                display_posts) -> (
        match Observed.to_option k.active_thread with
        | Some (tp, _) when String.equal tp.Wire_knowledge.id post_id -> Some tp
        | Some _ | None -> None)
    | Some _ | None -> selected_list_post
  in
  if Model.is_zoomed_active model then
    draw_board_preview ~grid ~cache ~rect:body_rect ~theme ~bp ~lang ~now_unix
      ~model ~k selected_post ~focused:(Model.body_has_focus model)
  else
    let list_rect, preview_rect =
      let left_ratio =
        Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.48
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.54 bp body_rect
    in
    let list_title =
      let n_s = Int.to_string filtered_len in
      if k.board_signal_only then
        match lang with
        | Say.Lang_ko -> "신호 타래 · " ^ n_s ^ "건"
        | Say.Lang_en -> "Signal Threads · " ^ n_s
      else
        match lang with
        | Say.Lang_ko -> "전체 보드 · " ^ n_s ^ "건"
        | Say.Lang_en -> "All Board · " ^ n_s
    in
    let has_expandable_chain =
      match selected_list_post with
      | Some { Wire_knowledge.succession_chain_root_id = Some root_id; _ } ->
          List.exists
            (fun (grp : Knowledge_store.succession_group) ->
              Option.equal String.equal grp.chain_root_id (Some root_id)
              && List.length grp.members > 1)
            groups
      | Some { Wire_knowledge.succession_chain_root_id = None; _ } | None ->
          false
    in
    let space_hint =
      if has_expandable_chain then
        Say.make ~ko:"[→/Tab] 댓글 · [Space] 계승 · [c] 댓글 · + / - 투표(2회)"
          ~en:"[→/Tab] Comments · [Space] Chain · [c] Reply · + / - Vote(2x)"
      else if k.board_signal_only then
        Say.make ~ko:"[→/Tab] 댓글 · [s] 전체 · [c] 댓글 · + / - 투표(2회)"
          ~en:"[→/Tab] Comments · [s] All · [c] Reply · + / - Vote(2x)"
      else
        Say.make ~ko:"[→/Tab] 댓글 · [s] 신호만 · [c] 댓글 · + / - 투표(2회)"
          ~en:"[→/Tab] Comments · [s] Signal · [c] Reply · + / - Vote(2x)"
    in
    let feed_meta_sub =
      match k.board_feed_meta with
      | None -> None
      | Some fm ->
          let parts =
            List.filter_map Fun.id
              [
                (if fm.has_more then
                   Some (Say.resolve lang (Say.make ~ko:"+더 있음" ~en:"+more"))
                 else None);
                (if fm.filtered_out_count > 0 then
                   Some
                     (Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "제외 %d" fm.filtered_out_count)
                           ~en:(Printf.sprintf "%d filtered" fm.filtered_out_count)))
                 else None);
                (if fm.signal_scan_truncated then
                   Some
                     (Say.resolve lang
                        (Say.make ~ko:"스캔 절단" ~en:"scan truncated"))
                 else None);
              ]
          in
          match parts with [] -> None | _ :: _ -> Some (String.concat " · " parts)
    in
    let list_inner =
      Card.draw ~cache grid ~rect:list_rect ~theme
        (H.card_spec ?subtitle:feed_meta_sub ~focused:(Model.pane_focused model 0)
           ~hotkey:(Say.resolve lang space_hint)
           list_title)
    in
    if not (Rect.is_empty list_inner) then begin
      let pad_x = H.pad_x ~bp list_inner in
      let live_hearths =
        match Observed.to_option k.board_hearths with
        | Some hs when hs <> [] ->
            hs |> H.safe_take 8
            |> List.map (fun (h : Wire_knowledge.board_hearth_entry) ->
                   (h.name, Some h.count))
        | Some _ | None ->
            all_posts
            |> List.filter_map (fun (p : Wire_knowledge.board_post) -> p.hearth)
            |> unique_strings |> H.safe_take 8
            |> List.map (fun h -> (h, None))
      in
      let hearth_rows =
        if list_inner.h >= 6 then 2 else if list_inner.h >= 4 then 1 else 0
      in
      let feed_h = Int.max 0 (list_inner.h - hearth_rows) in
      let cur_y = ref list_inner.y in
      if hearth_rows >= 1 then begin
        let h_rect =
          Rect.make ~x:(list_inner.x + pad_x) ~y:!cur_y
            ~w:(Int.max 0 (list_inner.w - (2 * pad_x)))
            ~h:1
        in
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
          (H.draw_pills ~grid ~rect:h_rect ~theme ~bg:theme.surface_1 h_pills);
        incr cur_y;
        if hearth_rows >= 2 then begin
          H.draw_divider ~grid ~rect:list_inner ~y:!cur_y ~theme ();
          incr cur_y
        end
      end;
      let feed_rect =
        Rect.make ~x:list_inner.x ~y:!cur_y ~w:list_inner.w ~h:feed_h
      in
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
             (fun (grp : Knowledge_store.succession_group) ->
               let is_expanded =
                 match grp.chain_root_id with
                 | Some root_id ->
                     Knowledge_store.is_succession_chain_expanded ~root_id k
                 | None -> false
               in
               let group_has_sel =
                 match sel_id with
                 | None -> false
                 | Some sid ->
                     List.exists
                       (fun (m : Wire_knowledge.board_post) ->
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
                   (fun idx (m : Wire_knowledge.board_post) ->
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
               ~viewport_rows:feed_rect.h ~scroll:k.scroll_offset
               ~selected:sel_v_idx
           in
           let left_focused = Model.pane_focused model 0 in
           let base_bg_rgb = theme.surface_1 in
           let base_whisper_st = H.whisper_style ~theme ~bg:base_bg_rgb () in
           let base_sec_st = H.secondary_style ~theme ~bg:base_bg_rgb () in
           let base_accent_bold_st =
             H.accent_style ~theme ~bg:base_bg_rgb ~attrs:Attr.bold ()
           in
           let base_pri_st = H.text_style ~theme ~bg:base_bg_rgb () in
           for row_i = 0 to feed_rect.h - 1 do
             let idx = start_v + row_i in
             if idx < total_v then begin
               let py = feed_rect.y + row_i in
               let r_rect =
                 Rect.make ~x:feed_rect.x ~y:py ~w:feed_rect.w ~h:1
               in
               let tx = feed_rect.x + 2 in
               let right_edge = Rect.right feed_rect - pad_r in
               match v_arr.(idx) with
               | `Group (grp, is_expanded, is_sel) ->
                   let p = grp.lead in
                   let whisper_st, sec_st, accent_bold_st, title_style =
                     if is_sel then begin
                       let row_bg =
                         H.selected_row_bg ~theme ~focused:left_focused
                       in
                       H.paint_selected_row_bg ~grid ~clip:feed_rect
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
                   let closed_prefix =
                     match Knowledge_store.post_extras_for ~post_id:p.id k with
                     | Some ex
                       when Option.is_some ex.closed_by
                            || Option.is_some ex.closed_successor_id ->
                         "[CLOSED] "
                     | Some _ | None -> ""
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
                     H.paint_selected_row_bg ~grid ~clip:feed_rect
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
           H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp feed_rect) ~theme
             (Say.resolve lang
                (Say.make ~ko:"조건에 맞는 보드 글이 없습니다"
                   ~en:"No board posts match the current filter"))
       | ( Observed.Loading _
         | Observed.Absent
         | Observed.Unreported
         | Observed.Failed _ ) as obs ->
           H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp feed_rect)
             ~theme ~lang obs)
    end;
    draw_board_preview ~grid ~cache ~rect:preview_rect ~theme ~bp ~lang
      ~now_unix ~model ~k selected_post ~focused:(Model.pane_focused model 1)

(* --- 2 & 3. Wiki and Artifacts Sub-Tabs (38/62 Split + Wide TOC Rail) --- *)

let wiki_source_badge ~lang = function
  | Wire_knowledge.Source_direct_experience ->
      Say.resolve lang (Say.make ~ko:"직접경험" ~en:"Direct")
  | Wire_knowledge.Source_research ->
      Say.resolve lang (Say.make ~ko:"리서치" ~en:"Research")
  | Wire_knowledge.Source_experiment ->
      Say.resolve lang (Say.make ~ko:"실험" ~en:"Experiment")
  | Wire_knowledge.Source_observation ->
      Say.resolve lang (Say.make ~ko:"관측" ~en:"Observation")

(* The wiki rail lists headings of level 1 to 3. It has six rows, and deeper
   headings would take them from the page's sections. *)
let wiki_rail_heading_depth = 3

let draw_wiki_preview ~show_inline_rail ~zoomed ~scroll ~grid ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp ~lang ~(k : Knowledge_store.t)
    ~focused =
  let sel_summary = Knowledge_store.selected_wiki_page k in
  let slug = Knowledge_store.selected_wiki_slug k in
  let page_obs =
    match slug with
    | Some slug -> Knowledge_store.wiki_page_for ~slug k
    | None -> Observed.unreported
  in
  let page_detail = Observed.to_option page_obs in
  let title, badge =
    match page_detail, sel_summary with
    | Some d, _ ->
        ( d.frontmatter.title
        , Some
            (H.make_badge ~glyph:Glyph.Live_healthy ~tone:Theme.Status_active
               (Printf.sprintf "r%d · %s" d.frontmatter.revision
                  (wiki_source_badge ~lang d.frontmatter.source))) )
    | None, Some s ->
        ( s.title
        , Some
            (H.make_badge ~tone:Theme.Status_active
               (Printf.sprintf "r%d · %s" s.revision
                  (wiki_source_badge ~lang s.source))) )
    | None, None ->
        let title =
          match slug with
          | Some slug -> slug
          | None -> Say.resolve lang (Say.make ~ko:"위키 페이지" ~en:"Wiki Page")
        in
        (title, None)
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused
         ~hotkey:
           (Say.resolve lang
              (if zoomed then
                 Say.make
                   ~ko:"[</>] 링크 · [e] 편집 · [Ctrl+E] $EDITOR · [z/Esc] 확대 해제"
                   ~en:"[</>] Links · [e] Edit · [Ctrl+E] $EDITOR · [z/Esc] Unzoom"
               else
                 Say.make
                   ~ko:"[Enter/z] 확대 · [e] 편집 · [^E] $EDITOR"
                   ~en:"[Enter/z] Zoom · [e] Edit · [^E] $EDITOR"))
         title)
  in
  if Rect.is_empty inner then ()
  else
    let pad_x = H.pad_x ~bp inner in
    (
        match page_detail with
        | Some d ->
            let embeds = Knowledge_store.wiki_markdown_embeds ~lang k d in
            let tags =
              match d.frontmatter.tags with
              | [] -> ""
              | ts -> " · #" ^ String.concat " #" ts
            in
            (* The detail response owns link existence. The index only
               supplies a title and summary for the destination. *)
            let link_target =
              Option.bind (Knowledge_store.selected_wiki_link ~slug:d.slug k)
                (fun link ->
                  List.find_map
                    (fun (raw, target) ->
                      if String.equal raw link then Some (link, target)
                      else None)
                    (Knowledge_store.wiki_page_links d))
            in
            let selected_link = Option.map fst link_target in
            (* While a body link is selected, the subtitle says where Enter
               goes: the target page and its summary from the index. *)
            let sub =
              match link_target with
              | Some (_, target) ->
                  let summary =
                    Option.bind (Observed.to_option k.wiki_index)
                      (fun (idx : Wire_knowledge.wiki_index) ->
                        List.find_map
                          (fun (p : Wire_knowledge.wiki_page_summary) ->
                            if String.equal p.slug target
                               && not (String.equal p.summary "")
                            then Some p.summary
                            else None)
                          idx.pages)
                  in
                  Printf.sprintf "%s %s%s"
                    (Glyph.to_utf8 Glyph.External_arrow)
                    target
                    (Option.fold ~none:"" ~some:(fun s -> " · " ^ s) summary)
              | None ->
                  Printf.sprintf "%s · @%s%s" d.slug d.frontmatter.author tags
            in
            let layout =
              Wiki_card_layout.page bp ~inline_rail:show_inline_rail inner
            in
            let right_meta =
              let base =
                Printf.sprintf "%s · r%d" d.frontmatter.updated
                  d.frontmatter.revision
              in
              match Wiki_card_layout.page_markdown layout with
              | None -> base
              | Some md_rect ->
                let total_md_lines =
                  List.length
                    (Markdown.render_lines ~width:(Int.max 1 md_rect.w) ~theme ~embeds
                       d.body_markdown)
                in
                let visible_lines = Int.max 1 md_rect.h in
                if total_md_lines > visible_lines then
                  let cs =
                    Int.min (Int.max 0 (total_md_lines - visible_lines))
                      (Int.max 0 scroll)
                  in
                  let ve = Int.min total_md_lines (cs + visible_lines) in
                  let rem = Int.max 0 (total_md_lines - ve) in
                  if rem > 0 then
                    Printf.sprintf "%s · L%d-%d/%d ↓+%d" base (cs + 1) ve total_md_lines rem
                  else Printf.sprintf "%s · L%d-%d/%d" base (cs + 1) ve total_md_lines
                else base
            in
            Card.draw_section_band ~pad_x grid ~rect:layout.band ~theme
              ~left_title:d.frontmatter.title ~right_meta
              ?subtitle:(if layout.band.h >= 2 then Some sub else None)
              ();
            (match layout.body with
             | None -> ()
             | Some
                 (Wiki_card_layout.Rail
                   { prose = prose_rect; rule; rail = rail_rect }) -> begin
                Card.draw_v_hairline grid ~x:rule.x ~y:rule.y ~h:rule.h ~theme;
                if not (Rect.is_empty prose_rect) then
                  ignore
                    (Markdown.draw grid ~rect:prose_rect ~theme ~osc8:true
                       ~scroll ?selected_link ~embeds d.body_markdown);
                if not (Rect.is_empty rail_rect) then begin
                  let ry = ref rail_rect.y and rbot = Rect.bottom rail_rect in
                  let headings =
                    Markdown.headings d.body_markdown
                    |> List.filter (fun (heading : Markdown.heading) ->
                           heading.level <= wiki_rail_heading_depth)
                  in
                  if !ry < rbot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                         (Say.resolve lang (Say.make ~ko:"목차" ~en:"TOC")));
                    incr ry
                  end;
                  if headings = [] then begin
                    if !ry < rbot then begin
                      ignore
                        (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                           ~y:!ry ~max_w:rail_rect.w
                           ~style:(H.whisper_style ~theme ())
                           (Glyph.to_utf8 Glyph.Missing_absent));
                      incr ry
                    end
                  end
                  else
                    List.iter
                      (fun ({ level = lvl; text = htxt } : Markdown.heading) ->
                        if !ry < rbot then begin
                          let indent = if lvl >= 3 then "  " else if lvl = 2 then " " else "" in
                          ignore
                            (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                               ~y:!ry ~max_w:rail_rect.w
                               ~style:(H.whisper_style ~theme ~italic:false ())
                               (indent ^ htxt));
                          incr ry
                        end)
                      (H.safe_take 6 headings);
                  if !ry < rbot then begin
                    H.draw_divider ~grid ~rect:rail_rect ~y:!ry ~theme ();
                    incr ry
                  end;
                  if !ry < rbot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                         (Printf.sprintf "%s (%d)"
                            (Say.resolve lang
                               (Say.make ~ko:"역링크" ~en:"Backlinks"))
                            (List.length d.backlinks)));
                    incr ry
                  end;
                  (match d.backlinks with
                   | [] when !ry < rbot ->
                       ignore
                         (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                            ~y:!ry ~max_w:rail_rect.w
                            ~style:(H.whisper_style ~theme ())
                            (Say.resolve lang
                               (Say.make ~ko:"없음 (고아)" ~en:"none (orphan)")));
                       incr ry
                   | bls ->
                       List.iter
                         (fun bl ->
                           if !ry < rbot then begin
                             ignore
                               (H.put_link ~grid ~clip:rail_rect ~x:rail_rect.x
                                  ~y:!ry ~max_w:rail_rect.w
                                  ~style:(H.accent_style ~theme ())
                                  ~uri:("masc://wiki/" ^ bl)
                                  (Glyph.to_utf8 Glyph.External_arrow ^ " " ^ bl));
                             incr ry
                           end)
                         (H.safe_take 6 bls));
                  if d.lint_findings <> [] && !ry + 1 < rbot then begin
                    let has_warning =
                      List.exists
                        (fun (lf : Wire_knowledge.wiki_lint_finding) ->
                          not (Wire_knowledge.wiki_lint_kind_is_informational lf.kind))
                        d.lint_findings
                    in
                    let tone, glyph =
                      if has_warning then Theme.Status_attention, Glyph.Warning_triangle
                      else Theme.Status_active, Glyph.Focus_caret
                    in
                    H.draw_divider ~grid ~rect:rail_rect ~y:!ry ~theme ();
                    incr ry;
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.status_style ~theme tone)
                         (Printf.sprintf "%s %s %d"
                            (Glyph.to_utf8 glyph)
                            (Say.resolve lang (Say.make ~ko:"린트" ~en:"Lint"))
                            (List.length d.lint_findings)))
                  end
                end
              end
             | Some
                 (Wiki_card_layout.Stacked { backlinks; rule; markdown }) -> begin
                if not (Rect.is_empty backlinks) then begin
                  let bl_lbl =
                    Printf.sprintf "%s (%d): "
                      (Say.resolve lang (Say.make ~ko:"역링크" ~en:"Backlinks"))
                      (List.length d.backlinks)
                  in
                  let x = ref backlinks.x in
                  let adv =
                    H.put_clipped ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                      ~max_w:backlinks.w
                      ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                      bl_lbl
                  in
                  x := !x + adv;
                  (match d.backlinks with
                   | [] ->
                       ignore
                         (H.put_clipped ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                            ~max_w:(Rect.right backlinks - !x)
                            ~style:(H.whisper_style ~theme ())
                            (Say.resolve lang
                               (Say.make ~ko:"없음 (고아 후보)"
                                  ~en:"none (orphan)")))
                   | bls ->
                       List.iter
                         (fun bl ->
                           let rem = Rect.right backlinks - !x in
                           if rem >= 4 then begin
                             let w =
                               H.put_link ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                                 ~max_w:rem ~style:(H.accent_style ~theme ())
                                 ~uri:("masc://wiki/" ^ bl)
                                 ("[[" ^ bl ^ "]]")
                             in
                             x := !x + w + 1
                           end)
                         (H.safe_take 5 bls));
                end;
                if not (Rect.is_empty rule) then
                  H.draw_divider ~grid ~rect:rule ~y:rule.y ~theme ();
                if not (Rect.is_empty markdown) then
                  ignore
                    (Markdown.draw grid ~rect:markdown ~theme ~osc8:true ~scroll
                       ?selected_link ~embeds d.body_markdown)
              end)
        | None -> (
            match sel_summary with
            | Some s ->
                let rows = Wiki_card_layout.summary bp inner in
                let heading = rows.heading and counts = rows.counts in
                if not (Rect.is_empty heading) then begin
                  let uri = "masc://wiki/" ^ s.slug in
                  let adv =
                    H.put_link ~grid ~clip:heading ~x:heading.x ~y:heading.y
                      ~max_w:heading.w
                      ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                      ~uri s.slug
                  in
                  let rem = heading.w - adv - 2 in
                  if rem > 4 then
                    ignore
                      (H.put_clipped ~grid ~clip:heading
                         ~x:(heading.x + adv + 2) ~y:heading.y ~max_w:rem
                         ~style:(H.whisper_style ~theme ())
                         (Printf.sprintf "@%s · %s" s.author s.updated))
                end;
                if not (Rect.is_empty counts) then
                  H.put_kv ~grid ~clip:counts ~x:counts.x ~y:counts.y
                    ~max_w:counts.w ~theme
                    ~key:(Say.resolve lang (Say.make ~ko:"링크" ~en:"Links"))
                    (Printf.sprintf "%s%d back · %d out · %d src · %d hearsay"
                       (Glyph.to_utf8 Glyph.External_arrow)
                       s.backlink_count s.outgoing_link_count s.sources_count
                       s.hearsay_count);
                if not (Rect.is_empty rows.rule) then
                  H.draw_divider ~grid ~rect:rows.rule ~y:rows.rule.y ~theme ();
                if not (Rect.is_empty rows.markdown) then
                  ignore
                    (Markdown.draw grid ~rect:rows.markdown ~theme ~osc8:true
                       ~scroll s.summary)
            | None ->
                let content = H.pad_content ~bp inner in
                match slug with
                | Some _ ->
                    H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang page_obs
                | None ->
                    H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang k.wiki_index))

(* The name of a lint kind. *)
let wiki_lint_kind_say = function
  | Wire_knowledge.Broken_link -> Say.make ~ko:"깨진 링크" ~en:"Broken link"
  | Wire_knowledge.Unsupported_link ->
      Say.make ~ko:"지원하지 않는 링크" ~en:"Unsupported link"
  | Wire_knowledge.Broken_media_embed ->
      Say.make ~ko:"없는 그림 임베드" ~en:"Missing image embed"
  | Wire_knowledge.Broken_wiki_embed ->
      Say.make ~ko:"없는 문서 임베드" ~en:"Missing page embed"
  | Wire_knowledge.Broken_artifact_embed ->
      Say.make ~ko:"없는 아티팩트 임베드" ~en:"Missing artifact embed"
  | Wire_knowledge.Invalid_embed -> Say.make ~ko:"잘못 쓴 임베드" ~en:"Invalid embed"
  | Wire_knowledge.Unsupported_embed ->
      Say.make ~ko:"지원하지 않는 임베드" ~en:"Unsupported embed"
  | Wire_knowledge.Orphan_page -> Say.make ~ko:"고아 문서" ~en:"Orphan page"
  | Wire_knowledge.Orphan_unconfirmed ->
      Say.make ~ko:"고아 후보" ~en:"Possible orphan"
  | Wire_knowledge.Missing_sources -> Say.make ~ko:"출처 없음" ~en:"No sources"
  | Wire_knowledge.Hearsay_only ->
      Say.make ~ko:"들은 말(said:)만 출처로 있음" ~en:"Hearsay sources only"
  | Wire_knowledge.Unreadable_page ->
      Say.make ~ko:"읽을 수 없는 문서" ~en:"Unreadable page"
  | Wire_knowledge.Revision_log_gap ->
      Say.make ~ko:"로그 리비전이 문서보다 앞섬" ~en:"Log ahead of page"
  | Wire_knowledge.Revision_log_hole ->
      Say.make ~ko:"로그에 빠진 리비전" ~en:"Revision missing from log"

let draw_wiki_links_lint_card ~slug ~lang ~(k : Knowledge_store.t) ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp grid =
  let side_inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle:slug
         (Say.resolve lang
            (Say.make ~ko:"역링크 · 외부 링크 · 린트"
               ~en:"Backlinks · Links · Lint")))
    |> H.pad_content ~bp
  in
  if not (Rect.is_empty side_inner) then begin
    let y = ref side_inner.y and bottom = Rect.bottom side_inner in
    match slug with
    | None ->
        H.draw_observed_placeholder ~grid ~rect:side_inner ~theme ~lang
          k.wiki_index
    | Some sl -> (
        let page_obs = Knowledge_store.wiki_page_for ~slug:sl k in
        match Observed.to_option page_obs with
        | Some d ->
            if !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme
                ~label:
                  (Printf.sprintf "%s (%d)"
                     (Say.resolve lang (Say.make ~ko:"역링크" ~en:"Backlinks"))
                     (List.length d.backlinks))
                ();
              incr y
            end;
            List.iter
              (fun bl ->
                if !y < bottom then begin
                  ignore
                    (H.put_link ~grid ~clip:side_inner ~x:side_inner.x ~y:!y
                       ~max_w:side_inner.w ~style:(H.accent_style ~theme ())
                       ~uri:("masc://wiki/" ^ bl)
                       (Glyph.to_utf8 Glyph.External_arrow ^ " " ^ bl));
                  incr y
                end)
              (H.safe_take 6 d.backlinks);
            if !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme
                ~label:
                  (Printf.sprintf "%s (%d)"
                     (Say.resolve lang
                        (Say.make ~ko:"나가는 링크" ~en:"Outgoing"))
                     (List.length d.outgoing_links))
                ();
              incr y
            end;
            List.iter
              (fun (ol : Wire_knowledge.wiki_outgoing_link) ->
                if !y < bottom then begin
                  let tone, g, shown, uri =
                    match ol.target with
                    | Wire_knowledge.Link_page { slug; exists = true } ->
                        ( Theme.Status_ok,
                          Glyph.Check_mark,
                          slug,
                          Some ("masc://wiki/" ^ slug) )
                    | Wire_knowledge.Link_page { slug; exists = false } ->
                        ( Theme.Status_critical,
                          Glyph.Live_failing,
                          slug,
                          Some ("masc://wiki/" ^ slug) )
                    | Wire_knowledge.Link_invalid_name raw ->
                        (Theme.Status_critical, Glyph.Live_failing, raw, None)
                    | Wire_knowledge.Link_external url ->
                        (Theme.Status_active, Glyph.Focus_caret, url, Some url)
                    | Wire_knowledge.Link_own_file file ->
                        (Theme.Status_active, Glyph.Focus_caret, file, None)
                    | Wire_knowledge.Link_unsupported _ ->
                        (Theme.Status_active, Glyph.Focus_caret, ol.raw, None)
                  in
                  let lbl =
                    Printf.sprintf "%s %s -> %s" (Glyph.to_utf8 g) ol.text shown
                  in
                  let style = H.status_style ~theme tone in
                  ignore
                    (match uri with
                    | Some uri ->
                        H.put_link ~grid ~clip:side_inner ~x:side_inner.x ~y:!y
                          ~max_w:side_inner.w ~style ~uri lbl
                    | None ->
                        H.put_clipped ~grid ~clip:side_inner ~x:side_inner.x
                          ~y:!y ~max_w:side_inner.w ~style lbl);
                  incr y
                end)
              (H.safe_take 6 d.outgoing_links);
            if d.lint_findings <> [] && !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme ~label:"Lint"
                ();
              incr y;
              List.iter
                (fun (lf : Wire_knowledge.wiki_lint_finding) ->
                  if !y < bottom then begin
                    let tone, glyph =
                      if Wire_knowledge.wiki_lint_kind_is_informational lf.kind then
                        Theme.Status_active, Glyph.Focus_caret
                      else Theme.Status_attention, Glyph.Warning_triangle
                    in
                    Card.draw_left_rail ~tone grid ~x:side_inner.x ~y:!y ~h:1 ~theme;
                    (* The card is about one page, so the row names the
                       finding and what it points at, not the page again. *)
                    let txt =
                      Printf.sprintf "%s %s%s"
                        (Glyph.to_utf8 glyph)
                        (Say.resolve lang (wiki_lint_kind_say lf.kind))
                        (match lf.target with
                         | Some target -> " · " ^ target
                         | None -> "")
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:side_inner
                         ~x:(side_inner.x + 2) ~y:!y
                         ~max_w:(Int.max 0 (side_inner.w - 2))
                         ~style:(H.status_style ~theme tone)
                         txt);
                    incr y
                  end)
                (H.safe_take 4 d.lint_findings)
            end
        | None ->
            H.draw_observed_placeholder ~grid ~rect:side_inner ~theme ~lang
              page_obs)
  end

let draw_doc_tab_strip ~grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang
    ~(tab : Nav.knowledge_tab) (k : Knowledge_store.t) =
  if Rect.is_empty rect then ()
  else
    let open_tabs = Knowledge_store.open_doc_tabs_for tab k in
    match open_tabs with
    | [] -> ()
    | _ :: _ ->
        let total = List.length open_tabs in
        let active_tab = Knowledge_store.active_doc_tab_for tab k in
        let active_idx =
          let rec find i = function
            | [] -> 0
            | key :: rest ->
                if Option.equal Knowledge_store.equal_doc_tab_key active_tab (Some key)
                then i
                else find (i + 1) rest
          in
          find 0 open_tabs
        in
        let hint_budget = if rect.w >= 36 then (rect.w / 3) + 4 else 2 in
        let pill_budget = Int.max 12 (rect.w - hint_budget) in
        let max_label_w =
          let per_tab = Int.max 4 ((pill_budget / Int.max 1 total) - 6) in
          Int.min 20 per_tab
        in
        let slot_w = max_label_w + 6 in
        let visible_cap = Int.max 1 (pill_budget / Int.max 1 slot_w) in
        let start_idx =
          if total <= visible_cap then 0
          else
            Int.max 0
              (Int.min (total - visible_cap) (active_idx - visible_cap + 1))
        in
        let pills =
          open_tabs
          |> List.mapi (fun idx key -> (idx, key))
          |> List.filter (fun (idx, _) -> idx >= start_idx)
          |> List.map (fun (idx, key) ->
                 let is_active =
                   Option.equal Knowledge_store.equal_doc_tab_key active_tab
                     (Some key)
                 in
                 let raw_label = Knowledge_store.doc_tab_label k key in
                 let fitted =
                   Grapheme.truncate_to_width ~max_width:max_label_w
                     (H.sanitize_single_line raw_label)
                 in
                 let label = Printf.sprintf "%d:%s" (idx + 1) fitted in
                 let tone =
                   match key with
                   | Knowledge_store.Tab_wiki _ ->
                       if is_active then Some Theme.Status_active else None
                   | Knowledge_store.Tab_artifact _ ->
                       if is_active then Some Theme.Status_ok else None
                 in
                 { H.label; active = is_active; tone; glyph = None })
        in
        let right_hint =
          Printf.sprintf "%d/%d · %s" total Knowledge_store.max_open_doc_tabs
            (Say.resolve lang
               (Say.make ~ko:"( / ) 탭 · w 닫기" ~en:"( / ) Tab · w Close"))
        in
        ignore (H.draw_pills ~grid ~rect ~theme ~right_hint pills)

let render_wiki ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    grid =
  let lang = model.lang in
  let k = model.knowledge in
  let now_unix = model.freshness.last_wall_unix in
  let wiki_n =
    match Observed.to_option k.wiki_index with
    | Some idx -> idx.pages_total
    | None -> 0
  in
  let lint_summary =
    match Observed.to_option k.wiki_lint with
    | Some rep ->
        let finding_orphans =
          List.filter_map
            (fun (f : Wire_knowledge.wiki_lint_finding) ->
              match f.kind with
              | Wire_knowledge.Orphan_page | Wire_knowledge.Orphan_unconfirmed -> (
                  match f.page with
                  | Some p when not (String.equal (String.trim p) "") -> Some p
                  | Some _ | None -> Some f.subject)
              | Wire_knowledge.Broken_link
              | Wire_knowledge.Unsupported_link
              | Wire_knowledge.Broken_media_embed
              | Wire_knowledge.Broken_wiki_embed
              | Wire_knowledge.Broken_artifact_embed
              | Wire_knowledge.Invalid_embed
              | Wire_knowledge.Unsupported_embed
              | Wire_knowledge.Missing_sources
              | Wire_knowledge.Hearsay_only
              | Wire_knowledge.Unreadable_page
              | Wire_knowledge.Revision_log_gap
              | Wire_knowledge.Revision_log_hole ->
                  None)
            rep.findings
          |> unique_strings
        in
        let orphans =
          if finding_orphans <> [] then finding_orphans
          else
            match Observed.to_option k.wiki_index with
            | Some idx -> idx.lint.orphans
            | None -> []
        in
        Some
          ( Wire_knowledge.wiki_lint_tally rep.counts
          , rep.duplicate_title_candidates
          , orphans )
    | None -> (
        match Observed.to_option k.wiki_index with
        | Some idx ->
            Some
              ( Wire_knowledge.wiki_lint_tally idx.lint.counts
              , idx.lint.duplicate_title_candidates
              , idx.lint.orphans )
        | None -> None)
  in
  let frame =
    Wiki_card_layout.frame
      ~split_ratio_delta:model.nav.split_ratio_delta
      ~show_tab_strip:(Knowledge_store.has_open_doc_tabs_for Nav.Knowledge_wiki k)
      ~zoomed:(Model.is_zoomed_active model) bp rect
  in
  let bar_rect = frame.bar in
  let lint_hint_str =
    match lint_summary with
    | None ->
        Say.resolve lang
          (Say.make ~ko:"wiki-lint: 미보고" ~en:"wiki-lint: Unreported")
    | Some ({ Wire_knowledge.duplicates; orphans; broken; other; informational }, _, _) ->
        let confirmed = orphans + broken + other in
        let glyph =
          if confirmed > 0 then Glyph.Warning_triangle else Glyph.Focus_caret
        in
        if confirmed + duplicates + informational = 0 then
          Printf.sprintf "%s %s"
            (Glyph.to_utf8 Glyph.Check_mark)
            (Say.resolve lang
               (Say.make ~ko:"wiki-lint 정상" ~en:"wiki-lint clean"))
        else
          (* The hint gets a third of the bar, so a zero count is left out. *)
          let part ~ko ~en n =
            if n > 0 then
              Some (Printf.sprintf "%s %d" (Say.resolve lang (Say.make ~ko ~en)) n)
            else None
          in
          Printf.sprintf "%s %s: %s"
            (Glyph.to_utf8 glyph)
            (Say.resolve lang (Say.make ~ko:"린트" ~en:"lint"))
            (String.concat " · "
               (List.filter_map Fun.id
                  [
                    part ~ko:"중복" ~en:"dup" duplicates;
                    part ~ko:"고아" ~en:"orphan" orphans;
                    part ~ko:"깨짐" ~en:"broken" broken;
                    part ~ko:"그 밖" ~en:"other" other;
                    part ~ko:"정보" ~en:"info" informational;
                  ]))
  in
  let wiki_search_label =
    match Knowledge_store.wiki_search_matching_query k with
    | Some resp ->
        Some
          (Printf.sprintf " · %s %d"
             (Say.resolve lang (Say.make ~ko:"검색" ~en:"search"))
             (List.length resp.results))
    | None -> None
  in
  let mode_pills =
    [
      {
        H.label =
          Printf.sprintf "%s (%d)%s"
            (Say.resolve lang (Say.make ~ko:"위키 페이지" ~en:"Wiki Pages"))
            wiki_n
            (Option.value ~default:"" wiki_search_label);
        active = true;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
    ]
  in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme ~right_hint:lint_hint_str
       mode_pills);
  draw_doc_tab_strip ~grid ~rect:frame.tab_strip ~theme ~lang
    ~tab:Nav.Knowledge_wiki k;
  if Model.is_zoomed_active model then begin
    let main_rect = frame.preview and side_rect = frame.aside in
    draw_wiki_preview ~show_inline_rail:frame.inline_rail ~zoomed:true
      ~scroll:k.detail_scroll_offset ~grid ~cache ~rect:main_rect ~theme ~bp
      ~lang ~k ~focused:(Model.body_has_focus model);
    let slug = Knowledge_store.selected_wiki_slug k in
    draw_wiki_links_lint_card ~slug ~lang ~k ~cache ~rect:side_rect ~theme ~bp
      grid
  end
  else
    let left_rect = frame.aside and right_rect = frame.preview in
    let left_inner =
      Card.draw ~cache grid ~rect:left_rect ~theme
        (H.card_spec ~focused:(Model.pane_focused model 0)
           (Say.resolve lang
              (Say.make ~ko:"위키 주제 트리 · log.md"
                 ~en:"Wiki Topic Tree · log.md")))
    in
    if not (Rect.is_empty left_inner) then begin
      let pad_x = H.pad_x ~bp left_inner in
      let log_entries =
        match Observed.to_option k.wiki_log with
        | Some log -> log.entries
        | None -> []
      in
      let lint_rows =
        match lint_summary with
        | Some ({ Wire_knowledge.duplicates; orphans; _ }, dups, orphs)
          when (duplicates > 0 || orphans > 0) && left_inner.h >= 10 ->
            Int.min 3 (1 + List.length dups + if orphs <> [] then 1 else 0)
        | Some _ | None -> 0
      in
      let log_rows =
        if log_entries <> [] && left_inner.h >= 8 then
          Int.min 4 (1 + List.length log_entries)
        else 0
      in
      let list_h = Int.max 0 (left_inner.h - lint_rows - log_rows) in
      let cur_y = ref left_inner.y in
      let list_area =
        Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:list_h
      in
      cur_y := !cur_y + list_h;
      let pad_r = if left_inner.w >= 24 then 2 else 1 in
      (match k.wiki_index with
       | Observed.Value _ ->
           let q = String.trim k.filter_query in
           let visible_pages = Knowledge_store.wiki_pages_filtered k in
           if visible_pages = [] then
             H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp list_area) ~theme
               (Say.resolve lang
                  (if String.equal q "" then
                     Say.make ~ko:"위키 페이지가 없습니다" ~en:"No wiki pages"
                   else
                     Say.make ~ko:"필터에 일치하는 위키 페이지 없음"
                       ~en:"No wiki pages match filter"))
           else
             let clusters = Knowledge_store.cluster_wiki_pages visible_pages in
             let sel_slug =
               match Knowledge_store.selected_wiki_page k with
               | Some s -> Some s.slug
               | None -> None
             in
             let rows_acc = ref [] in
             List.iter
               (fun (topic_opt, ps) ->
                 let topic =
                   match topic_opt with
                   | Some t -> t
                   | None -> Say.resolve lang (Say.make ~ko:"일반" ~en:"General")
                 in
                 rows_acc := (`Topic (topic, List.length ps)) :: !rows_acc;
                 List.iter
                   (fun (p : Wire_knowledge.wiki_page_summary) ->
                     let is_sel =
                       match sel_slug with
                       | Some sl -> String.equal sl p.slug
                       | None -> false
                     in
                     rows_acc := (`Page (p, is_sel)) :: !rows_acc)
                   ps)
               clusters;
             let arr = Array.of_list (List.rev !rows_acc) in
             let total = Array.length arr in
             let sel_row =
               let found = ref None in
               for i = 0 to total - 1 do
                 match arr.(i) with
                 | `Page (_, true) -> found := Some i
                 | `Page (_, false) | `Topic _ -> ()
               done;
               !found
             in
             let start, _ =
               Table.compute_viewport ~total_rows:total
                 ~viewport_rows:list_area.h ~scroll:k.scroll_offset
                 ~selected:sel_row
             in
             for i = 0 to list_area.h - 1 do
               let idx_row = start + i in
               if idx_row < total then begin
                 let py = list_area.y + i in
                 let r_rect =
                   Rect.make ~x:list_area.x ~y:py ~w:list_area.w ~h:1
                 in
                 let right_edge = Rect.right list_area - pad_r in
                 match arr.(idx_row) with
                 | `Topic (topic, cnt) ->
                     let hdr =
                       Printf.sprintf "%s #%s"
                         (Glyph.to_utf8 Glyph.Expand_open) topic
                     in
                     let cnt_s = Printf.sprintf "(%d)" cnt in
                     H.put_left_right ~grid ~clip:r_rect ~x:(list_area.x + 2)
                       ~right_x:right_edge ~y:py ~min_left:6
                       ~left_style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                       ~right_style:(H.whisper_style ~theme ())
                       ~left:hdr ~right:cnt_s ()
                 | `Page (p, is_sel) ->
                     let left_focused = Model.pane_focused model 0 in
                     let row_bg =
                       if is_sel then
                         H.selected_row_bg ~theme ~focused:left_focused
                       else theme.surface_1
                     in
                     if is_sel then
                       H.paint_selected_row_bg ~grid ~clip:list_area
                         ~row_rect:r_rect ~theme ~focused:left_focused ();
                     let meta =
                       Printf.sprintf "%s%d r%d"
                         (Glyph.to_utf8 Glyph.External_arrow)
                         p.backlink_count p.revision
                     in
                     let tx = list_area.x + 4 in
                     let title_style =
                       H.row_text_style ~theme ~selected:is_sel
                         ~focused:left_focused ~bg:row_bg
                     in
                     H.put_left_right ~grid ~clip:r_rect ~x:tx
                       ~right_x:right_edge ~y:py ~min_left:4
                       ~left_style:title_style
                       ~right_style:(H.whisper_style ~theme ~bg:row_bg ())
                       ~left:p.title ~right:meta ()
               end
             done
       | ( Observed.Loading _
         | Observed.Absent
         | Observed.Unreported
         | Observed.Failed _ ) as obs ->
           H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp list_area)
             ~theme ~lang obs);
      if lint_rows > 0 then begin
        let l_rect =
          Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:lint_rows
        in
        cur_y := !cur_y + lint_rows;
        let ly = ref l_rect.y and l_bot = Rect.bottom l_rect in
        H.draw_divider ~grid ~rect:l_rect ~y:!ly ~theme ~pad_x ~label:"wiki-lint"
          ();
        incr ly;
        let tx = l_rect.x + pad_x in
        let tw = Int.max 0 (l_rect.w - (2 * pad_x)) in
        match lint_summary with
        | Some (_, dups, orphs) ->
            List.iter
              (fun (d : Wire_knowledge.wiki_duplicate_candidate) ->
                if !ly < l_bot then begin
                  Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:tx
                    ~y:!ly ~h:1 ~theme;
                  let txt = Printf.sprintf "dup: %s / %s" d.page_a d.page_b in
                  ignore
                    (H.put_clipped ~grid ~clip:l_rect ~x:(tx + 2) ~y:!ly
                       ~max_w:(Int.max 0 (tw - 2))
                       ~style:(H.status_style ~theme Theme.Status_attention) txt);
                  incr ly
                end)
              dups;
            if orphs <> [] && !ly < l_bot then begin
              Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:tx ~y:!ly
                ~h:1 ~theme;
              let txt =
                Printf.sprintf "orphan: %s"
                  (String.concat ", " (H.safe_take 4 orphs))
              in
              ignore
                (H.put_clipped ~grid ~clip:l_rect ~x:(tx + 2) ~y:!ly
                   ~max_w:(Int.max 0 (tw - 2))
                   ~style:(H.status_style ~theme Theme.Status_attention) txt)
            end
        | None -> ()
      end;
      if log_rows > 0 then begin
        let log_rect =
          Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:log_rows
        in
        let ly = ref log_rect.y and l_bot = Rect.bottom log_rect in
        H.draw_divider ~grid ~rect:log_rect ~y:!ly ~theme ~pad_x ~label:"log.md"
          ();
        incr ly;
        let tx = log_rect.x + pad_x in
        let right_e = Rect.right log_rect - pad_x in
        List.iter
          (fun (e : Wire_knowledge.wiki_log_entry) ->
            if !ly < l_bot then begin
              let age = H.format_age ~now_unix e.written_at_unix in
              let line = Printf.sprintf "r%d %s %s" e.revision e.action e.page in
              H.put_left_right ~grid ~clip:log_rect ~x:tx ~right_x:right_e
                ~y:!ly ~min_left:4 ~left_style:(H.secondary_style ~theme ())
                ~right_style:(H.whisper_style ~theme ()) ~left:line ~right:age ();
              incr ly
            end)
          (H.safe_take (log_rows - 1) log_entries)
      end
    end;
    draw_wiki_preview ~show_inline_rail:frame.inline_rail ~zoomed:false
      ~scroll:k.detail_scroll_offset ~grid ~cache ~rect:right_rect ~theme ~bp
      ~lang ~k ~focused:(Model.pane_focused model 1)

(* --- 2b. Rich HTML & Markdown Artifacts Renderer (1st-class sub-tab + Dive) --- *)

let draw_rich_artifact_pane ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    ~lang ~(k : Knowledge_store.t) ~scroll ~show_published_fallback ~focused
    (art_opt : Wire_knowledge.artifact_entry option) =
  let detail_opt =
    match art_opt with
    | Some a -> Knowledge_store.artifact_detail_for_entry a k
    | None -> None
  in
  let fmt_tok =
    match art_opt with
    | Some a -> (
        match Wire_knowledge.artifact_format_of_entry a with
        | `Html -> "HTML"
        | `Markdown -> "MD")
    | None -> "MD"
  in
  let mode_lbl =
    match k.artifact_view_mode with
    | `Document -> Say.resolve lang (Say.make ~ko:"문서" ~en:"Doc")
    | `Raw_source -> Say.resolve lang (Say.make ~ko:"원본" ~en:"Raw")
  in
  let sharing = Option.bind detail_opt (fun d -> d.sharing) in
  let badge =
    match art_opt with
    | None -> None
    | Some a ->
        let eff_rev =
          match detail_opt with
          | Some d -> d.artifact.revision
          | None -> a.revision
        in
        let revision =
          match detail_opt with
          | Some d when d.revisions <> [] ->
              Printf.sprintf "r%d/%d" eff_rev (List.length d.revisions)
          | Some _ | None -> Printf.sprintf "r%d" eff_rev
        in
        let chk_s =
          match Knowledge_store.artifact_check_for ~id:a.id ~revision:eff_rev k with
          | Some c when c.checked -> Glyph.to_utf8 Glyph.Check_mark ^ " "
          | Some _ | None -> ""
        in
        let share_s =
          match sharing with
          | Some { shared = true; _ } ->
              " · " ^ Say.resolve lang (Say.make ~ko:"외부 공유 중" ~en:"Shared")
          | Some { shared = false; _ } | None -> ""
        in
        Some
          (H.make_badge ~tone:Theme.Status_active
             (Printf.sprintf "%s%s · %s · %s%s" chk_s fmt_tok revision
                mode_lbl share_s))
  in
  let is_html_artifact =
    match art_opt with
    | Some a -> Wire_knowledge.artifact_format_of_entry a = `Html
    | None -> false
  in
  let hotkey =
    if is_html_artifact then
      Say.resolve lang
        (Say.make ~ko:"[y] 복사 · [e] .html" ~en:"[y] Copy · [e] .html")
    else if show_published_fallback then
      Say.resolve lang
        (Say.make ~ko:"[v] 뷰 · [/] 검색" ~en:"[v] View · [/] Search")
    else
      Say.resolve lang
        (Say.make ~ko:"[v] 뷰 · [Enter/z] 확대" ~en:"[v] View · [Enter/z] Zoom")
  in
  let title =
    if show_published_fallback then
      Say.resolve lang
        (Say.make ~ko:"지식 > 아티팩트 뷰어" ~en:"Knowledge > Artifact Viewer")
    else Say.resolve lang (Say.make ~ko:"아티팩트 프리뷰" ~en:"Artifact Preview")
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused ~hotkey title)
  in
  if Rect.is_empty inner then ()
  else
    match art_opt with
    | None ->
        let content = H.pad_content ~bp inner in
        H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang k.artifacts
    | Some a ->
        let eff_art =
          match detail_opt with Some d -> d.artifact | None -> a
        in
        let pad_x = H.pad_x ~bp inner in
        let title_s =
          if String.trim eff_art.title <> "" then eff_art.title else eff_art.id
        in
        let fmt = Wire_knowledge.artifact_format_of_entry eff_art in
        let band_h = if inner.h >= 7 then 2 else 1 in
        let eff_rev = eff_art.revision in
        let check_opt =
          Knowledge_store.artifact_check_for ~id:eff_art.id ~revision:eff_rev k
        in
        let check_label =
          match (check_opt, Observed.to_option k.artifact_checks) with
          | Some { checked = true; _ }, _ ->
              Some
                (Glyph.to_utf8 Glyph.Check_mark ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"확인됨" ~en:"Checked"))
          | Some { checked = false; _ }, _ | None, Some _ ->
              Some
                (Glyph.to_utf8 Glyph.Live_idle ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"미확인" ~en:"Unchecked"))
          | None, None -> None
        in
        let share_label =
          Option.map
            (fun (s : Wire_knowledge.artifact_sharing) ->
              Say.resolve lang
                (if s.shared then Say.make ~ko:"외부 공유 중" ~en:"Shared"
                 else Say.make ~ko:"비공개" ~en:"Private"))
            sharing
        in
        let sub_s =
          String.concat " · "
            ([ eff_art.id; eff_art.body.mime ]
             @ List.filter_map Fun.id [ check_label; share_label ])
        in
        Card.draw_section_band ~pad_x grid
          ~rect:(Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:band_h)
          ~theme ~left_title:title_s
          ~right_meta:
            (Format_val.format_value Format_val.Bytes
               (float_of_int eff_art.body.bytes))
          ?subtitle:(if band_h >= 2 then Some sub_s else None)
          ();
        let content =
          Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
            ~h:(Int.max 0 (inner.h - band_h))
          |> H.pad_content ~bp
        in
        if Rect.is_empty content then ()
        else
          let y = ref content.y and bot = Rect.bottom content in
          (* Compact metadata strip *)
          if !y < bot then begin
            let prod_s =
              if String.trim eff_art.author <> "" then eff_art.author else "—"
            in
            let meta_line =
              Printf.sprintf "SHA:%s · %s"
                (H.short_hash ~len:10 eff_art.body.sha256)
                prod_s
            in
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(H.whisper_style ~theme ()) meta_line);
            incr y
          end;
          let raw_body =
            match detail_opt with
            | Some d -> d.content
            | None -> ""
          in
          let is_json = Knowledge_store.is_json_artifact eff_art in
          let json_pretty_lines =
            match (k.artifact_view_mode, fmt) with
            | `Document, `Markdown
              when is_json && not (String.equal (String.trim raw_body) "") ->
                Some
                  (Update_nav.artifact_json_wrapped_lines
                     ~width:(Int.max 1 content.w) raw_body)
            | `Document, (`Html | `Markdown) | `Raw_source, (`Html | `Markdown) ->
                None
          in
          let search_q = String.trim k.artifact_search_query in
          let active_match_line =
            if not (String.equal search_q "") && !y < bot then begin
              let matches =
                let q_lc = String.lowercase_ascii search_q in
                let collect_strings lines =
                  let rec collect i acc = function
                    | [] -> List.rev acc
                    | ln :: rest ->
                        let next =
                          if H.contains_ci ~needle:q_lc ln then i :: acc
                          else acc
                        in
                        collect (i + 1) next rest
                  in
                  collect 0 [] lines
                in
                match (k.artifact_view_mode, fmt) with
                | `Document, `Html ->
                    Html_doc.search_match_lines ~theme ~width:content.w ~lang
                      ~query:search_q raw_body
                | `Document, `Markdown when is_json ->
                    collect_strings (Option.value ~default:[] json_pretty_lines)
                | `Document, `Markdown ->
                    let rendered =
                      Markdown.render_lines ~width:content.w ~theme raw_body
                    in
                    let line_texts =
                      List.map
                        (fun (ln : Markdown.rendered_line) ->
                          ln.spans
                          |> List.map (fun (s : Markdown.styled_span) -> s.text)
                          |> String.concat "")
                        rendered
                    in
                    collect_strings line_texts
                | `Raw_source, (`Html | `Markdown) ->
                    collect_strings (String.split_on_char '\n' raw_body)
              in
              let n_matches = List.length matches in
              let cur_idx =
                if n_matches = 0 then 0
                else Int.max 0 (Int.min (n_matches - 1) k.artifact_search_match_idx)
              in
              let banner =
                if n_matches = 0 then
                  Printf.sprintf "/%s · 0 matches" search_q
                else
                  Printf.sprintf "/%s · %d/%d ([n]/[N])" search_q (cur_idx + 1)
                    n_matches
              in
              ignore
                (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                   ~max_w:content.w
                   ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention)
                   banner);
              incr y;
              List.nth_opt matches cur_idx
            end
            else None
          in
          if !y < bot then begin
            H.draw_divider ~grid ~rect:content ~y:!y ~theme ();
            incr y
          end;
          let doc_r =
            Rect.make ~x:content.x ~y:!y ~w:content.w
              ~h:(Int.max 0 (bot - !y))
          in
          if not (Rect.is_empty doc_r) then begin
            let rev_lines : (Update_nav.line_tone * string) list =
              match detail_opt with
              | Some d when d.revisions <> [] ->
                  ( Update_nav.Line_section
                  , Say.resolve lang
                        (Say.make ~ko:"리비전 이력 (< / >)"
                           ~en:"Revision History (< / >)") )
                  :: List.map
                       (fun (r : Wire_knowledge.artifact_revision_summary) ->
                         let cur =
                           if Int.equal r.revision eff_art.revision then "● "
                           else "  "
                         in
                         ( Update_nav.Line_plain
                         , Printf.sprintf "%sr%d · %s · %s · %s" cur r.revision
                             r.title r.author (H.short_hash ~len:8 r.sha256) ))
                       d.revisions
              | Some _ | None ->
                  if not show_published_fallback then []
                  else (
                    match Observed.to_option k.artifacts with
                    | Some items when List.length items > 1 ->
                        ( Update_nav.Line_section
                        , Say.resolve lang
                              (Say.make ~ko:"발행 아티팩트 목록"
                                 ~en:"Published Artifacts") )
                        :: List.map
                             (fun (it : Wire_knowledge.artifact_entry) ->
                               let cur =
                                 if String.equal it.id a.id then "● " else "  "
                               in
                               ( Update_nav.Line_plain
                               , Printf.sprintf "%sr%d · %s · %s" cur
                                   it.revision
                                   (if String.trim it.title <> "" then it.title
                                    else it.id)
                                   (H.short_hash ~len:8 it.body.sha256) ))
                             items
                    | Some _ | None -> [])
            in
            let draw_trailing_revs ~body_total =
              if rev_lines <> [] then begin
                let start_in_doc = body_total - Int.max 0 scroll in
                let rev_skip = Int.max 0 (-start_in_doc) in
                let dy = ref (doc_r.y + Int.max 0 start_in_doc) in
                let bg = Color.of_rgb theme.surface_1 in
                let clear_style = H.secondary_style ~theme () in
                List.iter
                  (fun (tone, ln) ->
                    if !dy < Rect.bottom doc_r then begin
                      let row_rect =
                        Rect.make ~x:doc_r.x ~y:!dy ~w:doc_r.w ~h:1
                      in
                      Cell_grid.fill_rect ~clip:doc_r grid ~rect:row_rect
                        ~style:clear_style ();
                      (match tone with
                       | Update_nav.Line_section ->
                           Card.draw_hairline ~pad_x:0 ~bg ~label:ln grid
                             ~rect:doc_r ~y:!dy ~theme
                       | Update_nav.Line_accent ->
                           ignore
                             (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                ~max_w:doc_r.w ~style:(H.accent_style ~theme ())
                                ln)
                       | Update_nav.Line_plain
                       | Update_nav.Line_selected
                       | Update_nav.Line_ok
                       | Update_nav.Line_warn
                       | Update_nav.Line_error ->
                           ignore
                             (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                ~max_w:doc_r.w
                                ~style:(H.secondary_style ~theme ())
                                ln));
                      incr dy
                    end)
                  (Store_scroll.drop rev_skip rev_lines)
              end
            in
            if String.equal (String.trim raw_body) "" then
              (match detail_opt with
              | Some _ ->
                  if rev_lines <> [] then draw_trailing_revs ~body_total:0
                  else
                    H.draw_empty_notice ~grid ~rect:doc_r ~theme
                      (Say.resolve lang
                         (Say.make ~ko:"(아티팩트 본문이 비어 있습니다)"
                            ~en:"(Empty artifact body)"))
              | None -> (
                  match Knowledge_store.artifact_detail_failure_for_entry a k with
                  | Some reason ->
                      H.draw_empty_notice ~grid ~rect:doc_r ~theme
                        (Say.resolve lang
                           (Say.make
                              ~ko:(Printf.sprintf "본문 조회 실패: %s · [r] 재시도"
                                     reason)
                              ~en:(Printf.sprintf "Body fetch failed: %s · [r] retry"
                                     reason)))
                  | None -> (
                      match k.active_artifact_detail with
                      | Observed.Failed _ | Observed.Absent ->
                          H.draw_observed_placeholder ~grid ~rect:doc_r ~theme
                            ~lang k.active_artifact_detail
                      | Observed.Loading _ | Observed.Unreported
                      | Observed.Value _ ->
                          H.draw_empty_notice ~grid ~rect:doc_r ~theme
                            (Say.resolve lang
                               (Say.make ~ko:"아티팩트 본문을 불러오는 중..."
                                  ~en:"Loading artifact body...")))))
            else
              let body_total =
                match (k.artifact_view_mode, fmt) with
                | `Document, `Html ->
                    Html_doc.draw grid ~rect:doc_r ~theme ~lang
                      ~scroll:(Int.max 0 scroll)
                      ~clamp_scroll:(rev_lines = [])
                      ?search_query:
                        (if String.equal search_q "" then None
                         else Some search_q)
                      ?active_match_line
                      ~image_rows:Html_doc.default_workspace_image_rows
                      raw_body
                | `Document, `Markdown -> (
                    match json_pretty_lines with
                    | Some lines ->
                        let skip = Int.max 0 scroll in
                        let dy = ref doc_r.y in
                        List.iter
                          (fun ln ->
                            if !dy < Rect.bottom doc_r then begin
                              ignore
                                (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                   ~max_w:doc_r.w ~style:(H.text_style ~theme ())
                                   ln);
                              incr dy
                            end)
                          (Store_scroll.drop skip lines);
                        List.length lines
                    | None ->
                        Markdown.draw grid ~rect:doc_r ~theme ~osc8:true
                          ~scroll:(Int.max 0 scroll) raw_body)
                | `Raw_source, (`Html | `Markdown) ->
                    let lines = String.split_on_char '\n' raw_body in
                    let skip = Int.max 0 scroll in
                    let dy = ref doc_r.y in
                    List.iteri
                      (fun idx ln ->
                        if !dy < Rect.bottom doc_r then begin
                          let line_num = skip + idx + 1 in
                          let num_s = Printf.sprintf "%4d " line_num in
                          let nw = Grapheme.display_width num_s in
                          ignore
                            (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                               ~max_w:nw ~style:(H.whisper_style ~theme ())
                               num_s);
                          ignore
                            (H.put_clipped ~grid ~clip:doc_r ~x:(doc_r.x + nw)
                               ~y:!dy ~max_w:(Int.max 0 (doc_r.w - nw))
                               ~style:(H.text_style ~theme ()) ln);
                          incr dy
                        end)
                      (Store_scroll.drop skip lines);
                    List.length lines
              in
              draw_trailing_revs ~body_total:(body_total + 1)
          end

let render_artifacts ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let art_n =
    match Observed.to_option k.artifacts with Some xs -> List.length xs | None -> 0
  in
  let show_doc_tabs =
    Knowledge_store.has_open_doc_tabs_for Nav.Knowledge_artifacts k
  in
  let bar_rect, tab_strip_rect, body_rect =
    if show_doc_tabs && rect.h >= Wiki_card_layout.doc_tab_strip_min_h then
      match
        Layout.split_v rect [ Layout.Fixed 1; Layout.Fixed 1; Layout.Flex 1 ]
      with
      | [ a; b; c ] -> (a, b, c)
      | _ -> (Rect.empty, Rect.empty, rect)
    else
      match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
      | [ a; b ] -> (a, Rect.empty, b)
      | _ -> (Rect.empty, Rect.empty, rect)
  in
  let mode_lbl =
    match k.artifact_view_mode with
    | `Document -> Say.resolve lang (Say.make ~ko:"[v] 문서 뷰" ~en:"[v] Doc View")
    | `Raw_source -> Say.resolve lang (Say.make ~ko:"[v] 원본 소스" ~en:"[v] Raw Source")
  in
  let pills =
    [
      {
        H.label =
          Printf.sprintf "%s (%d)"
            (Say.resolve lang (Say.make ~ko:"산출물" ~en:"Artifacts"))
            art_n;
        active = true;
        tone = Some Theme.Status_ok;
        glyph = Some Glyph.Tool_square;
      };
      {
        H.label = mode_lbl;
        active = false;
        tone = Some Theme.Status_active;
        glyph = None;
      };
    ]
  in
  let zoomed = Model.is_zoomed_active model in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"< / > 리비전 · [c] 확인 · [P] 공유 · [Y] URL"
               ~en:"< / > Rev · [c] Check · [P] Share · [Y] URL"))
       pills);
  draw_doc_tab_strip ~grid ~rect:tab_strip_rect ~theme ~lang
    ~tab:Nav.Knowledge_artifacts k;
  let sel_art = Knowledge_store.selected_artifact k in
  if zoomed then
    draw_rich_artifact_pane ~grid ~cache ~rect:body_rect ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:true
      ~focused:(Model.body_has_focus model) sel_art
  else
    let left_rect, right_rect =
      let left_ratio =
        Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.44
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.48 bp body_rect
    in
    let left_inner =
      Card.draw ~cache grid ~rect:left_rect ~theme
        (H.card_spec ~focused:(Model.pane_focused model 0)
           ~hotkey:
             (Say.resolve lang
                (Say.make ~ko:"[c] 확인 · [P] 공유 · [M] 뷰어 · [Enter/z] 확대"
                   ~en:"[c] Check · [P] Share · [M] Viewer · [Enter/z] Zoom"))
           (Say.resolve lang
              (Say.make ~ko:"발행 아티팩트 / 보고서"
                 ~en:"Published Artifacts & Reports")))
    in
    if not (Rect.is_empty left_inner) then begin
      match k.artifacts with
      | Observed.Value _ ->
          let q = String.trim k.filter_query in
          let visible_items = Knowledge_store.artifacts_filtered k in
          if visible_items = [] then
            H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp left_inner) ~theme
              (Say.resolve lang
                 (if String.equal q "" then
                    Say.make ~ko:"발행된 아티팩트가 없습니다"
                      ~en:"No published artifacts"
                  else
                    Say.make ~ko:"필터에 일치하는 아티팩트 없음"
                      ~en:"No artifacts match filter"))
          else
            let columns : Table.column list =
              [
                {
                  id = "chk";
                  header = Say.literal "✓";
                  priority = 0;
                  min_width = 2;
                  max_width = Some 3;
                  weight = 1;
                  align = Table.Center;
                };
                {
                  id = "name";
                  header = Say.make ~ko:"이름" ~en:"Name";
                  priority = 0;
                  min_width = 14;
                  max_width = None;
                  weight = 3;
                  align = Table.Left;
                };
                {
                  id = "fmt";
                  header = Say.make ~ko:"형식" ~en:"Fmt";
                  priority = 1;
                  min_width = 6;
                  max_width = Some 9;
                  weight = 1;
                  align = Table.Left;
                };
                {
                  id = "size";
                  header = Say.make ~ko:"크기" ~en:"Size";
                  priority = 2;
                  min_width = 7;
                  max_width = Some 10;
                  weight = 1;
                  align = Table.Right;
                };
                {
                  id = "producer";
                  header = Say.make ~ko:"생성자" ~en:"Producer";
                  priority = 3;
                  min_width = 10;
                  max_width = Some 16;
                  weight = 1;
                  align = Table.Left;
                };
              ]
            in
            let rows =
              List.map
                (fun (a : Wire_knowledge.artifact_entry) ->
                  let display =
                    if String.trim a.title <> "" then a.title else a.id
                  in
                  let prod =
                    if String.trim a.author <> "" then a.author
                    else Glyph.to_utf8 Glyph.Missing_absent
                  in
                  let checked =
                    match
                      Knowledge_store.artifact_check_for ~id:a.id
                        ~revision:a.revision k
                    with
                    | Some c -> c.checked
                    | None -> false
                  in
                  let chk_cell =
                    if checked then
                      Table.text_cell ~fg:(Color.of_rgb theme.status_ok)
                        ~attrs:Attr.bold (Glyph.to_utf8 Glyph.Check_mark)
                    else
                      Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                        (Glyph.to_utf8 Glyph.Live_idle)
                  in
                  let fmt_s =
                    Printf.sprintf "%s r%d"
                      (match Wire_knowledge.artifact_format_of_entry a with
                       | `Html -> "HTML"
                       | `Markdown -> "MD")
                      a.revision
                  in
                  {
                    Table.id =
                      if not (String.equal a.id "") then a.id else a.body.sha256;
                    cells =
                      [
                        ("chk", chk_cell);
                        ("name", Table.text_cell display);
                        ( "fmt"
                        , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                            fmt_s );
                        ( "size"
                        , Table.text_cell
                            (Format_val.format_value Format_val.Bytes
                               (float_of_int a.body.bytes)) );
                        ("producer", Table.text_cell prod);
                      ];
                  })
                visible_items
            in
            let sel =
              H.clamp_index (List.length visible_items) k.selected_index
            in
            ignore
              (Table.draw grid ~rect:left_inner ~theme ~caps:H.default_caps ~lang
                 ~col_gap:(Layout.table_col_gap bp) ~scroll:k.scroll_offset
                 ~selected:sel ~focused:(Model.pane_focused model 0) ~columns
                 rows)
      | ( Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ) as obs ->
          H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp left_inner)
            ~theme ~lang obs
    end;
    draw_rich_artifact_pane ~grid ~cache ~rect:right_rect ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:false
      ~focused:(Model.pane_focused model 1) sel_art

(* --- 3. Memory (World MVCC Conflicts with Violet/Amber Rails + Stacked_bar Heat) --- *)

let writer_state_display ~lang = function
  | Wire_knowledge.Writer_open ->
      (Glyph.Live_working, Theme.Status_active, Say.make ~ko:"열림" ~en:"Open")
  | Wire_knowledge.Writer_idle ->
      (Glyph.Live_healthy, Theme.Status_ok, Say.make ~ko:"유휴" ~en:"Idle")
  | Wire_knowledge.Writer_asking ->
      ( Glyph.Action_required
      , Theme.Status_attention
      , Say.make ~ko:"질문 대기" ~en:"Asking" )
  | Wire_knowledge.Writer_resting ->
      ( Glyph.Live_paused
      , Theme.Status_attention
      , Say.make ~ko:"휴식 중" ~en:"Resting" )
  | Wire_knowledge.Writer_refused_at_bottom ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.make ~ko:"하단 거부" ~en:"Refused at bottom" )
  | Wire_knowledge.Writer_booting ->
      ( Glyph.Transport_reconnecting
      , Theme.Status_active
      , Say.make ~ko:"기동 중" ~en:"Booting" )
  | Wire_knowledge.Writer_retired ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.make ~ko:"은퇴" ~en:"Retired" )
  | Wire_knowledge.Writer_stopped reason ->
      ( Glyph.Live_paused
      , Theme.Status_critical
      , Say.make ~ko:("중지: " ^ reason) ~en:("Stopped: " ^ reason) )
  | Wire_knowledge.Writer_no_writer ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.make ~ko:"라이터 없음" ~en:"No writer" )

let briefing_status_display ~lang = function
  | Wire_knowledge.Briefing_current ->
      ( Glyph.Live_healthy
      , Theme.Status_ok
      , Say.resolve lang (Say.make ~ko:"최신" ~en:"Current") )
  | Wire_knowledge.Briefing_missing ->
      ( Glyph.Live_idle
      , Theme.Status_historical
      , Say.resolve lang (Say.make ~ko:"미생성" ~en:"Missing") )

let draw_world_and_librarian ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~lang ~(auth_session : Rbac.auth_session) ~(k : Knowledge_store.t)
    ~focused =
  let wm_opt = Observed.to_option k.world_memory in
  let conflicts_n = match wm_opt with Some w -> w.conflicts_count | None -> 0 in
  let badge =
    if conflicts_n > 0 then
      Some
        (H.make_badge ~glyph:Glyph.Action_required ~tone:Theme.Status_attention
           (Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%d 실시간 충돌" conflicts_n)
                 ~en:(Printf.sprintf "%d LIVE CONFLICTS" conflicts_n))))
    else
      Some
        (H.make_badge ~glyph:Glyph.Live_healthy ~tone:Theme.Status_ok
           (Say.resolve lang (Say.make ~ko:"충돌 0" ~en:"0 conflicts")))
  in
  let wm_hotkey =
    if Rbac.is_allowed auth_session Rbac.Admin_only then
      Some
        (Say.resolve lang
           (Say.make ~ko:"[a] 사서 복구 · [A] 상세 · [D] rev고정"
              ~en:"[a] Recover · [A] Act · [D] Pin rev"))
    else None
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused ?hotkey:wm_hotkey
         (Say.resolve lang
            (Say.make ~ko:"공유 기억과 범위" ~en:"Shared memories and scope")))
  in
  let content = H.pad_content ~bp inner in
  if Rect.is_empty content then ()
  else
    let y = ref content.y in
    let bottom = Rect.bottom content in
    match k.world_memory with
    | Observed.Value { data = wm; _ } ->
        let shared =
          if Option.is_some k.world_chart || Option.is_some k.memory_diff_keeper then None
          else List.fold_left (fun best (c : Wire_knowledge.world_claim) ->
            match best with
            | Some (row : Wire_knowledge.world_claim) when row.support_count >= c.support_count -> best
            | Some _ | None -> Some c) None wm.claims in
        (match shared with
         | Some claim when !y < bottom ->
             ignore (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y ~max_w:content.w
               ~style:(H.anchor_style ~theme ()) (H.sanitize_single_line claim.claim));
             incr y;
             if !y < bottom && claim.supporting_keepers <> [] then begin
               ignore (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y ~max_w:content.w
                 ~style:(H.secondary_style ~theme ())
                 (String.concat " · " claim.supporting_keepers));
               incr y
             end
         | Some _ | None -> ());
        if Option.is_none shared && !y < bottom then begin
          let cx = ref content.x in
          let right_e = Rect.right content in
          let put_seg style txt =
            let adv =
              H.put_clipped ~grid ~clip:content ~x:!cx ~y:!y
                ~max_w:(Int.max 0 (right_e - !cx)) ~style txt
            in
            cx := !cx + adv
          in
          let dot_s = H.whisper_style ~theme ~italic:false () in
          put_seg (H.anchor_style ~theme ()) (string_of_int wm.claims_count);
          put_seg (H.secondary_style ~theme ())
            (" " ^ Say.resolve lang (Say.make ~ko:"주장" ~en:"claims"));
          put_seg dot_s Typography.sep_dot;
          put_seg (H.anchor_style ~theme ()) (string_of_int wm.facts_count);
          put_seg (H.secondary_style ~theme ())
            (" " ^ Say.resolve lang (Say.make ~ko:"사실" ~en:"facts"));
          put_seg dot_s Typography.sep_dot;
          let conf_tone =
            if wm.conflicts_count > 0 then Theme.Status_attention
            else Theme.Status_ok
          in
          put_seg
            (H.status_style ~theme ~attrs:Attr.bold conf_tone)
            (Printf.sprintf "%s %d %s"
               (Glyph.to_utf8
                  (if wm.conflicts_count > 0 then Glyph.Action_required
                   else Glyph.Live_healthy))
               wm.conflicts_count
               (Say.resolve lang (Say.make ~ko:"충돌" ~en:"conflicts")));
          incr y
        end;
        (* Row 2: Briefing freshness *)
        if !y < bottom then begin
          let bg_g, bt, bl = briefing_status_display ~lang wm.briefing.status in
          let text_s =
            match wm.briefing.text with
            | Some t -> Typography.sep_dot ^ H.sanitize_single_line t
            | None -> ""
          in
          let prefix =
            Printf.sprintf "%s %s: %s (%d src)" (Glyph.to_utf8 bg_g)
              (Say.resolve lang (Say.make ~ko:"브리핑" ~en:"Briefing"))
              bl wm.briefing.source_ids_count
          in
          let pw =
            H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
              ~max_w:content.w ~style:(H.status_style ~theme bt) prefix
          in
          if content.w - pw > 4 && not (String.equal text_s "") then
            ignore
              (H.put_clipped ~grid ~clip:content ~x:(content.x + pw) ~y:!y
                 ~max_w:(content.w - pw) ~style:(H.whisper_style ~theme ())
                 text_s);
          incr y
        end;
        (* MVCC Conflict A/B Comparison using Violet & Amber Left Rails (ZERO nested boxes!) *)
        let writer_reserve = if bottom - !y >= 6 then 4 else 2 in
        let conflicts = Knowledge_store.filtered_memory_conflicts k in
        if conflicts <> [] && !y + writer_reserve < bottom then begin
          H.draw_divider ~grid ~rect:content ~y:!y ~theme
            ~label:
              (Printf.sprintf "%s %s (%d)"
                 (Glyph.to_utf8 Glyph.Action_required)
                 (Say.resolve lang
                    (Say.make ~ko:"경합 주장 비교" ~en:"Competing Claims"))
                 (List.length conflicts))
            ();
          incr y;
          let conflict_budget = Int.max 0 (bottom - !y - writer_reserve) in
          let two_line_claims = conflict_budget >= 5 in
          let max_conflicts = if conflict_budget >= 11 then 2 else 1 in
          let total_c = List.length conflicts in
          let sel_c_opt =
            if k.selected_index >= 0 && k.selected_index < total_c then
              Some k.selected_index
            else None
          in
          let start_c, _ =
            Table.compute_viewport ~total_rows:total_c
              ~viewport_rows:max_conflicts ~scroll:k.scroll_offset
              ~selected:sel_c_opt
          in
          List.iteri
            (fun local_i (c : Wire_knowledge.memory_conflict) ->
              let idx = start_c + local_i in
              if !y + writer_reserve < bottom then begin
                let is_sel = Option.equal Int.equal sel_c_opt (Some idx) in
                let row_bg =
                  if is_sel then H.selected_row_bg ~theme ~focused
                  else theme.surface_1
                in
                if is_sel then begin
                  let r_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1
                  in
                  H.paint_selected_row_bg ~grid ~clip:content ~row_rect:r_rect
                    ~theme ~focused ~tone:Theme.Status_attention ()
                end;
                let prefix =
                  if is_sel && focused then Glyph.to_utf8 Glyph.Focus_caret ^ " "
                  else ""
                in
                let hdr =
                  Printf.sprintf "%s%s #%s (%d) %s" prefix
                    (Glyph.to_utf8 Glyph.Action_required)
                    (H.short_hash ~len:8 c.conflict_id)
                    c.member_count c.description
                in
                let hdr_style =
                  if is_sel then
                    H.row_text_style ~theme ~selected:true ~focused ~bg:row_bg
                  else
                    H.status_style ~theme ~bg:row_bg ~attrs:Attr.bold
                      Theme.Status_attention
                in
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:(content.x + 2) ~y:!y
                     ~max_w:(Int.max 0 (content.w - 2))
                     ~style:hdr_style hdr);
                incr y;
                let draw_claim_rail ~tag ~tone
                    (cl : Wire_knowledge.competing_claim) =
                  if !y + writer_reserve < bottom then begin
                    let rows_used =
                      if two_line_claims && !y + 1 + writer_reserve < bottom
                      then 2
                      else 1
                    in
                    Card.draw_left_rail ~tone grid ~x:content.x ~y:!y
                      ~h:rows_used ~theme;
                    let orig = cl.origin in
                    let txt = cl.claim in
                    let tx = content.x + 2 in
                    let tw = Int.max 0 (content.w - 2) in
                    if rows_used >= 2 then begin
                      let head_left =
                        Printf.sprintf "%s · @%s" tag cl.keeper_id
                      in
                      let head_meta =
                        Printf.sprintf "%s · %s" orig
                          (H.short_hash ~len:6 cl.claim_sha256)
                      in
                      let adv =
                        H.put_clipped ~grid ~clip:content ~x:tx ~y:!y ~max_w:tw
                          ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                          head_left
                      in
                      if tw - adv > 6 then
                        ignore
                          (H.put_right ~grid ~clip:content
                             ~right_x:(Rect.right content) ~y:!y
                             ~max_w:(tw - adv - 2)
                             ~style:(H.whisper_style ~theme ()) head_meta);
                      incr y;
                      if !y < bottom then begin
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:tx ~y:!y
                             ~max_w:tw ~style:(H.text_style ~theme ()) txt);
                        incr y
                      end
                    end
                    else begin
                      let prefix =
                        Printf.sprintf "%s · @%s: " tag cl.keeper_id
                      in
                      let adv =
                        H.put_clipped ~grid ~clip:content ~x:tx ~y:!y ~max_w:tw
                          ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                          prefix
                      in
                      if tw - adv > 2 then
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:(tx + adv) ~y:!y
                             ~max_w:(tw - adv) ~style:(H.text_style ~theme ())
                             txt);
                      incr y
                    end
                  end
                in
                match c.competing_claims with
                | a :: b :: _ ->
                    draw_claim_rail ~tag:"A" ~tone:Theme.Status_ai a;
                    draw_claim_rail ~tag:"B" ~tone:Theme.Status_attention b
                | [ a ] -> draw_claim_rail ~tag:"A" ~tone:Theme.Status_ai a
                | [] -> ()
              end)
            (Store_scroll.drop start_c conflicts |> H.safe_take max_conflicts)
        end
        else if
          wm.active_conflicts <> []
          && not (String.equal (String.trim k.filter_query) "")
          && !y + writer_reserve < bottom
        then begin
          ignore
            (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
               ~max_w:content.w ~style:(H.whisper_style ~theme ())
               (Say.resolve lang
                  (Say.make ~ko:"필터에 일치하는 경합 충돌 없음"
                     ~en:"No competing conflicts match filter")));
          incr y
        end;
        (* Librarian Writer Health & Real Server /memory/act Recovery Acts *)
        if !y < bottom then begin
          H.draw_divider ~grid ~rect:content ~y:!y ~theme
            ~label:
              (Say.resolve lang
                 (Say.make ~ko:"사서 라이터 · /memory/act 복구"
                    ~en:"Librarian Writers & /memory/act"))
            ();
          incr y
        end;
        let available_tokens =
          match wm.librarian_writers with
          | Wire_knowledge.Writers_none_in_process ->
              if !y < bottom then begin
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(H.whisper_style ~theme ())
                     (Say.resolve lang
                        (Say.make ~ko:"○ 프로세스 내 활성 사서 라이터 없음"
                           ~en:"○ No in-process Librarian writers")));
                incr y
              end;
              []
          | Wire_knowledge.Writers_running { error_count; warn_count; keepers } ->
              if !y < bottom then begin
                let tone =
                  if error_count > 0 then Theme.Status_critical
                  else if warn_count > 0 then Theme.Status_attention
                  else Theme.Status_ok
                in
                let hdr =
                  Printf.sprintf "%s %s: %d · err %d · warn %d"
                    (Glyph.to_utf8 Glyph.Live_healthy)
                    (Say.resolve lang (Say.make ~ko:"라이터" ~en:"Writers"))
                    (List.length keepers) error_count warn_count
                in
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(H.status_style ~theme ~attrs:Attr.bold tone)
                     hdr);
                incr y
              end;
              let visible_writers = Knowledge_store.filtered_librarian_writers k in
              let n_conflicts = List.length conflicts in
              let scope_entries =
                if visible_writers = [] then []
                else
                  `World
                  :: List.map (fun w -> `Writer w) visible_writers
              in
              let total_s = List.length scope_entries in
              let reserve_acts = 2 in
              let max_w = Int.max 0 (bottom - !y - reserve_acts) in
              let sel_s_idx =
                if total_s > 0 && k.selected_index >= n_conflicts then
                  Some (H.clamp_index total_s (k.selected_index - n_conflicts))
                else None
              in
              let start_s, _ =
                Table.compute_viewport ~total_rows:total_s
                  ~viewport_rows:(Int.max 1 max_w)
                  ~scroll:(Int.max 0 (k.scroll_offset - n_conflicts))
                  ~selected:sel_s_idx
              in
              List.iteri
                (fun local_i entry ->
                  let abs_s = start_s + local_i in
                  if !y < bottom - reserve_acts then begin
                    let is_sel =
                      Option.equal Int.equal sel_s_idx (Some abs_s)
                    in
                    let row_bg =
                      if is_sel then H.selected_row_bg ~theme ~focused
                      else theme.surface_1
                    in
                    if is_sel then
                      H.paint_selected_row_bg ~grid ~clip:content
                        ~row_rect:
                          (Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
                        ~theme ~focused ();
                    (match entry with
                    | `World ->
                        let is_active = Option.is_none k.memory_diff_keeper in
                        let mark =
                          if is_active then Glyph.to_utf8 Glyph.Live_healthy
                          else Glyph.to_utf8 Glyph.Live_idle
                        in
                        let left_s =
                          Printf.sprintf "%s %s" mark
                            (Say.resolve lang
                               (Say.make ~ko:"월드 메모리 (전체)"
                                  ~en:"World Memory (Global)"))
                        in
                        let tone =
                          if is_active then Theme.Status_active
                          else Theme.Status_historical
                        in
                        let st =
                          if is_sel then
                            H.row_text_style ~theme ~selected:true ~focused
                              ~bg:row_bg
                          else
                            H.status_style ~theme ~bg:row_bg
                              ~attrs:(if is_active then Attr.bold else Attr.none)
                              tone
                        in
                        ignore
                          (H.put_clipped ~grid ~clip:content ~x:(content.x + 2)
                             ~y:!y
                             ~max_w:(Int.max 0 (content.w - 2))
                             ~style:st left_s)
                    | `Writer (w : Wire_knowledge.librarian_writer_row) ->
                        let is_active =
                          Option.equal String.equal k.memory_diff_keeper
                            (Some w.keeper)
                        in
                        let g, tone, lbl = writer_state_display ~lang w.state in
                        let snap_s =
                          match w.snapshot_file with
                          | Some (Wire_knowledge.Snapshot_file_present { sha; _ })
                            ->
                              let short =
                                if String.length sha > 8 then String.sub sha 0 8
                                else sha
                              in
                              " · snap:" ^ short
                          | Some (Wire_knowledge.Snapshot_file_fault f) ->
                              " · snap:" ^ f
                          | None -> ""
                        in
                        let acts_s =
                          match w.available_act_tokens with
                          | [] -> ""
                          | xs -> String.concat ", " xs
                        in
                        let scope_mark = if is_active then "▸ " else "" in
                        let left_s =
                          Printf.sprintf "%s%s %s · %s%s" scope_mark
                            (Glyph.to_utf8 g) w.keeper (Say.resolve lang lbl)
                            snap_s
                        in
                        let tx = content.x + 2 in
                        let st =
                          if is_sel then
                            H.row_text_style ~theme ~selected:true ~focused
                              ~bg:row_bg
                          else
                            H.status_style ~theme ~bg:row_bg
                              ~attrs:(if is_active then Attr.bold else Attr.none)
                              tone
                        in
                        H.put_left_right ~grid ~clip:content ~x:tx
                          ~right_x:(Rect.right content) ~y:!y ~min_left:10
                          ~left_style:st
                          ~right_style:(H.whisper_style ~theme ~bg:row_bg ())
                          ~left:left_s ~right:acts_s ());
                    incr y
                  end)
                (Store_scroll.drop start_s scope_entries |> H.safe_take max_w);
              List.concat_map
                (fun (w : Wire_knowledge.librarian_writer_row) ->
                  w.available_act_tokens)
                keepers
              |> unique_strings
        in
        let keeper_diff_tokens =
          match Observed.to_option (Knowledge_store.current_memory_diff k) with
          | None -> []
          | Some { body = Wire_knowledge.World_diff _; _ } -> []
          | Some { body = Wire_knowledge.Keeper_diff { writer_status; _ }; _ } -> (
              match writer_status with
              | Some
                  (Wire_knowledge.Keeper_writer_active
                     { state = _; available_act_tokens; snapshot_file = _ }) ->
                  available_act_tokens
              | Some
                  ( Wire_knowledge.Keeper_writer_none_in_process
                  | Wire_knowledge.Keeper_writer_none )
              | None ->
                  [])
        in
        let available_tokens =
          unique_strings (available_tokens @ keeper_diff_tokens)
        in
        if !y < bottom then begin
          let act_specs =
            [
              ("resume", Say.make ~ko:"재개" ~en:"Resume");
              ("adopt", Say.make ~ko:"수용" ~en:"Adopt");
              ("restart_reading", Say.make ~ko:"다시 읽기" ~en:"Restart Reading");
              ("skip_item", Say.make ~ko:"항목 건너뛰기" ~en:"Skip Item");
              ("skip_line", Say.make ~ko:"줄 건너뛰기" ~en:"Skip Line");
            ]
          in
          if available_tokens = [] then
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(H.whisper_style ~theme ())
                 (Say.resolve lang
                    (Say.make
                       ~ko:"복구 액션: 대기 중인 복구 없음 (재개 · 수용 · 다시 읽기 · 건너뛰기)"
                       ~en:"Recovery: no actions needed (Resume · Adopt · Restart · Skip)")))
          else begin
            let act_pills =
              List.map
                (fun (tok, label_say) ->
                  let avail =
                    List.exists
                      (fun t -> String.equal (String.lowercase_ascii t) tok)
                      available_tokens
                  in
                  {
                    H.label = Say.resolve lang label_say;
                    active = avail;
                    tone =
                      Some
                        (if avail then Theme.Status_active
                         else Theme.Status_historical);
                    glyph = None;
                  })
                act_specs
            in
            let act_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
            ignore
              (H.draw_pills ~grid ~rect:act_rect ~theme ~bg:theme.surface_1
                 act_pills)
          end;
          incr y
        end;
        (match k.last_memory_act_answer with
         | Some (kp, ans) when !y < bottom ->
             let tone, summary =
               match ans with
               | Wire_knowledge.Memory_act_done st ->
                   let _, t, l = writer_state_display ~lang st in
                   (t, Printf.sprintf "%s -> %s" kp (Say.resolve lang l))
               | Wire_knowledge.Memory_act_refused { code; detail } ->
                   let d = match detail with Some s -> " · " ^ s | None -> "" in
                   ( Theme.Status_attention
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 거부됨: %s%s" kp code d)
                          ~en:(Printf.sprintf "%s refused: %s%s" kp code d)) )
               | Wire_knowledge.Memory_act_invalid msg ->
                   ( Theme.Status_critical
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 형식 오류: %s" kp msg)
                          ~en:(Printf.sprintf "%s invalid: %s" kp msg)) )
               | Wire_knowledge.Memory_act_no_writer ->
                   ( Theme.Status_historical
                   , Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%s 작성기 없음" kp)
                          ~en:(Printf.sprintf "%s no writer" kp)) )
             in
             ignore
               (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                  ~max_w:content.w ~style:(H.status_style ~theme tone) summary)
         | Some _ | None -> ())
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang obs

let draw_temporal_memory_diff ~(model : Model.t) ~grid ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp ~lang ~now_unix
    ~(k : Knowledge_store.t) ~focused =
  let scope_str =
    match k.memory_diff_keeper with
    | None -> Say.resolve lang (Say.make ~ko:"월드 메모리" ~en:"World Memory")
    | Some kp -> kp
  in
  let win_str =
    match k.memory_diff_window with
    | Knowledge_store.Window_24h -> "24h"
    | Knowledge_store.Window_7d -> "7d"
    | Knowledge_store.Window_30d -> "30d"
    | Knowledge_store.Window_revs { from_rev; to_rev } ->
        Printf.sprintf "rev %d->%d" from_rev to_rev
  in
  let pinned = Knowledge_store.is_memory_diff_pinned k in
  let title, hotkey =
    match k.memory_diff_keeper with
    | Some _ ->
        ( Say.resolve lang
            (Say.make ~ko:"키퍼 기억 탐색기" ~en:"Keeper Memory Explorer")
        , if pinned then
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[w/Esc] 고정 해제 · [M] 차트"
                    ~en:"[w/Esc] Unpin · [M] Chart"))
          else None )
    | None ->
        ( Say.resolve lang
            (Say.make ~ko:"세계 기억" ~en:"World Memory")
        , Some
            (Say.resolve lang
               (if pinned then
                  Say.make ~ko:"[w/Esc] 고정 해제 · [M] 목록/차트"
                    ~en:"[w/Esc] Unpin · [M] List/charts"
                else
                  Say.make ~ko:"[w] 기간 · [m] 범위 · [M] 목록/차트"
                    ~en:"[w] Window · [m] Scope · [M] List/charts")) )
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~subtitle:(Printf.sprintf "%s · %s" scope_str win_str)
         ?hotkey title)
  in
  let content = H.pad_content ~bp inner in
  if Rect.is_empty content then ()
  else
    match k.memory_diff_keeper with
    | Some keeper ->
        Masc_tui_screens_core.Memory_explorer.render_keeper_memory ~grid
          ~rect:content ~theme ~bp ~model ~keeper ~focused
          ~diff_scroll:k.diff_scroll_offset
    | None ->
        Masc_tui_screens_core.Memory_explorer.render_world_diff_body ~grid
          ~rect:content ~theme ~lang ~now:model.freshness.last_mono ~now_unix ~k ~focused
          ~diff_scroll:k.diff_scroll_offset

let draw_memory_subview_card ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~lang ~(k : Knowledge_store.t) ~focused =
  let title =
    match k.memory_subview with
    | Knowledge_store.Mem_health_ledger ->
        Say.resolve lang
          (Say.make ~ko:"기억 헬스 · 워크스페이스 원장"
             ~en:"Memory Health & Workspace Ledger")
    | Knowledge_store.Mem_context ->
        Say.resolve lang
          (Say.make ~ko:"워크스페이스 메모리 컨텍스트"
             ~en:"Workspace Memory Context")
    | Knowledge_store.Mem_diff_flow ->
        Say.resolve lang (Say.make ~ko:"기억 Diff" ~en:"Memory Diff")
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[v] 하위뷰 · [↑↓] 스크롤 · [r] 새로고침"
                 ~en:"[v] View · [↑↓] Scroll · [r] Refresh"))
         title)
  in
  let content = H.pad_content ~bp inner in
  if not (Rect.is_empty content) then begin
    let lines =
      Update_nav.knowledge_memory_subview_lines ~width:content.w k
    in
    let max_skip = Int.max 0 (List.length lines - content.h) in
    let skip = Int.min max_skip (Int.max 0 k.memory_subview_scroll) in
    let bg = Color.of_rgb theme.surface_1 in
    let y = ref content.y and bot = Rect.bottom content in
    List.iter
      (fun (ln : Update_nav.styled_line) ->
        if !y < bot then begin
          let put st =
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:st ln.text)
          in
          (match ln.tone with
          | Update_nav.Line_section ->
              Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                ~y:!y ~theme
          | Update_nav.Line_accent ->
              put (H.accent_style ~theme ~attrs:Attr.bold ())
          | Update_nav.Line_error ->
              put (H.status_style ~theme Theme.Status_critical)
          | Update_nav.Line_warn ->
              put (H.status_style ~theme Theme.Status_attention)
          | Update_nav.Line_ok -> put (H.status_style ~theme Theme.Status_ok)
          | Update_nav.Line_plain | Update_nav.Line_selected ->
              put (H.text_style ~theme ()));
          incr y
        end)
      (Store_scroll.drop skip lines)
  end

let render_memory ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let now_unix = model.freshness.last_wall_unix in
  let top_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let scope_label =
    match k.memory_diff_keeper with
    | None -> Say.resolve lang (Say.make ~ko:"범위: 월드" ~en:"Scope: World")
    | Some kp ->
        Say.resolve lang
          (Say.make ~ko:("범위: " ^ kp) ~en:("Scope: " ^ kp))
  in
  let rev_pill_label, rev_active =
    match k.memory_diff_window with
    | Knowledge_store.Window_revs { from_rev; to_rev } ->
        (Printf.sprintf "rev %d → %d" from_rev to_rev, true)
    | Knowledge_store.Window_24h
    | Knowledge_store.Window_7d
    | Knowledge_store.Window_30d ->
        ("rev A→B", false)
  in
  let pills =
    [
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"기억 읽기" ~en:"Memories");
        active =
          Knowledge_store.equal_memory_subview k.memory_subview
            Knowledge_store.Mem_diff_flow;
        tone = Some Theme.Status_active;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"헬스·원장" ~en:"Health & Ledger");
        active =
          Knowledge_store.equal_memory_subview k.memory_subview
            Knowledge_store.Mem_health_ledger;
        tone = Some Theme.Status_ok;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang (Say.make ~ko:"컨텍스트" ~en:"Context");
        active =
          Knowledge_store.equal_memory_subview k.memory_subview
            Knowledge_store.Mem_context;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
      {
        H.label = scope_label;
        active = true;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
      {
        H.label = "24h";
        active =
          Knowledge_store.equal_memory_diff_window k.memory_diff_window
            Knowledge_store.Window_24h;
        tone = None;
        glyph = None;
      };
      {
        H.label = "7d";
        active =
          Knowledge_store.equal_memory_diff_window k.memory_diff_window
            Knowledge_store.Window_7d;
        tone = None;
        glyph = None;
      };
      {
        H.label = "30d";
        active =
          Knowledge_store.equal_memory_diff_window k.memory_diff_window
            Knowledge_store.Window_30d;
        tone = None;
        glyph = None;
      };
      {
        H.label = rev_pill_label;
        active = rev_active;
        tone = None;
        glyph = None;
      };
    ]
  in
  ignore
    (H.draw_pills ~grid ~rect:top_rect ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"[v] 하위뷰 · [M] 차트 · [w] 기간"
               ~en:"[v] View · [M] Flow · [w] Window"))
       pills);
  let diagram_open =
    match k.memory_diagram with
    | Some d ->
        Knowledge_store.memory_diagram_matches_scope
          ~keeper_opt:k.memory_diff_keeper d
    | None -> false
  in
  let draw_right ~rect ~focused =
    if diagram_open then
      draw_temporal_memory_diff ~model ~grid ~cache ~rect
        ~theme ~bp ~lang ~now_unix ~k ~focused
    else
      match k.memory_subview with
      | Knowledge_store.Mem_diff_flow ->
          draw_temporal_memory_diff ~model ~grid ~cache ~rect
            ~theme ~bp ~lang ~now_unix ~k ~focused
      | Knowledge_store.Mem_health_ledger | Knowledge_store.Mem_context ->
          draw_memory_subview_card ~grid ~cache ~rect ~theme ~bp ~lang ~k ~focused
  in
  if Model.is_zoomed_active model || diagram_open then
    draw_right ~rect:body_rect ~focused:(Model.body_has_focus model)
  else
    let left_rect, right_rect =
      let left_ratio =
        Model.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.48
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.48 bp body_rect
    in
    draw_world_and_librarian ~grid ~cache ~rect:left_rect ~theme ~bp ~lang
      ~auth_session:model.auth_session ~k ~focused:(Model.pane_focused model 0);
    draw_right ~rect:right_rect ~focused:(Model.pane_focused model 1)

(* --- 4. Top-Level Workspace Render & Dive Render --- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    match
      Rbac_policy.decide_knowledge_tab model.auth_session
        model.knowledge.active_tab
    with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model
          ~title:(Nav.knowledge_tab_label model.knowledge.active_tab)
          ~reason
    | Rbac.Allowed -> (
        match model.knowledge.active_tab with
        | Nav.Knowledge_board ->
            render_board ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_wiki ->
            render_wiki ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_artifacts ->
            render_artifacts ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_memory ->
            render_memory ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_studio ->
            Screen_studio.render ~studio:model.studio ~model ~cache ~rect grid)
