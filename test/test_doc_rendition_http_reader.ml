(** Integration tests for:
    - [Server_routes_http_routes_attachments] document rendition routes:
      [GET /api/v1/attachments/<id>/rendition],
      [GET /api/v1/attachments/<id>/pages/<n>],
      [GET /api/v1/attachments/<id>/rendition.pdf],
      [GET /api/v1/attachments/<id>/text]
      (RFC workspace-documents-arrive-as-pages-and-text §3.4)
    - [Keeper_media_reading.production_readers_with_runner]
      [builtin.document_text] across the 8 non-PDF document formats and
      renderer-revision identity binding (RFC §3.5) *)

open Alcotest
open Masc
module Att = Attachment_store
module DR = Document_renderer
module Tar = Document_renderer_tar
module Routes = Server_routes_http_routes_attachments
module Reading = Keeper_media_reading

let () = Server_startup_state.mark_state_ready ()

let sha256_hex s = Agent_core_sha256.hex s

let ok_or_fail ~context = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" context msg
;;

let with_temp_base_path f =
  let dir = Filename.temp_file "masc_doc_rendition_http_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect
    ~finally:(fun () ->
      try Fs_compat.remove_tree dir with
      | Sys_error _ | Unix.Unix_error _ -> ())
    (fun () -> f dir)
;;

let make_png ~width ~height ~seed =
  let rgb =
    String.init (width * height * 3) (fun i -> Char.chr ((i + seed) land 0xff))
  in
  ok_or_fail ~context:"Rgb_png.encode" (Rgb_png.encode ~width ~height ~rgb)
;;

let make_zip members =
  let add archive (path, stored, data) =
    let file =
      ok_or_fail
        ~context:"zipc file"
        (if stored
         then Zipc.File.stored_of_binary_string data
         else Zipc.File.deflate_of_binary_string data)
    in
    Zipc.add
      (ok_or_fail ~context:"zipc member" (Zipc.Member.make ~path (Zipc.Member.File file)))
      archive
  in
  ok_or_fail ~context:"zipc to_binary" (Zipc.to_binary_string (List.fold_left add Zipc.empty members))
;;

let sample_pdf_bytes = "%PDF-1.4\n1 0 obj<<>>endobj\n%%EOF\n"

let sample_docx_bytes =
  let rels =
    {|<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>|}
  in
  let types =
    {|<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>|}
  in
  make_zip
    [ "[Content_Types].xml", false, types
    ; "_rels/.rels", false, rels
    ; "word/document.xml", false, "<w:document/>"
    ]
;;

let sample_hwpx_bytes =
  make_zip
    [ "mimetype", true, "application/hwp+zip"
    ; "version.xml", false, "<version/>"
    ; "Contents/content.hpf", false, "<package/>"
    ; "Contents/header.xml", false, "<head/>"
    ; "Contents/section0.xml", false, "<sec/>"
    ]
;;

let make_renderer ~digest_seed ~revision : DR.renderer =
  { runtime = Lane_addon_types.Docker
  ; image_digest = "sha256:" ^ sha256_hex digest_seed
  ; revision
  }
;;

let put_attachment ~base_path ?filename ~bytes () =
  let store = Att.create ~base_path in
  match
    Att.put
      ?filename
      ~origin:Att.User_upload
      ~created_by:"test-operator"
      ~retention:Att.Durable
      store
      ~bytes
  with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("Att.put failed: " ^ Att.put_error_to_string err)
;;

let dispatch_subpath
      ~base_path
      ~runner
      ?(may_read = fun _ _ -> Ok true)
      ?(extra_headers = [])
      ?(headers = [])
      ~path
      ()
  =
  Eio_main.run (fun _env ->
    let output = Buffer.create 1024 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Routes.serve_get_subpath_with_runner
          ~runner
          ~may_read
          ~extra_headers
          ~base_path
          (Httpun.Reqd.request reqd)
          (Http_reqd.of_httpun reqd))
    in
    let all_headers = ("Host", "localhost") :: headers in
    let header_block =
      String.concat
        "\r\n"
        (List.map (fun (k, v) -> Printf.sprintf "%s: %s" k v) all_headers)
    in
    let raw_request = Printf.sprintf "GET %s HTTP/1.1\r\n%s\r\n\r\n" path header_block in
    let input =
      Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
    in
    ignore
      (Httpun.Server_connection.read_eof
         connection
         input
         ~off:0
         ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string
                 output
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    Buffer.contents output)
;;

let parse_response response =
  let rec find i =
    if i + 4 > String.length response
    then Alcotest.failf "malformed HTTP response: %S" response
    else if String.sub response i 4 = "\r\n\r\n"
    then String.sub response 0 i, String.sub response (i + 4) (String.length response - i - 4)
    else find (i + 1)
  in
  let head, body = find 0 in
  let lines =
    String.split_on_char '\n' head
    |> List.map (fun l ->
      let len = String.length l in
      if len > 0 && l.[len - 1] = '\r' then String.sub l 0 (len - 1) else l)
  in
  let status =
    match lines with
    | status_line :: _ ->
      (match String.split_on_char ' ' status_line with
       | _ :: code :: _ -> int_of_string code
       | _ -> Alcotest.failf "bad status line: %S" status_line)
    | [] -> Alcotest.fail "empty HTTP head"
  in
  let hdrs =
    match lines with
    | _ :: rest ->
      List.filter_map
        (fun line ->
           match String.index_opt line ':' with
           | None -> None
           | Some idx ->
             let k = String.lowercase_ascii (String.trim (String.sub line 0 idx)) in
             let v = String.trim (String.sub line (idx + 1) (String.length line - idx - 1)) in
             Some (k, v))
        rest
    | [] -> []
  in
  status, hdrs, body
;;

let header_opt hdrs name = List.assoc_opt (String.lowercase_ascii name) hdrs

let assert_security_headers ~label hdrs =
  check
    (option string)
    (label ^ " nosniff")
    (Some "nosniff")
    (header_opt hdrs "x-content-type-options");
  check
    (option string)
    (label ^ " sandbox csp")
    (Some "default-src 'none'; sandbox")
    (header_opt hdrs "content-security-policy")
;;

let make_from_pdf_render_tar ~format ~pdf_bytes ~page1_png ~text_md =
  let manifest =
    Yojson.Safe.to_string
      (`Assoc
         [ "format", `String (DR.format_token format)
         ; "pages_kind", `String "from_pdf"
         ; ( "boxes"
           , `List
               [ `Assoc [ "index", `Int 1; "width_pt", `Float 595.0; "height_pt", `Float 842.0 ]
               ; `Assoc [ "index", `Int 2; "width_pt", `Float 595.0; "height_pt", `Float 842.0 ]
               ] )
         ])
  in
  let entries =
    [ "manifest.json", manifest
    ; "document.pdf", pdf_bytes
    ; "page-1.png", page1_png
    ]
    @ match text_md with Some md -> [ "text.md", md ] | None -> []
  in
  ok_or_fail ~context:"encode render tar" (Tar.create_tar entries)
;;

let make_prerendered_render_tar ~format ~page1_png ~page2_png ~text_md =
  let manifest =
    Yojson.Safe.to_string
      (`Assoc
         [ "format", `String (DR.format_token format)
         ; "pages_kind", `String "prerendered"
         ; ( "pages"
           , `List
               [ `Assoc [ "index", `Int 1; "width_px", `Int 16; "height_px", `Int 16 ]
               ; `Assoc [ "index", `Int 2; "width_px", `Int 16; "height_px", `Int 16 ]
               ] )
         ])
  in
  ok_or_fail
    ~context:"encode hwpx tar"
    (Tar.create_tar
       [ "manifest.json", manifest
       ; "page-1.png", page1_png
       ; "page-2.png", page2_png
       ; "text.md", text_md
       ])
;;

let make_page_tar ~page ~png =
  ok_or_fail
    ~context:"encode page tar"
    (Tar.create_tar [ Printf.sprintf "page-%d.png" page, png ])
;;

let make_pdf_tar ~pdf_bytes =
  ok_or_fail ~context:"encode pdf tar" (Tar.create_tar [ "document.pdf", pdf_bytes ])
;;

let make_stub_runner
      ~(renderer : (DR.renderer, DR.unavailable) result ref)
      ~(calls : DR.operation list ref)
      ~page1_png
      ~page2_png
      ~pdf_bytes
      ~text_md
      ()
  : DR.runner
  =
  { resolve_renderer = (fun () -> !renderer)
  ; run =
      (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
         calls := op :: !calls;
         match op with
         | DR.Render Document_format.Pdf ->
           DR.Reply_tar
             { stdout =
                 make_from_pdf_render_tar
                   ~format:Document_format.Pdf
                   ~pdf_bytes:(!pdf_bytes)
                   ~page1_png:(!page1_png)
                   ~text_md:None
             ; stderr = ""
             }
         | DR.Render ((Document_format.Hwp | Document_format.Hwpx) as fmt) ->
           DR.Reply_tar
             { stdout =
                 make_prerendered_render_tar
                   ~format:fmt
                   ~page1_png:(!page1_png)
                   ~page2_png:(!page2_png)
                   ~text_md:(!text_md)
             ; stderr = ""
             }
         | DR.Render
             (( Document_format.Doc
              | Document_format.Docx
              | Document_format.Xls
              | Document_format.Xlsx
              | Document_format.Ppt
              | Document_format.Pptx ) as fmt) ->
           DR.Reply_tar
             { stdout =
                 make_from_pdf_render_tar
                   ~format:fmt
                   ~pdf_bytes:(!pdf_bytes)
                   ~page1_png:(!page1_png)
                   ~text_md:(Some !text_md)
             ; stderr = ""
             }
         | DR.Page n ->
           let png = if n = 1 then !page1_png else !page2_png in
           DR.Reply_tar { stdout = make_page_tar ~page:n ~png; stderr = "" }
         | DR.Pdf _ ->
           DR.Reply_tar { stdout = make_pdf_tar ~pdf_bytes:(!pdf_bytes); stderr = "" }
         | DR.Export _ | DR.Export_page _ | DR.Look _ | DR.Workbook_losses ->
           DR.Reply_unavailable (DR.Output_invalid "unexpected export op"))
  ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
  }
;;

(* --- Test 1: Non-document attachment gets 415 not_a_document ------------- *)

let test_non_document_returns_415 () =
  with_temp_base_path (fun base_path ->
    let png = make_png ~width:16 ~height:16 ~seed:7 in
    let meta = put_attachment ~base_path ~filename:"photo.png" ~bytes:png () in
    let r = ref (Ok (make_renderer ~digest_seed:"v1" ~revision:"r1")) in
    let calls = ref [] in
    let runner =
      make_stub_runner
        ~renderer:r
        ~calls
        ~page1_png:(ref png)
        ~page2_png:(ref png)
        ~pdf_bytes:(ref sample_pdf_bytes)
        ~text_md:(ref "")
        ()
    in
    List.iter
      (fun subpath ->
         let path = Printf.sprintf "/api/v1/attachments/%s/%s" meta.id subpath in
         let status, hdrs, body =
           parse_response (dispatch_subpath ~base_path ~runner ~path ())
         in
         check int (subpath ^ " status") 415 status;
         assert_security_headers ~label:subpath hdrs;
         let json = Yojson.Safe.from_string body in
         let code = Yojson.Safe.Util.(json |> member "code" |> to_string) in
         check string (subpath ^ " error code") "not_a_document" code)
      [ "rendition"; "pages/1"; "rendition.pdf"; "text" ];
    check int "renderer never invoked for image" 0 (List.length !calls))
;;

(* --- Test 2: DOCX all 4 routes, ETag/304, ?max_px=, ?download=1 ---------- *)

let test_docx_routes_and_conditional_304 () =
  with_temp_base_path (fun base_path ->
    let meta =
      put_attachment ~base_path ~filename:"proposal.docx" ~bytes:sample_docx_bytes ()
    in
    let png1 = make_png ~width:16 ~height:16 ~seed:1 in
    let png2 = make_png ~width:16 ~height:16 ~seed:2 in
    let r = ref (Ok (make_renderer ~digest_seed:"v1" ~revision:"r1")) in
    let calls = ref [] in
    let runner =
      make_stub_runner
        ~renderer:r
        ~calls
        ~page1_png:(ref png1)
        ~page2_png:(ref png2)
        ~pdf_bytes:(ref sample_pdf_bytes)
        ~text_md:(ref "# Proposal\n\nBody text.")
        ()
    in
    (* /rendition *)
    let path_rend = Printf.sprintf "/api/v1/attachments/%s/rendition" meta.id in
    let st, hdrs, body = parse_response (dispatch_subpath ~base_path ~runner ~path:path_rend ()) in
    check int "rendition 200" 200 st;
    assert_security_headers ~label:"rendition" hdrs;
    check (option string) "rendition cache-control" (Some "private, no-cache") (header_opt hdrs "cache-control");
    let etag_rend =
      match header_opt hdrs "etag" with
      | Some e -> e
      | None -> Alcotest.fail "missing rendition etag"
    in
    let json = Yojson.Safe.from_string body in
    let open Yojson.Safe.Util in
    check string "outcome status" "rendered" (json |> member "data" |> member "status" |> to_string);
    check int "page_count" 2 (json |> member "data" |> member "rendition" |> member "page_count" |> to_int);
    (* /rendition 304 *)
    let st304, hdrs304, body304 =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~headers:[ "If-None-Match", etag_rend ]
           ~path:path_rend
           ())
    in
    check int "rendition 304" 304 st304;
    check string "rendition 304 empty body" "" body304;
    assert_security_headers ~label:"rendition 304" hdrs304;
    (* /pages/1 cached *)
    let path_p1 = Printf.sprintf "/api/v1/attachments/%s/pages/1" meta.id in
    let st_p1, hdrs_p1, body_p1 = parse_response (dispatch_subpath ~base_path ~runner ~path:path_p1 ()) in
    check int "page 1 200" 200 st_p1;
    check (option string) "page 1 content-type" (Some "image/png") (header_opt hdrs_p1 "content-type");
    check string "page 1 bytes" png1 body_p1;
    assert_security_headers ~label:"page 1" hdrs_p1;
    (* /pages/1?max_px=160 within bound *)
    let st_thumb, hdrs_thumb, body_thumb =
      parse_response
        (dispatch_subpath ~base_path ~runner ~path:(path_p1 ^ "?max_px=160") ())
    in
    check int "page 1 max_px=160 200" 200 st_thumb;
    check (option string) "page 1 thumb content-type" (Some "image/png") (header_opt hdrs_thumb "content-type");
    check string "page 1 small image unchanged" png1 body_thumb;
    (* /pages/1?max_px=bad -> 400 *)
    let st_bad_px, _, _ =
      parse_response
        (dispatch_subpath ~base_path ~runner ~path:(path_p1 ^ "?max_px=bad") ())
    in
    check int "invalid max_px 400" 400 st_bad_px;
    (* /pages/2 on demand *)
    let path_p2 = Printf.sprintf "/api/v1/attachments/%s/pages/2" meta.id in
    let st_p2, _, body_p2 = parse_response (dispatch_subpath ~base_path ~runner ~path:path_p2 ()) in
    check int "page 2 200" 200 st_p2;
    check string "page 2 bytes" png2 body_p2;
    (* /pages/9 -> 404, /pages/0 -> 400 *)
    let st_oob, hdrs_oob, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/pages/9" meta.id)
           ())
    in
    check int "page out of range 404" 404 st_oob;
    assert_security_headers ~label:"page oob" hdrs_oob;
    let st_zero, _, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/pages/0" meta.id)
           ())
    in
    check int "page 0 400" 400 st_zero;
    (* /rendition.pdf?download=1 *)
    let path_pdf = Printf.sprintf "/api/v1/attachments/%s/rendition.pdf?download=1" meta.id in
    let st_pdf, hdrs_pdf, body_pdf =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_pdf ())
    in
    check int "pdf 200" 200 st_pdf;
    check (option string) "pdf content-type" (Some "application/pdf") (header_opt hdrs_pdf "content-type");
    check
      (option string)
      "pdf download filename appends .pdf"
      (Some {|attachment; filename="proposal.docx.pdf"|})
      (header_opt hdrs_pdf "content-disposition");
    check string "pdf bytes" sample_pdf_bytes body_pdf;
    assert_security_headers ~label:"pdf" hdrs_pdf;
    (* /text *)
    let path_txt = Printf.sprintf "/api/v1/attachments/%s/text" meta.id in
    let st_txt, hdrs_txt, body_txt =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_txt ())
    in
    check int "text 200" 200 st_txt;
    check
      (option string)
      "text content-type"
      (Some "text/markdown; charset=utf-8")
      (header_opt hdrs_txt "content-type");
    check string "text body" "# Proposal\n\nBody text." body_txt;
    assert_security_headers ~label:"text" hdrs_txt)
;;

(* --- Test 3: Transient Unavailable recovery + renderer-upgrade ETag ------ *)

let test_unavailable_recovery_and_renderer_upgrade () =
  with_temp_base_path (fun base_path ->
    let meta =
      put_attachment ~base_path ~filename:"spec.docx" ~bytes:sample_docx_bytes ()
    in
    let png1 = ref (make_png ~width:16 ~height:16 ~seed:11) in
    let png2 = ref (make_png ~width:16 ~height:16 ~seed:12) in
    let text_md = ref "Version 1 text" in
    let r = ref (Error DR.Image_missing) in
    let calls = ref [] in
    let runner =
      make_stub_runner
        ~renderer:r
        ~calls
        ~page1_png:png1
        ~page2_png:png2
        ~pdf_bytes:(ref sample_pdf_bytes)
        ~text_md
        ()
    in
    let path_rend = Printf.sprintf "/api/v1/attachments/%s/rendition" meta.id in
    let path_txt = Printf.sprintf "/api/v1/attachments/%s/text" meta.id in
    (* 1. Image_missing -> no-store, no ETag on /rendition; 503 no-store on /text *)
    let st_u, hdrs_u, body_u =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_rend ())
    in
    check int "unavailable rendition 200" 200 st_u;
    check (option string) "unavailable cache-control" (Some "no-store") (header_opt hdrs_u "cache-control");
    check (option string) "unavailable has no etag" None (header_opt hdrs_u "etag");
    assert_security_headers ~label:"unavailable rendition" hdrs_u;
    let json_u = Yojson.Safe.from_string body_u in
    check
      string
      "unavailable kind"
      "image_missing"
      Yojson.Safe.Util.(json_u |> member "data" |> member "unavailable" |> member "kind" |> to_string);
    let st_t503, hdrs_t503, _ =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_txt ())
    in
    check int "unavailable text 503" 503 st_t503;
    check (option string) "unavailable text cache-control" (Some "no-store") (header_opt hdrs_t503 "cache-control");
    (* 2. Renderer becomes available (v1) -> same URL now succeeds! *)
    r := Ok (make_renderer ~digest_seed:"renderer-v1" ~revision:"r1");
    let st_v1, hdrs_v1, body_v1 =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_txt ())
    in
    check int "recovered v1 text 200" 200 st_v1;
    check string "v1 text body" "Version 1 text" body_v1;
    let etag_v1 =
      match header_opt hdrs_v1 "etag" with
      | Some e -> e
      | None -> Alcotest.fail "missing v1 text etag"
    in
    (* 3. Renderer upgrades to v2 -> old v1 ETag MUST NOT produce 304! *)
    r := Ok (make_renderer ~digest_seed:"renderer-v2" ~revision:"r2");
    text_md := "Version 2 text";
    let st_v2, hdrs_v2, body_v2 =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~headers:[ "If-None-Match", etag_v1 ]
           ~path:path_txt
           ())
    in
    check int "v2 text bypasses stale v1 ETag" 200 st_v2;
    check string "v2 text body" "Version 2 text" body_v2;
    let etag_v2 =
      match header_opt hdrs_v2 "etag" with
      | Some e -> e
      | None -> Alcotest.fail "missing v2 text etag"
    in
    check bool "v2 etag differs from v1 etag" true (not (String.equal etag_v1 etag_v2)))
;;

(* --- Test 4: HWPX Korean filename PDF download + PDF /text 404 ----------- *)

let test_hwpx_download_and_pdf_text_404 () =
  with_temp_base_path (fun base_path ->
    let hwpx_meta =
      put_attachment ~base_path ~filename:"안내서.hwpx" ~bytes:sample_hwpx_bytes ()
    in
    let pdf_meta =
      put_attachment ~base_path ~filename:"report.pdf" ~bytes:sample_pdf_bytes ()
    in
    let png = make_png ~width:16 ~height:16 ~seed:21 in
    let r = ref (Ok (make_renderer ~digest_seed:"hwpx-v1" ~revision:"r1")) in
    let calls = ref [] in
    let runner =
      make_stub_runner
        ~renderer:r
        ~calls
        ~page1_png:(ref png)
        ~page2_png:(ref png)
        ~pdf_bytes:(ref sample_pdf_bytes)
        ~text_md:(ref "## 1쪽\n\n한글 문서")
        ()
    in
    let st_hpdf, hdrs_hpdf, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/rendition.pdf?download=1" hwpx_meta.id)
           ())
    in
    check int "hwpx pdf 200" 200 st_hpdf;
    let disp =
      match header_opt hdrs_hpdf "content-disposition" with
      | Some d -> d
      | None -> Alcotest.fail "missing hwpx pdf content-disposition"
    in
    check
      bool
      "hwpx download includes RFC 5987 UTF-8 .hwpx.pdf"
      true
      (String.starts_with ~prefix:"attachment;" disp
       && String.ends_with ~suffix:".hwpx.pdf" disp);
    (* PDF /text -> 404 pdf_text_not_served *)
    let st_ptxt, hdrs_ptxt, body_ptxt =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/text" pdf_meta.id)
           ())
    in
    check int "pdf /text returns 404" 404 st_ptxt;
    assert_security_headers ~label:"pdf /text 404" hdrs_ptxt;
    let code =
      Yojson.Safe.from_string body_ptxt |> Yojson.Safe.Util.(fun j -> j |> member "code" |> to_string)
    in
    check string "pdf /text code" "pdf_text_not_served" code;
    (* PDF /rendition.pdf?download=1 does NOT double .pdf *)
    let st_ppdf, hdrs_ppdf, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/rendition.pdf?download=1" pdf_meta.id)
           ())
    in
    check int "pdf download 200" 200 st_ppdf;
    check
      (option string)
      "pdf download keeps single .pdf"
      (Some {|attachment; filename="report.pdf"|})
      (header_opt hdrs_ppdf "content-disposition"))
;;

(* --- Test 5: Refused caching + Ephemeral 403 ----------------------------- *)

let test_refusal_and_ephemeral_403 () =
  with_temp_base_path (fun base_path ->
    let meta =
      put_attachment ~base_path ~filename:"broken.docx" ~bytes:sample_docx_bytes ()
    in
    let r = make_renderer ~digest_seed:"ref-v1" ~revision:"r1" in
    let runner : DR.runner =
      { resolve_renderer = (fun () -> Ok r)
      ; run =
          (fun ~renderer:_ ~base_path:_ ~op:_ ~stdin:_ ->
             DR.Reply_refused (DR.Corrupt { evidence = "corrupt ooxml" }))
      ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
      }
    in
    let path_rend = Printf.sprintf "/api/v1/attachments/%s/rendition" meta.id in
    (* Ephemeral scope refusal *)
    let st_403, hdrs_403, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~may_read:(fun _ _ -> Ok false)
           ~path:path_rend
           ())
    in
    check int "ephemeral 403" 403 st_403;
    assert_security_headers ~label:"ephemeral 403" hdrs_403;
    (* Refused on /rendition -> 200 + private, no-cache + ETag *)
    let st_ref, hdrs_ref, body_ref =
      parse_response (dispatch_subpath ~base_path ~runner ~path:path_rend ())
    in
    check int "refused rendition 200" 200 st_ref;
    check (option string) "refused cache-control" (Some "private, no-cache") (header_opt hdrs_ref "cache-control");
    let etag_ref =
      match header_opt hdrs_ref "etag" with
      | Some e -> e
      | None -> Alcotest.fail "missing refused etag"
    in
    check
      string
      "refused status"
      "refused"
      Yojson.Safe.Util.(Yojson.Safe.from_string body_ref |> member "data" |> member "status" |> to_string);
    let st_ref304, _, _ =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~headers:[ "If-None-Match", etag_ref ]
           ~path:path_rend
           ())
    in
    check int "refused 304" 304 st_ref304;
    (* Refused on /pages/1 -> 422 document_refused *)
    let st_p422, hdrs_p422, body_p422 =
      parse_response
        (dispatch_subpath
           ~base_path
           ~runner
           ~path:(Printf.sprintf "/api/v1/attachments/%s/pages/1" meta.id)
           ())
    in
    check int "refused page 422" 422 st_p422;
    assert_security_headers ~label:"refused page 422" hdrs_p422;
    check
      string
      "refused page code"
      "document_refused"
      Yojson.Safe.Util.(Yojson.Safe.from_string body_p422 |> member "code" |> to_string))
;;

(* --- Test 6: Keeper builtin.document_text reader (RFC §3.5) -------------- *)

let test_keeper_builtin_document_text_reader () =
  with_temp_base_path (fun base_path ->
    let png = make_png ~width:16 ~height:16 ~seed:33 in
    let (r1 : DR.renderer) = make_renderer ~digest_seed:"keeper-v1" ~revision:"r1" in
    let (r2 : DR.renderer) = make_renderer ~digest_seed:"keeper-v2" ~revision:"r2" in
    let current = ref (Ok r1) in
    let calls = ref [] in
    let runner =
      make_stub_runner
        ~renderer:current
        ~calls
        ~page1_png:(ref png)
        ~page2_png:(ref png)
        ~pdf_bytes:(ref sample_pdf_bytes)
        ~text_md:(ref "## 1쪽\n\n추출된 본문")
        ()
    in
    let media_store = Agent_core.History.Memory_store.create () in
    let store_bytes ~media_type raw =
      match media_store.put ~media_type ~raw with
      | Ok stored -> stored
      | Error err ->
        Alcotest.fail (Agent_core.Error.to_string (Agent_core.Error.Media err))
    in
    let make_proj ~keeper_name () =
      Reading.projector
        ~media_store
        ~keeper_name
        ~resolve:
          (Reading.production_readers_with_runner
             ~document_runner:runner
             ~base_path
             ~account_request:Runtime_account_access.Operator_call)
        ()
    in
    (* PDF stays builtin.pdf_text *)
    let pdf_mime = Document_format.wire_mime Document_format.Pdf in
    let pdf_stored = store_bytes ~media_type:pdf_mime sample_pdf_bytes in
    (match
       Reading.read_stored
         (make_proj ~keeper_name:"k-pdf" ())
         ~kind:Reading.Document
         ~media_type:pdf_mime
         pdf_stored
     with
     | Reading.Read { Reading.reader; _ }
     | Reading.Unavailable (Reading.Reader_failed { reader; _ }) ->
       check string "pdf reader id" "builtin.pdf_text" reader.Reading.id;
       check string "pdf reader revision" "1" reader.Reading.revision
     | Reading.Unavailable
         (( Reading.Resolution_failed _
          | Reading.Invalid_source_reference
          | Reading.Source_unavailable _
          | Reading.External_failed _ ) as failure) ->
       Alcotest.failf
         "expected builtin.pdf_text for PDF, got %s"
         (Reading.failure_to_string failure)
     | Reading.Pending _ -> Alcotest.fail "unexpected Pending for PDF");
    (* All 8 non-PDF formats resolve to builtin.document_text with renderer revision *)
    let expected_rev_v1 = Printf.sprintf "%s:%s" r1.image_digest r1.revision in
    let non_pdf_formats =
      [ Document_format.Hwp
      ; Document_format.Hwpx
      ; Document_format.Doc
      ; Document_format.Docx
      ; Document_format.Xls
      ; Document_format.Xlsx
      ; Document_format.Ppt
      ; Document_format.Pptx
      ]
    in
    let proj_v1 = make_proj ~keeper_name:"k-v1" () in
    List.iter
      (fun fmt ->
         let media_type = Document_format.wire_mime fmt in
         let raw = Printf.sprintf "doc-fixture-%s" (DR.format_token fmt) in
         let stored = store_bytes ~media_type raw in
         match Reading.read_stored proj_v1 ~kind:Reading.Document ~media_type stored with
         | Reading.Read (r : Reading.reading) ->
           check string "doc reader id" "builtin.document_text" r.Reading.reader.Reading.id;
           check string "doc reader rev" expected_rev_v1 r.Reading.reader.Reading.revision;
           check string "extracted markdown" "## 1쪽\n\n추출된 본문" r.Reading.text
         | Reading.Unavailable failure ->
           Alcotest.failf
             "expected builtin.document_text for %s, got %s"
             (Document_format.extension fmt)
             (Reading.failure_to_string failure)
         | Reading.Pending _ ->
           Alcotest.failf "unexpected Pending for %s" (Document_format.extension fmt))
      non_pdf_formats;
    (* Execute reading across two projectors -> second hits Document_renderer on-disk cache *)
    calls := [];
    let hwpx_mime = Document_format.wire_mime Document_format.Hwpx in
    let hwpx_stored = store_bytes ~media_type:hwpx_mime sample_hwpx_bytes in
    (match
       Reading.read_stored
         (make_proj ~keeper_name:"k-cache-1" ())
         ~kind:Reading.Document
         ~media_type:hwpx_mime
         hwpx_stored
     with
     | Reading.Read (r : Reading.reading) ->
       check string "extracted markdown" "## 1쪽\n\n추출된 본문" r.Reading.text
     | Reading.Unavailable failure ->
       Alcotest.failf "expected extracted markdown, got %s" (Reading.failure_to_string failure)
     | Reading.Pending _ -> Alcotest.fail "unexpected Pending");
    check int "container called once" 1 (List.length !calls);
    (match
       Reading.read_stored
         (make_proj ~keeper_name:"k-cache-2" ())
         ~kind:Reading.Document
         ~media_type:hwpx_mime
         hwpx_stored
     with
     | Reading.Read (r : Reading.reading) ->
       check string "cached markdown" "## 1쪽\n\n추출된 본문" r.Reading.text
     | Reading.Unavailable failure ->
       Alcotest.failf "expected cached markdown, got %s" (Reading.failure_to_string failure)
     | Reading.Pending _ -> Alcotest.fail "unexpected Pending");
    check int "second read reused rendition cache" 1 (List.length !calls);
    (* Renderer upgrade changes reader identity revision *)
    current := Ok r2;
    let expected_rev_v2 = Printf.sprintf "%s:%s" r2.image_digest r2.revision in
    (match
       Reading.read_stored
         (make_proj ~keeper_name:"k-v2" ())
         ~kind:Reading.Document
         ~media_type:hwpx_mime
         hwpx_stored
     with
     | Reading.Read (r : Reading.reading) ->
       check string "v2 reader revision" expected_rev_v2 r.Reading.reader.Reading.revision;
       check
         bool
         "v2 reader revision differs from v1"
         true
         (not (String.equal r.Reading.reader.Reading.revision expected_rev_v1))
     | Reading.Unavailable failure ->
       Alcotest.failf "expected v2 reading, got %s" (Reading.failure_to_string failure)
     | Reading.Pending _ -> Alcotest.fail "unexpected Pending");
    (* Missing image fails resolution cleanly *)
    current := Error DR.Image_missing;
    let docx_mime = Document_format.wire_mime Document_format.Docx in
    let docx_stored = store_bytes ~media_type:docx_mime sample_docx_bytes in
    match
      Reading.read_stored
        (make_proj ~keeper_name:"k-missing" ())
        ~kind:Reading.Document
        ~media_type:docx_mime
        docx_stored
    with
    | Reading.Unavailable (Reading.Resolution_failed err) ->
      (match err with
       | Reading.Document_renderer_unavailable unavail ->
         (match unavail with
          | DR.Image_missing ->
            check
              string
              "failure reason string"
              "document_renderer_image_missing"
              (Reading.failure_to_string (Reading.Resolution_failed err))
          | DR.Engine_unreachable _
          | DR.Spawn_failed _
          | DR.Timed_out
          | DR.Output_invalid _
          | DR.Cancelled ->
            Alcotest.fail "expected Image_missing")
       | Reading.No_matching_reader | Reading.Stt_unavailable _ ->
         Alcotest.fail "expected Document_renderer_unavailable")
    | Reading.Read _ -> Alcotest.fail "expected Document_renderer_unavailable Image_missing"
    | Reading.Unavailable
        (( Reading.Invalid_source_reference
         | Reading.Source_unavailable _
         | Reading.Reader_failed _
         | Reading.External_failed _ ) as failure) ->
      Alcotest.failf
        "expected Resolution_failed, got %s"
        (Reading.failure_to_string failure)
    | Reading.Pending _ -> Alcotest.fail "unexpected Pending")
;;

let () =
  run
    "doc_rendition_http_reader"
    [ ( "http_routes"
      , [ test_case "non-document returns 415" `Quick test_non_document_returns_415
        ; test_case "docx routes and conditional 304" `Quick test_docx_routes_and_conditional_304
        ; test_case
            "unavailable recovery and renderer upgrade ETag"
            `Quick
            test_unavailable_recovery_and_renderer_upgrade
        ; test_case
            "hwpx download filename and pdf /text 404"
            `Quick
            test_hwpx_download_and_pdf_text_404
        ; test_case "refusal caching and ephemeral 403" `Quick test_refusal_and_ephemeral_403
        ] )
    ; ( "keeper_reader"
      , [ test_case
            "builtin.document_text across 8 formats and revision identity"
            `Quick
            test_keeper_builtin_document_text_reader
        ] )
    ]
;;
