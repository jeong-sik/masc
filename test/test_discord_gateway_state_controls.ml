open Alcotest
open Test_discord_gateway_state_fixture

module S = Discord_gateway_state

module Question = Discord_question

let question ?(free_text = false) ?(multiple = false) labels =
  Question.make ~ask_id:"ask1" ~opener:"123" ~body:"배포 범위" ~multiple ~free_text ~labels
  |> Option.get
;;

let original_controls post =
  let open Yojson.Safe.Util in
  List.tl (Question.components post)
  |> List.concat_map (fun row -> member "components" row |> to_list)
;;

let discord_payload ?guild_id ?(actor = "123") ?(bot = "333") ?(kind = 3) post data =
  let user = `Assoc [ "id", `String actor ] in
  let identity =
    match guild_id with
    | None -> [ "user", user ]
    | Some guild -> [ "guild_id", `String guild; "member", `Assoc [ "user", user ] ]
  in
  `Assoc ([ "type", `Int kind; "id", `String "444"; "application_id", `String "555"
          ; "token", `String "fixture"; "channel_id", `String "888"; "data", data
          ; "message", `Assoc [ "channel_id", `String "888"; "id", `String "777"
                               ; "author", `Assoc [ "id", `String bot ]
                               ; "components", `List (Question.components post) ] ]
          @ identity)
;;

let press ?(values = []) control =
  let member = Yojson.Safe.Util.member in
  `Assoc [ "component_type", member "type" control; "custom_id", member "custom_id" control
         ; "values", `List (List.map (fun s -> `String s) values) ]
;;

let submission payload =
  match Question.parse ~bot_user_id:"333" payload with
  | Some (Defer s) -> s
  | Some (Refuse | Show_modal _) | None -> fail "a valid click was not deferred"
;;

let refused_question payload =
  match Question.parse ~bot_user_id:"333" payload with
  | Some Refuse -> true
  | Some (Defer _ | Show_modal _) | None -> false
;;

let test_message_document () =
  let payload = Yojson.Safe.from_string {|{
    "id":"99","channel_id":"222","author":{"id":"111"},"content":"",
    "flags":32768,"components":[
      {"type":17,"components":[
        {"type":9,"components":[{"type":10,"content":"본문 <@333>"}],
         "accessory":{"type":11,"description":"지도","media":{"url":"https://example.org/preview?secret"}}},
        {"type":24,"items":[{"label":"자료","components":[{"type":10,"content":"수치"}]}]},
        {"type":12,"items":[
          {"description":"분기별 실적","media":{"attachment_id":"1","url":"attachment://slide.png"}},
          {"spoiler":true,"description":"감춘 설명","media":{"attachment_id":"2","url":"attachment://hidden.png"}}]},
        {"type":1,"components":[{"type":2,"custom_id":"hidden_button","label":"버튼"}]}
      ]},{"type":17,"spoiler":true,"components":[{"type":10,"content":"비공개"}]},
      {"type":9876,"content":"unknown"}],
    "attachments":[
      {"id":"1","filename":"slide.png","description":"한 장","size":7,"url":"https://cdn.example/slide.png"},
      {"id":"2","filename":"hidden.png","description":"감춘 파일","size":7,"url":"https://cdn.example/hidden.png"},
      {"id":"3","filename":"extra.png","description":"연결 없음","size":7,"url":"https://cdn.example/extra.png"}]
  }|} in
  match S.decode_dispatch ~bot_user_id:(Some "333") ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { rich_content; raw_content; attachments; explicit_mentions_bot; resolved_mentions; _ }) ->
    check string "no authored command" "" raw_content;
    check bool "no command or ping from displayed data" false explicit_mentions_bot;
    check int "no structured mention" 0 (List.length resolved_mentions);
    check (list string) "only the displayed upload is eligible for download"
      [ "1" ] (List.map (fun file -> file.S.ia_id) attachments);
    check string "only visible components"
      "본문 <@333>\n\n지도\n\n#### 자료\n\n수치\n\n분기별 실적\n\n한 장\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]\n\n[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]"
      (Discord_message_body.append ~content:raw_content rich_content)
  | Ok _ | Error _ -> fail "component message was not decoded"
;;

let test_rich_byte_budget () =
  let file : S.inbound_attachment =
    { ia_id = "123"; ia_filename = "도표.png"; ia_size = Some 7; ia_content_type = None }
  in
  let files = "\n[file] 도표.png · 7 bytes" in
  let authored_content = "질문 <@123>" in
  let project ?(authored_content = authored_content) ?(attachments = [file]) max_bytes extra =
    let rich_content, _ = Discord_message_body.read
      (`Assoc [ "embeds", `List [ `Assoc [ "type", `String "rich"; "description", `String extra ] ] ])
    in
    S.inbound_body ~max_bytes ~authored_content ~rich_content ~attachments
  in
  let large = String.make 4096 'z' in
  let preview = authored_content ^ "\n\n서울\n[Discord rich content omitted]" in
  let bytes = String.length (preview ^ files) in
  for remaining = 0 to 3 do
    let limited = project (bytes + remaining) ("서울🎨" ^ large) in
    check string "stop before a split code point" preview limited.text;
    check string "the file line always fits" (preview ^ files) limited.content;
    check bool "partial display" true limited.rich_omitted
  done;
  let required = authored_content ^ files in
  let exact = String.length required in
  List.iter (fun budget ->
    let limited = project budget large in
    check string "no marker may displace required bytes" required limited.content;
    check bool "omission survives outside the text" true limited.rich_omitted)
    [exact - 1; exact; exact + 1];
  let small = project (exact + 2 + String.length "그림") "그림" in
  check string "an exact fit needs no marker" (authored_content ^ "\n\n그림" ^ files) small.content;
  check bool "complete display" false small.rich_omitted;
  let captionless = project ~authored_content:"" (String.length files - 1) large in
  check string "an upload needs no leading newline" (String.trim files) captionless.content;
  let only_display = project ~authored_content:"" ~attachments:[] 4096 ("글" ^ large) in
  check bool "a display-only message remains visible and bounded" true
    (String.length only_display.content <= 4096 &&
     String.starts_with ~prefix:"글" only_display.content &&
     String.ends_with ~suffix:"[Discord rich content omitted]" only_display.content)
;;

let test_unsupported_components () =
  let message = Yojson.Safe.from_string {|{
    "flags":32768,"components":[
      {"type":14},{"type":1,"components":[{"type":2,"label":"hidden"}]},
      {"type":4},{"type":18},{"type":19},{"type":21},{"type":22},{"type":23},
      {"type":25},{"type":26},
      {"type":17,"spoiler":true,"components":[{"type":987,"content":"secret"}]},
      {"type":17,"components":[{"type":987,"content":"<@333>","custom_id":"secret"}]},
      {"type":988,"spoiler":true,"content":"hidden"}
    ]}|}
  in
  let display, files = Discord_message_body.read message in
  check int "no file inferred" 0 (List.length files);
  check string "only the exposed unknown is reported, without its data"
    "[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]"
    (Discord_message_body.append ~content:"" display);
  let display, _, notes = Discord_message_body.read_quote message in
  check bool "the omission is not quoted as someone else's words" true
    (Discord_message_body.is_empty display);
  check (list string) "the host reports it separately"
    [ "[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]" ] notes
;;

let test_attachment_visibility () =
  let file id flags =
    let name = id ^ ".png" in
    `Assoc [ "id", `String id; "filename", `String name; "url", `String ("https://cdn.example/" ^ name)
           ; "description", `String ("caption " ^ id); "size", `Int 7; "flags", `Int flags ]
  in
  let read extra files =
    let payload = `Assoc ([ "id", `String "99"; "channel_id", `String "222"
                          ; "author", `Assoc [ "id", `String "111" ]; "content", `String ""
                          ; "attachments", `List files ] @ extra)
    in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { attachments; rich_content; _ }) ->
      Discord_message_body.append ~content:"" rich_content,
      List.map (fun attachment -> attachment.S.ia_id) attachments
    | Ok _ | Error _ -> fail "expected a message with attachments"
  in
  check (pair string (list string)) "a spoiler or a grid thumbnail is not a message attachment"
    ("caption 1\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]", ["1"])
    (read [] [file "1" 32; file "2" 40; file "3" 2; file "4" 10]);
  check (pair string (list string)) "a message of covered files alone is not an empty one"
    ("[스포일러로 가린 파일 2개는 읽지 않았습니다]", []) (read [] [file "1" 8; file "2" 8]);
  check (pair string (list string)) "duplicate entries cannot uncover a file"
    ("[스포일러로 가린 파일 1개는 읽지 않았습니다]", []) (read [] [file "1" 0; file "1" 8]);
  let components = Yojson.Safe.from_string {|[
    {"type":9,"components":[{"type":10,"content":"Map"}],
     "accessory":{"type":11,"media":{"attachment_id":"1"},"description":"city"}},
    {"type":24,"items":[{"label":"Plans","components":[{"type":13,"file":{"attachment_id":"2"}}]}]},
    {"type":17,"spoiler":true,"components":[{"type":13,"file":{"attachment_id":"3"}}]},
    {"type":13,"spoiler":true,"file":{"attachment_id":"4"}},
    {"type":12,"items":[{"media":{"attachment_id":"5"},"description":"hidden by attachment flags"}]},
    {"type":9,"components":[{"type":10,"content":"End"}],
     "accessory":{"type":11,"spoiler":true,"media":{"attachment_id":"6"},"description":"hidden thumbnail"}}
  ]|} in
  check (pair string (list string)) "V2 respects ancestry, file, thumbnail and attachment spoilers"
    ("Map\n\ncity\n\n#### Plans\n\nEnd\n\ncaption 1\n\ncaption 2\n\n[스포일러로 가린 파일 4개는 읽지 않았습니다]", ["1"; "2"])
    (read [ "flags", `Int Discord_message_body.components_v2; "components", components ]
       [file "1" 0; file "2" 0; file "3" 0; file "4" 0; file "5" 8; file "6" 0; file "7" 8]);
  let components = Yojson.Safe.from_string {|[
    {"type":17,"spoiler":true,"components":[
      {"type":10,"content":"hidden"},
      {"type":13,"spoiler":false,"file":{"attachment_id":"1"}},
      {"type":12,"items":[{"description":"hidden","media":{"attachment_id":"1"}}]}
    ]},
    {"type":13,"spoiler":"false","file":{"attachment_id":"2"}}
  ]|} in
  let v2 parts =
    read [ "flags", `Int Discord_message_body.components_v2; "components", parts ]
  in
  check (pair string (list string)) "a V2-only spoiler counts once and exposes no metadata"
    ("[스포일러로 가린 파일 1개는 읽지 않았습니다]", []) (v2 components [file "2" 0]);
  let visible = Yojson.Safe.from_string {|{"type":13,"file":{"attachment_id":"1"}}|} in
  check (pair string (list string)) "a file shown elsewhere is not unread"
    ("caption 1", ["1"])
    (v2 (`List (visible :: Yojson.Safe.Util.to_list components)) [file "1" 0])
;;

let test_component_uploads_without_top_level_files () =
  let payload = Yojson.Safe.from_string {|{
    "id":"99","channel_id":"222","author":{"id":"111"},"content":"",
    "flags":32768,"attachments":[],"components":[
      {"type":9,"components":[{"type":10,"content":"실적"}],
       "accessory":{"type":11,"media":{"attachment_id":"17","content_type":"image/png",
        "url":"https://cdn.discordapp.com/attachments/222/17/%EC%84%9C%EC%9A%B8.png?hm=private"},"description":"서울"}},
      {"type":12,"items":[{"media":{"attachment_id":"17","content_type":"image/png",
        "url":"https://cdn.discordapp.com/attachments/222/17/%EC%84%9C%EC%9A%B8.png?hm=another"}},
        {"media":{"url":"https://example.org/chart.png"},"description":"대전"},
        {"spoiler":true,"media":{"attachment_id":"18","url":"https://cdn.discordapp.com/attachments/222/18/b.png"},
          "description":"숨김"}]},
      {"type":24,"items":[{"label":"대화","components":[
        {"type":13,"name":"clip.ogg","size":345,"file":{"attachment_id":"19","content_type":"audio/ogg",
          "url":"https://cdn.discordapp.com/attachments/222/19/clip.ogg?ex=signed"}}
      ]}]}
    ]}|} in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { attachments; rich_content; _ }) ->
    let body = Discord_message_body.append ~content:"" rich_content in
    check string "visible alt text only"
      "실적\n\n서울\n\n대전\n\n#### 대화\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]" body;
    check (list (pair string (option int))) "only authenticated upload metadata, in display order"
      [ "17", None; "19", Some 345 ]
      (List.map (fun a -> a.S.ia_id, a.S.ia_size) attachments);
    check (list string) "decoded filenames, no URL or query"
      [ "서울.png"; "clip.ogg" ] (List.map (fun a -> a.S.ia_filename) attachments)
  | Ok _ -> fail "expected a message"
  | Error reason -> fail reason
;;

let test_shared_component_upload () =
  let media fields =
    `Assoc (("attachment_id", `String "17") ::
            ("url", `String "https://cdn.discordapp.com/attachments/222/17/plot.png") :: fields)
  in
  let gallery fields =
    `Assoc [ "type", `Int 12; "items", `List [ `Assoc [ "media", media fields ] ] ]
  in
  let file fields = `Assoc (("type", `Int 13) :: ("file", media []) :: fields) in
  let decode components =
    let payload = `Assoc [ "id", `String "99"; "channel_id", `String "222";
      "author", `Assoc [ "id", `String "111" ]; "content", `String "";
      "flags", `Int Discord_components.components_v2; "attachments", `List [];
      "components", `List components ] in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { attachments; _ }) ->
      List.map (fun a -> a.S.ia_id, a.S.ia_size, a.S.ia_content_type) attachments
    | Ok _ -> fail "expected a message"
    | Error reason -> fail reason
  in
  let png = "content_type", `String "image/png" and size = "size", `Int 68 in
  let image = gallery [png] and exact = file [size] in
  let check_files = check (list (triple string (option int) (option string))) in
  let expected = ["17", Some 68, Some "image/png"] in
  check_files "File supplies the size" expected (decode [image; exact]);
  check_files "gallery supplies the MIME type" expected (decode [exact; image]);
  check_files "different sizes" [] (decode [exact; file ["size", `Int 77]; image]);
  check_files "different MIME types" []
    (decode [image; gallery ["content_type", `String "image/jpeg"]; exact]);
  check_files "ambiguous size" [] (decode [image; file [size; size]; exact]);
  check_files "ambiguous MIME type" [] (decode [gallery [png; png]; exact])
;;

let test_component_upload_authority () =
  let file url = `Assoc [ "type", `Int 13; "file", `Assoc
    ["attachment_id", `String "44"; "url", `String url] ] in
  let url = "https://cdn.discordapp.com/attachments/222/44/file.mp3" in
  let listed = `Assoc [ "id", `String "44"; "filename", `String "file.mp3"; "url", `String url ] in
  let read ?(attachments = []) nodes =
    let _, files = Discord_message_body.read
      (`Assoc [ "channel_id", `String "222"; "flags", `Int Discord_components.components_v2;
                "attachments", `List attachments; "components", `List nodes ]) in
    List.length files
  in
  let hidden = `Assoc (("flags", `Int 8) :: Yojson.Safe.Util.to_assoc listed) in
  check int "component-only file" 1 (read [file url]);
  check int "cannot restore a hidden listing" 0 (read ~attachments:[hidden] [file url]);
  check int "duplicate listings cannot disambiguate visibility" 0
    (read ~attachments:[hidden; listed] [file url]);
  check int "conflicting declarations" 0 (read [file url; file (url ^ ".png")]);
  check int "a remote URL is not an attachment" 0 (read [file "https://example.org/name"]);
  check int "another attachment" 0
    (read [file "https://cdn.discordapp.com/attachments/222/45/file.mp3"]);
  check int "a different channel" 0
    (read [file "https://cdn.discordapp.com/attachments/333/44/file.mp3"]);
  check int "a hidden parent" 0
    (read [`Assoc [ "type", `Int 17; "spoiler", `Bool true; "components", `List [file url] ]])
;;

let test_embed_and_poll () =
  let render json =
    let rich_content, _ = Discord_message_body.read (Yojson.Safe.from_string json) in
    Discord_message_body.append ~content:"요약" rich_content
  in
  check string "authored media descriptions survive, link previews and URLs stay out"
    "요약\n\n문서\n\n그래프\n\n음성"
    (render {|{"embeds":[{"type":"rich","description":"문서",
      "image":{"url":"https://example.org","description":"그래프"},
      "audio":{"description":"음성"}},{"type":"link","description":"preview"}]}|});
  check string "preserve the table while ignoring previews and action URLs"
    "요약\n\n#### 표\n\n| 항목 | 값 |\n| --- | --- |\n| a\\|b | 001 |\n\n합계"
    (render {|{"embeds":[{"type":"rich","title":"표","fields":[{"name":"a|b","value":"001"}],
                "footer":{"text":"합계"},"url":"https://example.org/hidden"},
                {"type":"link","title":"자동 미리보기"}],"components":[{"type":10,"content":"no flag"}]}|});
  check string "nonsequential ids and zero votes after finalization"
    "요약\n\n점심\n\n| 선택지 | 최종 득표수 |\n| --- | --- |\n| A | 0 |\n| B | 12 |"
    (render {|{"poll":{"question":{"text":"점심"},"answers":[{"answer_id":6,"poll_media":{"text":"A"}},
               {"answer_id":4,"poll_media":{"text":"B"}}],
               "results":{"is_finalized":true,"answer_counts":[{"id":4,"count":12}]}}}|});
  check string "no invented tally before results"
    "요약\n\n| 선택지 |\n| --- |\n| 자료 |"
    (render {|{"poll":{"answers":[{"answer_id":9,"poll_media":{"text":"자료"}}]}}|})
;;

let test_overflow () =
  let open Yojson.Safe.Util in
  let labels = List.init 11 (fun i -> string_of_int (i + 1)) in
  let post = question ~free_text:true labels in
  let menu, write =
    match original_controls post with
    | [ first; _; _; menu; write ] ->
      check int "first button remains visible" 2 (member "type" first |> to_int);
      check bool "direct selection" true
        (Question.matches (submission (discord_payload post (press first)))
           ~multiple:false ~free_text:true ~labels);
      menu, write
    | _ -> fail "expected overflow and free writing"
  in
  check int "overflow" 25 (member "type" menu |> to_int);
  check int "separate write button" 2 (member "type" write |> to_int);
  let entries = member "groups" menu |> to_list |> List.hd |> member "components" |> to_list in
  check int "eight choices" 8 (List.length entries);
  let last = List.nth entries 7 in
  check int "menu action" 26 (member "type" last |> to_int);
  let answer = submission (discord_payload post (press last)) in
  check bool "menu action maps to the approved label" true
    (Question.matches answer ~multiple:false ~free_text:true ~labels);
  check bool "stale options rejected" false
    (Question.matches answer ~multiple:false ~free_text:true ~labels:(List.rev labels));
  let wrong_kind = `Assoc [ "component_type", `Int 2; "custom_id", member "custom_id" last ] in
  check bool "cannot claim it was a button" true (refused_question (discord_payload post wrong_kind));
  check int "no overflow beyond the limit" 13
    (List.length (original_controls (question ("more" :: "other" :: labels))))
;;

let test_question_dispatch () =
  let m = connected_with_policy ~policy:(S.User_only "999") ~bot_user_id:"333" in
  let post = question [ "가"; "나" ] in
  let payload = discord_payload post (press (List.nth (original_controls post) 1)) in
  let frame = dispatch_frame ~event_name:"INTERACTION_CREATE" ~payload ~seq:12 in
  let after, effects = S.step m ~now_mono:3.0 (S.Frame_received frame) in
  (match S.state after with
   | S.Connected { last_seq = Some 12; _ } -> ()
   | _ -> fail "interaction must advance the resume sequence");
  (match effects with
   | [ S.Respond_to_interaction delivery ] ->
     check bool "defer update without a callback secret" true
       (Discord_interaction.initial_body delivery = `Assoc [ "type", `Int 6 ])
   | _ -> fail "must not wait in message dispatch");
  let click = submission payload in
  check bool "original controls" true
    (Question.matches click ~multiple:false ~free_text:false ~labels:[ "가"; "나" ]);
  check bool "stale label" false
    (Question.matches click ~multiple:false ~free_text:false ~labels:[ "가"; "다" ]);
  check bool "different application" true
    (Option.is_none (Discord_interaction.receive ~application_id:"222" ~bot_user_id:"333" payload));
  let fake = discord_payload ~bot:"111" post (press (List.hd (original_controls post))) in
  check bool "other author" true (refused_question fake)
;;

let test_question_before_thread_dispatch () =
  let gateway = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"333" in
  let guild = guild_create_frame_with_threads ~threads:[ "887", "500"; "888", "600" ] ~seq:10 in
  let gateway, pending = S.step gateway ~now_mono:5.0 (S.Frame_received guild) in
  check bool "bulk thread registration is still queued" true (has_emit_threads_bulk_tracked pending);
  (* Do not run the queued effects. The interaction fiber can start first. *)
  let post = question [ "가"; "나" ] in
  let payload = discord_payload ~guild_id:"G1" post (press (List.hd (original_controls post))) in
  let frame = dispatch_frame ~event_name:"INTERACTION_CREATE" ~payload ~seq:11 in
  match S.step gateway ~now_mono:6.0 (S.Frame_received frame) with
  | _, [ S.Respond_to_interaction interaction ] ->
    check (option string) "interaction carries this thread's parent" (Some "600")
      (Discord_interaction.parent_channel_id interaction)
  | _ -> fail "expected the interaction before the dispatch queue drains"
;;

let test_question_multi () =
  let labels = [ "가"; "나"; "다" ] in
  let post = question ~multiple:true labels in
  let select values = discord_payload post (press ~values (List.hd (original_controls post))) in
  let valid values = Question.matches (submission (select values)) ~multiple:true ~free_text:false ~labels in
  check bool "two choices" true (valid [ "1"; "3" ]);
  check bool "a repeated choice" false (valid [ "1"; "1" ]);
  List.iter (fun values ->
    check bool "invalid selection" true (refused_question (select values)))
    [ []; [ "4" ]; [ "01" ] ]
;;

let test_question_text () =
  let post = question ~free_text:true [] in
  let click actor = discord_payload ~actor post (press (List.hd (original_controls post))) in
  let reply payload =
    Discord_interaction.receive ~application_id:"555" ~bot_user_id:"333" payload
    |> Option.get |> Discord_interaction.initial_body
  in
  let open Yojson.Safe.Util in
  let rejection = reply (click "124") in
  check int "private refusal" 64 (rejection |> member "data" |> member "flags" |> to_int);
  let opened = reply (click "123") in
  check int "modal first response" 9 (opened |> member "type" |> to_int);
  let modal = member "data" opened in
  let label = modal |> member "components" |> to_list |> List.hd in
  check int "label" 18 (label |> member "type" |> to_int);
  let input = member "component" label in
  let fill answer =
    let component = `Assoc [ "type", member "type" input; "custom_id", member "custom_id" input
                           ; "value", `String answer ] in
    discord_payload ~kind:5 post
      (`Assoc [ "custom_id", member "custom_id" modal
              ; "components", `List [ `Assoc [ "type", member "type" label; "component", component ] ] ])
  in
  check bool "blank submit refused" true (refused_question (fill " "));
  match (submission (fill "내일")).answer with
  | Written answer -> check string "text" "내일" answer
  | _ -> fail "missing modal input"
;;

let test_question_choice_named_like_write_button () =
  let write_label =
    question ~free_text:true [] |> original_controls |> List.hd
    |> Yojson.Safe.Util.member "label" |> Yojson.Safe.Util.to_string
  in
  let labels = [ write_label; "나중에" ] in
  let post = question ~free_text:true labels in
  match original_controls post with
  | [ menu; write ] ->
    let selected = submission (discord_payload post (press ~values:[ "1" ] menu)) in
    check bool "the identically named option can be chosen" true
      (Question.matches selected ~multiple:false ~free_text:true ~labels);
    (match Question.parse ~bot_user_id:"333" (discord_payload post (press write)) with
     | Some (Show_modal _) -> ()
     | Some (Refuse | Defer _) | None -> fail "the write button should still open a modal")
  | _ -> fail "the write button and choice must be separate controls"
;;

let test_v2_components () =
  let labels = List.init 26 string_of_int in
  let message = question labels in
  let fields = Question.fields message in
  check bool "V2 flag" true (List.assoc "flags" fields = `Int (1 lsl 15));
  check bool "no legacy content" false (List.mem_assoc "content" fields);
  check int "all choices" 26 (List.length (original_controls message));
  List.iter (fun row ->
    check bool "row capacity" true
      (Yojson.Safe.Util.(member "components" row |> to_list |> List.length) <= 5))
    (List.tl (Question.components message));
  let closed = Question.settled ~body:(Question.body message) ~notice:"저장됨" in
  check bool "text remains and buttons are gone" true
    (Yojson.Safe.Util.to_list (List.assoc "components" closed)
     |> List.for_all (fun x -> Yojson.Safe.Util.member "type" x = `Int 10));
  check bool "no silent drop for 26 multi choices" true
    (Option.is_none (Question.make ~ask_id:"ask1" ~opener:"123" ~body:"질문"
       ~multiple:true ~free_text:false ~labels))
;;

let test_question_settlement_text_limit () =
  let make body =
    Question.make ~ask_id:"ask1" ~opener:"123" ~body ~multiple:false
      ~free_text:true ~labels:[ "예"; "아니요" ]
  in
  let close body notice include_notice =
    let post = Option.get (make body) in
    let click = submission (discord_payload post (press (List.hd (original_controls post)))) in
    let fields = Question.settled ~body:click.body ~notice in
    let displays = if include_notice then [ body; notice ] else [ body ] in
    let contents =
      Yojson.Safe.Util.to_list (List.assoc "components" fields)
      |> List.map (fun item ->
           check bool "only text remains" true (Yojson.Safe.Util.member "type" item = `Int 10);
           Yojson.Safe.Util.(member "content" item |> to_string))
    in
    check bool "V2 flag retained" true (List.assoc "flags" fields = `Int Question.components_v2);
    check (list string) "full question, plus the notice only if it fits" displays contents;
    check bool "caller can choose a private notice" include_notice
      (Question.notice_fits ~body:click.body ~notice)
  in
  let body characters = String.make (characters - 1) 'x' ^ "문" in
  close (body 4000) "저장됨" false;
  close (body 3998) "저장됨" false;
  close (body 3997) "저장됨" true;
  close "질문" " " false;
  check bool "oversized question has no controls" true (Option.is_none (make (body 4001)))
;;

let suites =
  [ ( "question controls"
    , [ test_case "visible components independent of triggers" `Quick test_message_document
      ; test_case "rich content uses the remaining bytes" `Quick test_rich_byte_budget
      ; test_case "unsupported visible components get a notice" `Quick test_unsupported_components
      ; test_case "attachment visibility controls file IDs and captions" `Quick test_attachment_visibility
      ; test_case "component upload metadata" `Quick test_component_uploads_without_top_level_files
      ; test_case "gallery and File share an upload" `Quick test_shared_component_upload
      ; test_case "component upload authority" `Quick test_component_upload_authority
      ; test_case "embed fields and actual poll counts" `Quick test_embed_and_poll
      ; test_case "native overflow menu actions" `Quick test_overflow
      ; test_case "interaction is off the dispatch queue" `Quick test_question_dispatch
      ; test_case "thread parent before GUILD_CREATE dispatch drains" `Quick
            test_question_before_thread_dispatch
      ; test_case "validated multi select" `Quick test_question_multi
      ; test_case "label-based modal" `Quick test_question_text
      ; test_case "keep the write action distinct from a matching choice" `Quick
            test_question_choice_named_like_write_button
      ; test_case "component budget and edits" `Quick test_v2_components
      ; test_case "combined Text Display limit on settlement" `Quick
            test_question_settlement_text_limit
      ] )
  ]
