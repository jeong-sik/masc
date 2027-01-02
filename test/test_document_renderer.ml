open Masc

let test_png_1x1 =
  (* Minimal valid 1x1 RGB PNG (IHDR + IDAT + IEND). *)
  "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0\x00\x00\x00\x00IEND\xaeB`\x82"
;;

let test_pdf_bytes = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

let sha256 = Agent_core_sha256.digest_string

let with_temp_base fn =
  let dir = Filename.temp_dir "masc-doc-renderer-test-" "" in
  Fun.protect
    ~finally:(fun () ->
      try Fs_compat.remove_tree dir with
      | Sys_error _ | Unix.Unix_error _ -> ())
    (fun () -> fn dir)
;;

let make_renderer ?(digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111") ?(rev = "1") () =
  { Document_renderer.runtime = Lane_addon_types.Docker
  ; image_digest = digest
  ; revision = rev
  }
;;

let make_bad_tar_with_typeflag ~name ~typeflag =
  let header = Bytes.make 512 '\000' in
  Bytes.blit_string name 0 header 0 (String.length name);
  Bytes.blit_string "0000644\000" 0 header 100 8;
  Bytes.blit_string "0000000\000" 0 header 108 8;
  Bytes.blit_string "0000000\000" 0 header 116 8;
  Bytes.blit_string "00000000000\000" 0 header 124 12;
  Bytes.blit_string "00000000000\000" 0 header 136 12;
  Bytes.fill header 148 8 ' ';
  Bytes.set header 156 typeflag;
  Bytes.blit_string "ustar\000" 0 header 257 6;
  Bytes.blit_string "00" 0 header 263 2;
  let sum = ref 0 in
  for i = 0 to 511 do
    sum := !sum + Char.code (Bytes.get header i)
  done;
  let chk = Printf.sprintf "%06o\000 " !sum in
  Bytes.blit_string chk 0 header 148 8;
  Bytes.to_string header ^ String.make 1024 '\000'
;;

let test_tar_security () =
  let archive =
    match Document_renderer_tar.create_tar [ "manifest.json", "{}"; "page-1.png", test_png_1x1 ] with
    | Ok s -> s
    | Error e -> Alcotest.fail e
  in
  (match
     Document_renderer_tar.extract_closed
       ~allowed:(fun n -> n = "manifest.json" || n = "page-1.png")
       ~max_bytes:Document_renderer.render_output_max_bytes
       archive
   with
   | Ok [ ("manifest.json", "{}"); ("page-1.png", png) ] ->
     Alcotest.(check string) "png roundtrip" test_png_1x1 png
   | Ok _ -> Alcotest.fail "unexpected entries"
   | Error e -> Alcotest.fail (Document_renderer_tar.error_to_string e));
  let symlink_tar = make_bad_tar_with_typeflag ~name:"page-1.png" ~typeflag:'2' in
  (match
     Document_renderer_tar.extract_closed
       ~allowed:(fun _ -> true)
       ~max_bytes:100_000
       symlink_tar
   with
   | Error (Document_renderer_tar.Unsupported_entry_type { typeflag = '2'; _ }) -> ()
   | Error
       ( Document_renderer_tar.Unsupported_entry_type _
       | Document_renderer_tar.Truncated_archive
       | Document_renderer_tar.Bad_checksum _
       | Document_renderer_tar.Invalid_header _
       | Document_renderer_tar.Invalid_path _
       | Document_renderer_tar.Disallowed_entry _
       | Document_renderer_tar.Duplicate_entry _
       | Document_renderer_tar.Output_too_large _ )
   | Ok _ -> Alcotest.fail "symlink entry must be rejected");
  let traversal_tar = make_bad_tar_with_typeflag ~name:"../evil.png" ~typeflag:'0' in
  (match
     Document_renderer_tar.extract_closed
       ~allowed:(fun _ -> true)
       ~max_bytes:100_000
       traversal_tar
   with
   | Error (Document_renderer_tar.Invalid_path _) -> ()
   | Error
       ( Document_renderer_tar.Unsupported_entry_type _
       | Document_renderer_tar.Truncated_archive
       | Document_renderer_tar.Bad_checksum _
       | Document_renderer_tar.Invalid_header _
       | Document_renderer_tar.Disallowed_entry _
       | Document_renderer_tar.Duplicate_entry _
       | Document_renderer_tar.Output_too_large _ )
   | Ok _ -> Alcotest.fail "path traversal entry must be rejected");
  (match
     Document_renderer_tar.extract_closed
       ~allowed:(fun n -> n = "manifest.json")
       ~max_bytes:100_000
       archive
   with
   | Error (Document_renderer_tar.Disallowed_entry "page-1.png") -> ()
   | Error
       ( Document_renderer_tar.Disallowed_entry _
       | Document_renderer_tar.Unsupported_entry_type _
       | Document_renderer_tar.Truncated_archive
       | Document_renderer_tar.Bad_checksum _
       | Document_renderer_tar.Invalid_header _
       | Document_renderer_tar.Invalid_path _
       | Document_renderer_tar.Duplicate_entry _
       | Document_renderer_tar.Output_too_large _ )
   | Ok _ -> Alcotest.fail "disallowed filename must be rejected");
  (match
     Document_renderer_tar.extract_closed
       ~allowed:(fun _ -> true)
       ~max_bytes:10
       archive
   with
   | Error (Document_renderer_tar.Output_too_large _) -> ()
   | Error
       ( Document_renderer_tar.Unsupported_entry_type _
       | Document_renderer_tar.Truncated_archive
       | Document_renderer_tar.Bad_checksum _
       | Document_renderer_tar.Invalid_header _
       | Document_renderer_tar.Invalid_path _
       | Document_renderer_tar.Disallowed_entry _
       | Document_renderer_tar.Duplicate_entry _ )
   | Ok _ -> Alcotest.fail "oversized archive must be rejected")
;;

let test_container_isolation_args () =
  let args =
    Document_renderer.container_create_arguments
      ~runtime:Lane_addon_types.Docker
      ~name:"masc-doc-test"
      ~instance_id:"inst-1"
      ~scope:"document-renderer:scope"
      ~image:"sha256:abcd"
      (Document_renderer.Render Document_format.Docx)
  in
  let has_pair a b =
    let rec loop = function
      | x :: y :: rest -> (x = a && y = b) || loop (y :: rest)
      | _ -> false
    in
    loop args
  in
  Alcotest.(check bool) "pull never" true (has_pair "--pull" "never");
  Alcotest.(check bool) "network none" true (has_pair "--network" "none");
  Alcotest.(check bool) "cap drop ALL" true (has_pair "--cap-drop" "ALL");
  Alcotest.(check bool) "read-only" true (List.mem "--read-only" args);
  Alcotest.(check bool) "tmpfs present" true (List.mem "--tmpfs" args);
  Alcotest.(check bool) "no host bind mount" false (List.mem "--mount" args);
  Alcotest.(check bool) "no volume flag" false (List.mem "-v" args)
;;

let nameserver = "192.0.2.53"

(* Apple container as the renderer asks it. The image and each VM are files
   beside this program. A build finds its packages only through [nameserver], and
   none comes of a quiet one, which the real engine never ends. A
   VM boots the image its tag named at create, or the one in [moved-to]. With
   [create-breaks] there, create makes the VM and then fails. The worker answers
   with what it was given, and like the real one it needs a /tmp it can write on
   a read-only root. *)
let apple_container =
  {|#!/usr/bin/env python3
import json, pathlib, sys
root = pathlib.Path(__file__).parent
argv = sys.argv[1:]
image = root / 'image.json'
def emit(value): print(json.dumps(value), flush=True)
def after(flag): return argv[argv.index(flag) + 1]
def labels(): return dict(pair.split('=', 1) for flag, pair in zip(argv, argv[1:]) if flag == '--label')
def vm(name): return root / (name + '.vm')
if argv[:2] == ['system', 'status']:
    emit({'status': 'running', 'paths': {'appRoot': '/fixture'}})
elif argv[0] == 'build':
    assert (pathlib.Path(argv[-1]) / 'Dockerfile').is_file(), argv
    if '--quiet' in argv or '--dns' not in argv or after('--dns') != (root / 'nameserver').read_text(): sys.exit(1)
    image.write_text(json.dumps({'tag': after('--tag'), 'digest': 'sha256:' + 'a' * 64, 'labels': labels()}))
elif argv[:2] == ['image', 'inspect']:
    if not image.exists(): sys.exit(1)
    built = json.loads(image.read_text())
    assert argv[2] == built['tag'], argv
    emit([{'configuration': {'descriptor': {'digest': built['digest']}}, 'variants': [
        {'platform': {'os': 'linux', 'architecture': 'amd64'}, 'config': {'config': {}}},
        {'platform': {'os': 'linux', 'architecture': 'arm64'}, 'config': {'config': {'Labels': built['labels']}}}]}])
elif argv[0] == 'create':
    built, name, moved = json.loads(image.read_text()), after('--name'), root / 'moved-to'
    assert argv[argv.index('--') + 1] == built['tag'], argv
    where, options = after('--tmpfs').split(':', 1)
    limits = [option for option in options.split(',') if option not in ('rw', 'noexec', 'nosuid', 'nodev')]
    assert all(option.split('=')[0] in ('size', 'mode') for option in limits), argv
    vm(name).write_text(json.dumps({'id': name, 'writable': where == '/tmp', 'configuration': {
        'id': name, 'labels': labels(), 'readOnly': '--read-only' in argv, 'networks': [],
        'resources': {'cpus': int(after('--cpus')), 'memoryInBytes': int(after('--memory')[:-1]) * 1048576},
        'image': {'descriptor': {'digest': moved.read_text() if moved.exists() else built['digest']}},
        'capAdd': [], 'capDrop': [after('--cap-drop')], 'publishedPorts': [], 'publishedSockets': []}}))
    if (root / 'create-breaks').exists(): sys.exit(1)
    print(name, flush=True)
elif argv[0] == 'inspect':
    emit([json.loads(vm(argv[1]).read_text())])
elif argv[0] == 'start':
    (root / 'started').touch()
    given = sys.stdin.buffer.read()
    if not json.loads(vm(argv[-1]).read_text())['writable']: sys.exit(1)
    sys.stdout.buffer.write(given)
elif argv[0] == 'list':
    emit([json.loads(path.read_text()) for path in root.glob('*.vm')])
elif argv[0] == 'delete':
    vm(argv[-1]).unlink()
else: sys.exit(2)
|}
;;

let write_file path contents =
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch contents)
;;

let vms_in dir =
  Sys.readdir dir |> Array.to_list |> List.filter (fun name -> Filename.check_suffix name ".vm")
;;

let with_apple_container fn =
  with_temp_base (fun dir ->
    let program = Filename.concat dir "container" in
    write_file program apple_container;
    write_file (Filename.concat dir "nameserver") nameserver;
    Unix.chmod program 0o700;
    Eio_main.run (fun env ->
      Process_eio.init
        ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
        ~proc_mgr:(Eio.Stdenv.process_mgr env)
        ~clock:(Eio.Stdenv.clock env);
      Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
        let runner =
          Document_renderer.container_runner
            ~runtime:(fun () -> Ok Lane_addon_types.Apple_container)
            ~command:(fun (_ : Lane_addon_types.runtime) -> program)
        in
        fn ~dir ~program runner)))
;;

let build_apple_image program =
  Document_renderer_image.setup
    ~command:program
    ~nameserver:(fun () -> Ok (Ipaddr.of_string_exn nameserver))
    ~runtime:Lane_addon_types.Apple_container
    ()
;;

let resolved (runner : Document_renderer.runner) =
  match runner.resolve_renderer () with
  | Ok renderer -> renderer
  | Error _ -> Alcotest.fail "the image that was just built must be found"
;;

let test_apple_container_converts_a_document () =
  with_apple_container (fun ~dir ~program runner ->
    (match runner.resolve_renderer () with
     | Error Document_renderer.Image_missing -> ()
     | Ok _ | Error _ -> Alcotest.fail "nothing is built yet");
    (match build_apple_image program with
     | Ok Document_renderer_image.Built -> ()
     | Ok Document_renderer_image.Already_built | Error _ ->
       Alcotest.fail "the first setup must build the image");
    (match build_apple_image program with
     | Ok Document_renderer_image.Already_built -> ()
     | Ok Document_renderer_image.Built | Error _ ->
       Alcotest.fail "the image this binary built must not be built again");
    let document = "PK\x03\x04\x00\r\n\xff" ^ String.make 200_000 '\x00' in
    (match
       runner.run
         ~renderer:(resolved runner)
         ~base_path:dir
         ~op:(Document_renderer.Render Document_format.Docx)
         ~stdin:document
     with
     | Document_renderer.Reply_tar { stdout; stderr = _ } ->
       Alcotest.(check bool) "the worker got and gave every byte" true
         (String.equal document stdout)
     | Document_renderer.Reply_refused _ | Document_renderer.Reply_unavailable _ ->
       Alcotest.fail "the worker must answer");
    Alcotest.(check (list string)) "the VM is gone" [] (vms_in dir))
;;

let test_no_usable_nameserver_builds_no_apple_image () =
  with_apple_container (fun ~dir ~program _ ->
    (match
       Document_renderer_image.setup
         ~command:program
         ~nameserver:(fun () -> Error "the host names no usable resolver")
         ~runtime:Lane_addon_types.Apple_container
         ()
     with
     | Error (Document_renderer_image.Image_not_built { reason; image = _ }) ->
       Alcotest.(check string) "why" "the host names no usable resolver" reason
     | Ok _ -> Alcotest.fail "a builder that resolves no name cannot build the image");
    Alcotest.(check bool) "nothing was built" false
      (Sys.file_exists (Filename.concat dir "image.json")))
;;

let test_an_apple_vm_of_another_image_is_not_started () =
  with_apple_container (fun ~dir ~program runner ->
    ignore (build_apple_image program);
    let renderer = resolved runner in
    write_file (Filename.concat dir "moved-to") ("sha256:" ^ String.make 64 'b');
    (match
       runner.run
         ~renderer
         ~base_path:dir
         ~op:(Document_renderer.Render Document_format.Docx)
         ~stdin:"document"
     with
     | Document_renderer.Reply_unavailable (Document_renderer.Spawn_failed _) -> ()
     | Document_renderer.Reply_unavailable _
     | Document_renderer.Reply_tar _
     | Document_renderer.Reply_refused _ ->
       Alcotest.fail "a VM of another image must be refused");
    Alcotest.(check bool) "it never ran" false (Sys.file_exists (Filename.concat dir "started"));
    Alcotest.(check (list string)) "the VM is gone" [] (vms_in dir))
;;

let test_an_apple_vm_whose_create_failed_is_removed () =
  with_apple_container (fun ~dir ~program runner ->
    ignore (build_apple_image program);
    let renderer = resolved runner in
    write_file (Filename.concat dir "create-breaks") "";
    (match
       runner.run
         ~renderer
         ~base_path:dir
         ~op:(Document_renderer.Render Document_format.Docx)
         ~stdin:"document"
     with
     | Document_renderer.Reply_unavailable (Document_renderer.Spawn_failed _) -> ()
     | Document_renderer.Reply_unavailable _
     | Document_renderer.Reply_tar _
     | Document_renderer.Reply_refused _ ->
       Alcotest.fail "a failed create must be told");
    Alcotest.(check (list string)) "the VM is gone" [] (vms_in dir))
;;

let test_the_apple_sweep_leaves_other_servers_alone () =
  with_apple_container (fun ~dir ~program:_ runner ->
    let vm name base_path =
      write_file
        (Filename.concat dir (name ^ ".vm"))
        (Yojson.Safe.to_string
           (`Assoc
             [ "id", `String name
             ; ( "configuration"
               , `Assoc
                   [ "id", `String name
                   ; ( "labels"
                     , `Assoc
                         [ ( Lane_addon_engine.scope_label
                           , `String (Document_renderer.container_scope ~base_path) )
                         ] )
                   ] )
             ]))
    in
    vm "left-behind" dir;
    vm "another-server" "/another/workspace";
    Alcotest.(check (result int string)) "one was left behind" (Ok 1)
      (runner.sweep_orphans ~base_path:dir);
    Alcotest.(check (list string)) "the other server's stays" [ "another-server.vm" ] (vms_in dir))
;;

let test_rendition_invariants_and_etag () =
  let r1 = make_renderer ~rev:"1" () in
  let r2 = make_renderer ~rev:"2" () in
  let src_sha = sha256 "doc-bytes" in
  let png_sha = sha256 test_png_1x1 in
  let pdf_sha = sha256 test_pdf_bytes in
  let txt_sha = sha256 "hello" in
  let valid_pdf =
    Document_renderer.make_rendition
      ~source_sha256:src_sha
      ~renderer:r1
      ~format:Document_format.Pdf
      ~pages:
        (Document_renderer.From_pdf
           { boxes = [ { index = 1; width_pt = 595.0; height_pt = 842.0 } ]
           ; first = { index = 1; png_sha256 = png_sha; width_px = 1; height_px = 1 }
           })
      ~pdf:(Document_renderer.Pdf_ready { sha256 = pdf_sha })
      ~text:Document_renderer.Builtin_pdf_reader
  in
  Alcotest.(check bool) "valid PDF rendition" true (Result.is_ok valid_pdf);
  let bad_hwp =
    Document_renderer.make_rendition
      ~source_sha256:src_sha
      ~renderer:r1
      ~format:Document_format.Hwp
      ~pages:
        (Document_renderer.From_pdf
           { boxes = [ { index = 1; width_pt = 595.0; height_pt = 842.0 } ]
           ; first = { index = 1; png_sha256 = png_sha; width_px = 1; height_px = 1 }
           })
      ~pdf:(Document_renderer.Pdf_ready { sha256 = pdf_sha })
      ~text:(Document_renderer.Extracted { sha256 = txt_sha })
  in
  Alcotest.(check bool) "HWP cannot be From_pdf" true (Result.is_error bad_hwp);
  let etag1 = Document_renderer.rendition_etag ~renderer:r1 ~content_digest:png_sha in
  let etag2 = Document_renderer.rendition_etag ~renderer:r2 ~content_digest:png_sha in
  Alcotest.(check bool) "ETag changes with renderer revision" true (etag1 <> etag2);
  let unavail_json = Document_renderer.outcome_to_json (Document_renderer.Unavailable Image_missing) in
  Alcotest.(check bool) "Unavailable is not decodable as cached outcome" true
    (Result.is_error (Document_renderer.outcome_of_json unavail_json));
  let valid_rendition = Result.get_ok valid_pdf in
  let encoded = Yojson.Safe.to_string (Document_renderer.outcome_to_json (Rendered valid_rendition)) in
  let decoded = Document_renderer.outcome_of_json (Yojson.Safe.from_string encoded) in
  Alcotest.(check bool) "Rendered outcome JSON roundtrips" true (Result.is_ok decoded)
;;

let test_office_cache_pages_and_gc () =
  with_temp_base (fun base_path ->
    let renderer_ref = ref (make_renderer ~rev:"1" ()) in
    let render_calls = ref 0 in
    let page_calls = ref 0 in
    let available = ref false in
    let runner : Document_renderer.runner =
      { resolve_renderer =
          (fun () ->
            if !available then Ok !renderer_ref else Error Document_renderer.Image_missing)
      ; run =
          (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
            match op with
            | Document_renderer.Render Document_format.Docx ->
              incr render_calls;
              let manifest =
                {|{"format":"docx","pages_kind":"from_pdf","boxes":[{"index":1,"width_pt":595,"height_pt":842},{"index":2,"width_pt":595,"height_pt":842}],"first":{"index":1,"width_px":1,"height_px":1}}|}
              in
              let tar =
                Result.get_ok
                  (Document_renderer_tar.create_tar
                     [ "manifest.json", manifest
                     ; "document.pdf", test_pdf_bytes
                     ; "page-1.png", test_png_1x1
                     ; "text.md", "# Title\n\n한글 본문"
                     ])
              in
              Document_renderer.Reply_tar { stdout = tar; stderr = "" }
            | Document_renderer.Page 2 ->
              incr page_calls;
              let tar =
                Result.get_ok (Document_renderer_tar.create_tar [ "page-2.png", test_png_1x1 ])
              in
              Document_renderer.Reply_tar { stdout = tar; stderr = "" }
            | Document_renderer.Render
                ( Document_format.Pdf
                | Document_format.Hwp
                | Document_format.Hwpx
                | Document_format.Doc
                | Document_format.Xls
                | Document_format.Xlsx
                | Document_format.Ppt
                | Document_format.Pptx )
            | Document_renderer.Page _
            | Document_renderer.Pdf _
            | Document_renderer.Export _
            | Document_renderer.Export_page _
            | Document_renderer.Look _
            | Document_renderer.Workbook_losses ->
              Document_renderer.Reply_unavailable (Output_invalid "unexpected op"))
      ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
      }
    in
    let src_bytes = "fake-docx-source" in
    let src_sha = sha256 src_bytes in
    (* Unavailable must NOT be cached: flipping available=true immediately succeeds. *)
    (match
       Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Document_renderer.Unavailable Document_renderer.Image_missing -> ()
     | Document_renderer.Unavailable
         ( Document_renderer.Engine_unreachable _
         | Document_renderer.Spawn_failed _
         | Document_renderer.Timed_out
         | Document_renderer.Output_invalid _
         | Document_renderer.Cancelled )
     | Document_renderer.Rendered _
     | Document_renderer.Refused _ ->
       Alcotest.fail "expected Image_missing while unavailable");
    available := true;
    (match
       Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Document_renderer.Rendered r ->
       Alcotest.(check int) "page count" 2 (Document_renderer.page_count r)
     | Document_renderer.Refused _ | Document_renderer.Unavailable _ ->
       Alcotest.fail "expected Rendered after becoming available");
    (* Second call must hit cache without re-running worker. *)
    ignore
      (Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ());
    Alcotest.(check int) "render ran once" 1 !render_calls;
    (* Page 2 renders on demand and caches; page 3 is out of range. *)
    (match
       Document_renderer.get_page_png
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ~page:2
         ()
     with
     | Ok (png, _, _) -> Alcotest.(check string) "page 2 png" test_png_1x1 png
     | Error _ -> Alcotest.fail "page 2 should succeed");
    ignore
      (Document_renderer.get_page_png
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ~page:2
         ());
    Alcotest.(check int) "page 2 rendered once" 1 !page_calls;
    (match
       Document_renderer.get_page_png
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ~page:3
         ()
     with
     | Error (Document_renderer.Page_out_of_range { page = 3; page_count = 2 }) -> ()
     | Error
         ( Document_renderer.Page_out_of_range _
         | Document_renderer.Page_refused _
         | Document_renderer.Page_unavailable _ )
     | Ok _ -> Alcotest.fail "page 3 must be Page_out_of_range");
    (* Scaled page PNG cache path lives inside rendition dir and is cleaned by prune. *)
    let old_scaled_path =
      Result.get_ok
        (Document_renderer.page_scaled_cache_path
           ~base_path
           ~source_sha256:src_sha
           ~renderer:!renderer_ref
           ~page:1
           ~max_px:320)
    in
    ignore (Fs_compat.save_file_atomic_strict old_scaled_path test_png_1x1);
    Alcotest.(check bool) "scaled page cached inside rendition dir" true (Sys.file_exists old_scaled_path);
    (* Extracted text matches UTF-8 markdown. *)
    (match
       Document_renderer.get_extracted_text
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Ok (txt, _, _) -> Alcotest.(check string) "extracted text" "# Title\n\n한글 본문" txt
     | Error _ -> Alcotest.fail "extracted text should succeed");
    (* Prune stale renditions removes old renderer key, keeps new one. *)
    let old_key = Document_renderer.renderer_key !renderer_ref in
    renderer_ref := make_renderer ~rev:"2" ();
    let new_key = Document_renderer.renderer_key !renderer_ref in
    ignore
      (Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ());
    let store = Attachment_store.create ~base_path in
    (match Attachment_store.prune_stale_renditions store ~current_renderer_key:new_key with
     | Ok n -> Alcotest.(check int) "pruned old renderer key" 1 n
     | Error e -> Alcotest.fail e);
    let rdir =
      Attachment_store.renditions_dir store ~sha256:src_sha
    in
    let key_dir key = Filename.concat rdir (Agent_core_sha256.to_hex key) in
    Alcotest.(check bool) "old key removed" false (Sys.file_exists (key_dir old_key));
    Alcotest.(check bool) "old scaled page reclaimed by prune" false (Sys.file_exists old_scaled_path);
    Alcotest.(check bool) "new key kept" true (Sys.file_exists (key_dir new_key));
    (* A source its Keeper's next file pushes out takes its renditions along. *)
    let capture bytes =
      match
        Attachment_store.put_opaque
          ~ephemeral_max_entries:1
          ~origin:Attachment_store.Tool_capture
          ~created_by:"keeper:alpha"
          ~retention:(Attachment_store.Ephemeral { keeper = "alpha" })
          store
          ~bytes
      with
      | Ok (_ : Attachment_store.meta) -> ()
      | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
    in
    capture src_bytes;
    Alcotest.(check bool) "renditions stay with a stored source" true (Sys.file_exists rdir);
    capture "the next file";
    Alcotest.(check bool) "the evicted source takes its renditions along" false
      (Sys.file_exists rdir))
;;

let test_hwp_prerendered_and_on_demand_pdf () =
  with_temp_base (fun base_path ->
    let renderer = make_renderer ~rev:"1" () in
    let pdf_calls = ref 0 in
    let runner : Document_renderer.runner =
      { resolve_renderer = (fun () -> Ok renderer)
      ; run =
          (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
            match op with
            | Document_renderer.Render Document_format.Hwp ->
              let manifest =
                {|{"format":"hwp","pages_kind":"prerendered","pages":[{"index":1,"width_px":1,"height_px":1}]}|}
              in
              let tar =
                Result.get_ok
                  (Document_renderer_tar.create_tar
                     [ "manifest.json", manifest
                     ; "page-1.png", test_png_1x1
                     ; "text.md", "## 1쪽\n\n한글 문서"
                     ])
              in
              Document_renderer.Reply_tar { stdout = tar; stderr = "" }
            | Document_renderer.Pdf Document_format.Hwp ->
              incr pdf_calls;
              let tar =
                Result.get_ok
                  (Document_renderer_tar.create_tar [ "document.pdf", test_pdf_bytes ])
              in
              Document_renderer.Reply_tar { stdout = tar; stderr = "" }
            | Document_renderer.Render
                ( Document_format.Pdf
                | Document_format.Hwpx
                | Document_format.Doc
                | Document_format.Docx
                | Document_format.Xls
                | Document_format.Xlsx
                | Document_format.Ppt
                | Document_format.Pptx )
            | Document_renderer.Pdf
                ( Document_format.Pdf
                | Document_format.Hwpx
                | Document_format.Doc
                | Document_format.Docx
                | Document_format.Xls
                | Document_format.Xlsx
                | Document_format.Ppt
                | Document_format.Pptx )
            | Document_renderer.Page _
            | Document_renderer.Export _
            | Document_renderer.Export_page _
            | Document_renderer.Look _
            | Document_renderer.Workbook_losses ->
              Document_renderer.Reply_unavailable (Output_invalid "unexpected op"))
      ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
      }
    in
    let src_bytes = "fake-hwp-source" in
    let src_sha = sha256 src_bytes in
    (match
       Document_renderer.get_rendition_pdf
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Hwp
         ~source_bytes:src_bytes
         ()
     with
     | Ok (pdf, _, _) -> Alcotest.(check string) "on-demand HWP PDF" test_pdf_bytes pdf
     | Error _ -> Alcotest.fail "on-demand HWP PDF should succeed");
    ignore
      (Document_renderer.get_rendition_pdf
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Hwp
         ~source_bytes:src_bytes
         ());
    Alcotest.(check int) "HWP PDF generated once" 1 !pdf_calls)
;;

let find_input path =
  match
    List.find_opt
      (fun (f : Document_renderer_image.file) -> String.equal f.path path)
      Document_renderer_image.image_inputs
  with
  | Some f -> f.contents
  | None -> Alcotest.fail ("missing image input: " ^ path)
;;

let test_image_inputs_preserve_bytes_and_digest () =
  let paths =
    [ "Dockerfile"; "artifact-masc-charts.ts"; "hwpx_inline.py"; "hwpx_look.py"; "page_blocks.py"
    ; "page_browser.py"; "page_color.py"; "page_export.py"; "page_letters.py"; "page_look.py"; "sheet_formula.py"
    ; "slide_plan.py"; "slide_reference.py"; "word_reference.py"; "workbook.py"; "workbook_kept.py"; "worker.py" ]
  in
  let embedded =
    List.map
      (fun (file : Document_renderer_image.file) -> file.path)
      Document_renderer_image.image_inputs
  in
  Alcotest.(check (list string)) "build context in path order" paths embedded;
  let original path =
    let folder =
      if Filename.check_suffix path ".ts" then "../dashboard/src/lib" else "../assets/document-renderer"
    in
    let bytes =
      In_channel.with_open_bin
        (Filename.concat folder path)
        In_channel.input_all
    in
    Alcotest.(check bool) (path ^ " embedded byte for byte") true
      (String.equal bytes (find_input path));
    Printf.sprintf "%s\000%d\000%s" path (String.length bytes) bytes
  in
  let expected = List.map original paths |> String.concat "" |> Agent_core_sha256.hex in
  Alcotest.(check string)
    "renderer image label covers the files from disk"
    expected Document_renderer_image.image_digest
;;

let test_worker_refusal_after_noisy_tool_output () =
  with_temp_base (fun dir ->
    let worker = Filename.concat dir "worker.py" in
    Out_channel.with_open_bin worker (fun out -> output_string out (find_input "worker.py"));
    let exercise =
      {|import runpy, sys
run = runpy.run_path(sys.argv[1])["run_cmd"]
tool = "import sys; print('w' * 8000, file=sys.stderr); print('가' * 500, file=sys.stderr); sys.exit(int(sys.argv[1]))"
for status in ("0", "1"):
    run([sys.executable, "-c", tool, status])
|}
    in
    let error_path = Filename.concat dir "worker.stderr" in
    let fd = Unix.openfile error_path [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600 in
    let pid =
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
        Unix.create_process "python3" [| "python3"; "-I"; "-c"; exercise; worker |]
          Unix.stdin Unix.stdout fd)
    in
    let _, status = Unix.waitpid [] pid in
    Alcotest.(check bool) "worker reports a document refusal" true (status = Unix.WEXITED 2);
    let stderr = In_channel.with_open_bin error_path In_channel.input_all in
    let _, refusal = Document_renderer.capture_stderr_chunks [ stderr ] in
    match refusal with
    | Some (Document_renderer.Corrupt { evidence }) ->
      Alcotest.(check bool) "multibyte diagnostic reaches the host" true
        (String.ends_with ~suffix:"가" evidence)
    | Some (Document_renderer.Empty_document | Document_renderer.Output_too_large _) | None ->
      Alcotest.fail "worker refusal missing at host")
;;

let test_corrupt_refusal_persists_and_short_circuits_queue () =
  (* 1. Host parser maps worker MASC_DOC_REFUSAL markers to closed refusals. *)
  (match
     Document_renderer.parse_structured_refusal
       "warning: bad zip header\nMASC_DOC_REFUSAL:corrupt:soffice exited 1: invalid archive\n"
   with
   | Some (Document_renderer.Corrupt { evidence }) ->
     Alcotest.(check string) "corrupt evidence" "soffice exited 1: invalid archive" evidence
   | Some (Document_renderer.Empty_document | Document_renderer.Output_too_large _) | None ->
     Alcotest.fail "expected Corrupt refusal from MASC_DOC_REFUSAL:corrupt");
  (match
     Document_renderer.parse_structured_refusal "MASC_DOC_REFUSAL:empty_document:PDF has zero pages\n"
   with
   | Some Document_renderer.Empty_document -> ()
   | Some (Document_renderer.Corrupt _ | Document_renderer.Output_too_large _) | None ->
     Alcotest.fail "expected Empty_document refusal");
  Alcotest.(check bool)
    "plain stderr stays None (Unavailable)"
    true
    (Option.is_none (Document_renderer.parse_structured_refusal "Killed\n"));
  (* 1b. Verbose >4096-byte stderr split across chunks never truncates MASC_DOC_REFUSAL. *)
  let noisy_line = String.make 100 'w' ^ "\n" in
  let noisy_prefix = String.concat "" (List.init 60 (fun _ -> noisy_line)) in
  let preview, parsed_after_noise =
    Document_renderer.capture_stderr_chunks
      [ noisy_prefix; "MASC_DOC_REFUSAL:cor"; "rupt:soffice exited 1: noisy corrupt\n" ]
  in
  Alcotest.(check int) "stderr preview remains capped at 4096 bytes" 4096 (String.length preview);
  (match parsed_after_noise with
   | Some (Document_renderer.Corrupt { evidence }) ->
     Alcotest.(check string) "refusal detected past 4KiB preview" "soffice exited 1: noisy corrupt" evidence
   | Some (Document_renderer.Empty_document | Document_renderer.Output_too_large _) | None ->
     Alcotest.fail "expected Corrupt refusal even after >4KiB stderr noise");
  (* 2. Corrupt refusal persists to outcome.json and skips runner.run on subsequent calls. *)
  with_temp_base (fun base_path ->
    let renderer_ref = ref (make_renderer ~rev:"1" ()) in
    let calls = ref 0 in
    let runner : Document_renderer.runner =
      { resolve_renderer = (fun () -> Ok !renderer_ref)
      ; run =
          (fun ~renderer:_ ~base_path:_ ~op:_ ~stdin:_ ->
            incr calls;
            Document_renderer.Reply_refused
              (Document_renderer.Corrupt { evidence = "soffice exited 1: truncated docx" }))
      ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
      }
    in
    let src_bytes = "PK\x03\x04truncated-corrupt-docx" in
    let src_sha = sha256 src_bytes in
    (match
       Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Document_renderer.Refused (Document_renderer.Corrupt { evidence }) ->
       Alcotest.(check string) "first refusal evidence" "soffice exited 1: truncated docx" evidence
     | Document_renderer.Refused (Document_renderer.Empty_document | Document_renderer.Output_too_large _)
     | Document_renderer.Rendered _
     | Document_renderer.Unavailable _ ->
       Alcotest.fail "expected Refused Corrupt on first call");
    Alcotest.(check int) "worker invoked once" 1 !calls;
    let store = Attachment_store.create ~base_path in
    let rdir =
      Attachment_store.renditions_dir store ~sha256:src_sha
    in
    let outcome_file =
      Filename.concat
        (Filename.concat
           rdir
           (Agent_core_sha256.to_hex (Document_renderer.renderer_key !renderer_ref)))
        "outcome.json"
    in
    Alcotest.(check bool) "refusal outcome.json persisted" true (Sys.file_exists outcome_file);
    (* Second ensure_rendition + page/pdf/text calls all hit cached refusal without invoking worker. *)
    (match
       Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Document_renderer.Refused (Document_renderer.Corrupt _) -> ()
     | Document_renderer.Refused (Document_renderer.Empty_document | Document_renderer.Output_too_large _)
     | Document_renderer.Rendered _
     | Document_renderer.Unavailable _ ->
       Alcotest.fail "expected cached Refused Corrupt on second call");
    (match
       Document_renderer.get_page_png
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ~page:1
         ()
     with
     | Error (Document_renderer.Page_refused (Document_renderer.Corrupt _)) -> ()
     | Error
         ( Document_renderer.Page_out_of_range _
         | Document_renderer.Page_refused
             (Document_renderer.Empty_document | Document_renderer.Output_too_large _)
         | Document_renderer.Page_unavailable _ )
     | Ok _ ->
       Alcotest.fail "expected cached Page_refused Corrupt");
    (match
       Document_renderer.get_extracted_text
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ()
     with
     | Error (Document_renderer.Text_refused (Document_renderer.Corrupt _)) -> ()
     | Error
         ( Document_renderer.Pdf_uses_builtin_reader
         | Document_renderer.Text_refused
             (Document_renderer.Empty_document | Document_renderer.Output_too_large _)
         | Document_renderer.Text_unavailable _ )
     | Ok _ ->
       Alcotest.fail "expected cached Text_refused Corrupt");
    Alcotest.(check int) "subsequent calls reused cached refusal without queuing worker" 1 !calls;
    (* Renderer upgrade invalidates old refusal key and allows re-evaluation. *)
    renderer_ref := make_renderer ~rev:"2" ();
    ignore
      (Document_renderer.ensure_rendition
         ~runner
         ~base_path
         ~source_sha256:src_sha
         ~format:Document_format.Docx
         ~source_bytes:src_bytes
         ());
    Alcotest.(check int) "renderer upgrade re-ran worker" 2 !calls)
;;

let zip_members members =
  let add archive (path, data) =
    let file = Result.get_ok (Zipc.File.stored_of_binary_string data) in
    let member = Result.get_ok (Zipc.Member.make ~path (Zipc.Member.File file)) in
    Zipc.add member archive
  in
  Result.get_ok (Zipc.to_binary_string (List.fold_left add Zipc.empty members))
;;

let minimal_ooxml ~part ~content_type =
  let rels =
    Printf.sprintf
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships \
       xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship \
       Id=\"rId1\" \
       Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" \
       Target=\"%s\"/></Relationships>"
      part
  in
  let types =
    Printf.sprintf
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types \
       xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Override \
       PartName=\"/%s\" ContentType=\"%s\"/></Types>"
      part
      content_type
  in
  zip_members [ "_rels/.rels", rels; "[Content_Types].xml", types; part, "<root/>" ]
;;

let test_docx_bytes =
  minimal_ooxml
    ~part:"word/document.xml"
    ~content_type:
      "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
;;

let test_pptx_bytes =
  minimal_ooxml
    ~part:"ppt/presentation.xml"
    ~content_type:
      "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
;;

let test_xlsx_bytes =
  minimal_ooxml
    ~part:"xl/workbook.xml"
    ~content_type:
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
;;

let test_hwpx_bytes =
  zip_members
    [ "mimetype", "application/hwp+zip"
    ; ( "META-INF/manifest.xml"
      , "<?xml version=\"1.0\" encoding=\"UTF-8\"?><manifest:manifest \
         xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\"/>" )
    ]
;;

(* Written by the rhwp that the image installs, from one line of text. *)
let test_hwp_bytes =
  In_channel.with_open_bin "fixtures/document_renderer/rhwp.hwp" In_channel.input_all
;;

let sample_bytes_for_export = function
  | Export_format.Docx -> test_docx_bytes
  | Export_format.Pptx -> test_pptx_bytes
  | Export_format.Pdf -> test_pdf_bytes
  | Export_format.Xlsx -> test_xlsx_bytes
  | Export_format.Hwpx -> test_hwpx_bytes
  | Export_format.Hwp -> test_hwp_bytes
;;

let export_tar ~token ~name bytes =
  let manifest =
    Printf.sprintf
      {|{"format":"%s","filename":"%s","bytes":%d}|}
      token
      name
      (String.length bytes)
  in
  Result.get_ok (Document_renderer_tar.create_tar [ "manifest.json", manifest; name, bytes ])
;;

let test_export_format_tar_and_validation () =
  List.iter
    (fun fmt ->
       let token = Export_format.to_string fmt in
       Alcotest.(check bool)
         ("roundtrip " ^ token)
         true
         (Export_format.of_string token = Some fmt))
    Export_format.all;
  Alcotest.(check bool) "unknown format rejected" true (Option.is_none (Export_format.of_string "rtf"));
  Alcotest.(check bool) "uppercase rejected" true (Option.is_none (Export_format.of_string "PDF"));
  (* create_export_tar allows flat names and media/<flat> only. *)
  (match
     Document_renderer_tar.create_export_tar
       [ "document.md", "# Hello"; "media/att_0123.png", test_png_1x1 ]
   with
   | Ok tar -> Alcotest.(check bool) "export tar non-empty" true (String.length tar >= 1024)
   | Error msg -> Alcotest.fail ("expected valid export tar: " ^ msg));
  List.iter
    (fun bad_name ->
       match Document_renderer_tar.create_export_tar [ bad_name, "x" ] with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail ("must reject disallowed export tar path: " ^ bad_name))
    [ "../escape"; "/abs/file"; "media/../escape"; "media/sub/deep.png"; "other/file.png" ];
  (match
     Document_renderer_tar.create_export_tar [ "document.md", "a"; "document.md", "b" ]
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "must reject duplicate export tar entries");
  (* validate_export_tar verifies every format with real Media_format.detect. *)
  List.iter
    (fun fmt ->
       let out_name = Export_format.output_filename fmt in
       let out_bytes = sample_bytes_for_export fmt in
       let manifest =
         Printf.sprintf
           {|{"format":"%s","filename":"%s","bytes":%d}|}
           (Export_format.to_string fmt)
           out_name
           (String.length out_bytes)
       in
       let tar =
         Result.get_ok
           (Document_renderer_tar.create_tar [ "manifest.json", manifest; out_name, out_bytes ])
       in
       match Document_renderer.validate_export_tar ~format:fmt tar with
       | Ok (bytes, sha) ->
         Alcotest.(check string) ("bytes " ^ out_name) out_bytes bytes;
         Alcotest.(check bool)
           ("sha " ^ out_name)
           true
           (Agent_core_sha256.equal (sha256 out_bytes) sha)
       | Error _ -> Alcotest.fail ("validate_export_tar failed for " ^ out_name))
    Export_format.all;
  (* Mismatched Media_format.detect bytes (PDF claiming to be DOCX) must fail. *)
  let bad_tar =
    Result.get_ok
      (Document_renderer_tar.create_tar
         [ "manifest.json", {|{"format":"docx","filename":"export.docx","bytes":32}|}
         ; "export.docx", test_pdf_bytes
         ])
  in
  (match Document_renderer.validate_export_tar ~format:Export_format.Docx bad_tar with
   | Error (Document_renderer.Output_invalid _) -> ()
   | Error
       ( Document_renderer.Engine_unreachable _
       | Document_renderer.Image_missing
       | Document_renderer.Spawn_failed _
       | Document_renderer.Timed_out
       | Document_renderer.Cancelled )
   | Ok _ -> Alcotest.fail "mismatched bytes must fail validate_export_tar");
  (* export_document runs through runner with Export op and verifies output. *)
  with_temp_base (fun base_path ->
    let renderer = make_renderer ~rev:"1" () in
    let seen_op = ref None in
    let runner : Document_renderer.runner =
      { resolve_renderer = (fun () -> Ok renderer)
      ; run =
          (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
            seen_op := Some op;
            match op with
            | Document_renderer.Export Export_format.Hwpx ->
              let manifest =
                Printf.sprintf
                  {|{"format":"hwpx","filename":"export.hwpx","bytes":%d}|}
                  (String.length test_hwpx_bytes)
              in
              let tar =
                Result.get_ok
                  (Document_renderer_tar.create_tar
                     [ "manifest.json", manifest; "export.hwpx", test_hwpx_bytes ])
              in
              Document_renderer.Reply_tar { stdout = tar; stderr = "" }
            | Document_renderer.Render _
            | Document_renderer.Page _
            | Document_renderer.Pdf _
            | Document_renderer.Export
                ( Export_format.Docx
                | Export_format.Pptx
                | Export_format.Pdf
                | Export_format.Xlsx
                | Export_format.Hwp )
            | Document_renderer.Export_page _
            | Document_renderer.Look _
            | Document_renderer.Workbook_losses ->
              Document_renderer.Reply_unavailable (Output_invalid "unexpected op"))
      ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
      }
    in
    let input_tar =
      Result.get_ok (Document_renderer_tar.create_export_tar [ "hwpx.json", "{}" ])
    in
    match
      Document_renderer.export_document
        ~runner
        ~base_path
        ~format:Export_format.Hwpx
        ~input_tar
        ()
    with
    | Ok (bytes, _, _) ->
      Alcotest.(check string) "exported hwpx bytes" test_hwpx_bytes bytes;
      Alcotest.(check (list string))
        "worker argv"
        [ "export"; "hwpx" ]
        (Document_renderer.worker_command (Option.get !seen_op))
    | Error _ -> Alcotest.fail "export_document hwpx should succeed")
;;

let test_page_export_formats () =
  let bytes_for = function
    | Page_export_format.Html -> "<p>한글</p>"
    | Page_export_format.Markdown -> "# 한글"
    | Page_export_format.Document format -> sample_bytes_for_export format
  in
  let validate ~format bytes =
    export_tar
      ~token:(Page_export_format.to_string format)
      ~name:(Page_export_format.output_filename format)
      bytes
    |> Document_renderer.validate_page_export_tar ~format
    |> Result.map fst
  in
  let refused result =
    match result with
    | Error (Document_renderer.Output_invalid _) -> true
    | Error
        ( Document_renderer.Engine_unreachable _
        | Document_renderer.Image_missing
        | Document_renderer.Spawn_failed _
        | Document_renderer.Timed_out
        | Document_renderer.Cancelled )
    | Ok _ -> false
  in
  List.iter
    (fun format ->
       let token = Page_export_format.to_string format in
       Alcotest.(check bool) ("token of " ^ token) true
         (Page_export_format.of_string token = Some format);
       let bytes = bytes_for format in
       Alcotest.(check bool) (token ^ " accepted") true (validate ~format bytes = Ok bytes);
       (* No format is UTF-8 text and a document at once. *)
       Alcotest.(check bool) (token ^ " refuses bytes of another kind") true
         (refused (validate ~format "\255\254")))
    Page_export_format.all
;;

let no_faint_letters = {|{"count":0,"listed":[]}|}

let look_tar
      ?(screens = 5)
      ?(faint_letters = no_faint_letters)
      ?(takes_any_answer = {|{"count":0,"listed":[]}|})
      ?(more = "")
      pictures
  =
  let manifest =
    Printf.sprintf {|{"screens":%d,"wider_by":12,"faint_letters":%s,"takes_any_answer":%s%s}|}
      screens faint_letters takes_any_answer more
  in
  Document_renderer_tar.create_tar
    (("manifest.json", manifest)
     :: List.map (fun (n, bytes) -> Printf.sprintf "screen-%d.png" n, bytes) pictures)
  |> Result.get_ok
;;

let test_a_look_holds_the_screens_that_were_asked_for () =
  let numbers ~first tar =
    Document_renderer.validate_look_tar ~first tar
    |> Result.map
         (fun
           { Document_renderer.pictures
           ; screens
           ; wider_by
           ; faint_letters = _
           ; open_questions = _
           ; formulas = _
           }
         -> List.map fst pictures, screens, wider_by)
    |> Result.to_option
  in
  let check name expected actual =
    Alcotest.(check (option (triple (list int) int int))) name expected actual
  in
  let png = test_png_1x1 in
  check "in the order of the page" (Some ([ 9; 10; 11 ], 11, 12))
    (numbers ~first:9 (look_tar ~screens:11 [ 10, png; 9, png; 11, png ]));
  check "a page that ends before the first one asked" (Some ([], 5, 12))
    (numbers ~first:6 (look_tar []));
  List.iter
    (fun (name, first, tar) -> check name None (numbers ~first tar))
    [ "a picture is missing between two", 1, look_tar [ 1, png; 3, png ]
    ; "another screen than the one asked", 2, look_tar [ 1, png ]
    ; "a screen the page does not have", 5, look_tar [ 5, png; 6, png ]
    ; "no picture of a screen the page has", 1, look_tar []
    ; "a picture that is no PNG", 1, look_tar [ 1, "<svg/>" ]
    ];
  Alcotest.(check (list string)) "worker argv" [ "look"; "phone"; "3" ]
    (Document_renderer.worker_command (Look { screen = Phone; first = 3 }))
;;

let test_a_look_tells_of_the_formulas_of_the_page () =
  let read more =
    Document_renderer.validate_look_tar ~first:1
      (look_tar ~screens:1 ~more [ 1, test_png_1x1 ])
    |> Result.map (fun look -> look.Document_renderer.formulas)
    |> Result.to_option
  in
  let check name expected actual = Alcotest.(check bool) name true (actual = expected) in
  check "a page without formulas" (Some None) (read "");
  check "one that does not hold, and a total that does not follow"
    (Some
       (Some
          { Document_renderer.kept = 2
          ; problem_count = 9
          ; problems =
              [ { Document_renderer.table = "예산"; cell = "B2"; written = Some "=2*3"; why = "다름"; gives = Some "6" }
              ; { Document_renderer.table = "예산"; cell = "B9"; written = None; why = "그대로"; gives = None }
              ]
          ; unread = 1
          }))
    (read
       {|,"formulas":{"kept":2,"problem_count":9,"problems":[{"table":"예산","cell":"B2","why":"다름","formula":"=2*3","gives":"6"},{"table":"예산","cell":"B9","why":"그대로"}],"unread":1}|});
  List.iter
    (fun (name, more) -> check name None (read more))
    [ "no count", {|,"formulas":{"kept":2,"problems":[],"unread":0}|}
    ; "a count below zero", {|,"formulas":{"kept":-1,"problem_count":0,"problems":[],"unread":0}|}
    ; "a problem without its cell",
      {|,"formulas":{"kept":0,"problem_count":1,"problems":[{"table":"예산","why":"다름"}],"unread":0}|}
    ; "a formula that is no text",
      {|,"formulas":{"kept":0,"problem_count":1,"problems":[{"table":"예산","cell":"B2","why":"다름","formula":6}],"unread":0}|}
    ; "no word of the unread ones", {|,"formulas":{"kept":0,"problem_count":0,"problems":[]}|}
    ; "more problems than it counted",
      {|,"formulas":{"kept":0,"problem_count":0,"problems":[{"table":"예산","cell":"B2","why":"다름"}],"unread":0}|}
    ]
;;

let test_a_look_tells_of_faint_letters () =
  let read faint_letters =
    Document_renderer.validate_look_tar ~first:1
      (look_tar ~screens:1 ~faint_letters [ 1, test_png_1x1 ])
    |> Result.map (fun look -> look.Document_renderer.faint_letters)
    |> Result.to_option
  in
  let check name expected actual = Alcotest.(check bool) name true (actual = expected) in
  let group ?(colors = {|["light","dark"]|}) ?(texts = 7) ?(screen = {|,"screen":2|}) () =
    Printf.sprintf
      {|{"colors":%s,"letters":"#bec9d3","behind":"#ffffff","contrast":1.68,"needs":3,"texts":%d,"examples":["지름","와"]%s}|}
      colors texts screen
  in
  let told count group = Printf.sprintf {|{"count":%d,"listed":[%s]}|} count group in
  check "all of them can be read" (Some { Document_renderer.count = 0; listed = []; stopped = None })
    (read no_faint_letters);
  let in_the_picture =
    { Document_renderer.reader_colors = [ Light; Dark ]
    ; letters = "#bec9d3"
    ; behind = "#ffffff"
    ; contrast = 1.68
    ; needs = 3.
    ; screen = Some 2
    ; texts = 7
    ; examples = [ "지름"; "와" ]
    }
  in
  check "the first of four groups"
    (Some { Document_renderer.count = 4; listed = [ in_the_picture ]; stopped = None })
    (read (told 4 (group ())));
  check "on no picture, and not read to the end"
    (Some
       { Document_renderer.count = 1
       ; listed = [ { in_the_picture with screen = None; reader_colors = [ Dark ] } ]
       ; stopped = Some "it took longer than 60 seconds"
       })
    (read
       (Printf.sprintf {|{"count":1,"listed":[%s],"stopped":"it took longer than 60 seconds"}|}
          (group ~colors:{|["dark"]|} ~screen:"" ())));
  List.iter
    (fun (name, faint_letters) -> check name None (read faint_letters))
    [ "nothing was read", "null"
    ; "more groups than it counted", told 0 (group ())
    ; "colors that no device asks for", told 1 (group ~colors:{|["sepia"]|} ())
    ; "no word of the colors", told 1 (group ~colors:"[]" ())
    ; "more examples than texts", told 1 (group ~texts:1 ())
    ; "a screen before the first", told 1 (group ~screen:{|,"screen":-1|} ())
    ; "a screen without a number", told 1 (group ~screen:{|,"screen":"2"|} ())
    ; "stopped without a reason", {|{"count":0,"listed":[],"stopped":true}|}
    ]
;;

let test_a_look_tells_of_questions_that_take_any_answer () =
  let read takes_any_answer =
    Document_renderer.validate_look_tar ~first:1
      (look_tar ~screens:1 ~takes_any_answer [ 1, test_png_1x1 ])
    |> Result.map (fun look -> look.Document_renderer.open_questions)
    |> Result.to_option
  in
  let check name expected actual = Alcotest.(check bool) name true (actual = expected) in
  let question = {|{"label":"명령","pattern":"a\\-b"}|} in
  let told count question = Printf.sprintf {|{"count":%d,"listed":[%s]}|} count question in
  check "every answer is compared" (Some { Document_renderer.open_count = 0; first_open = [] })
    (read (told 0 ""));
  check "the first of nine"
    (Some
       { Document_renderer.open_count = 9; first_open = [ { label = "명령"; pattern = {|a\-b|} } ] })
    (read (told 9 question));
  List.iter
    (fun (name, takes_any_answer) -> check name None (read takes_any_answer))
    [ "nothing was asked", "null"
    ; "more questions than it counted", told 0 question
    ; "a question without its pattern", told 1 {|{"label":"명령"}|}
    ]
;;

let losses_tar manifest =
  Document_renderer_tar.create_tar [ "manifest.json", manifest ] |> Result.get_ok
;;

let test_the_losses_of_a_workbook_are_read () =
  let read manifest =
    Document_renderer.validate_losses_tar (losses_tar manifest)
    |> Result.map (fun { Document_renderer.features; gone } ->
      ( List.map
          (fun { Document_renderer.feature; had; lost; examples } ->
             Workbook_feature.to_string feature, (had, lost), examples)
          features
      , gone ))
    |> Result.to_option
  in
  let expected =
    Alcotest.(
      option (pair (list (triple string (pair int int) (list (list string)))) (list string)))
  in
  let loss ?(feature = "names") ?(had = 2) ?(lost = 1) ?(examples = {|[["_xlnm.Print_Titles","S!$1:$1"]]|}) () =
    Printf.sprintf
      {|{"features":[{"feature":"%s","had":%d,"lost":%d,"examples":%s}],"gone":["sp3d"]}|}
      feature had lost examples
  in
  Alcotest.check expected "a lost name"
    (Some ([ "names", (2, 1), [ [ "_xlnm.Print_Titles"; "S!$1:$1" ] ] ], [ "sp3d" ]))
    (read (loss ()));
  Alcotest.check expected "nothing lost" (Some ([], [])) (read {|{"features":[],"gone":[]}|});
  List.iter
    (fun (name, manifest) -> Alcotest.check expected name None (read manifest))
    [ "a feature nobody knows", loss ~feature:"magic" ()
    ; "more lost than there was", loss ~had:1 ~lost:2 ()
    ; "nothing lost of a feature", loss ~lost:0 ~examples:"[]" ()
    ; "lost without a place", loss ~examples:"[]" ()
    ; "no list of what vanished", {|{"features":[]}|}
    ; "no JSON", "<html/>"
    ];
  Alcotest.(check (list string)) "worker argv" [ "losses"; "xlsx" ]
    (Document_renderer.worker_command Workbook_losses)
;;

let () =
  Alcotest.run
    "document_renderer"
    [ ( "tar"
      , [ Alcotest.test_case "closed extraction and security rejections" `Quick test_tar_security ] )
    ; ( "isolation"
      , [ Alcotest.test_case "shared container isolation arguments" `Quick test_container_isolation_args
        ] )
    ; ( "apple_container"
      , [ Alcotest.test_case "a document is converted in a VM" `Quick
            test_apple_container_converts_a_document
        ; Alcotest.test_case "without a usable nameserver no image is built" `Quick
            test_no_usable_nameserver_builds_no_apple_image
        ; Alcotest.test_case "a VM of another image is not started" `Quick
            test_an_apple_vm_of_another_image_is_not_started
        ; Alcotest.test_case "a VM whose create failed is removed" `Quick
            test_an_apple_vm_whose_create_failed_is_removed
        ; Alcotest.test_case "the sweep leaves other servers alone" `Quick
            test_the_apple_sweep_leaves_other_servers_alone
        ] )
    ; ( "invariants"
      , [ Alcotest.test_case "closed rendition invariants and ETag" `Quick test_rendition_invariants_and_etag
        ; Alcotest.test_case
            "embedded image inputs preserve exact bytes and digest"
            `Quick
            test_image_inputs_preserve_bytes_and_digest
        ; Alcotest.test_case "worker refusal survives noisy tool output" `Quick test_worker_refusal_after_noisy_tool_output
        ; Alcotest.test_case
            "corrupt refusal persists per renderer key and short-circuits serial queue"
            `Quick
            test_corrupt_refusal_persists_and_short_circuits_queue
        ] )
    ; ( "cache_and_gc"
      , [ Alcotest.test_case "office cache, on-demand pages, prune and GC" `Quick test_office_cache_pages_and_gc
        ; Alcotest.test_case "HWP prerendered pages and on-demand PDF" `Quick test_hwp_prerendered_and_on_demand_pdf
        ] )
    ; ( "export"
      , [ Alcotest.test_case
            "export formats, nested media tar, Media_format validation and runner"
            `Quick
            test_export_format_tar_and_validation
        ; Alcotest.test_case "page exports are checked by format" `Quick test_page_export_formats
        ; Alcotest.test_case "the losses of a workbook are read" `Quick
            test_the_losses_of_a_workbook_are_read
        ; Alcotest.test_case "a look holds the screens that were asked for" `Quick
            test_a_look_holds_the_screens_that_were_asked_for
        ; Alcotest.test_case "a look tells of letters that are hard to read" `Quick
            test_a_look_tells_of_faint_letters
        ; Alcotest.test_case "a look tells of questions that take any answer" `Quick
            test_a_look_tells_of_questions_that_take_any_answer
        ; Alcotest.test_case "a look tells of the formulas of the page" `Quick
            test_a_look_tells_of_the_formulas_of_the_page
        ] )
    ]
;;
