(* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5 (layer 5b):
   the turn downloads a Slack message's files when it starts and hands them
   on the way a dashboard upload arrives. *)

open Alcotest
open Masc
module Files = Keeper_slack_inbound_files
module Payload = Keeper_chat_operation_payload

let with_store f =
  let dir = Filename.temp_file "masc_slack_inbound_files_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree dir with Sys_error _ | Unix.Unix_error _ -> ())
    (fun () -> f (Attachment_store.create ~base_path:dir))

let tiny_png =
  Base64.decode_exn
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII="

let file ?name ?mimetype ?size file_id : Payload.slack_file =
  { file_id; name; mimetype; size }

let url id = "https://files.slack.com/files-pri/T123-" ^ id ^ "/download/f"

let failure_name = function
  | Files.Not_a_slack_turn -> "Not_a_slack_turn"
  | Files.Token_unavailable _ -> "Token_unavailable"
  | Files.Details_unavailable _ -> "Details_unavailable"
  | Files.No_download_url -> "No_download_url"
  | Files.Invalid_file -> "Invalid_file"
  | Files.Encrypted_document -> "Encrypted_document"
  | Files.Stored_format_conflict -> "Stored_format_conflict"
  | Files.Unreadable_format -> "Unreadable_format"
  | Files.No_preview_image -> "No_preview_image"
  | Files.Download_failed _ -> "Download_failed"
  | Files.Size_mismatch -> "Size_mismatch"
  | Files.Deadline_exceeded -> "Deadline_exceeded"
  | Files.Login_page -> "Login_page"
  | Files.Over_message_budget _ -> "Over_message_budget"
  | Files.Same_bytes_as earlier -> "Same_bytes_as " ^ earlier
  | Files.Not_stored _ -> "Not_stored"

let failures (loaded : Files.loaded) =
  List.map (fun ((file : Payload.slack_file), failure) -> file.file_id, failure_name failure)
    loaded.failures

let pair = pair string string

(* Answers each URL with the bytes and type the test names, and counts the
   requests. *)
let downloads answers =
  let requests = ref [] in
  let download ~token ~url ~max_bytes =
    requests := (token, url, max_bytes) :: !requests;
    match List.assoc_opt url answers with
    | Some (bytes, content_type) ->
      Ok ({ bytes; content_type } : Slack_rest_client.downloaded_file)
    | None -> Error (Files.Download_failed "http 404")
  in
  requests, download

(* Answers [files.info] for each ID the test names, and counts the requests. *)
let details answers =
  let requests = ref [] in
  let describe ~token ~file_id =
    requests := (token, file_id) :: !requests;
    match List.assoc_opt file_id answers with
    | Some described -> Ok described
    | None -> Error (Files.Details_unavailable "slack api: file_not_found")
  in
  requests, describe

let described ?name ?mimetype ?size ?url ?preview if_id : Slack_file_object.t =
  { if_id
  ; if_name = name
  ; if_mimetype = mimetype
  ; if_size = size
  ; if_permalink = None
  ; if_access = Some Slack_file_object.Visible
  ; if_url_private = url
  ; if_url_private_download = None
  ; if_preview_url = preview
  }

let describe_urls ids =
  snd (details (List.map (fun id -> id, described ~url:(url id) id) ids))

let resolve ?(token = Ok "xoxb-test") ?(describe = snd (details [])) ~download store files =
  Files.For_testing.resolve ~token:(fun () -> token) ~describe ~download ~store
    ~created_by:"U123" files

let test_inline_files_are_resolved_from_the_visible_message () =
  with_store @@ fun store ->
  let module S = Slack_gateway_state in
  let envelope = Yojson.Safe.from_string
    {|{"type":"events_api","envelope_id":"E1","payload":{"type":"event_callback",
       "team_id":"T1","event":{"type":"app_mention","channel":"C1","user":"U1","ts":"1.000100",
        "files":[{"id":"F1","name":"meeting.md","mimetype":"text/x-markdown"}],
        "blocks":[
          {"type":"container","title":{"type":"plain_text","text":"Decisions"},
           "icon":{"type":"image","slack_file":{"id":"F2","url_private":"not-authority"}},
           "child_blocks":[{"type":"section","accessory":{"type":"image","slack_file":{"id":"F2"}}}]},
          {"type":"layout","label":"Compare","rows":[{"items":[{"block":
             {"type":"context","elements":[{"type":"image","slack_file":{"id":"F3"}}]}}]}],
           "fallback":[{"type":"image","slack_file":{"id":"F4"}}]},
          {"type":"actions","elements":[{"type":"button","value":{"type":"image","slack_file":{"id":"F5"}}}]},
          {"type":"carousel","elements":[{"type":"card","hero_image":{"type":"image","slack_file":{"id":"F2"}}}]},
          {"type":"image","slack_file":{"id":"F6","url":"https://files.slack.com/private"}},
          {"type":"image","slack_file":{"id":"F7","id":"F8"}},
          {"type":"image","slack_file":{"id":"https://example.invalid/file"}}],
        "attachments":[{"blocks":[{"type":"image","slack_file":{"id":"F9"}}]}]}}}|} in
  let files =
    match S.parse_envelope ~bot_user_id:None envelope with
    | Ok { event = Some (App_mention { files; _ }); _ } -> List.map Files.slack_file_of_object files
    | Ok _ -> fail "expected an app mention with files"
    | Error reason -> fail reason
  in
  let ids = ["F1"; "F2"; "F3"; "F9"] in
  check (list string) "only visible ids in source order" ids
    (List.map (fun (f : Payload.slack_file) -> f.file_id) files);
  let asked, describe = details (List.map (fun id -> id, described ~url:(url id) id) ids) in
  let _, download = downloads
    [ url "F1", ("# notes", Some "text/markdown")
    ; url "F2", (tiny_png, Some "image/png")
    ; url "F3", (tiny_png, Some "image/png") ] in
  let loaded = resolve ~describe ~download store files in
  check (list string) "each distinct file resolved once via files.info" ids (List.rev_map snd !asked);
  check (list pair) "original filename and verified MIME"
    ["meeting.md", "text/markdown"; "F2", "image/png"]
    (List.map (fun (f : Keeper_chat_store.attachment) -> f.name, f.mime_type) loaded.files);
  check (list pair) "a duplicate and a missing file leave independent notices"
    ["F3", "Same_bytes_as F2"; "F9", "Download_failed"] (failures loaded)
;;

let test_only_verified_text_and_image_previews_are_kept () =
  with_store @@ fun store ->
  let inputs =
    [ "F1", "application/x-yaml; charset=UTF-8", "owner: 리나"
    ; "F2", "application/x-ndjson", "{\"i\":1}\n{\"i\":2}"
    ; "F3", "text/x-patch", "diff\000not text"
    ; "F4", "text/vtt", "<html>login page</html>"
    ; "F5", "image/heif", "valid text is not a preview"
    ; "F6", "text/javascript", "alert(1)"
    ; "F7", "image/png", "not a png" ] in
  let _, describe = details (List.map (fun (id,_,_) ->
    id, described ~url:(url id) ~preview:(url id) id) inputs) in
  let requests, download = downloads (List.map (fun (id,mime,bytes) ->
    url id, (bytes, Some mime)) inputs) in
  let loaded = resolve ~describe ~download store
    (List.map (fun (id,mimetype,_) -> file ~mimetype id) inputs) in
  check (list string) "text readers use canonical names" ["text/yaml"; "text/plain"]
    (List.map (fun (f : Keeper_chat_store.attachment) -> f.mime_type) loaded.files);
  check (list pair) "bad bytes, active content and fake preview refused"
    ["F3", "Unreadable_format"; "F4", "Unreadable_format"; "F5", "No_preview_image";
     "F6", "Unreadable_format"; "F7", "Unreadable_format"] (failures loaded);
  check bool "the active declaration was never fetched" false
    (List.exists (fun (_, value, _) -> value = url "F6") !requests);
  List.iter (fun (id, _, bytes) ->
    let sha256 = Agent_core_sha256.digest_string bytes in
    check bool ("no stored bytes for " ^ id) true
      (Attachment_store.get_meta_by_sha256 store ~sha256 = Ok None))
    (List.drop 2 inputs)
;;

let test_an_image_and_a_text_file_are_handed_on () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_png, Some "image/png")
      ; url "F2", ("# notes\nhello\n", Some "text/plain; charset=utf-8")
      ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~name:"shot.png" ~mimetype:"image/png" "F1"
      ; file ~name:"notes.md" ~mimetype:"text/plain" "F2"
      ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ image; text ] ->
     check bool "the image is an image" true (image.att_type = Attachment_store.Image);
     check string "the image keeps its name" "shot.png" image.name;
     check bool "the text is a document" true (text.att_type = Attachment_store.Document);
     (match
        Attachment_store.get_bytes_by_sha256 store
          ~sha256:(Result.get_ok (Attachment_store.parse_id image.id))
      with
      | Ok (Some bytes) -> check string "the stored bytes are the download" tiny_png bytes
      | Ok None | Error _ -> fail "the image is not in the store")
   | _ -> fail "expected an image and a document");
  match List.rev !requests with
  | [ (token, _, image_max); (_, _, text_max) ] ->
    check string "the app's bot token downloads" "xoxb-test" token;
    check int "an image is bounded by what the model takes"
      (Keeper_vision_tool.max_image_bytes ()) image_max;
    check int "text is bounded by the store" (Attachment_store.max_bytes ()) text_max
  | _ -> fail "expected two requests"

let test_files_the_turn_does_not_read_are_not_downloaded () =
  with_store @@ fun store ->
  let requests, download = downloads [] in
  let asked, describe = details [] in
  let loaded =
    resolve ~describe ~download store
      [ file ~name:"bundle.zip" ~mimetype:"application/zip" "F1"
      ; file ~name:"score.mid" ~mimetype:"audio/midi" "F2"
      ]
  in
  check (list pair) "each gets its reason"
    [ "F1", "Unreadable_format"; "F2", "Unreadable_format" ]
    (failures loaded);
  check int "no request was made" 0 (List.length !requests);
  check int "and files.info was not asked" 0 (List.length !asked)

(* A Slack Connect event carries the file's ID and nothing else. *)
(* An ID3-tagged MP3, and an MP4 whose brand names video. *)
let tiny_mp3 = "ID3\x03\x00\x00\x00\x00\x00\x00spoken words"

let tiny_mp4 =
  "\x00\x00\x00\x18ftypM4V \x00\x00\x00\x00M4V isom" ^ String.make 16 '\x00'

let test_attachment_names_belong_to_the_message () =
  with_store @@ fun store ->
  let _, download =
    downloads [ url "F1", (tiny_png, Some "image/png"); url "F2", (tiny_png, Some "image/png") ]
  in
  let describe = describe_urls [ "F1"; "F2" ] in
  let load id name =
    match (resolve ~describe ~download store [file ~name ~mimetype:"image/png" id]).files with
    | [file] -> file
    | _ -> fail "expected one retained file"
  in
  let first = load "F1" "prior.png" in
  let second = load "F2" "folder/다른이름.png" in
  check string "deduplicated backing bytes" first.id second.id;
  check string "the current name is independent of the first upload" "다른이름.png" second.name;
  (match (resolve ~describe ~download store [ file ~mimetype:"image/png" "F2" ]).files with
   | [ unnamed ] ->
     check string "no other upload's name on an unnamed Slack file" "F2" unnamed.name
   | _ -> fail "expected an unnamed Slack file");
  (match Keeper_multimodal_input.hydrate_attachments
           ~base_path:(Attachment_store.base_path store)
           ~readers:[]
           ~attachments:[ { first with name = "" } ] [] with
   | Ok [ dashboard ] -> check string "dashboard defaults to the upload name" "prior.png" dashboard.name
   | Ok _ | Error _ -> fail "expected a hydrated dashboard reference");
  let restore (saved : Keeper_chat_store.attachment) =
    let sha256 = Result.get_ok (Attachment_store.parse_id saved.id) in
    Keeper_chat_attachment.restore ~store ~keeper:"atlas" ~sha256 saved
  in
  check bool "replay keeps the same reference" true (restore second = Ok second);
  check bool "a different kind cannot be replayed" true
    (Result.is_error (restore { second with att_type = Attachment_store.Video }));
  check bool "a different size cannot be replayed" true
    (Result.is_error (restore { second with size = second.size + 1 }))
;;

let test_a_sound_and_a_video_are_handed_on () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_mp3, Some "audio/mpeg"); url "F2", (tiny_mp4, Some "video/mp4") ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~name:"memo.mp3" ~mimetype:"audio/mpeg" "F1"
      ; file ~name:"clip.mp4" ~mimetype:"video/mp4" "F2"
      ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ sound; video ] ->
     check bool "the sound is audio" true (sound.att_type = Attachment_store.Audio);
     check string "and keeps its name" "memo.mp3" sound.name;
     check bool "the video is a video" true (video.att_type = Attachment_store.Video)
   | _ -> fail "expected a sound and a video");
  match List.rev !requests with
  | [ (_, _, sound_max); (_, _, video_max) ] ->
    check int "a sound is bounded by the store" (Attachment_store.max_bytes ()) sound_max;
    check int "a video is bounded by the store's video limit"
      (Attachment_store.max_video_bytes ()) video_max
  | _ -> fail "expected two requests"

(* What the turn does with the loaded video: the same blocks a dashboard
   upload gets, where a video is a text reference and never inlined. *)
let test_a_video_reaches_the_model_as_a_reference () =
  with_store @@ fun store ->
  let _, download = downloads [ url "F1", (tiny_mp4, Some "video/mp4") ] in
  let loaded =
    resolve ~describe:(describe_urls [ "F1" ]) ~download store
      [ file ~name:"clip.mp4" ~mimetype:"video/mp4" "F1" ]
  in
  let blocks = Keeper_multimodal_input.normalize_user_blocks ~attachments:loaded.files [] in
  match
    Keeper_multimodal_input.to_agent_core_blocks
      ~base_path:(Attachment_store.base_path store)
      ~media_store:(Agent_core.History.Memory_store.create ())
      ~attachments:loaded.files blocks
  with
  | Error error -> fail (Keeper_multimodal_input.input_error_to_string error)
  | Ok [ Agent_core.Types.Text text ] ->
    check bool "the model reads a reference to the video" true
      (String.starts_with ~prefix:"[Video attachment: clip.mp4" text)
  | Ok _ -> fail "expected one text block"

let test_videos_are_read_after_the_other_files () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_mp4, Some "video/mp4"); url "F2", (tiny_png, Some "image/png") ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~name:"clip.mp4" ~mimetype:"video/mp4" "F1"
      ; file ~name:"photo.png" ~mimetype:"image/png" "F2"
      ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  check (list string) "the transcript retains upload order" ["clip.mp4"; "photo.png"]
    (List.map (fun (f : Keeper_chat_store.attachment) -> f.name) loaded.files);
  check (list string) "the picture is downloaded before the video"
    [ url "F2"; url "F1" ]
    (List.rev_map (fun (_, requested, _) -> requested) !requests)

let test_a_heic_picture_is_read_through_slack's_preview () =
  with_store @@ fun store ->
  let preview = "https://files.slack.com/files-tmb/T123-F1-abc/img_1024.jpg" in
  let requests, download = downloads [ preview, (tiny_png, Some "image/png") ] in
  let asked, describe =
    details [ "F1", described ~mimetype:"image/heic" ~url:(url "F1") ~preview "F1" ]
  in
  let loaded =
    resolve ~describe ~download store
      [ file ~name:"IMG_1.HEIC" ~mimetype:"image/heic" ~size:(50 * 1024 * 1024) "F1" ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ image ] ->
     check bool "the preview is an image" true (image.att_type = Attachment_store.Image);
     check string "named as the person named it" "IMG_1.HEIC" image.name
   | _ -> fail "expected the preview");
  check (list pair) "files.info is asked for the preview" [ "xoxb-test", "F1" ] !asked;
  match !requests with
  | [ (_, requested, max_bytes) ] ->
    check string "the preview is downloaded, not the HEIC file" preview requested;
    check int "within what the model takes" (Keeper_vision_tool.max_image_bytes ()) max_bytes
  | _ -> fail "expected one request"

let test_a_heic_picture_without_a_preview_is_named () =
  with_store @@ fun store ->
  let requests, download = downloads [] in
  let _, describe =
    details [ "F1", described ~mimetype:"image/heif" ~url:(url "F1") "F1" ]
  in
  let loaded =
    resolve ~describe ~download store
      [ file ~name:"IMG_2.HEIF" ~mimetype:"image/heif" "F1" ]
  in
  check (list pair) "the missing preview is named" [ "F1", "No_preview_image" ]
    (failures loaded);
  check int "nothing is downloaded" 0 (List.length !requests)

let test_a_withheld_file_is_read_through_files_info () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_png, Some "image/png"); url "F2", ("a,b\n1,2\n", Some "text/csv") ]
  in
  let asked, describe =
    details
      [ "F1", described ~name:"shot.png" ~mimetype:"image/png" ~url:(url "F1") "F1"
      ; "F2", described ~name:"t.csv" ~mimetype:"text/csv" ~url:(url "F2") "F2"
      ]
  in
  let loaded =
    resolve ~describe ~download store
      [ file "F1"; file ~name:"t.csv" ~mimetype:"text/csv" "F2" ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ image; _ ] ->
     check bool "the type files.info gave makes it an image" true
       (image.att_type = Attachment_store.Image);
     check string "and its name is kept" "shot.png" image.name
   | _ -> fail "expected both files");
  check (list pair) "every readable file resolves its URL through files.info"
    [ "xoxb-test", "F1"; "xoxb-test", "F2" ] (List.rev !asked);
  check int "both are downloaded" 2 (List.length !requests)

let test_files_info_must_name_the_requested_file () =
  with_store @@ fun store ->
  let requests, download = downloads [ url "OTHER", (tiny_png, Some "image/png") ] in
  let wrong = described ~mimetype:"image/png" ~url:(url "OTHER") ~preview:(url "OTHER") "OTHER" in
  let _, describe = details [ "F1", wrong; "F2", wrong ] in
  let loaded = resolve ~describe ~download store [ file "F1"; file ~mimetype:"image/heic" "F2" ] in
  check (list pair) "refuse both mismatches on their original IDs"
    [ "F1", "Details_unavailable"; "F2", "Details_unavailable" ] (failures loaded);
  check int "no original or preview request" 0 (List.length !requests);
  check int "no other file enters the turn" 0 (List.length loaded.files)

let test_positive_sizes_bind_the_original_download () =
  with_store @@ fun store ->
  let body = "still valid text" in
  let size = String.length body in
  let _, download =
    downloads (List.map (fun id -> url id, (body, Some "text/plain")) [ "F1"; "F2"; "F3"; "F4" ])
  in
  let _, describe =
    details [ "F1", described ~url:(url "F1") "F1"
            ; "F2", described ~size:(size - 1) ~url:(url "F2") "F2"
            ; "F3", described ~url:(url "F3") "F3"
            ; "F4", described ~url:(url "F4") "F4" ]
  in
  let loaded = resolve ~describe ~download store
    [ file ~size:(size + 1) "F1"; file "F2"; file ~size:(size + 1) "F3" ] in
  check (list pair) "direct, described and event-only size mismatches"
    [ "F1", "Size_mismatch"; "F2", "Size_mismatch"; "F3", "Size_mismatch" ] (failures loaded);
  let sha256 = Agent_core_sha256.digest_string body in
  check bool "mismatches leave no stored bytes" true
    (Attachment_store.get_bytes_by_sha256 store ~sha256 = Ok None);
  let unknown = resolve ~describe ~download store [ file ~size:0 "F4" ] in
  check int "zero is not a known positive size" 1 (List.length unknown.files)

let test_opaque_sidecar_is_not_model_input () =
  with_store @@ fun store ->
  let bytes = "ordinary text" in
  (match Attachment_store.put_opaque ~origin:Tool_capture ~created_by:"atlas"
           ~retention:(Ephemeral { keeper = "atlas" })
           store ~bytes with
   | Ok meta -> check bool "capture is opaque" true (Attachment_store.is_opaque_binary meta)
   | Error error -> fail (Attachment_store.put_error_to_string error));
  let _, download = downloads [ url "F1", (bytes, Some "text/plain") ] in
  let loaded = resolve ~describe:(describe_urls [ "F1" ]) ~download store [ file ~mimetype:"text/plain" "F1" ] in
  check (list pair) "conflicting retention is distinct from bad bytes" [ "F1", "Stored_format_conflict" ] (failures loaded);
  let sha256 = Agent_core_sha256.digest_string bytes in
  check bool "failed ingestion does not promote a private capture" true
    (Attachment_store.can_keeper_read store ~keeper:"other" ~sha256 = Ok false);
  check int "opaque sidecar cannot enter a document block" 0 (List.length loaded.files)

let test_files_info_decides_what_a_withheld_file_is () =
  with_store @@ fun store ->
  let requests, download = downloads [] in
  let maximum = Keeper_vision_tool.max_image_bytes () in
  let _, describe =
    details
      [ "F1", described ~name:"bundle.zip" ~mimetype:"application/zip" ~url:(url "F1") "F1"
      ; "F2", described ~mimetype:"image/png" ~size:(maximum + 1) ~url:(url "F2") "F2"
      ; "F3", described ~name:"shot.png" ~mimetype:"image/png" "F3"
      ]
  in
  let loaded = resolve ~describe ~download store [ file "F1"; file "F2"; file "F3"; file "F4" ] in
  check (list pair) "each gets its reason"
    [ "F1", "Unreadable_format"
    ; "F2", "Over_message_budget"
    ; "F3", "No_download_url"
    ; "F4", "Details_unavailable"
    ]
    (failures loaded);
  check (list (option string)) "a failure names the file as Slack described it"
    [ Some "bundle.zip"; None; Some "shot.png"; None ]
    (List.map (fun ((file : Payload.slack_file), _) -> file.name) loaded.failures);
  check int "none is downloaded" 0 (List.length !requests)

let test_a_login_page_is_not_the_file () =
  with_store @@ fun store ->
  let _, download =
    downloads [ url "F1", ("<!DOCTYPE html><html>sign in</html>", Some "text/html; charset=utf-8") ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1" ]) ~download store [ file ~name:"shot.png" ~mimetype:"image/png" "F1" ]
  in
  check (list pair) "the page is named" [ "F1", "Login_page" ] (failures loaded);
  check int "nothing is handed on" 0 (List.length loaded.files)

let test_opaque_bytes_are_judged_before_the_store_keeps_them () =
  with_store @@ fun store ->
  let _, download =
    downloads
      [ url "F1", ("plain words", Some "application/octet-stream")
      ; url "F2", ("\x00\x01\x02binary", Some "application/octet-stream")
      ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~name:"README" ~mimetype:"application/octet-stream" "F1"
      ; file ~name:"blob.bin" "F2"
      ]
  in
  (match loaded.files with
   | [ text ] -> check bool "UTF-8 text is a document" true (text.att_type = Attachment_store.Document)
   | _ -> fail "expected the text file");
  check (list pair) "binary bytes are refused by the store" [ "F2", "Unreadable_format" ]
    (failures loaded)

let test_diagnostics_stay_out_of_file_notices () =
  let private_detail = "internal-only-path" in
  List.iter (fun failure ->
      check bool "only a public reason" false
        (Astring.String.is_infix ~affix:private_detail (Files.reason failure)))
    [Files.Token_unavailable private_detail; Files.Details_unavailable private_detail;
     Files.Download_failed private_detail; Files.Not_stored private_detail]
;;

let test_no_token_reads_nothing () =
  with_store @@ fun store ->
  let requests, download = downloads [] in
  let loaded =
    resolve ~token:(Error "binding moved") ~download store
      [ file ~mimetype:"image/png" "F1"; file "F2" ]
  in
  check (list pair) "every file names the token"
    [ "F1", "Token_unavailable"; "F2", "Token_unavailable" ] (failures loaded);
  check int "no request was made" 0 (List.length !requests)

let test_the_same_bytes_twice_are_handed_on_once () =
  with_store @@ fun store ->
  let _, download =
    downloads [ url "F1", (tiny_png, Some "image/png"); url "F2", (tiny_png, Some "image/png") ]
  in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~name:"first.png" ~mimetype:"image/png" "F1"
      ; file ~name:"again.png" ~mimetype:"image/png" "F2"
      ]
  in
  (match loaded.files with
   | [ image ] -> check string "the first file's Slack name" "first.png" image.name
   | _ -> fail "expected one attachment");
  check (list pair) "the second names the first" [ "F2", "Same_bytes_as F1" ] (failures loaded)

let test_a_message's_images_share_one_budget () =
  with_store @@ fun store ->
  let requests, download = downloads [ url "F1", (tiny_png, Some "image/png") ] in
  let maximum = Keeper_vision_tool.max_image_bytes () in
  let loaded =
    resolve ~describe:(describe_urls [ "F1"; "F2" ]) ~download store
      [ file ~mimetype:"image/png" "F1"
      ; file ~mimetype:"image/png"
          ~size:(maximum - String.length tiny_png + 1)
          "F2"
      ]
  in
  check int "the first image is handed on" 1 (List.length loaded.files);
  check (list pair) "the second does not fit what is left" [ "F2", "Over_message_budget" ]
    (failures loaded);
  check int "and is not downloaded" 1 (List.length !requests)

let () =
  run "slack_inbound_files"
    [ ( "resolve"
      , [ test_case "visible Slack images share the file loader" `Quick
            test_inline_files_are_resolved_from_the_visible_message
        ; test_case "verified text types and preview storage" `Quick
            test_only_verified_text_and_image_previews_are_kept
        ; test_case "an image and a text file are handed on" `Quick
            test_an_image_and_a_text_file_are_handed_on
        ; test_case "files the turn does not read are not downloaded" `Quick
            test_files_the_turn_does_not_read_are_not_downloaded
        ; test_case "replayed file name and metadata" `Quick test_attachment_names_belong_to_the_message
        ; test_case "a sound and a video are handed on" `Quick
            test_a_sound_and_a_video_are_handed_on
        ; test_case "a video reaches the model as a reference" `Quick
            test_a_video_reaches_the_model_as_a_reference
        ; test_case "videos are read after the other files" `Quick
            test_videos_are_read_after_the_other_files
        ; test_case "a HEIC picture is read through Slack's preview" `Quick
            test_a_heic_picture_is_read_through_slack's_preview
        ; test_case "a HEIC picture without a preview is named" `Quick
            test_a_heic_picture_without_a_preview_is_named
        ; test_case "a withheld file is read through files.info" `Quick
            test_a_withheld_file_is_read_through_files_info
        ; test_case "original and preview identities" `Quick test_files_info_must_name_the_requested_file
        ; test_case "original sizes bind downloads" `Quick test_positive_sizes_bind_the_original_download
        ; test_case "opaque sidecars cannot replace documents" `Quick test_opaque_sidecar_is_not_model_input
        ; test_case "files.info decides what a withheld file is" `Quick
            test_files_info_decides_what_a_withheld_file_is
        ; test_case "a login page is not the file" `Quick test_a_login_page_is_not_the_file
        ; test_case "opaque bytes are judged before the store keeps them" `Quick
            test_opaque_bytes_are_judged_before_the_store_keeps_them
        ; test_case "file notices omit internal detail" `Quick test_diagnostics_stay_out_of_file_notices
        ; test_case "no token reads nothing" `Quick test_no_token_reads_nothing
        ; test_case "the same bytes twice are handed on once" `Quick
            test_the_same_bytes_twice_are_handed_on_once
        ; test_case "a message's images share one budget" `Quick
            test_a_message's_images_share_one_budget
        ] )
    ]
