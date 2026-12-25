open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui

let retained_image_height ~(model : Model.t) ~keeper ~width =
  let _ = (model, keeper) in
  if width >= 16 then 6 else 1

let is_inline_retained_image (img : Wire_chat_history.retained_image) =
  match img.kind, img.mime_type with
  | Wire_attachment.Kind_image, None -> true
  | Wire_attachment.Kind_image, Some m -> Wire_attachment.is_raster_image_mime m
  | (Wire_attachment.Kind_audio | Wire_attachment.Kind_video | Wire_attachment.Kind_document), _ ->
      false

let is_video_retained (img : Wire_chat_history.retained_image) =
  match img.kind, img.mime_type with
  | Wire_attachment.Kind_video, _ -> true
  | (Wire_attachment.Kind_image | Wire_attachment.Kind_audio | Wire_attachment.Kind_document), Some m ->
      Wire_attachment.is_video_mime m
  | (Wire_attachment.Kind_image | Wire_attachment.Kind_audio | Wire_attachment.Kind_document), None ->
      false

let is_playable_retained (img : Wire_chat_history.retained_image) =
  match img.kind, img.mime_type with
  | (Wire_attachment.Kind_audio | Wire_attachment.Kind_video), _ -> true
  | (Wire_attachment.Kind_image | Wire_attachment.Kind_document), Some m ->
      Wire_attachment.is_playable_media_mime m
  | (Wire_attachment.Kind_image | Wire_attachment.Kind_document), None -> false

let is_document_retained (img : Wire_chat_history.retained_image) =
  match img.mime_type with
  | Some m -> Wire_attachment.is_document_mime m
  | None -> false

let is_rendition_document_retained (img : Wire_chat_history.retained_image) =
  is_document_retained img
  && Wire_attachment.is_attachment_store_path img.media_path

let has_inline_preview_slots (img : Wire_chat_history.retained_image) =
  is_inline_retained_image img
  || (is_video_retained img && Wire_attachment.is_attachment_path img.media_path)
  || is_rendition_document_retained img

let retained_item_row_count ~height (img : Wire_chat_history.retained_image) =
  if has_inline_preview_slots img then Int.max 1 height else 1

let format_retained_bytes = function
  | Some n when n > 0 ->
      if n < 1024 then Some (Printf.sprintf "%dB" n)
      else if n < 1024 * 1024 then Some (Printf.sprintf "%dKB" ((n + 511) / 1024))
      else Some (Printf.sprintf "%.1fMB" (float_of_int n /. (1024.0 *. 1024.0)))
  | Some _ | None -> None

let retained_base_name ~lang (img : Wire_chat_history.retained_image) =
  let default_name =
    match img.kind with
    | Wire_attachment.Kind_image ->
        Say.resolve lang (Say.make ~ko:"이미지" ~en:"Image")
    | Wire_attachment.Kind_audio ->
        Say.resolve lang (Say.make ~ko:"오디오" ~en:"Audio")
    | Wire_attachment.Kind_video ->
        Say.resolve lang (Say.make ~ko:"비디오" ~en:"Video")
    | Wire_attachment.Kind_document ->
        Say.resolve lang (Say.make ~ko:"문서" ~en:"Document")
  in
  match img.caption, img.filename with
  | Some c, (Some _ | None) when not (String.equal (String.trim c) "") -> c
  | (Some _ | None), Some f when not (String.equal (String.trim f) "") ->
      Filename.basename f
  | (Some _ | None), (Some _ | None) -> default_name

let document_caption_line ~lang ~page (img : Wire_chat_history.retained_image) =
  let badge =
    match img.mime_type with
    | Some m -> Wire_attachment.document_format_badge m
    | None -> "DOC"
  in
  let base_name = retained_base_name ~lang img in
  let page_part =
    Say.resolve lang
      (Say.make ~ko:(Printf.sprintf "%d쪽" page) ~en:(Printf.sprintf "p.%d" page))
  in
  let size_part = format_retained_bytes img.bytes in
  let meta_parts =
    List.filter_map Fun.id
      [
        Some page_part;
        size_part;
        Some (Say.resolve lang (Say.make ~ko:"/page <쪽>" ~en:"/page <n>"));
      ]
  in
  Printf.sprintf "[%s] %s · %s" badge base_name (String.concat " · " meta_parts)

let document_embeds_for_message ~lang ~height ~document_pages ~content images =
  if height <= 1 || String.equal (String.trim content) "" || images = [] then
    ([], images)
  else
    let standalone_targets = Markdown.standalone_image_targets content in
    if standalone_targets = [] then ([], images)
    else
      let rev_embeds = ref [] in
      let rev_remaining = ref [] in
      List.iter
        (fun (img : Wire_chat_history.retained_image) ->
          let url = img.media_path in
          if
            is_rendition_document_retained img
            && List.exists (String.equal url) standalone_targets
          then begin
            let page = Fleet_transcript_view.document_page_in_map ~url document_pages in
            let page_path = Wire_attachment.attachment_page_path ~page url in
            let badge =
              match img.mime_type with
              | Some m -> Wire_attachment.document_format_badge m
              | None -> "DOC"
            in
            let base_name = retained_base_name ~lang img in
            let preview =
              Some
                {
                  Markdown.label = document_caption_line ~lang ~page img;
                  path = page_path;
                  rows = height - 1;
                  fallback =
                    Say.resolve lang
                      (Say.make
                         ~ko:(Printf.sprintf "%d쪽 미리보기를 불러오는 중입니다." page)
                         ~en:(Printf.sprintf "Loading page %d preview." page));
                }
            in
            rev_embeds :=
              {
                Markdown.raw = url;
                shown =
                  Markdown.Embed_document
                    {
                      label = base_name;
                      attachment = url;
                      format_badge = badge;
                      preview;
                    };
              }
              :: !rev_embeds
          end
          else rev_remaining := img :: !rev_remaining)
        images;
      (List.rev !rev_embeds, List.rev !rev_remaining)

let retained_image_rows ~(theme : Theme.t) ~lang ~width ~height
    ?(document_pages = Fleet_state.String_map.empty) images =
  List.concat_map
    (fun (img : Wire_chat_history.retained_image) ->
      let base_name = retained_base_name ~lang img in
      let dims_part =
        match img.width, img.height with
        | Some w, Some h when w > 0 && h > 0 -> Some (Printf.sprintf "%dx%d" w h)
        | _ -> None
      in
      let size_part = format_retained_bytes img.bytes in
      if is_inline_retained_image img then
        let meta_parts =
          List.filter_map Fun.id
            [
              dims_part;
              size_part;
              Some (Say.resolve lang (Say.make ~ko:"[M] 크게 보기" ~en:"[M] Inspect"));
            ]
        in
        let caption_line =
          Printf.sprintf "[img] %s · %s" base_name
            (String.concat " · " meta_parts)
        in
        let text =
          Grapheme.truncate_to_width ~max_width:(Int.max 1 (width - 4)) caption_line
        in
        let spans =
          [ { Markdown.text; style = Typography.whisper theme; hyperlink = None } ]
        in
        let count = Int.max 0 (height - 1) in
        if count = 0 then [ { Markdown.spans; image_part = None } ]
        else
          let rows : Cell_grid.document_image_rows =
            {
              source =
                Cell_grid.Retained_image
                  { path = img.media_path; mime_type = img.mime_type };
              count;
            }
          in
          { Markdown.spans; image_part = None }
          :: List.init count (fun index ->
                 {
                   Markdown.spans = [];
                   image_part = Some { rows; index; left_inset = 0 };
                 })
      else if is_video_retained img then
        let meta_parts =
          List.filter_map Fun.id
            [
              size_part;
              Some (Say.resolve lang (Say.make ~ko:"/play 재생" ~en:"/play"));
            ]
        in
        let caption_line =
          Printf.sprintf "[VIDEO] %s · %s" base_name
            (String.concat " · " meta_parts)
        in
        let text =
          Grapheme.truncate_to_width ~max_width:(Int.max 1 (width - 4)) caption_line
        in
        let spans =
          [ { Markdown.text; style = Typography.whisper theme; hyperlink = None } ]
        in
        let count = Int.max 0 (height - 1) in
        if count = 0 || not (Wire_attachment.is_attachment_path img.media_path) then
          [ { Markdown.spans; image_part = None } ]
        else
          let poster_path =
            Wire_attachment.attachment_render_path ~max_px:640 ~format:"png"
              img.media_path
          in
          let rows : Cell_grid.document_image_rows =
            {
              source =
                Cell_grid.Retained_image
                  { path = poster_path; mime_type = Some "image/png" };
              count;
            }
          in
          { Markdown.spans; image_part = None }
          :: List.init count (fun index ->
                 {
                   Markdown.spans = [];
                   image_part = Some { rows; index; left_inset = 0 };
                 })
      else if is_rendition_document_retained img then
        let page =
          Fleet_transcript_view.document_page_in_map ~url:img.media_path document_pages
        in
        let caption_line = document_caption_line ~lang ~page img in
        let text =
          Grapheme.truncate_to_width ~max_width:(Int.max 1 (width - 4)) caption_line
        in
        let spans =
          [ { Markdown.text; style = Typography.whisper theme; hyperlink = None } ]
        in
        let count = Int.max 0 (height - 1) in
        if count = 0 then
          [ { Markdown.spans; image_part = None } ]
        else
          let page_path =
            Wire_attachment.attachment_page_path ~page img.media_path
          in
          let rows : Cell_grid.document_image_rows =
            {
              source =
                Cell_grid.Retained_image
                  { path = page_path; mime_type = Some "image/png" };
              count;
            }
          in
          { Markdown.spans; image_part = None }
          :: List.init count (fun index ->
                 {
                   Markdown.spans = [];
                   image_part = Some { rows; index; left_inset = 0 };
                 })
      else
        let tag =
          match img.kind, img.mime_type with
          | Wire_attachment.Kind_audio, Some m
            when String.equal (Wire_attachment.normalize_mime m) "audio/midi" ->
              "MIDI"
          | Wire_attachment.Kind_audio, _ -> "AUDIO"
          | Wire_attachment.Kind_video, _ -> "VIDEO"
          | Wire_attachment.Kind_document, Some m ->
              Wire_attachment.document_chip_label m
          | Wire_attachment.Kind_document, None -> "file"
          | Wire_attachment.Kind_image, Some m -> m
          | Wire_attachment.Kind_image, None -> "img"
        in
        let play_hint =
          if is_playable_retained img then
            Some (Say.resolve lang (Say.make ~ko:"/play 재생" ~en:"/play"))
          else None
        in
        let meta =
          List.filter_map Fun.id [ size_part; play_hint; Some img.media_path ]
        in
        let label =
          Printf.sprintf "[%s] %s · %s" tag base_name (String.concat " · " meta)
        in
        let text =
          Grapheme.truncate_to_width ~max_width:(Int.max 1 (width - 4)) label
        in
        let spans =
          [ { Markdown.text; style = Typography.whisper theme; hyperlink = None } ]
        in
        [ { Markdown.spans; image_part = None } ])
    images

let collect_chat_media_matching ~predicate ~(model : Model.t) ~keeper =
  let seen = Hashtbl.create 16 in
  let rev_acc = ref [] in
  let add (img : Wire_chat_history.retained_image) =
    if predicate img then
      let key =
        match img.attachment_id with
        | Some id when not (String.equal id "") -> "id:" ^ id
        | Some _ | None -> "url:" ^ img.media_path
      in
      if not (Hashtbl.mem seen key) then begin
        Hashtbl.replace seen key ();
        rev_acc := img :: !rev_acc
      end
  in
  let hist_msgs =
    match Fleet_state.String_map.find_opt keeper model.fleet.chat_histories with
    | Some obs -> (
        match Observed.to_option obs with Some p -> p.messages | None -> [])
    | None -> []
  in
  List.iter
    (fun (msg : Wire_chat_history.chat_message) -> List.iter add msg.retained_images)
    hist_msgs;
  List.iter
    (fun (tx : Drafts.pending_message) ->
      List.iter
        (fun att -> add (Wire_chat_history.retained_image_of_attachment att))
        tx.attachments)
    (Drafts.pending_txs_for_keeper ~keeper model.drafts);
  (match Fleet_state.String_map.find_opt keeper model.fleet.chat_streams with
   | Some buf -> List.iter add buf.attachments
   | None -> ());
  List.rev !rev_acc

let collect_chat_images ~(model : Model.t) ~keeper =
  collect_chat_media_matching ~predicate:is_inline_retained_image ~model ~keeper

let collect_chat_playable_media ~(model : Model.t) ~keeper =
  collect_chat_media_matching ~predicate:is_playable_retained ~model ~keeper

let collect_chat_documents ~(model : Model.t) ~keeper =
  collect_chat_media_matching ~predicate:is_rendition_document_retained ~model ~keeper
