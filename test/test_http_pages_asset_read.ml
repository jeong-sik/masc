(** Asset handlers of [Server_routes_http_pages].

    The GraphQL Playground script and stylesheet are carried by the binary
    ([Embedded_playground]), so [GET /static/js/middleware.js] and
    [/static/css/middleware.css] answer wherever the binary is installed. The
    dashboard asset tests pin the statuses of a missing, unreadable or private
    bundle file. *)

open Alcotest

module Pages = Server_routes_http_pages
module Http = Masc.Http_server_eio

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_temp_dir f =
  let dir = Filename.temp_file "masc_http_pages_test" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let restore_env name = function
  | Some value -> Unix.putenv name value
  | None -> unsetenv name
;;

let with_env vars f =
  let original = List.map (fun (name, _) -> (name, Sys.getenv_opt name)) vars in
  List.iter (fun (name, value) -> Unix.putenv name value) vars;
  Fun.protect f ~finally:(fun () ->
    List.iter (fun (name, value) -> restore_env name value) original)
;;

let expected_dashboard_etag body =
  let hash = Digest.string body |> Digest.to_hex in
  String.sub hash 0 (min Pages.dashboard_etag_hex_chars (String.length hash))
;;

let test_dashboard_etag_of_body_content_hash () =
  let first = Pages.dashboard_etag_of_body "first body" in
  let second = Pages.dashboard_etag_of_body "second body" in
  check string "matches content digest" (expected_dashboard_etag "first body") first;
  check bool "changes when content changes" true (not (String.equal first second))
;;

let http1_dashboard_raw_response path =
  let router =
    Server_routes_http_routes_frontend.add_routes
      (Http.Router.create ())
  in
  let response_buf = Buffer.create 256 in
  let conn =
    Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
  in
  let request =
    Printf.sprintf "GET %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n\r\n" path
  in
  let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length request) request in
  let rec feed off =
    let remaining = Bigstringaf.length bytes - off in
    if remaining > 0 then begin
      let consumed = Httpun.Server_connection.read conn bytes ~off ~len:remaining in
      if consumed <= 0 then fail "HTTP/1 test connection made no read progress";
      feed (off + consumed)
    end
  in
  let rec flush () =
    match Httpun.Server_connection.next_write_operation conn with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string
               response_buf
               (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
             total + iov.len)
          0
          iovecs
      in
      Httpun.Server_connection.report_write_result conn (`Ok written);
      flush ()
    | `Yield | `Close _ -> ()
  in
  feed 0;
  flush ();
  Buffer.contents response_buf
;;

let http1_dashboard_asset_response path =
  let response = http1_dashboard_raw_response path in
  let body_offset =
    try Some (Str.search_forward (Str.regexp_string "\r\n\r\n") response 0 + 4)
    with Not_found -> None
  in
  match String.split_on_char ' ' response, body_offset with
  | _version :: code :: _, Some offset ->
    int_of_string code, String.sub response offset (String.length response - offset)
  | _ -> failf "invalid HTTP/1 response: %S" response
;;

let http2_dashboard_asset_response path =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let ledger =
    Masc.Http_h2_response_ledger.create
      ~max_pending_bytes:(H2_response_limits.max_pending_bytes ())
  in
  Masc.Http_h2_response_ledger.with_request ledger ~sw @@ fun () ->
  let router =
    Server_routes_http_routes_frontend.add_routes
      (Http.Router.create ())
  in
  let status = ref None in
  let response_body = Buffer.create 256 in
  let body_complete = ref false in
  let connection_error = ref false in
  let stream_error = ref false in
  let client =
    H2.Client_connection.create
      ~error_handler:(fun _ -> connection_error := true)
      ()
  in
  let request =
    H2.Request.create
      ~headers:(H2.Headers.of_list [ ":authority", "127.0.0.1:8935" ])
      ~scheme:"http"
      `GET
      path
  in
  let request_body =
    H2.Client_connection.request
      client
      request
      ~error_handler:(fun _ -> stream_error := true)
      ~response_handler:(fun response body ->
        status := Some (H2.Status.to_code response.H2.Response.status);
        let rec consume () =
          H2.Body.Reader.schedule_read
            body
            ~on_eof:(fun () -> body_complete := true)
            ~on_read:(fun buffer ~off ~len ->
              Buffer.add_string
                response_body
                (Bigstringaf.substring buffer ~off ~len);
              consume ())
        in
        consume ())
  in
  H2.Body.Writer.close request_body;
  let server =
    H2.Server_connection.create (fun h2_reqd ->
      (* The asset is answered at once, far inside the 90 s bound. *)
      let stream_end =
        Masc.Http_h2_stream.Stream_end.create
          ~stream_sw:sw
          ~clock:(Eio.Stdenv.clock env)
          ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
          ~request:(H2.Reqd.request h2_reqd)
          h2_reqd
      in
      let reqd =
        Masc.Http_reqd.of_h2
          ~stream_end
          ~ledger:(Masc.Http_h2_response_ledger.current_exn ())
          h2_reqd
      in
      Http.Router.dispatch router (Masc.Http_reqd.request reqd) reqd)
  in
  let transfer next_write report_write read =
    let rec drain progressed =
      match next_write () with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t H2.IOVec.t) ->
               let rec feed off remaining =
                 if remaining > 0 then begin
                   let consumed = read iov.buffer ~off ~len:remaining in
                   if consumed <= 0 then
                     fail "HTTP/2 in-memory connection made no read progress";
                   feed (off + consumed) (remaining - consumed)
                 end
               in
               feed iov.off iov.len;
               total + iov.len)
            0
            iovecs
        in
        report_write (`Ok written);
        drain true
      | `Yield | `Close _ -> progressed
    in
    drain false
  in
  let rec pump () =
    let client_progress =
      transfer
        (fun () -> H2.Client_connection.next_write_operation client)
        (H2.Client_connection.report_write_result client)
        (H2.Server_connection.read server)
    in
    let server_progress =
      transfer
        (fun () -> H2.Server_connection.next_write_operation server)
        (H2.Server_connection.report_write_result server)
        (H2.Client_connection.read client)
    in
    if !body_complete then ()
    else if client_progress || server_progress then pump ()
    else fail "HTTP/2 in-memory connection stalled before response completion"
  in
  pump ();
  check bool "no HTTP/2 connection error" false !connection_error;
  check bool "no HTTP/2 stream error" false !stream_error;
  match !status with
  | Some code -> code, Buffer.contents response_body
  | None -> fail "HTTP/2 response did not include a status"
;;

(* MASC_ASSETS_DIR names an empty directory, as in a server installed without
   assets/playground, where the page's script and stylesheet were a 404. *)
let test_playground_assets_are_served_from_the_binary () =
  let script = "static/js/middleware.js" in
  let files = [ script; "static/css/middleware.css" ] in
  with_temp_dir (fun empty_assets ->
    with_env [ "MASC_ASSETS_DIR", empty_assets ] (fun () ->
      List.iter (fun name ->
        check bool (name ^ " is carried by the binary") true
          (List.mem name Embedded_playground.file_list))
        files;
      List.iter (fun (protocol, request) ->
        List.iter (fun name ->
          let status, body = request ("/" ^ name) in
          check int (protocol ^ " answers /" ^ name) 200 status;
          (match Embedded_playground.read name with
           | Some embedded ->
             check bool (protocol ^ " sends the embedded bytes of " ^ name) true
               (String.equal embedded body)
           | None -> failf "%s is not embedded" name);
          check bool (protocol ^ " sends a body for " ^ name) true (body <> "");
          (* The page's boot script calls GraphQLPlayground.init. *)
          if String.equal name script then
            check bool (protocol ^ " sends a script that defines GraphQLPlayground") true
              (String_util.contains_substring body "GraphQLPlayground"))
          files)
        [ "HTTP/1", http1_dashboard_asset_response; "HTTP/2", http2_dashboard_asset_response ]))
;;

let with_dashboard_asset_tree f =
  with_temp_dir (fun assets ->
    let asset_dir = Filename.concat assets "dashboard/assets" in
    Fs_compat.mkdir_p asset_dir;
    with_env [ "MASC_ASSETS_DIR", assets ] (fun () -> f asset_dir))
;;

let test_dashboard_static_missing_statuses () =
  with_dashboard_asset_tree (fun _asset_dir ->
    let h1_status, _ =
      http1_dashboard_asset_response "/dashboard/assets/missing.js"
    in
    let h2_status, _ =
      http2_dashboard_asset_response "/dashboard/assets/missing.js"
    in
    check int "HTTP/1 missing asset" 404
      h1_status;
    check int "HTTP/2 missing asset" 404
      h2_status)
;;

let test_dashboard_static_read_error_statuses () =
  with_dashboard_asset_tree (fun asset_dir ->
    let linked = Filename.concat asset_dir "broken.js" in
    Out_channel.with_open_bin linked (fun oc -> Out_channel.output_string oc "linked bytes");
    Unix.link linked (Filename.concat asset_dir "second-name.js");
    let h1_status, h1_body =
      http1_dashboard_asset_response "/dashboard/assets/broken.js"
    in
    let h2_status, h2_body =
      http2_dashboard_asset_response "/dashboard/assets/broken.js"
    in
    check int "HTTP/1 asset read error" 503
      h1_status;
    check int "HTTP/2 asset read error" 503
      h2_status;
    List.iter
      (fun (protocol, body) ->
        check bool
          (protocol ^ " points to typed health recovery")
          true
          (String_util.contains_substring body "/health dashboard_surface.recovery"))
      [ "HTTP/1", h1_body; "HTTP/2", h2_body ])
;;

let test_report_snapshots_are_not_public_assets () =
  with_dashboard_asset_tree (fun asset_dir ->
    let snapshots = Filename.concat asset_dir "published-artifacts" in
    Unix.mkdir snapshots 0o755;
    let name = "artifact-0123456789abcdef0123456789abcdef-r1.json" in
    let snapshot = Filename.concat snapshots name in
    Out_channel.with_open_bin snapshot
      (fun oc -> Out_channel.output_string oc "private snapshot");
    Out_channel.with_open_bin (Filename.concat asset_dir "bundle.js")
      (fun oc -> Out_channel.output_string oc "dashboard asset");
    let nested = Filename.concat asset_dir "nested" in
    Unix.mkdir nested 0o755;
    Out_channel.with_open_bin (Filename.concat nested "bundle.js")
      (fun oc -> Out_channel.output_string oc "nested dashboard asset");
    Unix.symlink snapshots (Filename.concat asset_dir "snapshot-directory");
    Unix.symlink snapshot (Filename.concat asset_dir "snapshot-file.json");
    Unix.symlink snapshot (Filename.concat nested "snapshot.json");
    Unix.link snapshot (Filename.concat asset_dir "snapshot-hardlink.json");
    let private_paths =
      [ "/dashboard/assets/published-artifacts/" ^ name
      ; "/dashboard/assets/Published-Artifacts/" ^ name
      ; "/dashboard/assets/publiſhed-artifacts/" ^ name
      ; "/dashboard/assets/snapshot-directory/" ^ name
      ; "/dashboard/assets/snapshot-file.json"
      ; "/dashboard/assets/nested/snapshot.json"
      ; "/dashboard/assets/snapshot-hardlink.json"
      ] in
    List.iter (fun (protocol, request) ->
      List.iter (fun path ->
        let status, body = request path in
        check bool (protocol ^ " refuses " ^ path) true (status = 404 || status = 503);
        check bool (protocol ^ " does not return snapshot bytes for " ^ path) false
          (String_util.contains_substring body "private snapshot")) private_paths;
      List.iter (fun (path, expected) ->
        let status, body = request path in
        check int (protocol ^ " still serves " ^ path) 200 status;
        check string (protocol ^ " returns the asset bytes") expected body)
        [ "/dashboard/assets/bundle.js", "dashboard asset"
        ; "/dashboard/assets/nested/bundle.js", "nested dashboard asset" ])
      [ "HTTP/1", http1_dashboard_asset_response; "HTTP/2", http2_dashboard_asset_response ])
;;

let test_report_snapshot_exclusion_uses_directory_identity () =
  with_dashboard_asset_tree (fun asset_dir ->
    let snapshots = Filename.concat asset_dir "published-artifacts" in
    Unix.mkdir snapshots 0o755;
    Out_channel.with_open_bin (Filename.concat snapshots "snapshot.json")
      (fun oc -> Out_channel.output_string oc "private snapshot");
    let relative components = match Fs_compat.owned_relative_path components with
      | Ok path -> path | Error detail -> fail detail in
    let excluded = relative ["assets"; "published-artifacts"] in
    let read components =
      Fs_compat.load_single_link_regular_file_beneath
        ~root:(Filename.dirname asset_dir) ~excluded_directory:excluded (relative components) in
    check bool "the held protected directory is never read" true
      (Result.is_error (read ["assets"; "published-artifacts"; "snapshot.json"]));
    (* On case-insensitive filesystems long s can name the same directory even
       when the request uses a different spelling. Exercise that real alias. *)
    if Sys.file_exists (Filename.concat asset_dir "publiſhed-artifacts") then
      check bool "a Unicode alias of the protected directory names no file" true
        (match read ["assets"; "publiſhed-artifacts"; "snapshot.json"] with
         | Ok None -> true
         | Ok (Some _) | Error _ -> false))
;;

let relative_path components =
  match Fs_compat.owned_relative_path components with
  | Ok path -> path
  | Error detail -> fail detail
;;

let write_file path body =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc body)
;;

(* A new file under the name, as a build writes one: the bytes are written
   beside it and renamed over it. *)
let replace_file path body =
  let staged = path ^ ".staged" in
  write_file staged body;
  Unix.rename staged path
;;

let loaded_contents ~root components =
  match Fs_compat.load_single_link_regular_file_beneath ~root (relative_path components) with
  | Ok (Some contents) -> contents
  | Ok None -> fail "the file was not found"
  | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let reread =
  testable
    (fun fmt -> function
       | Fs_compat.Same_file -> Format.pp_print_string fmt "Same_file"
       | Fs_compat.Read contents -> Format.fprintf fmt "Read %S" contents.Fs_compat.content)
    (fun left right ->
       match left, right with
       | Fs_compat.Same_file, Fs_compat.Same_file -> true
       | Fs_compat.Read left, Fs_compat.Read right ->
         String.equal left.Fs_compat.content right.Fs_compat.content
       | Fs_compat.Same_file, Fs_compat.Read _ | Fs_compat.Read _, Fs_compat.Same_file -> false)
;;

(* What a reload answers, with the bytes alone standing for a read. *)
let reloaded ~root ~held components =
  match
    Fs_compat.reload_single_link_regular_file_beneath ~root ~held (relative_path components)
  with
  | Ok (Some answer) -> answer
  | Ok None -> fail "the file was not found"
  | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let read_of body =
  (* Only the bytes are compared, so any snapshot stands here. *)
  fun (held : Fs_compat.owned_regular_file_snapshot) ->
    Fs_compat.Read { Fs_compat.content = body; snapshot = held }
;;

let test_reload_does_not_read_the_file_it_holds () =
  with_temp_dir (fun root ->
    write_file (Filename.concat root "kept.js") "kept bytes";
    let held = (loaded_contents ~root [ "kept.js" ]).Fs_compat.snapshot in
    check reread "the file is as it was" Fs_compat.Same_file (reloaded ~root ~held [ "kept.js" ]))
;;

let test_reload_reads_a_replaced_file () =
  with_temp_dir (fun root ->
    let path = Filename.concat root "bundle.js" in
    write_file path "first bytes";
    let held = (loaded_contents ~root [ "bundle.js" ]).Fs_compat.snapshot in
    replace_file path "bytes of a new file";
    check
      reread
      "a new file under the name"
      (read_of "bytes of a new file" held)
      (reloaded ~root ~held [ "bundle.js" ]))
;;

let test_reload_reads_a_file_written_to_another_length () =
  with_temp_dir (fun root ->
    let path = Filename.concat root "index.html" in
    write_file path "short";
    let held = (loaded_contents ~root [ "index.html" ]).Fs_compat.snapshot in
    write_file path "written in place, longer";
    check int "the write kept the inode" held.Fs_compat.inode (Unix.stat path).Unix.st_ino;
    check
      reread
      "the same inode with another length"
      (read_of "written in place, longer" held)
      (reloaded ~root ~held [ "index.html" ]))
;;

let test_reload_keeps_the_checks_of_the_load () =
  with_temp_dir (fun root ->
    let path = Filename.concat root "linked.js" in
    write_file path "linked bytes";
    let held = (loaded_contents ~root [ "linked.js" ]).Fs_compat.snapshot in
    Unix.link path (Filename.concat root "second-name.js");
    check bool "a second hard link is refused" true
      (Result.is_error
         (Fs_compat.reload_single_link_regular_file_beneath
            ~root ~held (relative_path [ "linked.js" ])));
    let snapshots = Filename.concat root "published-artifacts" in
    Unix.mkdir snapshots 0o755;
    write_file (Filename.concat snapshots "snapshot.json") "private snapshot";
    let held =
      (loaded_contents ~root [ "published-artifacts"; "snapshot.json" ]).Fs_compat.snapshot
    in
    check bool "the excluded directory is refused to a caller that holds its file" true
      (Result.is_error
         (Fs_compat.reload_single_link_regular_file_beneath
            ~root
            ~excluded_directory:(relative_path [ "published-artifacts" ])
            ~held
            (relative_path [ "published-artifacts"; "snapshot.json" ]))))
;;

let absent_or_error =
  testable
    (fun fmt -> function
       | Ok None -> Format.pp_print_string fmt "no such file"
       | Ok (Some body) -> Format.fprintf fmt "bytes %S" body
       | Error detail -> Format.fprintf fmt "read error: %s" detail)
    ( = )
;;

let load_beneath ~root components =
  Fs_compat.load_single_link_regular_file_beneath ~root (relative_path components)
  |> Result.map (Option.map (fun (contents : Fs_compat.owned_regular_file_contents) ->
       contents.content))
  |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
;;

let other_case_names = [ "INDEX-48NNFFCC.JS"; "Index-48nnFfCc.js"; "index-48nnffcc.JS" ]

(* On a file system that folds case (APFS as macOS formats it) [openat] opens
   the entry under each of these names. On one that does not, the kernel
   already answers that there is no such entry. *)
let test_load_takes_only_the_listed_name () =
  with_temp_dir (fun root ->
    write_file (Filename.concat root "index-48nnffcc.js") "bundle bytes";
    Unix.mkdir (Filename.concat root "nested") 0o755;
    write_file (Filename.concat root "nested/chunk.js") "chunk bytes";
    check absent_or_error "the listed name" (Ok (Some "bundle bytes"))
      (load_beneath ~root [ "index-48nnffcc.js" ]);
    check absent_or_error "a listed directory and name" (Ok (Some "chunk bytes"))
      (load_beneath ~root [ "nested"; "chunk.js" ]);
    List.iter
      (fun name -> check absent_or_error name (Ok None) (load_beneath ~root [ name ]))
      other_case_names;
    check absent_or_error "another case of a directory" (Ok None)
      (load_beneath ~root [ "NESTED"; "chunk.js" ]);
    check absent_or_error "another case of a name in a directory" (Ok None)
      (load_beneath ~root [ "nested"; "Chunk.js" ]);
    let held = (loaded_contents ~root [ "index-48nnffcc.js" ]).Fs_compat.snapshot in
    check bool "a reload under another case does not answer with the held file" true
      (match
         Fs_compat.reload_single_link_regular_file_beneath
           ~root ~held (relative_path [ "INDEX-48NNFFCC.JS" ])
       with
       | Ok None -> true
       | Ok (Some (Fs_compat.Same_file | Fs_compat.Read _)) | Error _ -> false))
;;

(* Names for which the tree has no regular file. Before, each was a read
   error: ENOTDIR, ENAMETOOLONG and a leaf that is a directory. *)
let test_load_finds_no_file_where_the_tree_has_none () =
  with_temp_dir (fun root ->
    write_file (Filename.concat root "bundle.js") "bundle bytes";
    Unix.mkdir (Filename.concat root "nested") 0o755;
    check absent_or_error "a component before the last is a regular file" (Ok None)
      (load_beneath ~root [ "bundle.js"; "x" ]);
    check absent_or_error "a name longer than a directory entry can be" (Ok None)
      (load_beneath ~root [ String.make 300 'a' ^ ".js" ]);
    check absent_or_error "a long name below a directory" (Ok None)
      (load_beneath ~root [ "nested"; String.make 300 'a' ^ ".js" ]);
    check absent_or_error "the last component is a directory" (Ok None)
      (load_beneath ~root [ "nested" ]);
    check absent_or_error "a name the directory does not list" (Ok None)
      (load_beneath ~root [ "nested"; "missing.js" ]))
;;

(* What the exact name does not turn into "no such file". *)
let test_load_still_refuses_links () =
  with_temp_dir (fun root ->
    let target = Filename.concat root "target.js" in
    write_file target "target bytes";
    Unix.symlink target (Filename.concat root "symlink.js");
    Unix.mkdir (Filename.concat root "nested") 0o755;
    write_file (Filename.concat root "nested/chunk.js") "chunk bytes";
    Unix.symlink (Filename.concat root "nested") (Filename.concat root "linked-directory");
    check bool "a symbolic link under its listed name" true
      (Result.is_error (load_beneath ~root [ "symlink.js" ]));
    check bool "a symbolic link to a directory before the last component" true
      (Result.is_error (load_beneath ~root [ "linked-directory"; "chunk.js" ]));
    Unix.link target (Filename.concat root "second-name.js");
    check bool "a file with a second hard link" true
      (Result.is_error (load_beneath ~root [ "target.js" ])))
;;

(* The header block of a raw HTTP/1 response, names lowercased. *)
let response_headers response =
  let head =
    match Str.search_forward (Str.regexp_string "\r\n\r\n") response 0 with
    | offset -> String.sub response 0 offset
    | exception Not_found -> failf "no header block in %S" response
  in
  List.filter_map
    (fun line ->
       match String.index_opt line ':' with
       | None -> None
       | Some colon ->
         Some
           ( String.lowercase_ascii (String.sub line 0 colon)
           , String.trim (String.sub line (colon + 1) (String.length line - colon - 1)) ))
    (String.split_on_char '\n' (String.concat "" (String.split_on_char '\r' head)))
;;

(* A browser registers a service worker only from a script answered with a
   JavaScript type and no redirect, and checks it for an update on every
   visit; the manifest is read the same way. *)
let test_dashboard_root_files_answer_their_own_type_uncached () =
  with_dashboard_asset_tree (fun asset_dir ->
    let root = Filename.dirname asset_dir in
    write_file (Filename.concat root "sw.js") "self.addEventListener('push', () => {})";
    write_file (Filename.concat root "manifest.webmanifest") "{\"name\":\"MASC Dashboard\"}";
    write_file (Filename.concat root "index.html") "<!doctype html><title>shell</title>";
    List.iter
      (fun (file, content_type, body) ->
         let path = Pages.dashboard_root_file_path file in
         let response = http1_dashboard_raw_response path in
         check bool (path ^ " answers 200") true (String.starts_with ~prefix:"HTTP/1.1 200" response);
         let headers = response_headers response in
         check (option string) (path ^ " content-type") (Some content_type) (List.assoc_opt "content-type" headers);
         check (option string) (path ^ " cache-control") (Some Pages.dashboard_index_cache_control)
           (List.assoc_opt "cache-control" headers);
         check bool (path ^ " sends the file, not the page shell") true
           (String_util.contains_substring response body))
      [ Pages.Service_worker, "application/javascript; charset=utf-8", "addEventListener('push'"
      ; Pages.Web_app_manifest, "application/manifest+json", "MASC Dashboard"
      ];
    check (pair int bool) "HTTP/2 sends the worker" (200, true)
      (let status, body = http2_dashboard_asset_response "/dashboard/sw.js" in
       status, String_util.contains_substring body "addEventListener('push'");
    Unix.unlink (Filename.concat root "sw.js");
    let status, (_ : string) = http1_dashboard_asset_response "/dashboard/sw.js" in
    check int "a missing worker is a 404, not the page shell" 404 status)
;;

let test_dashboard_static_answers_only_the_listed_name () =
  with_dashboard_asset_tree (fun asset_dir ->
    write_file (Filename.concat asset_dir "index-48nnffcc.js") "bundle bytes";
    Unix.mkdir (Filename.concat asset_dir "nested") 0o755;
    List.iter
      (fun (protocol, request) ->
         check (pair int string) (protocol ^ " the listed name") (200, "bundle bytes")
           (request "/dashboard/assets/index-48nnffcc.js");
         List.iter
           (fun name ->
              let status, body = request ("/dashboard/assets/" ^ name) in
              check int (protocol ^ " " ^ name) 404 status;
              check bool (protocol ^ " " ^ name ^ " carries no asset bytes") false
                (String_util.contains_substring body "bundle bytes"))
           (other_case_names
            @ [ "index-48nnffcc.js/x"; String.make 300 'a' ^ ".js"; "nested" ]);
         (* A name the table took is asked again through the reload. *)
         check (pair int string) (protocol ^ " the listed name again") (200, "bundle bytes")
           (request "/dashboard/assets/index-48nnffcc.js"))
      [ "HTTP/1", http1_dashboard_asset_response; "HTTP/2", http2_dashboard_asset_response ])
;;

let test_dashboard_static_serves_a_replaced_asset () =
  with_dashboard_asset_tree (fun asset_dir ->
    List.iter
      (fun (protocol, name, request) ->
         let path = Filename.concat asset_dir name in
         let url = "/dashboard/assets/" ^ name in
         write_file path "first asset bytes";
         check (pair int string) (protocol ^ " first request") (200, "first asset bytes") (request url);
         check (pair int string) (protocol ^ " file as it was") (200, "first asset bytes") (request url);
         replace_file path "the asset after a rebuild";
         check
           (pair int string)
           (protocol ^ " new file under the name")
           (200, "the asset after a rebuild")
           (request url))
      [ "HTTP/1", "reread-h1.js", http1_dashboard_asset_response
      ; "HTTP/2", "reread-h2.js", http2_dashboard_asset_response
      ])
;;

let test_with_env_restores_missing_env_as_unset () =
  let name = "MASC_HTTP_PAGES_TEST_RESTORE_ENV" in
  unsetenv name;
  with_env [ name, "temporary" ] (fun () ->
    check (option string) "set in body" (Some "temporary") (Sys.getenv_opt name));
  check (option string) "unset after body" None (Sys.getenv_opt name)
;;

let test_graphql_small_json_estimator () =
  let module T = Pages.Graphql_transport_for_testing in
  let tiny : Yojson.Basic.t =
    `Assoc [ "data", `Assoc [ "__typename", `String "Query" ] ]
  in
  check bool "tiny response stays inline" true (T.is_small_graphql_json tiny);
  let medium_string : Yojson.Basic.t =
    `Assoc [ "data", `String (String.make 1024 'a') ]
  in
  check
    bool
    "1024-byte string exceeds conservative 2048 budget"
    false
    (T.is_small_graphql_json medium_string);
  let wide_list : Yojson.Basic.t =
    `List (List.init 200 (fun i -> `Int i))
  in
  check bool "wide list exceeds inline budget" false (T.is_small_graphql_json wide_list);
  check
    bool
    "custom tight budget rejects slightly larger object"
    false
    (T.is_small_graphql_json ~budget:16 tiny);
  check
    bool
    "custom sufficient budget accepts tiny object"
    true
    (T.is_small_graphql_json ~budget:128 tiny)
;;

let test_graphql_compressed_cache_hit_isolation_and_eviction () =
  let module T = Pages.Graphql_transport_for_testing in
  let body_a = String.make 4096 'a' in
  let digest_a = Digest.string body_a in
  check
    string
    "weak_etag_of_digest matches weak_etag_value"
    (Http.Response.weak_etag_value body_a)
    (Http.Response.weak_etag_of_digest digest_a);
  let cache =
    T.create_compressed_cache
      ~max_entries:2
      ~max_total_bytes:1024
      ~max_entry_bytes:512
      ~min_body_bytes:256
      ()
  in
  let calls = ref 0 in
  let fake_compress enc body =
    incr calls;
    match enc with
    | Masc.Http_response_payload.Prefer_gzip ->
      "gz:" ^ String.sub body 0 8, [ "content-encoding", "gzip"; Masc.Http_response_payload.vary_accept_encoding ]
    | Masc.Http_response_payload.Prefer_zstd ->
      "zs:" ^ String.sub body 0 8, [ "content-encoding", "zstd"; Masc.Http_response_payload.vary_accept_encoding ]
    | Masc.Http_response_payload.Identity_only ->
      body, [ Masc.Http_response_payload.vary_accept_encoding ]
  in
  (* Identity encoding never invokes compressor or populates cache. *)
  let id_body, id_headers =
    T.compress_with_cache
      ~cache
      ~accept_encoding:None
      ~compress:fake_compress
      ~digest:digest_a
      body_a
  in
  check string "identity returns raw body" body_a id_body;
  check
    (list (pair string string))
    "identity carries vary header"
    [ Masc.Http_response_payload.vary_accept_encoding ]
    id_headers;
  check int "identity makes 0 compressor calls" 0 !calls;
  check (pair int int) "identity leaves cache empty" (0, 0) (T.compressed_cache_stats cache);
  (* Small body below min_body_bytes compresses without polluting cache. *)
  let small_body = String.make 64 's' in
  let _ =
    T.compress_with_cache
      ~cache
      ~accept_encoding:(Some "gzip")
      ~compress:fake_compress
      ~digest:(Digest.string small_body)
      small_body
  in
  check int "small body invokes compressor" 1 !calls;
  check (pair int int) "small body not cached" (0, 0) (T.compressed_cache_stats cache);
  (* Gzip fill -> hit -> zstd encoding isolation. *)
  let gz1_body, gz1_hdrs =
    T.compress_with_cache
      ~cache
      ~accept_encoding:(Some "gzip")
      ~compress:fake_compress
      ~digest:digest_a
      body_a
  in
  let gz2_body, gz2_hdrs =
    T.compress_with_cache
      ~cache
      ~accept_encoding:(Some "gzip")
      ~compress:fake_compress
      ~digest:digest_a
      body_a
  in
  check int "gzip hit skips compressor" 2 !calls;
  check string "gzip cached body matches" gz1_body gz2_body;
  check (list (pair string string)) "gzip cached headers match" gz1_hdrs gz2_hdrs;
  let zs1_body, _ =
    T.compress_with_cache
      ~cache
      ~accept_encoding:(Some "zstd, gzip")
      ~compress:fake_compress
      ~digest:digest_a
      body_a
  in
  check int "zstd does not collide with gzip entry" 3 !calls;
  check bool "zstd output differs from gzip" true (not (String.equal gz1_body zs1_body));
  check int "cache holds 2 encoding entries" 2 (fst (T.compressed_cache_stats cache));
  (* Touch gzip entry so zstd entry is LRU; inserting body_b evicts zstd, not gzip. *)
  ignore
    (T.compress_with_cache
       ~cache
       ~accept_encoding:(Some "gzip")
       ~compress:fake_compress
       ~digest:digest_a
       body_a);
  check int "touching gzip stays a hit" 3 !calls;
  let body_b = String.make 4096 'b' in
  let digest_b = Digest.string body_b in
  ignore
    (T.compress_with_cache
       ~cache
       ~accept_encoding:(Some "gzip")
       ~compress:fake_compress
       ~digest:digest_b
       body_b);
  check int "body_b misses and evicts LRU" 4 !calls;
  check int "cache stays capped at max_entries=2" 2 (fst (T.compressed_cache_stats cache));
  ignore
    (T.compress_with_cache
       ~cache
       ~accept_encoding:(Some "gzip")
       ~compress:fake_compress
       ~digest:digest_a
       body_a);
  check int "MRU gzip entry still hits" 4 !calls;
  ignore
    (T.compress_with_cache
       ~cache
       ~accept_encoding:(Some "zstd")
       ~compress:fake_compress
       ~digest:digest_a
       body_a);
  check int "evicted LRU zstd entry misses" 5 !calls;
  (* Byte-cap multi-entry eviction and max_entry_bytes bypass. *)
  let byte_cache =
    T.create_compressed_cache
      ~max_entries:10
      ~max_total_bytes:250
      ~max_entry_bytes:200
      ~min_body_bytes:64
      ()
  in
  let sized_compress n _enc _body =
    String.make n 'x', [ "content-encoding", "gzip"; Masc.Http_response_payload.vary_accept_encoding ]
  in
  let put_sized label len =
    let raw = label ^ String.make 128 'p' in
    T.compress_with_cache
      ~cache:byte_cache
      ~accept_encoding:(Some "gzip")
      ~compress:(sized_compress len)
      ~digest:(Digest.string raw)
      raw
  in
  ignore (put_sized "one" 100);
  ignore (put_sized "two" 100);
  check (pair int int) "two 100B entries fit in 250B cap" (2, 200) (T.compressed_cache_stats byte_cache);
  ignore (put_sized "three" 180);
  check
    (pair int int)
    "180B entry evicts both older 100B entries to stay <= 250B"
    (1, 180)
    (T.compressed_cache_stats byte_cache);
  (* Oversized compressed entry (> max_entry_bytes=200) bypasses without evicting. *)
  let big_out, _ = put_sized "oversized" 220 in
  check int "oversized entry still returned" 220 (String.length big_out);
  check
    (pair int int)
    "oversized entry leaves existing cache intact"
    (1, 180)
    (T.compressed_cache_stats byte_cache)
;;

let () =
  run "http_pages_asset_read"
    [ ( "playground_assets"
      , [ test_case
            "served from the binary, with no assets directory"
            `Quick
            test_playground_assets_are_served_from_the_binary
        ] )
    ; ( "dashboard_assets"
      , [ test_case
            "H1/H2 missing static asset -> 404"
            `Quick
            test_dashboard_static_missing_statuses
        ; test_case
            "H1/H2 static asset read error -> 503"
            `Quick
            test_dashboard_static_read_error_statuses
        ; test_case
            "H1/H2 refuse static report snapshots"
            `Quick
            test_report_snapshots_are_not_public_assets
        ; test_case
            "snapshot exclusion uses directory identity"
            `Quick
            test_report_snapshot_exclusion_uses_directory_identity
        ; test_case
            "H1/H2 answer only the listed name"
            `Quick
            test_dashboard_static_answers_only_the_listed_name
        ; test_case
            "H1/H2 serve a replaced asset"
            `Quick
            test_dashboard_static_serves_a_replaced_asset
        ] )
    ; ( "reload"
      , [ test_case "the held file is not read" `Quick test_reload_does_not_read_the_file_it_holds
        ; test_case "a replaced file is read" `Quick test_reload_reads_a_replaced_file
        ; test_case
            "a file written to another length is read"
            `Quick
            test_reload_reads_a_file_written_to_another_length
        ; test_case "the checks of the load stay" `Quick test_reload_keeps_the_checks_of_the_load
        ] )
    ; ( "exact_name"
      , [ test_case "only the listed name is read" `Quick test_load_takes_only_the_listed_name
        ; test_case
            "no file where the tree has none"
            `Quick
            test_load_finds_no_file_where_the_tree_has_none
        ; test_case "links stay refused" `Quick test_load_still_refuses_links
        ] )
    ; ( "dashboard_etag"
      , [ test_case "body content hash" `Quick test_dashboard_etag_of_body_content_hash ] )
    ; ( "dashboard_root_files"
      , [ test_case "the worker and manifest answer their own type, uncached" `Quick
            test_dashboard_root_files_answer_their_own_type_uncached
        ] )
    ; ( "env_helper"
      , [ test_case "missing env restored as unset" `Quick
            test_with_env_restores_missing_env_as_unset
        ] )
    ; ( "graphql_transport"
      , [ test_case "small JSON estimator enforces inline byte budget" `Quick
            test_graphql_small_json_estimator
        ; test_case "compressed-body cache hit, encoding isolation, LRU and byte-cap eviction"
            `Quick test_graphql_compressed_cache_hit_isolation_and_eviction
        ] )
    ]
;;
