(* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5 (layer 5b):
   the turn downloads a Slack message's files when it starts and hands them
   on the way a dashboard upload arrives. *)

open Alcotest
open Masc
module Files = Server_slack_inbound_files
module Payload = Keeper_chat_operation_payload

let with_store f =
  let dir = Filename.temp_file "masc_slack_inbound_files_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let rec remove path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  Fun.protect
    ~finally:(fun () -> try remove dir with Sys_error _ | Unix.Unix_error _ -> ())
    (fun () -> f (Attachment_store.create ~base_path:dir))

let tiny_png =
  Base64.decode_exn
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII="

let file ?name ?mimetype ?size ?url file_id : Payload.slack_file =
  { file_id; name; mimetype; size; url }

let url id = "https://files.slack.com/files-pri/T123-" ^ id ^ "/download/f"

let failure_name = function
  | Files.Not_a_slack_turn -> "Not_a_slack_turn"
  | Files.Token_unavailable _ -> "Token_unavailable"
  | Files.Details_unavailable _ -> "Details_unavailable"
  | Files.No_download_url -> "No_download_url"
  | Files.Unreadable_format -> "Unreadable_format"
  | Files.Download_failed _ -> "Download_failed"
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

let described ?name ?mimetype ?size ?url if_id : Slack_file_object.t =
  { if_id
  ; if_name = name
  ; if_mimetype = mimetype
  ; if_size = size
  ; if_permalink = None
  ; if_access = Some Slack_file_object.Visible
  ; if_url_private = url
  ; if_url_private_download = None
  }

let resolve ?(token = Ok "xoxb-test") ?(describe = snd (details [])) ~download store files =
  Files.For_testing.resolve ~token:(fun () -> token) ~describe ~download ~store
    ~created_by:"U123" files

let test_an_image_and_a_text_file_are_handed_on () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_png, Some "image/png")
      ; url "F2", ("# notes\nhello\n", Some "text/plain; charset=utf-8")
      ]
  in
  let loaded =
    resolve ~download store
      [ file ~name:"shot.png" ~mimetype:"image/png" ~url:(url "F1") "F1"
      ; file ~name:"notes.md" ~mimetype:"text/plain" ~url:(url "F2") "F2"
      ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ image; text ] ->
     check bool "the image is an image" true (image.att_type = Attachment_store.Image);
     check string "the image keeps its name" "shot.png" image.name;
     check bool "the text is a document" true (text.att_type = Attachment_store.Document);
     (match Attachment_store.get_bytes store ~id:image.id with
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
      [ file ~name:"bundle.zip" ~mimetype:"application/zip" ~url:(url "F1") "F1"
      ; file ~name:"talk.mp3" ~mimetype:"audio/mpeg" "F2"
      ]
  in
  check (list pair) "each gets its reason"
    [ "F1", "Unreadable_format"; "F2", "Unreadable_format" ]
    (failures loaded);
  check int "no request was made" 0 (List.length !requests);
  check int "and files.info was not asked" 0 (List.length !asked)

(* A Slack Connect event carries the file's ID and nothing else. *)
let test_a_withheld_file_is_read_through_files_info () =
  with_store @@ fun store ->
  let requests, download =
    downloads
      [ url "F1", (tiny_png, Some "image/png"); url "F2", ("a,b\n1,2\n", Some "text/csv") ]
  in
  let asked, describe =
    details [ "F1", described ~name:"shot.png" ~mimetype:"image/png" ~url:(url "F1") "F1" ]
  in
  let loaded =
    resolve ~describe ~download store
      [ file "F1"; file ~name:"t.csv" ~mimetype:"text/csv" ~url:(url "F2") "F2" ]
  in
  check (list pair) "nothing failed" [] (failures loaded);
  (match loaded.files with
   | [ image; _ ] ->
     check bool "the type files.info gave makes it an image" true
       (image.att_type = Attachment_store.Image);
     check string "and its name is kept" "shot.png" image.name
   | _ -> fail "expected both files");
  check (list pair) "only the file with no URL is asked about" [ "xoxb-test", "F1" ] !asked;
  check int "both are downloaded" 2 (List.length !requests)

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
    resolve ~download store [ file ~name:"shot.png" ~mimetype:"image/png" ~url:(url "F1") "F1" ]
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
    resolve ~download store
      [ file ~name:"README" ~mimetype:"application/octet-stream" ~url:(url "F1") "F1"
      ; file ~name:"blob.bin" ~url:(url "F2") "F2"
      ]
  in
  (match loaded.files with
   | [ text ] -> check bool "UTF-8 text is a document" true (text.att_type = Attachment_store.Document)
   | _ -> fail "expected the text file");
  check (list pair) "binary bytes are refused by the store" [ "F2", "Not_stored" ]
    (failures loaded)

let test_no_token_reads_nothing () =
  with_store @@ fun store ->
  let requests, download = downloads [] in
  let loaded =
    resolve ~token:(Error "binding moved") ~download store
      [ file ~mimetype:"image/png" ~url:(url "F1") "F1"; file ~url:(url "F2") "F2" ]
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
    resolve ~download store
      [ file ~name:"first.png" ~mimetype:"image/png" ~url:(url "F1") "F1"
      ; file ~name:"again.png" ~mimetype:"image/png" ~url:(url "F2") "F2"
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
    resolve ~download store
      [ file ~mimetype:"image/png" ~url:(url "F1") "F1"
      ; file ~mimetype:"image/png"
          ~size:(maximum - String.length tiny_png + 1)
          ~url:(url "F2") "F2"
      ]
  in
  check int "the first image is handed on" 1 (List.length loaded.files);
  check (list pair) "the second does not fit what is left" [ "F2", "Over_message_budget" ]
    (failures loaded);
  check int "and is not downloaded" 1 (List.length !requests)

let () =
  run "slack_inbound_files"
    [ ( "resolve"
      , [ test_case "an image and a text file are handed on" `Quick
            test_an_image_and_a_text_file_are_handed_on
        ; test_case "files the turn does not read are not downloaded" `Quick
            test_files_the_turn_does_not_read_are_not_downloaded
        ; test_case "a withheld file is read through files.info" `Quick
            test_a_withheld_file_is_read_through_files_info
        ; test_case "files.info decides what a withheld file is" `Quick
            test_files_info_decides_what_a_withheld_file_is
        ; test_case "a login page is not the file" `Quick test_a_login_page_is_not_the_file
        ; test_case "opaque bytes are judged before the store keeps them" `Quick
            test_opaque_bytes_are_judged_before_the_store_keeps_them
        ; test_case "no token reads nothing" `Quick test_no_token_reads_nothing
        ; test_case "the same bytes twice are handed on once" `Quick
            test_the_same_bytes_twice_are_handed_on_once
        ; test_case "a message's images share one budget" `Quick
            test_a_message's_images_share_one_budget
        ] )
    ]
