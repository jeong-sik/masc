(** Integration tests for:
    - [Server_routes_http_routes_attachments] (raw & multipart upload, auth,
      GET/HEAD, ETag/304, security headers, [?download=1], [?format=png],
      [?max_px=], [/meta], 400/404/413/415/422)
    - [GET /api/v1/media/<id>] delegation to [Attachment_store] + legacy fallback
    - [Tool_blob_sweep] leaving attachments alone, and telling which records
      name one
    - [Mcp_server_eio_resource] [masc://attachments/<id>] BlobResourceContents *)

module Att = Attachment_store
module Routes = Server_routes_http_routes_attachments
module Voice_routes = Server_routes_http_routes_voice
module Http = Masc.Http_server_eio

let hex (meta : Att.meta) = Agent_core_sha256.to_hex meta.sha256

let () = Masc.Server_startup_state.mark_state_ready ()

let with_temp_base_path f =
  let dir = Filename.temp_file "masc_attachments_http_test_" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let cleanup () =
    try Fs_compat.remove_tree dir with
    | Sys_error _ | Unix.Unix_error _ -> ()
  in
  let r =
    try Ok (f dir) with
    | e -> Error e
  in
  cleanup ();
  match r with
  | Ok v -> v
  | Error e -> raise e
;;

let make_png ~width ~height ~seed =
  let rgb =
    String.init (width * height * 3) (fun i -> Char.chr ((i + seed) land 0xff))
  in
  match Rgb_png.encode ~width ~height ~rgb with
  | Ok png -> png
  | Error msg -> Alcotest.fail ("Rgb_png.encode failed: " ^ msg)
;;

let valid_1x1_gif =
  "GIF89a\x01\x00\x01\x00\x80\x00\x00\xff\xff\xff\x00\x00\x00\x21\xf9\x04\x01\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00\x3b"
;;

let localhost_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "invalid localhost test authority"
;;

let response_body_offset response =
  let rec find i =
    if i + 4 > String.length response then None
    else if String.sub response i 4 = "\r\n\r\n" then Some (i + 4)
    else find (i + 1)
  in
  find 0
;;

let dispatch_in_eio ~router ~meth ~path ?(auth_headers = []) ?(headers = []) ?content_length
    ?on_write ~body () =
  Server_request_authority.with_current (localhost_authority ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Http.Router.dispatch
          router
          (Httpun.Reqd.request reqd)
          (Masc.Http_reqd.of_httpun reqd))
    in
    let cl_hdr =
      match meth with
      | "POST" ->
        [ "Content-Length", string_of_int (Option.value content_length ~default:(String.length body)) ]
      | _ -> []
    in
    let all_headers = ("Host", "localhost:8935") :: (auth_headers @ headers @ cl_hdr) in
    let header_block =
      String.concat
        "\r\n"
        (List.map (fun (k, v) -> Printf.sprintf "%s: %s" k v) all_headers)
    in
    let raw_request =
      Printf.sprintf "%s %s HTTP/1.1\r\n%s\r\n\r\n%s" meth path header_block body
    in
    let input =
      Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
    in
    let done_reading, finish = Eio.Promise.create () in
    let read () =
      ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
      Eio.Promise.resolve finish ()
    in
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
        (match on_write with
         | Some peer when peer output written = `Closed ->
           Httpun.Server_connection.report_write_result connection `Closed
         | Some _ | None ->
           Httpun.Server_connection.report_write_result connection (`Ok written);
           drain ())
      | `Yield when not (Eio.Promise.is_resolved done_reading) ->
        let ready, wake = Eio.Promise.create () in
        Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve wake ());
        Eio.Fiber.first (fun () -> Eio.Promise.await ready) (fun () -> Eio.Promise.await done_reading);
        drain ()
      | `Yield | `Close _ -> ()
    in
    (* A producer can suspend inside read_eof awaiting a transport flush. *)
    (match on_write with Some _ -> Eio.Fiber.both read drain | None -> read (); drain ());
    Buffer.contents output)
;;

let split_response response =
  let head, body =
    match response_body_offset response with
    | None -> Alcotest.failf "malformed HTTP response: %S" response
    | Some off -> String.sub response 0 (off - 4), String.sub response off (String.length response - off)
  in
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

let with_router ?operator_keepers f =
  with_temp_base_path (fun base_path ->
    Eio_main.run (fun env ->
      Masc_test_rbac_fixture.with_fixture ~base_path ?operator_keepers (fun fx ->
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let player =
          Masc_test_rbac_fixture.player_credential_headers fx.player_credential
        in
        let saved_state = Server_auth.For_testing.snapshot_server_state () in
        Fun.protect
          ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved_state)
          (fun () ->
             let state = Masc.Mcp_server.For_testing.create_state ~base_path in
             Server_auth.For_testing.restore_server_state (Some state);
             let router =
               Http.Router.create ()
               |> Routes.add_routes
               |> Voice_routes.add_routes
             in
             f ~env ~fx ~base_path ~state ~router ~worker ~player))))
;;

let test_reused_opaque_upload_in_tui () =
  let module Wire = Masc_tui_protocol.Wire_attachment in
  with_router (fun ~env:_ ~fx:_ ~base_path ~state:_ ~router ~worker ~player:_ ->
    let bytes = "A previously captured transcript." in
    let original =
      Att.put_opaque ~declared_mime:"application/x-capture" ~filename:"capture.bin"
        ~origin:Att.Model_generated ~created_by:"keeper:transcript"
        ~retention:Att.Durable (Att.create ~base_path) ~bytes |> Result.get_ok
    in
    Alcotest.(check bool) "first stored as opaque" true (Att.is_opaque_binary original);
    let upload_id = Random_id.uuid_v7 () in
    let status, _, body =
      dispatch_in_eio ~router ~meth:"POST" ~path:"/api/v1/attachments" ~auth_headers:worker
        ~headers:[ "Content-Type", "text/plain"; "X-Filename", "notes.txt";
                   "X-Masc-Upload-Id", upload_id ] ~body:bytes ()
      |> split_response
    in
    Alcotest.(check int) "server accepts these bytes as text" 201 status;
    let json = Yojson.Safe.from_string body in
    match Wire.decode_upload_response ~upload_id ~bytes json with
    | Error e -> Alcotest.fail e
    | Ok item ->
      Alcotest.(check string) "original format" "application/octet-stream" item.mime_type;
      (match item.kind with
       | Wire.Kind_document -> ()
       | Wire.Kind_image | Wire.Kind_video | Wire.Kind_audio -> Alcotest.fail "wrong kind");
      let open Yojson.Safe.Util in
      Alcotest.(check string) "TUI submits the reused file" original.id
        (Wire.encode_user_block item |> member "attachment_id" |> to_string))
;;

let test_upload_attempt_identity () =
  with_router (fun ~env:_ ~fx ~base_path ~state:_ ~router ~worker ~player:_ ->
    let png = make_png ~width:31 ~height:29 ~seed:41 in
    let sha256 = Agent_core_sha256.digest_string png in
    let store = Att.create ~base_path in
    let send ids =
      dispatch_in_eio
        ~router ~meth:"POST" ~path:"/api/v1/attachments" ~auth_headers:worker
        ~headers:(("Content-Type", "image/png") :: ("X-Masc-Agent", "other") ::
                  List.map (fun id -> "X-Masc-Upload-Id", id) ids)
        ~body:png ()
      |> split_response
    in
    let first = Random_id.uuid_v7 () and second = Random_id.uuid_v7 () in
    List.iter (fun ids ->
      let status, _, _ = send ids in
      Alcotest.(check int) "invalid or repeated upload id" 400 status;
      match Att.get_meta_by_sha256 store ~sha256 with
      | Ok None -> ()
      | Ok (Some _) | Error _ -> Alcotest.fail "invalid attempt must not create a record")
      [ [ "bad" ]; [ "" ]; [ first; second ]; [ first; first ] ];
    let check id =
      let status, _, body = send [id] in
      Alcotest.(check int) "stored" 201 status;
      let open Yojson.Safe.Util in
      let answer = Yojson.Safe.from_string body in
      Alcotest.(check string) "this attempt" id (answer |> member "upload_id" |> to_string);
      let data = member "data" answer in
      Alcotest.(check string) "stored content" (Att.id_of_sha256 sha256) (data |> member "id" |> to_string);
      Alcotest.(check int) "exact byte count" (String.length png) (data |> member "bytes" |> to_int)
    in
    check first;
    (match Att.get_meta_by_sha256 store ~sha256 with
     | Ok (Some meta) ->
       Alcotest.(check string) "the authenticated creator survives storage"
         (Masc_test_rbac_fixture.worker_actor fx) meta.created_by
     | Ok None | Error _ -> Alcotest.fail "upload did not leave readable metadata");
    check second;
    let status, _, legacy = send [] in
    Alcotest.(check int) "without header" 201 status;
    let fields = Yojson.Safe.from_string legacy |> Yojson.Safe.Util.to_assoc in
    Alcotest.(check bool) "no attempt inherited from the stored file" false (List.mem_assoc "upload_id" fields))
;;

let test_http_auth_and_upload_variants () =
  with_router (fun ~env:_ ~fx:_ ~base_path:_ ~state:_ ~router ~worker ~player ->
    let png = make_png ~width:64 ~height:48 ~seed:5 in
    (* Anonymous -> 401; Player -> 403 *)
    let st_anon, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~headers:[ "Content-Type", "image/png" ]
        ~body:png
        ()
      |> split_response
    in
    Alcotest.(check int) "anonymous upload 401" 401 st_anon;
    let st_player, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:player
        ~headers:[ "Content-Type", "image/png" ]
        ~body:png
        ()
      |> split_response
    in
    Alcotest.(check int) "player upload 403" 403 st_player;
    (* Worker (CanBroadcast, NOT CanAdmin) raw binary upload -> 201 *)
    let st_raw, _, body_raw =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "image/png"; "X-Filename", "hero.png" ]
        ~body:png
        ()
      |> split_response
    in
    Alcotest.(check int) "worker raw upload 201" 201 st_raw;
    let open Yojson.Safe.Util in
    let j_raw = Yojson.Safe.from_string body_raw in
    Alcotest.(check bool) "ok=true" true (j_raw |> member "ok" |> to_bool);
    let data = j_raw |> member "data" in
    let id = data |> member "id" |> to_string in
    let sha256 = data |> member "sha256" |> to_string in
    Alcotest.(check string) "attachment_id matches id" id (data |> member "attachment_id" |> to_string);
    Alcotest.(check string) "url" ("/api/v1/attachments/" ^ id) (data |> member "url" |> to_string);
    Alcotest.(check int) "width" 64 (data |> member "width" |> to_int);
    Alcotest.(check int) "height" 48 (data |> member "height" |> to_int);
    Alcotest.(check string) "filename" "hero.png" (data |> member "filename" |> to_string);
    (* The limits a client reads before it sends a file follow the setting *)
    let st_limits, _, body_limits =
      Masc_test_deps.with_process_env "MASC_ATTACHMENT_MAX_BYTES" (Some "41943040") (fun () ->
        dispatch_in_eio
          ~router
          ~meth:"GET"
          ~path:"/api/v1/attachments/limits"
          ~auth_headers:worker
          ~body:""
          ()
        |> split_response)
    in
    Alcotest.(check int) "limits 200" 200 st_limits;
    let limits = Yojson.Safe.from_string body_limits |> member "data" in
    Alcotest.(check int) "max_bytes is the setting" 41943040 (limits |> member "max_bytes" |> to_int);
    Alcotest.(check int)
      "max_video_bytes"
      (Att.max_video_bytes ())
      (limits |> member "max_video_bytes" |> to_int);
    (* Multipart upload of the exact same PNG returns identical id *)
    let boundary = "----MascTestBoundary987654" in
    let mp_body =
      Printf.sprintf
        "--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"multi.png\"\r\nContent-Type: image/png\r\n\r\n%s\r\n--%s--\r\n"
        boundary
        png
        boundary
    in
    let st_mp, _, body_mp =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "multipart/form-data; boundary=" ^ boundary ]
        ~body:mp_body
        ()
      |> split_response
    in
    Alcotest.(check int) "multipart upload 201" 201 st_mp;
    let id_mp =
      Yojson.Safe.from_string body_mp |> member "data" |> member "id" |> to_string
    in
    Alcotest.(check string) "multipart dedups to same id" id id_mp;
    (* SVG upload rejected with 415 *)
    let st_svg, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "image/svg+xml" ]
        ~body:"<svg></svg>"
        ()
      |> split_response
    in
    Alcotest.(check int) "svg rejected 415" 415 st_svg;
    (* GET content + headers *)
    let st_get, hdrs_get, body_get =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "GET 200" 200 st_get;
    Alcotest.(check string) "GET exact bytes" png body_get;
    Alcotest.(check (option string)) "content-type" (Some "image/png") (List.assoc_opt "content-type" hdrs_get);
    Alcotest.(check (option string)) "nosniff" (Some "nosniff") (List.assoc_opt "x-content-type-options" hdrs_get);
    Alcotest.(check (option string)) "csp" (Some "default-src 'none'; sandbox") (List.assoc_opt "content-security-policy" hdrs_get);
    let etag_get =
      match List.assoc_opt "etag" hdrs_get with
      | Some tag -> tag
      | None -> Alcotest.fail "missing attachment etag"
    in
    Alcotest.(check bool)
      "etag is caller-scoped rather than raw sha256"
      false
      (String.equal etag_get ("\"" ^ sha256 ^ "\""));
    Alcotest.(check (option string)) "cache-control" (Some "private, max-age=31536000, immutable") (List.assoc_opt "cache-control" hdrs_get);
    Alcotest.(check (option string)) "inline disposition" (Some "inline; filename=\"hero.png\"") (List.assoc_opt "content-disposition" hdrs_get);
    (* Conditional GET with caller's scoped ETag -> 304 Not Modified *)
    let st_304, _, body_304 =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "If-None-Match", etag_get ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "If-None-Match 304" 304 st_304;
    Alcotest.(check string) "304 empty body" "" body_304;
    (* Raw unscoped sha256 ETag does not match caller-scoped validator *)
    let st_raw_inm, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "If-None-Match", "\"" ^ sha256 ^ "\"" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "unscoped raw sha256 ETag misses 304" 200 st_raw_inm;
    (* HEAD -> 200 with empty body *)
    let st_head, hdrs_head, body_head =
      dispatch_in_eio
        ~router
        ~meth:"HEAD"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "HEAD 200" 200 st_head;
    Alcotest.(check string) "HEAD empty body" "" body_head;
    Alcotest.(check (option string)) "HEAD content-type" (Some "image/png") (List.assoc_opt "content-type" hdrs_head);
    (* ?download=1 *)
    let st_dl, hdrs_dl, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id ^ "?download=1")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "download=1 200" 200 st_dl;
    Alcotest.(check (option string))
      "attachment disposition"
      (Some "attachment; filename=\"hero.png\"")
      (List.assoc_opt "content-disposition" hdrs_dl);
    (* ?max_px=32 and ?max_px=100 on 240x180 PNG quantize to 160px bucket *)
    let png240 = make_png ~width:240 ~height:180 ~seed:6 in
    let st_240, _, body_240 =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:
          [ "Content-Type", "image/png"
          ; "X-Origin", "model_generated"
          ; "X-Retention", "ephemeral"
          ; "X-Keeper", "victim-keeper"
          ]
        ~body:png240
        ()
      |> split_response
    in
    Alcotest.(check int) "240px upload 201" 201 st_240;
    let data_240 = Yojson.Safe.from_string body_240 |> member "data" in
    let id_240 = data_240 |> member "id" |> to_string in
    let sha_240 = data_240 |> member "sha256" |> to_string in
    (* Public HTTP upload MUST ignore untrusted X-Origin/X-Retention/X-Keeper *)
    Alcotest.(check string) "public upload forces user_upload origin" "user_upload" (data_240 |> member "origin" |> to_string);
    Alcotest.(check string) "public upload forces durable retention" "durable" (data_240 |> member "retention" |> to_string);
    let st_thumb, hdrs_thumb, body_thumb =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id_240 ^ "?max_px=32")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "max_px=32 200" 200 st_thumb;
    Alcotest.(check (option string)) "thumb mime" (Some "image/png") (List.assoc_opt "content-type" hdrs_thumb);
    let etag_thumb =
      match List.assoc_opt "etag" hdrs_thumb with
      | Some tag -> tag
      | None -> Alcotest.fail "missing max_px=32 ETag"
    in
    Alcotest.(check bool)
      "max_px=32 ETag is caller-scoped"
      false
      (String.equal etag_thumb ("\"" ^ sha_240 ^ "-max160\""));
    (match Att.detect_image_dimensions body_thumb with
     | Some (w, h) -> Alcotest.(check bool) "thumb <= 160px" true (max w h <= 160 && min w h > 0)
     | None -> Alcotest.fail "thumb PNG unreadable");
    let st_thumb2, hdrs_thumb2, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id_240 ^ "?max_px=100")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "max_px=100 200" 200 st_thumb2;
    Alcotest.(check (option string))
      "max_px=100 shares quantized max160 ETag"
      (Some etag_thumb)
      (List.assoc_opt "etag" hdrs_thumb2);
    (* /meta *)
    let st_meta, _, body_meta =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id ^ "/meta")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "GET /meta 200" 200 st_meta;
    Alcotest.(check string)
      "meta id"
      id
      (Yojson.Safe.from_string body_meta |> member "data" |> member "id" |> to_string);
    (* Invalid ID -> 400; absent valid ID -> 404 *)
    let st_bad, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:"/api/v1/attachments/bad-id" ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "invalid id 400" 400 st_bad;
    let st_404, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/att_" ^ String.make 64 '0')
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "absent id 404" 404 st_404;
    (* Non-image ?format=png -> 422 *)
    let pdf = "%PDF-1.7\n%%EOF\n" in
    let st_pdf_up, _, body_pdf =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "application/pdf" ]
        ~body:pdf
        ()
      |> split_response
    in
    Alcotest.(check int) "pdf upload 201" 201 st_pdf_up;
    let pdf_id =
      Yojson.Safe.from_string body_pdf |> member "data" |> member "id" |> to_string
    in
    let st_422, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ pdf_id ^ "?format=png")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "pdf ?format=png 422" 422 st_422;
    (* /api/v1/media/<id> and /api/v1/media/<sha256> delegate to Attachment_store *)
    let st_media_id, _, body_media_id =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "/api/v1/media/<att_id> 200" 200 st_media_id;
    Alcotest.(check string) "media att_id bytes" png body_media_id;
    let st_media_sha, _, body_media_sha =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ sha256) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "/api/v1/media/<sha256> 200" 200 st_media_sha;
    Alcotest.(check string) "media sha256 bytes" png body_media_sha;
    (* Header X-Filename is percent-decoded, while multipart filename is preserved verbatim *)
    let png_hdr = make_png ~width:12 ~height:12 ~seed:101 in
    let st_hdr_fn, _, body_hdr_fn =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "image/png"; "X-Filename", "my%20shot.png" ]
        ~body:png_hdr
        ()
      |> split_response
    in
    Alcotest.(check int) "x-filename upload 201" 201 st_hdr_fn;
    Alcotest.(check string)
      "x-filename pct-decoded"
      "my shot.png"
      (Yojson.Safe.from_string body_hdr_fn |> member "data" |> member "filename" |> to_string);
    let png_mp = make_png ~width:12 ~height:12 ~seed:102 in
    let mp_pct_body =
      Printf.sprintf
        "--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"100%%20done.png\"\r\nContent-Type: image/png\r\n\r\n%s\r\n--%s--\r\n"
        boundary
        png_mp
        boundary
    in
    let st_mp_fn, _, body_mp_fn =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "multipart/form-data; boundary=" ^ boundary ]
        ~body:mp_pct_body
        ()
      |> split_response
    in
    Alcotest.(check int) "multipart literal % upload 201" 201 st_mp_fn;
    Alcotest.(check string)
      "multipart filename is not pct-decoded"
      "100%20done.png"
      (Yojson.Safe.from_string body_mp_fn |> member "data" |> member "filename" |> to_string);
    (* Non-ASCII UTF-8 filename emits ASCII fallback + RFC 5987 filename*=UTF-8'' *)
    let korean_name = "테스트_패턴.png" in
    let korean_pct = "%ED%85%8C%EC%8A%A4%ED%8A%B8_%ED%8C%A8%ED%84%B4.png" in
    let png_kr = make_png ~width:12 ~height:12 ~seed:103 in
    let mp_kr_body =
      Printf.sprintf
        "--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"%s\"\r\nContent-Type: image/png\r\n\r\n%s\r\n--%s--\r\n"
        boundary
        korean_name
        png_kr
        boundary
    in
    let st_kr_up, _, body_kr_up =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "multipart/form-data; boundary=" ^ boundary ]
        ~body:mp_kr_body
        ()
      |> split_response
    in
    Alcotest.(check int) "korean filename upload 201" 201 st_kr_up;
    let kr_data = Yojson.Safe.from_string body_kr_up |> member "data" in
    let kr_id = kr_data |> member "id" |> to_string in
    Alcotest.(check string) "korean meta filename preserved" korean_name (kr_data |> member "filename" |> to_string);
    let st_kr_dl, hdrs_kr_dl, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ kr_id ^ "?download=1")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "korean ?download=1 200" 200 st_kr_dl;
    let expected_kr_dl =
      Printf.sprintf "attachment; filename=\"%s.png\"; filename*=UTF-8''%s" kr_id korean_pct
    in
    Alcotest.(check (option string))
      "korean download Content-Disposition has ASCII fallback + RFC 5987"
      (Some expected_kr_dl)
      (List.assoc_opt "content-disposition" hdrs_kr_dl);
    Alcotest.(check bool)
      "korean download header is strictly ASCII"
      true
      (String.for_all (fun c -> Char.code c >= 0x20 && Char.code c <= 0x7e) expected_kr_dl);
    Alcotest.(check string)
      "RFC 5987 pct-decode round-trips UTF-8 filename"
      korean_name
      (Uri.pct_decode korean_pct);
    let st_kr_inline, hdrs_kr_inline, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ kr_id)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "korean inline GET 200" 200 st_kr_inline;
    Alcotest.(check (option string))
      "korean inline Content-Disposition has ASCII fallback + RFC 5987"
      (Some (Printf.sprintf "inline; filename=\"%s.png\"; filename*=UTF-8''%s" kr_id korean_pct))
      (List.assoc_opt "content-disposition" hdrs_kr_inline);
    (* Mixed ASCII + non-ASCII keeps ASCII stem fallback alongside RFC 5987 *)
    let mixed_name = "report_테스트.png" in
    let png_mixed = make_png ~width:12 ~height:12 ~seed:104 in
    let mp_mixed_body =
      Printf.sprintf
        "--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"%s\"\r\nContent-Type: image/png\r\n\r\n%s\r\n--%s--\r\n"
        boundary
        mixed_name
        png_mixed
        boundary
    in
    let st_mixed_up, _, body_mixed_up =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "multipart/form-data; boundary=" ^ boundary ]
        ~body:mp_mixed_body
        ()
      |> split_response
    in
    Alcotest.(check int) "mixed utf8 filename upload 201" 201 st_mixed_up;
    let mixed_id =
      Yojson.Safe.from_string body_mixed_up |> member "data" |> member "id" |> to_string
    in
    let st_mixed_dl, hdrs_mixed_dl, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ mixed_id ^ "?download=1")
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "mixed ?download=1 200" 200 st_mixed_dl;
    Alcotest.(check (option string))
      "mixed download preserves ASCII stem fallback + RFC 5987"
      (Some "attachment; filename=\"report_.png\"; filename*=UTF-8''report_%ED%85%8C%EC%8A%A4%ED%8A%B8.png")
      (List.assoc_opt "content-disposition" hdrs_mixed_dl))
;;

(* Regression test for P0: live server initializes Process_eio; derivatives must
   run on the Eio fiber (not inside Eio_unix.run_in_systhread) so
   Process_eio.run_argv_with_status_split_or_refusal can enter Eio.Switch.run
   without raising Effect.Unhandled. *)
let test_derivatives_with_process_eio_init () =
  with_router (fun ~env ~fx:_ ~base_path:_ ~state:_ ~router ~worker ~player:_ ->
    Process_eio.init
      ~cwd_default:(Eio.Stdenv.cwd env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env);
    Fun.protect
      ~finally:Process_eio.reset_for_testing
      (fun () ->
         Alcotest.(check bool)
           "Process_eio initialized"
           true
           (Process_eio.is_initialized ());
         let open Yojson.Safe.Util in
         let png240 = make_png ~width:240 ~height:180 ~seed:77 in
         let st_up, _, body_up =
           dispatch_in_eio
             ~router
             ~meth:"POST"
             ~path:"/api/v1/attachments"
             ~auth_headers:worker
             ~headers:[ "Content-Type", "image/png" ]
             ~body:png240
             ()
           |> split_response
         in
         Alcotest.(check int) "png upload 201" 201 st_up;
         let png_id =
           Yojson.Safe.from_string body_up |> member "data" |> member "id" |> to_string
         in
         let st_thumb, hdrs_thumb, body_thumb =
           dispatch_in_eio
             ~router
             ~meth:"GET"
             ~path:("/api/v1/attachments/" ^ png_id ^ "?max_px=32")
             ~auth_headers:worker
             ~body:""
             ()
           |> split_response
         in
         Alcotest.(check int) "Process_eio active ?max_px=32 returns 200" 200 st_thumb;
         Alcotest.(check (option string))
           "thumb content-type"
           (Some "image/png")
           (List.assoc_opt "content-type" hdrs_thumb);
         (match Att.detect_image_dimensions body_thumb with
          | Some (w, h) ->
            Alcotest.(check bool) "thumb <= 160px" true (max w h <= 160 && min w h > 0)
          | None -> Alcotest.fail "thumb PNG unreadable under Process_eio");
         let st_gif_up, _, body_gif_up =
           dispatch_in_eio
             ~router
             ~meth:"POST"
             ~path:"/api/v1/attachments"
             ~auth_headers:worker
             ~headers:[ "Content-Type", "image/gif" ]
             ~body:valid_1x1_gif
             ()
           |> split_response
         in
         Alcotest.(check int) "gif upload 201" 201 st_gif_up;
         let gif_id =
           Yojson.Safe.from_string body_gif_up |> member "data" |> member "id" |> to_string
         in
         let st_png, hdrs_png, body_png =
           dispatch_in_eio
             ~router
             ~meth:"GET"
             ~path:("/api/v1/attachments/" ^ gif_id ^ "?format=png")
             ~auth_headers:worker
             ~body:""
             ()
           |> split_response
         in
         Alcotest.(check int) "Process_eio active ?format=png returns 200" 200 st_png;
         Alcotest.(check (option string))
           "transcoded content-type"
           (Some "image/png")
           (List.assoc_opt "content-type" hdrs_png);
         Alcotest.(check bool)
           "transcoded bytes sniff as PNG"
           true
           (Att.sniff_mime body_png = Some Att.Image_png);
         let st_media_png, _, body_media_png =
           dispatch_in_eio
             ~router
             ~meth:"GET"
             ~path:("/api/v1/media/" ^ gif_id ^ "?format=png")
             ~auth_headers:worker
             ~body:""
             ()
           |> split_response
         in
         Alcotest.(check int) "/api/v1/media/<id>?format=png 200" 200 st_media_png;
         Alcotest.(check bool)
           "media delegation ?format=png sniffs as PNG"
           true
           (Att.sniff_mime body_media_png = Some Att.Image_png)))
;;

let test_opaque_serve_and_ephemeral_scope () =
  with_router ~operator_keepers:[ "op-keeper" ] (fun ~env:_ ~fx ~base_path ~state:_ ~router ~worker ~player:_ ->
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"keeper-worker-1"
      ~engine_name:"worker-keeper";
    let store = Att.create ~base_path in
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
    (* 1. Opaque generated binary (FLAC) MUST always serve as octet-stream attachment, never inline *)
    let flac = "fLaC\x00\x00\x00\x22opaque-http-payload" in
    let opaque_meta =
      Att.put_opaque
        ~declared_mime:"audio/flac"
        ~filename:"clip.flac"
        ~origin:Att.Model_generated
        ~created_by:"keeper:music"
        ~retention:Att.Durable
        store
        ~bytes:flac
      |> Result.get_ok
    in
    let st_op, hdrs_op, body_op =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ opaque_meta.id)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "opaque GET 200" 200 st_op;
    Alcotest.(check string) "opaque raw bytes match" flac body_op;
    Alcotest.(check (option string))
      "opaque forced application/octet-stream"
      (Some "application/octet-stream")
      (List.assoc_opt "content-type" hdrs_op);
    Alcotest.(check (option string))
      "opaque forced Content-Disposition attachment (never inline)"
      (Some "attachment; filename=\"clip.flac\"")
      (List.assoc_opt "content-disposition" hdrs_op);
    Alcotest.(check (option string)) "opaque nosniff" (Some "nosniff") (List.assoc_opt "x-content-type-options" hdrs_op);
    Alcotest.(check (option string)) "opaque sandbox csp" (Some "default-src 'none'; sandbox") (List.assoc_opt "content-security-policy" hdrs_op);
    let st_service, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ opaque_meta.id)
        ~auth_headers:service
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "service principal denied member attachment 403" 403 st_service;
    let st_media_worker_durable, hdrs_media_worker_durable, body_media_worker_durable =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/media/" ^ opaque_meta.id)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "worker reads durable attachment via /api/v1/media/<id> 200" 200 st_media_worker_durable;
    Alcotest.(check string) "media durable bytes match" flac body_media_worker_durable;
    let has_vary_cookie hdrs =
      List.exists (fun (k, v) -> String.equal k "vary" && String.equal v "Cookie") hdrs
    in
    Alcotest.(check bool)
      "media durable carries Vary: Cookie"
      true
      (has_vary_cookie hdrs_media_worker_durable);
    let st_media_service_id, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/media/" ^ opaque_meta.id)
        ~auth_headers:service
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "service principal denied durable attachment via /api/v1/media/<id> 403" 403 st_media_service_id;
    let st_media_service_sha, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/media/" ^ hex opaque_meta)
        ~auth_headers:service
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "service principal denied durable attachment via /api/v1/media/<sha256> 403" 403 st_media_service_sha;
    let absent_sha = String.make 64 'd' in
    let st_media_service_absent, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/media/" ^ absent_sha)
        ~auth_headers:service
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "service principal gets uniform 403 on absent /api/v1/media/<sha256>" 403 st_media_service_absent;
    let st_media_worker_absent, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/media/" ^ absent_sha)
        ~auth_headers:worker
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "member still gets 404 on absent /api/v1/media/<sha256>" 404 st_media_worker_absent;
    (* 2. Ephemeral attachment scope: visible-keeper owners allowed; other members 403 *)
    let frame = make_png ~width:16 ~height:16 ~seed:205 in
    let eph_meta =
      Att.put
        ~origin:Att.Tool_capture
        ~created_by:"keeper:op-keeper"
        ~retention:(Att.Ephemeral { keeper = "op-keeper" })
        store
        ~bytes:frame
      |> Result.get_ok
    in
    let st_admin, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ eph_meta.id) ~auth_headers:admin ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "admin reads operator-keeper ephemeral 200" 200 st_admin;
    let st_other, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ eph_meta.id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "worker refused operator-keeper ephemeral 403" 403 st_other;
    (* A header that only names the owning Keeper is not a credential. *)
    List.iter
      (fun path ->
         let status, _, body =
           dispatch_in_eio
             ~router
             ~meth:"GET"
             ~path
             ~headers:[ "X-MASC-Keeper-Name", "op-keeper" ]
             ~body:""
             ()
           |> split_response
         in
         Alcotest.(check int) ("no credential: 401 " ^ path) 401 status;
         Alcotest.(check bool) ("no credential: no bytes " ^ path) false (String.equal frame body))
      [ "/api/v1/attachments/" ^ eph_meta.id
      ; "/api/v1/attachments/" ^ eph_meta.id ^ "/meta"
      ; "/api/v1/media/" ^ eph_meta.id
      ; "/api/v1/media/" ^ hex eph_meta
      ];
    (* [node(id:)] over HTTP asks the same judge for the same callers. *)
    let graphql_router =
      Http.Router.create ()
      |> Server_route.add
           Server_route.Ready_read_signed_in
           ~path:"/graphql"
           ~methods:[ `GET ]
           Server_routes_http_pages.handle_graphql
    in
    let node_errors ~sha256 auth_headers =
      let query =
        Printf.sprintf
          "{ node(id: %S) { ... on Attachment { attachmentId } } }"
          Masc.Graphql_node_ref.(encode (Attachment sha256))
      in
      let status, _, body =
        dispatch_in_eio
          ~router:graphql_router
          ~meth:"GET"
          ~path:("/graphql?query=" ^ Uri.pct_encode ~component:`Query_value query)
          ~auth_headers
          ~body:""
          ()
        |> split_response
      in
      Alcotest.(check int) "GraphQL answers 200" 200 status;
      let open Yojson.Safe.Util in
      let json = Yojson.Safe.from_string body in
      let messages =
        match member "errors" json with
        | `Null -> []
        | errors -> to_list errors |> List.map (fun e -> member "message" e |> to_string)
      in
      let attachment_id =
        match json |> member "data" |> member "node" with
        | `Null -> None
        | node -> node |> member "attachmentId" |> to_string_option
      in
      messages, attachment_id
    in
    Alcotest.(check (pair (list string) (option string)))
      "node: worker reads durable attachment"
      ([], Some opaque_meta.id)
      (node_errors ~sha256:opaque_meta.sha256 worker);
    Alcotest.(check (pair (list string) (option string)))
      "node: service refused durable attachment"
      ([ "member access requires an active workspace member" ], None)
      (node_errors ~sha256:opaque_meta.sha256 service);
    Alcotest.(check (pair (list string) (option string)))
      "node: admin reads operator-keeper ephemeral"
      ([], Some eph_meta.id)
      (node_errors ~sha256:eph_meta.sha256 admin);
    Alcotest.(check (pair (list string) (option string)))
      "node: worker refused operator-keeper ephemeral"
      ([ "ephemeral attachment belongs to another keeper" ], None)
      (node_errors ~sha256:eph_meta.sha256 worker);
    let st_other_meta, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ eph_meta.id ^ "/meta") ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "worker refused operator-keeper ephemeral /meta 403" 403 st_other_meta;
    (* Once worker's Person Keeper also pins identical frame, worker is permitted *)
    ignore
      (Att.put
         ~origin:Att.Tool_capture
         ~created_by:"keeper:worker-keeper"
         ~retention:(Att.Ephemeral { keeper = "worker-keeper" })
         store
         ~bytes:frame
       |> Result.get_ok);
    let st_other_after, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ eph_meta.id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "worker permitted after own keeper pins identical bytes 200" 200 st_other_after;
    (* Private Person Keeper ephemeral is readable by owner, refused to admin and colliding service *)
    let worker_frame = make_png ~width:16 ~height:16 ~seed:206 in
    let worker_eph =
      Att.put
        ~origin:Att.Tool_capture
        ~created_by:"keeper:worker-keeper"
        ~retention:(Att.Ephemeral { keeper = "worker-keeper" })
        store
        ~bytes:worker_frame
      |> Result.get_ok
    in
    let colliding_service =
      let service_id =
        match Authz_types.Service_id.of_string "worker-keeper" with
        | Ok id -> id
        | Error err ->
          Alcotest.fail ("service_id rejected: " ^ Authz_id.error_to_string err)
      in
      match
        Authz_service_credential.issue
          fx.zone
          ~service_id
          ~draw:(fun () -> Random_id.hex ~bytes:32)
      with
      | Ok cred -> Masc_test_rbac_fixture.service_headers cred
      | Error err ->
        Alcotest.fail
          ("colliding service credential issue failed: " ^ Authz_write.error_to_string err)
    in
    let st_worker_own, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ worker_eph.id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "worker reads own person-keeper ephemeral 200" 200 st_worker_own;
    let st_admin_private, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ worker_eph.id) ~auth_headers:admin ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "admin refused worker person-keeper ephemeral 403" 403 st_admin_private;
    let st_media_worker_own, hdrs_media_worker_own, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ worker_eph.id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "worker reads own person-keeper ephemeral via /api/v1/media/ 200" 200 st_media_worker_own;
    Alcotest.(check bool)
      "media ephemeral carries Vary: Cookie"
      true
      (has_vary_cookie hdrs_media_worker_own);
    let st_media_admin_private, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ worker_eph.id) ~auth_headers:admin ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "admin refused worker person-keeper ephemeral via /api/v1/media/ 403" 403 st_media_admin_private;
    let st_media_sha_admin_private, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ hex worker_eph) ~auth_headers:admin ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "admin refused worker person-keeper ephemeral via /api/v1/media/<sha256> 403" 403 st_media_sha_admin_private;
    let st_media_colliding_id, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ worker_eph.id) ~auth_headers:colliding_service ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "service named worker-keeper denied ephemeral via /api/v1/media/<id> 403" 403 st_media_colliding_id;
    let st_media_colliding_sha, _, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/media/" ^ hex worker_eph) ~auth_headers:colliding_service ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "service named worker-keeper denied ephemeral via /api/v1/media/<sha256> 403" 403 st_media_colliding_sha;
    Alcotest.(check (pair (list string) (option string)))
      "node: worker reads own person-keeper ephemeral"
      ([], Some worker_eph.id)
      (node_errors ~sha256:worker_eph.sha256 worker);
    Alcotest.(check (pair (list string) (option string)))
      "node: service named worker-keeper refused person-keeper ephemeral"
      ([ "member access requires an active workspace member" ], None)
      (node_errors ~sha256:worker_eph.sha256 colliding_service);
    let authz_state = (Authz_zone.snapshot fx.zone).Authz_zone.state in
    let colliding_caller = Masc_test_deps.service_caller "worker-keeper" in
    Alcotest.(check (list string))
      "service named worker-keeper has no attachment_readers"
      []
      (Server_auth_context.attachment_readers ~state:authz_state colliding_caller);
    Alcotest.(check bool)
      "may_read_attachment refuses durable for service"
      true
      (Server_auth_context.may_read_attachment ~state:authz_state ~caller:colliding_caller store opaque_meta = Ok false);
    Alcotest.(check bool)
      "may_read_attachment refuses name-colliding ephemeral for service"
      true
      (Server_auth_context.may_read_attachment ~state:authz_state ~caller:colliding_caller store worker_eph = Ok false))
;;

let test_mcp_attachment_resource () =
  with_router ~operator_keepers:[ "op-keeper" ]
    (fun ~env:_ ~fx ~base_path ~state ~router:_ ~worker:_ ~player:_ ->
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"keeper-worker-1"
      ~engine_name:"worker-keeper";
    (* Template discovery: masc://attachments/{id} advertised in resource_templates *)
    Alcotest.(check bool)
      "masc://attachments/{id} registered in Mcp_server.resource_templates"
      true
      (List.exists
         (fun (t : Masc.Mcp_server.mcp_resource_template) ->
            String.equal t.uri_template "masc://attachments/{id}")
         Masc.Mcp_server.resource_templates);
    let store = Att.create ~base_path in
    let png = make_png ~width:10 ~height:10 ~seed:42 in
    let meta =
      Att.put ~origin:Att.Model_generated ~created_by:"keeper" ~retention:Att.Durable store ~bytes:png
      |> Result.get_ok
    in
    let session ~role user_id =
      Masc_test_deps.gate_principal ~role (Authz_types.User_id.to_string user_id)
    in
    let owner = session ~role:Masc_domain.Worker fx.worker_user_id in
    let admin = session ~role:Masc_domain.Admin fx.admin_user_id in
    let service =
      Masc.Request_principal.of_caller (Masc_test_deps.service_caller "worker-keeper")
    in
    let uri_of id = "masc://attachments/" ^ id in
    let read ~sender id =
      Masc.Mcp_server_eio_resource.handle_read_resource_eio
        ~sender
        state
        (`Int 7)
        (Some (`Assoc [ "uri", `String (uri_of id) ]))
    in
    let uri = uri_of meta.id in
    let open Yojson.Safe.Util in
    let contents_of response =
      response |> member "result" |> member "contents" |> to_list
    in
    let error_code response =
      response |> member "error" |> member "code" |> to_int
    in
    let contents = contents_of (read ~sender:owner meta.id) in
    Alcotest.(check int) "one content entry" 1 (List.length contents);
    let item = List.hd contents in
    Alcotest.(check string) "uri echoed" uri (item |> member "uri" |> to_string);
    Alcotest.(check string) "mimeType" "image/png" (item |> member "mimeType" |> to_string);
    let blob_b64 = item |> member "blob" |> to_string in
    Alcotest.(check string) "decoded blob matches raw PNG" png (Base64.decode_exn blob_b64);
    (* The answers of the HTTP route: a member reads a durable attachment and
       what a Keeper they see holds, a service reads none. *)
    let held_by keeper ~seed =
      let held =
        Att.put
          ~origin:Att.Tool_capture
          ~created_by:("keeper:" ^ keeper)
          ~retention:(Att.Ephemeral { keeper })
          store
          ~bytes:(make_png ~width:10 ~height:10 ~seed)
        |> Result.get_ok
      in
      held.Att.id
    in
    let of_owner = held_by "worker-keeper" ~seed:43 in
    let of_operator = held_by "op-keeper" ~seed:44 in
    let check_reads what sender id =
      Alcotest.(check int) what 1 (List.length (contents_of (read ~sender id)))
    in
    let check_refused what ~code sender id =
      Alcotest.(check int) what code (error_code (read ~sender id))
    in
    check_reads "the owner reads what their Keeper holds" owner of_owner;
    check_refused "an administrator does not" ~code:(-32007) admin of_owner;
    check_refused "nor does a service with the Keeper's name" ~code:(-32007) service of_owner;
    check_reads "an administrator reads what an Operator Keeper holds" admin of_operator;
    check_refused "a member does not" ~code:(-32007) owner of_operator;
    check_refused "a service reads no durable attachment" ~code:(-32007) service meta.id;
    (* Invalid attachment id -> JSON-RPC Invalid_params (-32602) *)
    check_refused "invalid id jsonrpc code" ~code:(-32602) owner "not-valid";
    (* Absent valid id -> JSON-RPC -32602 Resource not found *)
    check_refused
      "missing id jsonrpc code"
      ~code:(-32602)
      owner
      ("att_" ^ String.make 64 'f'))
;;

let generate_tiny_mp4_in_eio () =
  let out = Filename.temp_file "masc_http_test_vid_" ".mp4" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove out with Sys_error _ -> ())
    (fun () ->
       match
         Process_eio.run_argv_with_status_split_or_refusal
           ~timeout_sec:10.0
           [ "ffmpeg"
           ; "-nostdin"
           ; "-hide_banner"
           ; "-loglevel"
           ; "error"
           ; "-y"
           ; "-f"
           ; "lavfi"
           ; "-i"
           ; "color=c=red:s=320x240:d=0.2:r=5"
           ; "-pix_fmt"
           ; "yuv420p"
           ; "-movflags"
           ; "+faststart"
           ; out
           ]
       with
       | Ok (Unix.WEXITED 0, _, _) when Sys.file_exists out ->
         let ic = open_in_bin out in
         let bytes =
           Fun.protect
             ~finally:(fun () -> close_in_noerr ic)
             (fun () -> really_input_string ic (in_channel_length ic))
         in
         if String.length bytes > 0 then Some bytes else None
       | _ -> None)
;;

let test_streamed_media_range () =
  with_router (fun ~env:_ ~fx:_ ~base_path:_ ~state:_ ~router ~worker ~player:_ ->
    let window = Masc.Http_h2_stream.Response_body.(slice_bytes * slices_in_h2) in
    let video = "\x00\x00\x00\x18ftypM4V \x00\x00\x00\x00M4V isom" ^
      String.init (window * 3) (fun index -> Char.chr (index land 0xff)) in
    let total = String.length video in
    let status, _, body = dispatch_in_eio ~router ~meth:"POST" ~path:"/api/v1/attachments"
        ~auth_headers:worker ~headers:[ "Content-Type", "video/mp4"; "X-Filename", "stream.mp4" ]
        ~body:video () |> split_response in
    Alcotest.(check int) "video fixture accepted" 201 status;
    let id = Yojson.Safe.(from_string body |> Util.member "data" |> Util.member "id" |> Util.to_string) in
    let read ~start ~length range =
      let writes = ref [] in
      let status, headers, received =
        dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ id)
          ~auth_headers:worker ~headers:[ "Range", range ] ~body:""
          ~on_write:(fun _ n -> writes := n :: !writes; `Written) () |> split_response
      in
      let header field expected =
        Alcotest.(check (option string)) field (Some expected) (List.assoc_opt field headers)
      in
      Alcotest.(check int) range 206 status;
      header "content-range" (Printf.sprintf "bytes %d-%d/%d" start (start + length - 1) total);
      header "content-length" (string_of_int length);
      header "cache-control" "private, no-store";
      header "accept-ranges" "bytes";
      header "x-content-type-options" "nosniff";
      Alcotest.(check string) "exact playback bytes" (String.sub video start length) received;
      if length > window then
        Alcotest.(check bool) "the transport receives bytes before the entire range is ready"
          true (List.for_all (fun n -> n < length) !writes && !writes <> [])
    in
    read ~start:0 ~length:1 "bytes=0-0";
    read ~start:0 ~length:total "bytes=0-";
    (* A seek may close the old stream while its first body write awaits
       acknowledgement. The dispatch joins the producer as well as the
       peer, so a flush left waiting on a disconnected peer cannot pass. *)
    let disconnect output _ =
      match response_body_offset (Buffer.contents output) with
      | Some off when Buffer.length output > off -> `Closed
      | None | Some _ -> `Written
    in
    let status, _, offered =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker ~headers:[ "Range", "bytes=0-" ] ~body:""
        ~on_write:disconnect () |> split_response
    in
    Alcotest.(check int) "disconnected during partial content" 206 status;
    let offered_length = String.length offered in
    Alcotest.(check bool) "only the first window was offered" true
      (offered_length > 0 && offered_length <= window);
    Alcotest.(check string) "the offered prefix" (String.sub video 0 offered_length) offered;
    let seek = window + 1 in
    read ~start:seek ~length:(total - seek) (Printf.sprintf "bytes=%d-" seek))
;;

let test_http_range_and_video_poster () =
  with_router (fun ~env ~fx:_ ~base_path:_ ~state:_ ~router ~worker ~player:_ ->
    let png = make_png ~width:16 ~height:16 ~seed:88 in
    let total = String.length png in
    let st_up, _, body_up =
      dispatch_in_eio
        ~router
        ~meth:"POST"
        ~path:"/api/v1/attachments"
        ~auth_headers:worker
        ~headers:[ "Content-Type", "image/png" ]
        ~body:png
        ()
      |> split_response
    in
    Alcotest.(check int) "upload 201" 201 st_up;
    let open Yojson.Safe.Util in
    let id = Yojson.Safe.from_string body_up |> member "data" |> member "id" |> to_string in
    (* Full GET advertises Accept-Ranges: bytes *)
    let st_200, hdrs_200, _ =
      dispatch_in_eio ~router ~meth:"GET" ~path:("/api/v1/attachments/" ^ id) ~auth_headers:worker ~body:"" ()
      |> split_response
    in
    Alcotest.(check int) "full GET 200" 200 st_200;
    Alcotest.(check (option string)) "Accept-Ranges bytes" (Some "bytes") (List.assoc_opt "accept-ranges" hdrs_200);
    (* Bounded Range: bytes=0-9 -> 206 *)
    let st_r1, hdrs_r1, body_r1 =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "Range", "bytes=0-9" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "bounded range 206" 206 st_r1;
    Alcotest.(check string) "bounded range slice" (String.sub png 0 10) body_r1;
    Alcotest.(check (option string))
      "bounded Content-Range"
      (Some (Printf.sprintf "bytes 0-9/%d" total))
      (List.assoc_opt "content-range" hdrs_r1);
    Alcotest.(check (option string)) "206 Accept-Ranges" (Some "bytes") (List.assoc_opt "accept-ranges" hdrs_r1);
    (* Open-ended Range: bytes=10- -> 206 *)
    let st_r2, hdrs_r2, body_r2 =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "Range", "bytes=10-" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "open-ended range 206" 206 st_r2;
    Alcotest.(check string) "open-ended slice" (String.sub png 10 (total - 10)) body_r2;
    Alcotest.(check (option string))
      "open-ended Content-Range"
      (Some (Printf.sprintf "bytes 10-%d/%d" (total - 1) total))
      (List.assoc_opt "content-range" hdrs_r2);
    (* Suffix Range: bytes=-8 -> 206 *)
    let st_r3, hdrs_r3, body_r3 =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "Range", "bytes=-8" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "suffix range 206" 206 st_r3;
    Alcotest.(check string) "suffix slice" (String.sub png (total - 8) 8) body_r3;
    Alcotest.(check (option string))
      "suffix Content-Range"
      (Some (Printf.sprintf "bytes %d-%d/%d" (total - 8) (total - 1) total))
      (List.assoc_opt "content-range" hdrs_r3);
    (* Out-of-bounds and malformed ranges -> 416 with Content-Range: bytes */<total> *)
    let st_416a, hdrs_416a, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "Range", "bytes=999999-" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "out-of-bounds range 416" 416 st_416a;
    Alcotest.(check (option string))
      "416 Content-Range"
      (Some (Printf.sprintf "bytes */%d" total))
      (List.assoc_opt "content-range" hdrs_416a);
    let st_416b, _, _ =
      dispatch_in_eio
        ~router
        ~meth:"GET"
        ~path:("/api/v1/attachments/" ^ id)
        ~auth_headers:worker
        ~headers:[ "Range", "bytes=20-10" ]
        ~body:""
        ()
      |> split_response
    in
    Alcotest.(check int) "inverted range 416" 416 st_416b;
    List.iter
      (fun bad_range ->
         let st_bad, _, _ =
           dispatch_in_eio
             ~router
             ~meth:"GET"
             ~path:("/api/v1/attachments/" ^ id)
             ~auth_headers:worker
             ~headers:[ "Range", bad_range ]
             ~body:""
             ()
           |> split_response
         in
         Alcotest.(check int) ("non-ASCII-digit range 416: " ^ bad_range) 416 st_bad)
      [ "bytes=0x10-0x20"; "bytes=1_0-2_0"; "bytes=+0-5"; "bytes=-+5" ];
    (* Video upload + ?poster=1 + ?format=png&max_px=160 with Process_eio.init active *)
    Process_eio.init
      ~cwd_default:(Eio.Stdenv.cwd env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env);
    Fun.protect
      ~finally:Process_eio.reset_for_testing
      (fun () ->
         match generate_tiny_mp4_in_eio () with
         | None -> ()
         | Some mp4_bytes ->
           let st_vid, _, body_vid =
             dispatch_in_eio
               ~router
               ~meth:"POST"
               ~path:"/api/v1/attachments"
               ~auth_headers:worker
               ~headers:[ "Content-Type", "video/mp4"; "X-Filename", "demo.mp4" ]
               ~body:mp4_bytes
               ()
             |> split_response
           in
           Alcotest.(check int) "video upload 201" 201 st_vid;
           let vdata = Yojson.Safe.from_string body_vid |> member "data" in
           let vid = vdata |> member "id" |> to_string in
           Alcotest.(check string) "video kind" "video" (vdata |> member "kind" |> to_string);
           Alcotest.(check string) "video mime" "video/mp4" (vdata |> member "mime_type" |> to_string);
           let st_p1, hdrs_p1, body_p1 =
             dispatch_in_eio
               ~router
               ~meth:"GET"
               ~path:("/api/v1/attachments/" ^ vid ^ "?poster=1&max_px=160")
               ~auth_headers:worker
               ~body:""
               ()
             |> split_response
           in
           Alcotest.(check int) "video ?poster=1&max_px=160 returns 200" 200 st_p1;
           Alcotest.(check (option string))
             "poster content-type"
             (Some "image/png")
             (List.assoc_opt "content-type" hdrs_p1);
           Alcotest.(check bool)
             "poster sniffs PNG"
             true
             (Att.sniff_mime body_p1 = Some Att.Image_png);
           let st_p2, hdrs_p2, body_p2 =
             dispatch_in_eio
               ~router
               ~meth:"GET"
               ~path:("/api/v1/attachments/" ^ vid ^ "?format=png&max_px=160")
               ~auth_headers:worker
               ~body:""
               ()
             |> split_response
           in
           Alcotest.(check int) "video ?format=png&max_px=160 returns 200" 200 st_p2;
           Alcotest.(check (option string))
             "video format=png content-type"
             (Some "image/png")
             (List.assoc_opt "content-type" hdrs_p2);
           Alcotest.(check string) "poster and format=png return identical cached PNG" body_p1 body_p2))
;;

let test_the_sweep_of_tool_results_leaves_attachments () =
  with_temp_base_path (fun base_path ->
    let attachments = Att.create ~base_path in
    let bytes = make_png ~width:8 ~height:8 ~seed:1 in
    let unnamed =
      Att.put ~origin:Att.User_upload ~created_by:"op" ~retention:Att.Durable attachments ~bytes
      |> Result.get_ok
    in
    let (Tool_output.Stored _) =
      Tool_blob_store.put
        (Tool_blob_store.create ~base_path)
        ~bytes:"a result nothing names"
        ~mime:"text/plain"
    in
    let report, deletion =
      Tool_result_sweep.sweep_ok ~base_path ~scope:Server_tool_blob_scope.scope
    in
    Alcotest.(check (list string)) "the sweep knows every entry" [] report.unclassified;
    Alcotest.(check int) "the unnamed tool result goes" 1 deletion.deleted;
    Alcotest.(check bool) "the unnamed attachment stays" true
      (Att.get_bytes_by_sha256 attachments ~sha256:unnamed.sha256 = Ok (Some bytes)))
;;

(* In a stored record JSON escapes hide the end of a media reference: an escaped
   quote right after the URL, an escaped newline between an unclosed [![[] and
   the embed. *)
let test_a_record_names_an_attachment_in_every_form () =
  with_temp_base_path (fun base_path ->
    let digest = String.make 64 'a' in
    let names text =
      Tool_blob_sweep.names_stored_bytes
        ~base_path
        ~path:(Filename.concat (Common.masc_dir_from_base_path ~base_path) "record.json")
        (`Assoc [ "text", `String text ])
    in
    List.iter
      (fun (form, text) -> Alcotest.(check bool) form true (names text))
      [ "canonical id", "see /api/v1/attachments/att_" ^ digest
      ; "media URL in an HTML attribute", "<img src=\"/api/v1/media/" ^ digest ^ "\">"
      ; "embed after an unclosed one", "![[draft\n![[media:" ^ digest ^ "]]"
      ];
    Alcotest.(check bool) "a digest on its own names nothing" false (names digest))
;;

let () =
  Alcotest.run
    "attachments_http_and_gc"
    [ ( "http, gc scope, and mcp resource"
      , [ Alcotest.test_case "TUI attaches an earlier opaque capture on re-upload" `Quick test_reused_opaque_upload_in_tui
        ; Alcotest.test_case "upload attempt and stored content" `Quick test_upload_attempt_identity
        ; Alcotest.test_case "HTTP upload/get/head/304/download/thumb/meta/media-delegation" `Quick test_http_auth_and_upload_variants
        ; Alcotest.test_case "HTTP ?max_px and ?format=png with Process_eio.init active" `Quick test_derivatives_with_process_eio_init
        ; Alcotest.test_case "start and seek streamed media" `Quick test_streamed_media_range
        ; Alcotest.test_case "HTTP Range 206/416 streaming and video ?poster=1" `Quick test_http_range_and_video_poster
        ; Alcotest.test_case "HTTP opaque attachment download-only and ephemeral keeper scope" `Quick test_opaque_serve_and_ephemeral_scope
        ; Alcotest.test_case "the sweep of tool results leaves attachments" `Quick test_the_sweep_of_tool_results_leaves_attachments
        ; Alcotest.test_case "a record names an attachment in every form" `Quick test_a_record_names_an_attachment_in_every_form
        ; Alcotest.test_case "MCP masc://attachments/{id} template, BlobResourceContents, and ephemeral scope" `Quick test_mcp_attachment_resource
        ] )
    ]
;;
