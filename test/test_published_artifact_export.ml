(* From the request for a file to the file: what the renderer is given and what
   the reader is told. The container is replaced; its programs have their own
   tests. *)

module A = Masc.Published_artifact
module S = Masc.Published_artifact_store
module R = Masc.Document_renderer
module Routes = Server_routes_http_routes_published_artifacts

let png =
  "\137PNG\r\n\026\n\000\000\000\rIHDR\000\000\000\001\000\000\000\001\008\002\000\000\000\144wS\222"
;;

let pdf = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

let with_base f =
  let base = Filename.temp_dir "published_artifact_export" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

let publish ~base_path ?(title = "12월 보고") format content =
  let json =
    `Assoc
      [ "title", `String title
      ; "summary", `String "요약"
      ; "format", `String format
      ; "content", `String content
      ]
  in
  match A.request_of_json json with
  | Error message -> Alcotest.fail message
  | Ok request ->
    (match S.publish ~base_path ~author:"tester" request with
     | Ok (artifact, _) -> artifact.A.id
     | Error error -> Alcotest.fail (S.error_message error))
;;

let store_picture ~base_path =
  match
    Masc.Keeper_chat_media_store.persist_result ~base_dir:base_path ~media_type:"image/png" ~data:png
  with
  | Ok (sha256, url) -> Agent_core_sha256.to_hex sha256, url
  | Error message -> Alcotest.fail message
;;

(* A renderer that answers with [reply] and keeps what it was asked. *)
let renderer reply =
  let asked = ref [] in
  let runner : R.runner =
    { resolve_renderer =
        (fun () ->
          Ok
            { R.runtime = Masc.Lane_addon_types.Docker
            ; image_digest = "sha256:" ^ String.make 64 '3'
            ; revision = "1"
            })
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op ~stdin ->
          asked := (R.worker_command op, stdin) :: !asked;
          reply)
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  runner, asked
;;

let reply_file ~token ~name bytes =
  let manifest =
    Printf.sprintf {|{"format":"%s","filename":"%s","bytes":%d}|} token name (String.length bytes)
  in
  match Masc.Document_renderer_tar.create_tar [ "manifest.json", manifest; name, bytes ] with
  | Ok stdout -> R.Reply_tar { stdout; stderr = "" }
  | Error message -> Alcotest.fail message
;;

let export ?(actor = Some "reader") ~runner ~base_path target =
  let request = Httpun.Request.create `GET ("/api/v1/published-artifact-exports/" ^ target) in
  Routes.export ~runner ~host_detail:Routes.Withheld ~base_path ~actor ~request ()
;;

let check_refused name (status, code) = function
  | Routes.Export_refused response ->
    Alcotest.(check int) (name ^ ": status") status (Httpun.Status.to_code response.Routes.status);
    let text = Yojson.Safe.to_string response.json in
    Alcotest.(check bool) (name ^ ": " ^ code) true (String_util.contains_substring text code)
  | Routes.Export_private -> Alcotest.fail (name ^ ": answered as private")
  | Routes.Exported _ -> Alcotest.fail (name ^ ": exported")
;;

let media_entry digest = "media/" ^ digest ^ "."

let input_of asked =
  match !asked with
  | [ (_, input) ] -> input
  | _ -> Alcotest.fail "the renderer was not asked exactly once"
;;

let test_a_page_and_its_pictures_reach_the_renderer () =
  with_base (fun base_path ->
    let digest, url = store_picture ~base_path in
    let missing = String.make 64 'c' in
    let id =
      publish ~base_path ~title:"12월/운영 보고" "html"
        (Printf.sprintf
           "<!doctype html><h1>보고</h1><img src=\"%s\"><img src=\"/api/v1/media/%s\">" url missing)
    in
    let runner, asked = renderer (reply_file ~token:"pdf" ~name:"export.pdf" pdf) in
    (match export ~runner ~base_path (id ^ "?format=pdf") with
     | Routes.Exported { filename; content_type; bytes } ->
       Alcotest.(check string) "the renderer's file" pdf bytes;
       Alcotest.(check string) "content type" "application/pdf" content_type;
       Alcotest.(check string) "a name with no path in it" "12월-운영 보고-r1.pdf" filename
     | Routes.Export_private | Routes.Export_refused _ -> Alcotest.fail "the page was not exported");
    match !asked with
    | [ (command, input) ] ->
      Alcotest.(check (list string)) "worker command" [ "export-page"; "pdf" ] command;
      Alcotest.(check bool) "the stored picture is sent" true
        (String_util.contains_substring input (media_entry digest ^ "png"));
      Alcotest.(check bool) "a picture nobody stored is left out" false
        (String_util.contains_substring input (media_entry missing));
      Alcotest.(check bool) "with the styles a shared link shows" true
        (String_util.contains_substring input "data-masc-artifact-foundation")
    | _ -> Alcotest.fail "the renderer was not asked exactly once")
;;

(* An ephemeral attachment is open only to those its Keeper answers to, also
   when somebody else may read the artifact that names it. *)
let test_a_picture_the_reader_may_not_open_is_left_out () =
  with_base (fun base_path ->
    let meta =
      match
        Attachment_store.put (Attachment_store.create ~base_path) ~bytes:png
          ~origin:Attachment_store.User_upload ~created_by:"other"
          ~retention:(Attachment_store.Ephemeral { keeper = "other" })
      with
      | Ok meta -> meta
      | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
    in
    let digest = Agent_core_sha256.to_hex meta.Attachment_store.sha256 in
    let html = Printf.sprintf "<!doctype html><p>글</p><img src=\"/api/v1/attachments/%s\">" meta.Attachment_store.id in
    let id = publish ~base_path "html" html in
    let runner, asked = renderer (reply_file ~token:"pdf" ~name:"export.pdf" pdf) in
    (match export ~runner ~base_path (id ^ "?format=pdf") with
     | Routes.Exported _ -> ()
     | Routes.Export_private | Routes.Export_refused _ -> Alcotest.fail "the page was not exported");
    Alcotest.(check bool) "no caller holds the picture" false
      (String_util.contains_substring (input_of asked) (media_entry digest));
    let sent ~allowed =
      let runner, asked = renderer (reply_file ~token:"pdf" ~name:"export.pdf" pdf) in
      match
        Server_published_artifact_export.export ~runner ~may_read:(fun _ _ -> Ok allowed) ~base_path
          ~format:(Page_export_format.Document Export_format.Pdf)
          ~page:(fun () ->
            Ok { Server_published_artifact_export.html; media_refs = [ meta.Attachment_store.sha256 ] })
          ()
      with
      | Ok _ -> String_util.contains_substring (input_of asked) (media_entry digest)
      | Error _ -> Alcotest.fail "the page was not exported"
    in
    Alcotest.(check (pair bool bool)) "sent only to one who may open it" (true, false)
      (sent ~allowed:true, sent ~allowed:false))
;;

(* Two readers ask while one conversion runs at a time. *)
let test_a_reader_waits_with_one_request_that_reads_in_its_turn () =
  with_base (fun base_path ->
    let digest = Agent_core_sha256.(digest_string png |> to_hex) in
    let id =
      publish ~base_path "html"
        (Printf.sprintf "<!doctype html><p>글</p><img src=\"/api/v1/media/%s\">" digest)
    in
    let reply = reply_file ~token:"pdf" ~name:"export.pdf" pdf in
    let first_runs, first_started = Eio.Promise.create () in
    let first_may_end, let_first_end = Eio.Promise.create () in
    let slow, _ = renderer reply in
    let slow =
      { slow with
        R.run =
          (fun ~renderer:_ ~base_path:_ ~op:_ ~stdin:_ ->
            Eio.Promise.resolve first_started ();
            Eio.Promise.await first_may_end;
            reply)
      }
    in
    let next, asked = renderer reply in
    let next_waits, next_asked_for_a_turn = Eio.Promise.create () in
    let next =
      { next with
        R.resolve_renderer =
          (fun () ->
            Eio.Promise.resolve next_asked_for_a_turn ();
            next.R.resolve_renderer ())
      }
    in
    let target = id ^ "?format=pdf" in
    let exported name actor runner =
      match export ~actor:(Some actor) ~runner ~base_path target with
      | Routes.Exported _ -> ()
      | Routes.Export_private | Routes.Export_refused _ -> Alcotest.fail (name ^ " got no file")
    in
    let idle, idle_asked = renderer reply in
    let check_one_at_a_time name actor =
      check_refused name (429, "artifact_export_in_progress")
        (export ~actor:(Some actor) ~runner:idle ~base_path target)
    in
    Eio.Fiber.all
      [ (fun () -> exported "the first reader" "first" slow)
      ; (fun () -> Eio.Promise.await first_runs; exported "the second reader" "second" next)
      ; (fun () ->
          Eio.Promise.await next_waits;
          check_one_at_a_time "asking again while one's file is made" "first";
          check_one_at_a_time "asking again while one waits" "second";
          Alcotest.(check int) "a refused request starts nothing" 0 (List.length !idle_asked);
          let stored, _ = store_picture ~base_path in
          Alcotest.(check string) "the picture the page names" digest stored;
          Eio.Promise.resolve let_first_end ())
      ];
    Alcotest.(check bool) "a picture stored during the wait is in the document" true
      (String_util.contains_substring (input_of asked) (media_entry digest));
    exported "the first reader, asking again after the answer" "first" idle)
;;

let test_an_input_over_the_limit_starts_no_container () =
  with_base (fun base_path ->
    let runner, asked = renderer (R.Reply_unavailable R.Timed_out) in
    let html = String.make (R.page_input_max_bytes + 1) ' ' in
    (match
       Server_published_artifact_export.export ~runner ~may_read:(fun _ _ -> Ok true) ~base_path
         ~format:Page_export_format.Html
         ~page:(fun () -> Ok { Server_published_artifact_export.html; media_refs = [] })
         ()
     with
     | Error Server_published_artifact_export.Input_too_large -> ()
     | Ok _
     | Error
         ( Server_published_artifact_export.No_table
         | Server_published_artifact_export.Input_unavailable
         | Server_published_artifact_export.Refused _
         | Server_published_artifact_export.Unavailable _ ) ->
       Alcotest.fail "a page over the limit was accepted");
    Alcotest.(check int) "the renderer was never asked" 0 (List.length !asked))
;;

let test_an_older_markdown_revision_is_exported () =
  with_base (fun base_path ->
    let id = publish ~base_path "markdown" "# 처음 글" in
    let update =
      `Assoc
        [ "id", `String id; "expected_revision", `Int 1; "title", `String "12월 보고"
        ; "summary", `String "요약"; "format", `String "markdown"; "content", `String "# 고친 글" ]
    in
    (match A.request_of_json update with
     | Error message -> Alcotest.fail message
     | Ok request ->
       (match S.publish ~base_path ~author:"tester" request with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (S.error_message error)));
    let runner, asked = renderer (reply_file ~token:"html" ~name:"export.html" "<h1>처음 글</h1>") in
    (match export ~runner ~base_path (id ^ "?format=html&revision=1") with
     | Routes.Exported { filename; _ } ->
       Alcotest.(check string) "the revision is in the name" "12월 보고-r1.html" filename
     | Routes.Export_private | Routes.Export_refused _ -> Alcotest.fail "revision 1 was not exported");
    match !asked with
    | [ (_, input) ] ->
      Alcotest.(check bool) "the first text" true (String_util.contains_substring input "처음 글");
      Alcotest.(check bool) "not the second" false (String_util.contains_substring input "고친 글")
    | _ -> Alcotest.fail "the renderer was not asked exactly once")
;;

let test_requests_that_start_no_container () =
  with_base (fun base_path ->
    let id = publish ~base_path "html" "<!doctype html><p>표가 없는 글</p>" in
    let runner, asked = renderer (R.Reply_unavailable R.Timed_out) in
    let export ?actor target = export ?actor ~runner ~base_path target in
    check_refused "no format" (400, "format is required") (export id);
    check_refused "unknown format" (400, "format must be one of") (export (id ^ "?format=rtf"));
    check_refused "no table for a workbook" (422, "no_table") (export (id ^ "?format=xlsx"));
    check_refused "unknown artifact" (404, "not_found")
      (export ("artifact-" ^ String.make 32 'f' ^ "?format=pdf"));
    (match S.set_shared ~base_path ~id ~shared:true with
     | Ok _ -> ()
     | Error error -> Alcotest.fail (S.error_message error));
    (match export ~actor:None (id ^ "?format=pdf") with
     | Routes.Export_private -> ()
     | Routes.Export_refused _ | Routes.Exported _ ->
       Alcotest.fail "an anonymous reader of a shared link started an export");
    Alcotest.(check int) "the renderer was never asked" 0 (List.length !asked))
;;

let test_a_page_with_scripts_is_not_saved_as_html () =
  with_base (fun base_path ->
    let id =
      publish ~base_path "html_with_scripts"
        "<!doctype html><p>움직이는 글</p><script>run()</script>"
    in
    let runner, asked = renderer (reply_file ~token:"pdf" ~name:"export.pdf" pdf) in
    check_refused "html" (400, "invalid_artifact_request")
      (export ~runner ~base_path (id ^ "?format=html"));
    Alcotest.(check int) "the renderer was not asked" 0 (List.length !asked);
    match export ~runner ~base_path (id ^ "?format=pdf") with
    | Routes.Exported { filename; _ } ->
      Alcotest.(check string) "other files are made" "12월 보고-r1.pdf" filename
    | Routes.Export_private | Routes.Export_refused _ -> Alcotest.fail "the PDF was not made")
;;

let test_renderer_failures_keep_the_host_to_themselves () =
  with_base (fun base_path ->
    let id = publish ~base_path "html" "<!doctype html><p>글</p>" in
    let answer reply =
      let runner, _ = renderer reply in
      export ~runner ~base_path (id ^ "?format=hwp")
    in
    let secret = "/private/host/path" in
    let check name expected reply =
      let answered = answer reply in
      check_refused name expected answered;
      match answered with
      | Routes.Export_refused response ->
        Alcotest.(check bool) (name ^ ": host detail withheld") false
          (String_util.contains_substring (Yojson.Safe.to_string response.Routes.json) secret)
      | Routes.Export_private | Routes.Exported _ -> ()
    in
    check "conversion refused" (422, "document_refused")
      (R.Reply_refused (R.Corrupt { evidence = secret }));
    check "renderer could not start" (503, "renderer_unavailable")
      (R.Reply_unavailable (R.Spawn_failed secret));
    check "renderer not installed" (503, "masc document-renderer-setup")
      (R.Reply_unavailable R.Image_missing);
    check "a file of another format" (503, "renderer_unavailable")
      (reply_file ~token:"hwp" ~name:"export.hwp" pdf))
;;

let () =
  Eio_main.run (fun _ ->
    Alcotest.run
      "published artifact export"
      [ ( "export"
        , [ Alcotest.test_case "a page and its pictures reach the renderer" `Quick
              test_a_page_and_its_pictures_reach_the_renderer
          ; Alcotest.test_case "a picture the reader may not open is left out" `Quick
              test_a_picture_the_reader_may_not_open_is_left_out
          ; Alcotest.test_case "a reader waits with one request that reads in its turn" `Quick
              test_a_reader_waits_with_one_request_that_reads_in_its_turn
          ; Alcotest.test_case "an input over the limit starts no container" `Quick
              test_an_input_over_the_limit_starts_no_container
          ; Alcotest.test_case "an older Markdown revision is exported" `Quick
              test_an_older_markdown_revision_is_exported
          ; Alcotest.test_case "requests that start no container" `Quick
              test_requests_that_start_no_container
          ; Alcotest.test_case "a page with scripts is not saved as html" `Quick
              test_a_page_with_scripts_is_not_saved_as_html
          ; Alcotest.test_case "renderer failures keep the host to themselves" `Quick
              test_renderer_failures_keep_the_host_to_themselves
          ] )
      ])
;;
