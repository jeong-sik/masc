open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads

let discord_reply ~now (m : Model.t) =
  let warn ~ko ~en =
    (Model.with_toast ~now ~level:Model.Toast_warning (Say.make ~ko ~en) m, [])
  in
  (match (viewed_keeper_name m, Update_nav.expected_workspace_of m) with
   | Some keeper, Some workspace when Model.is_in_keeper_chat m ->
       let sources = Update_nav.discord_sources_in_history ~keeper m in
       if sources = [] then
         warn ~ko:"불러온 채팅에 답장할 수 있는 Discord 원본이 없습니다"
           ~en:"No replyable Discord messages in loaded history"
       else
         Update_nav.open_palette m
           (Model.Palette_discord_replies { epoch = m.epoch; workspace; sources })
   | Some _, None when Model.is_in_keeper_chat m ->
       warn ~ko:"워크스페이스를 확인하는 중입니다" ~en:"Waiting for workspace identity"
   | _ ->
       warn ~ko:"Keeper 채팅에서 /discord-reply를 실행하세요"
         ~en:"Run /discord-reply in Keeper chat")

let attach ~now (m : Model.t) (raw_path : string) =
  let target_path =
    match Wire_attachment.normalize_pasted_path raw_path with
    | Some p -> p
    | None -> String.trim raw_path
  in
  if String.equal target_path "" then
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make ~ko:"첨부할 파일 경로를 입력하세요"
           ~en:"Specify a local file path to attach")
        m
    , [] )
  else
    let keeper =
      Option.value (Update_nav.resolve_target_keeper m)
        ~default:(Drafts.target_keeper_key m.drafts)
    in
    let drafts =
      m.drafts
      |> Drafts.set_active_keeper keeper
      |> Drafts.inc_uploading ~keeper
    in
    let fname = Filename.basename target_path in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:(Printf.sprintf "첨부 업로드 중: %s…" fname)
           ~en:(Printf.sprintf "Uploading attachment: %s…" fname))
        { m with drafts }
    , [
        Cmd.Upload_attachment_file
          {
            epoch = m.epoch;
            target = Cmd.Upload_for_keeper keeper;
            path = target_path;
          };
      ] )

let detach ~now (m : Model.t) (which : [ `Last | `All | `Index of int ]) =
  match which with
  | `Last -> (
      let drafts, removed = Drafts.remove_last_attachment m.drafts in
      match removed with
      | Some att ->
          let chip = Wire_attachment.format_chip att in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("첨부 제거됨: " ^ chip)
                 ~en:("Removed attachment: " ^ chip))
              { m with drafts }
          , [] )
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"제거할 첨부가 없습니다"
                 ~en:"No draft attachments to remove")
              m
          , [] ))
  | `Index idx -> (
      let drafts, removed = Drafts.remove_attachment_at idx m.drafts in
      match removed with
      | Some att ->
          let chip = Wire_attachment.format_chip att in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("첨부 제거됨: " ^ chip)
                 ~en:("Removed attachment: " ^ chip))
              { m with drafts }
          , [] )
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:(Printf.sprintf "%d번 첨부가 없습니다" idx)
                 ~en:(Printf.sprintf "No draft attachment #%d" idx))
              m
          , [] ))
  | `All ->
      let drafts, count = Drafts.clear_attachments m.drafts in
      if count = 0 then
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"제거할 첨부가 없습니다"
               ~en:"No draft attachments to remove")
            m
        , [] )
      else
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "첨부 %d개 모두 제거됨" count)
               ~en:(Printf.sprintf "Cleared %d draft attachment(s)" count))
            { m with drafts }
        , [] )

let paste_image ~now (m : Model.t) =
  let keeper =
    Option.value (Update_nav.resolve_target_keeper m)
      ~default:(Drafts.target_keeper_key m.drafts)
  in
  let drafts =
    m.drafts
    |> Drafts.set_active_keeper keeper
    |> Drafts.inc_uploading ~keeper
  in
  ( Model.with_toast ~now ~level:Model.Toast_info
      (Say.make ~ko:"클립보드 이미지 읽는 중…"
         ~en:"Reading clipboard image…")
      { m with drafts }
  , [
      Cmd.Paste_clipboard_image
        { epoch = m.epoch; target = Cmd.Upload_for_keeper keeper };
    ] )

let play ~now (m : Model.t) (arg_opt : string option) =
  let dispatch_remote (img : Wire_fleet.retained_image) =
    let label =
      match img.filename with
      | Some f when not (String.equal (String.trim f) "") -> String.trim f
      | Some _ | None -> (
          match img.attachment_id with
          | Some id when not (String.equal (String.trim id) "") ->
              String.trim id
          | Some _ | None -> Filename.basename img.media_path)
    in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:(Printf.sprintf "미디어 준비 중: %s…" label)
           ~en:(Printf.sprintf "Preparing media: %s…" label))
        m
    , [
        Cmd.Play_media
          {
            epoch = m.epoch;
            source = `Remote (img.media_path, label);
            mime_type = img.mime_type;
            label;
          };
      ] )
  in
  let find_in_chat () =
    match
      match viewed_keeper_name m with
      | Some k -> Some k
      | None -> Update_nav.resolve_target_keeper m
    with
    | None -> []
    | Some keeper ->
        List.rev (Chat_media.collect_chat_playable_media ~model:m ~keeper)
  in
  match arg_opt with
  | None -> (
      match find_in_chat () with
      | latest :: _ -> dispatch_remote latest
      | [] ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"이 대화에 재생할 오디오·MIDI·비디오 첨부가 없습니다"
                 ~en:"No playable audio, MIDI, or video attachments in this chat")
              m
          , [] ))
  | Some raw -> (
      let trimmed = String.trim raw in
      let local_playable =
        match Wire_attachment.resolve_local_media_file trimmed with
        | None -> None
        | Some local_path -> (
            let head =
              try
                In_channel.with_open_bin local_path (fun ic ->
                    let buf = Bytes.create 512 in
                    let n = In_channel.input ic buf 0 512 in
                    Bytes.sub_string buf 0 n)
              with Sys_error _ | Unix.Unix_error _ -> ""
            in
            match Wire_attachment.sniff_mime head with
            | Some mime when Wire_attachment.is_playable_media_mime mime ->
                Some (local_path, mime)
            | Some _ | None -> None)
      in
      match local_playable with
      | Some (local_path, mime) ->
          let label = Filename.basename local_path in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:(Printf.sprintf "로컬 미디어 재생 중: %s…" label)
                 ~en:(Printf.sprintf "Playing local media: %s…" label))
              m
          , [
              Cmd.Play_media
                {
                  epoch = m.epoch;
                  source = `Local local_path;
                  mime_type = Some mime;
                  label;
                };
            ] )
      | None -> (
          let media = find_in_chat () in
          let needle_lc = String.lowercase_ascii trimmed in
          let contains_ci s =
            let hay = String.lowercase_ascii s in
            let nlen = String.length needle_lc in
            let hlen = String.length hay in
            if nlen = 0 || nlen > hlen then false
            else
              let rec scan i =
                if i + nlen > hlen then false
                else if String.sub hay i nlen = needle_lc then true
                else scan (i + 1)
              in
              scan 0
          in
          let matched =
            match int_of_string_opt trimmed with
            | Some idx when idx >= 1 -> List.nth_opt media (idx - 1)
            | Some _ | None ->
                List.find_opt
                  (fun (img : Wire_fleet.retained_image) ->
                    (match img.attachment_id with
                    | Some id ->
                        String.equal (String.lowercase_ascii id) needle_lc
                        || contains_ci id
                    | None -> false)
                    || (match img.filename with
                       | Some f -> contains_ci f
                       | None -> false)
                    || contains_ci img.media_path)
                  media
          in
          match matched with
          | Some img -> dispatch_remote img
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:(Printf.sprintf "재생할 미디어를 찾지 못했습니다: %s" trimmed)
                     ~en:(Printf.sprintf "No matching playable media found: %s" trimmed))
                  m
              , [] )))

let page ~now (m : Model.t) ~(page : int) ~(target : string option) =
  let docs_newest_first =
    match
      match viewed_keeper_name m with
      | Some k -> Some k
      | None -> Update_nav.resolve_target_keeper m
    with
    | None -> []
    | Some keeper ->
        List.rev (Chat_media.collect_chat_documents ~model:m ~keeper)
  in
  let label_of (doc : Wire_fleet.retained_image) =
    match doc.filename with
    | Some f when not (String.equal (String.trim f) "") ->
        Filename.basename (String.trim f)
    | Some _ | None -> (
        match doc.attachment_id with
        | Some id when not (String.equal (String.trim id) "") ->
            String.trim id
        | Some _ | None -> Filename.basename doc.media_path)
  in
  let switch_to (doc : Wire_fleet.retained_image) =
    let label = label_of doc in
    let fleet =
      Fleet_transcript_view.set_document_page ~url:doc.media_path ~page m.fleet
    in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:(Printf.sprintf "문서 페이지 이동: %s · %d쪽" label page)
           ~en:(Printf.sprintf "Document page: %s · p.%d" label page))
        { m with fleet }
    , [] )
  in
  match target, docs_newest_first with
  | (None | Some _), [] ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"이 대화에 페이지로 볼 문서 첨부가 없습니다"
             ~en:"No document attachments in this chat")
          m
      , [] )
  | None, latest :: _ -> switch_to latest
  | Some raw, (_ :: _ as docs) -> (
      let trimmed = String.trim raw in
      let needle_lc = String.lowercase_ascii trimmed in
      let contains_ci s =
        let hay = String.lowercase_ascii s in
        let nlen = String.length needle_lc in
        let hlen = String.length hay in
        if nlen = 0 || nlen > hlen then false
        else
          let rec scan i =
            if i + nlen > hlen then false
            else if String.equal (String.sub hay i nlen) needle_lc then true
            else scan (i + 1)
          in
          scan 0
      in
      let matched =
        match int_of_string_opt trimmed with
        | Some idx when idx >= 1 -> List.nth_opt docs (idx - 1)
        | Some _ | None ->
            List.find_opt
              (fun (doc : Wire_fleet.retained_image) ->
                (match doc.attachment_id with
                | Some id ->
                    String.equal (String.lowercase_ascii id) needle_lc
                    || contains_ci id
                | None -> false)
                || (match doc.filename with
                   | Some f -> contains_ci f
                   | None -> false)
                || contains_ci doc.media_path)
              docs
      in
      match matched with
      | Some doc -> switch_to doc
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:(Printf.sprintf "문서를 찾지 못했습니다: %s" trimmed)
                 ~en:(Printf.sprintf "No matching document found: %s" trimmed))
              m
          , [] ))

let clear ~now (m : Model.t) =
  let cur_draft = Drafts.current_draft m.drafts in
  let draft_was_empty =
    String.equal (String.trim cur_draft.text) ""
    && cur_draft.attachments = []
  in
  let drafts = Drafts.clear_current_draft_all m.drafts in
  let fleet = Fleet_transcript_view.reset_chat_scroll m.fleet in
  let base = { m with drafts; fleet } in
  let (cleared, cmds), msg =
    if
      draft_was_empty
      && not (String.equal (Update_nav.current_filter_query base) "")
    then
      ( Update_nav.set_active_filter_query "" base
      , Say.make ~ko:"현재 초안 및 화면 필터가 초기화되었습니다"
          ~en:"Cleared draft and active filter" )
    else
      ( (base, [])
      , Say.make ~ko:"현재 초안이 비워졌습니다" ~en:"Cleared current draft" )
  in
  (Model.with_toast ~now ~level:Model.Toast_info msg cleared, cmds)

let theme ~now (m : Model.t) (opt : Theme.preset option) =
  let preset =
    match opt with Some p -> p | None -> next_theme_preset m.theme_preset
  in
  let config =
    m.config
    |> Config_store.apply_tui_pref_op ~observed_at:now ~full_key:"tui.theme"
         (Wire_config.Set_scalar
            { table = "tui"; key = "theme"; value = Theme.preset_name preset })
    |> Config_store.unstage_patch ~full_key:"tui.theme"
  in
  let next =
    { m with theme_preset = preset; cli_theme_override = false; config }
    |> Model.with_toast ~now ~level:Model.Toast_info
         (Say.concat ~sep:": "
            [
              Say.make ~ko:"테마 변경" ~en:"Theme";
              Theme.preset_label preset;
            ])
  in
  ( next
  , [
      Cmd.Http_post
        {
          epoch = m.epoch;
          req =
            Cmd.Post_tui_preference
              (Wire_config.Pref_theme (Some (Theme.preset_name preset)));
        };
    ] )

let lang ~now (m : Model.t) (opt : Say.lang option) =
  let lang =
    match opt with
    | Some l -> l
    | None -> (
        match m.lang with
        | Say.Lang_ko -> Say.Lang_en
        | Say.Lang_en -> Say.Lang_ko)
  in
  let lang_s = match lang with Say.Lang_ko -> "ko" | Say.Lang_en -> "en" in
  let config =
    m.config
    |> Config_store.apply_tui_pref_op ~observed_at:now
         ~full_key:"tui.language"
         (Wire_config.Set_scalar
            { table = "tui"; key = "language"; value = lang_s })
    |> Config_store.unstage_patch ~full_key:"tui.language"
  in
  let next =
    { m with lang; cli_lang_override = false; config }
    |> Model.with_toast ~now ~level:Model.Toast_info
         (Say.make ~ko:"언어: 한국어" ~en:"Language: English")
  in
  ( next
  , [
      Cmd.Http_post
        {
          epoch = m.epoch;
          req = Cmd.Post_tui_preference (Wire_config.Pref_language lang);
        };
    ] )

let score ~now (m : Model.t) (index : int) =
  match loaded_alphatex_sources m with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"/score: 열린 키퍼 대화가 없습니다"
             ~en:"/score: no keeper conversation is open")
          m,
        [] )
  | Some sources ->
      let count = List.length sources in
      if index > count then
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make
               ~ko:
                 (Printf.sprintf
                    "/score: 불러온 대화에 닫힌 alphaTex 코드 블록이 %d개 있습니다"
                    count)
               ~en:
                 (Printf.sprintf
                    "/score: this loaded conversation has %d closed alphaTex block%s"
                    count
                    (if count = 1 then "" else "s")))
            m,
          [] )
      else
        ( m,
          [ Cmd.Open_terminal_program (Cmd.Score_view { sources; index }) ]
        )
