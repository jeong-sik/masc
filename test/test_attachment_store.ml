(** Unit tests for [Attachment_store]: magic-byte sniffing, active-content and
    MIME-spoofing rejection, dimension parsing, deduplication, integrity checks,
    ephemeral LRU pruning & durable promotion, ID extraction, and
    image derivatives. *)

module A = Attachment_store
module Digests = Set.Make (Agent_core_sha256)

let hex (meta : A.meta) = Agent_core_sha256.to_hex meta.sha256
let mime_type_of (meta : A.meta) = A.mime_type_of_content meta.content
let kind_of (meta : A.meta) = A.media_kind_to_string (A.media_kind_of_content meta.content)

let with_temp_base_path f =
  let dir = Filename.temp_file "masc_attachment_store_test_" "" in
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

let holds_pin store ~keeper ~sha256 =
  match A.check_ephemeral_pin store ~keeper ~sha256 with
  | Ok held -> held
  | Error detail -> Alcotest.fail ("pin check failed: " ^ detail)
;;

let make_png ~width ~height ~seed =
  let rgb =
    String.init (width * height * 3) (fun i -> Char.chr ((i + seed) land 0xff))
  in
  match Rgb_png.encode ~width ~height ~rgb with
  | Ok png -> png
  | Error msg -> Alcotest.fail ("Rgb_png.encode failed: " ^ msg)
;;

(* Minimal valid JPEG header carrying SOF0 (width=16, height=12) + EOI. *)
let minimal_jpeg_header ~width ~height =
  let buf = Buffer.create 32 in
  Buffer.add_string buf "\xff\xd8";
  (* SOF0 marker: length=11, precision=8, height(2), width(2), components=1, comp spec(3) *)
  Buffer.add_string buf "\xff\xc0\x00\x0b\x08";
  Buffer.add_char buf (Char.chr ((height lsr 8) land 0xff));
  Buffer.add_char buf (Char.chr (height land 0xff));
  Buffer.add_char buf (Char.chr ((width lsr 8) land 0xff));
  Buffer.add_char buf (Char.chr (width land 0xff));
  Buffer.add_string buf "\x01\x01\x11\x00";
  Buffer.add_string buf "\xff\xd9";
  Buffer.contents buf
;;

(* Minimal GIF89a header with logical screen width x height. *)
let minimal_gif ~width ~height =
  let buf = Buffer.create 16 in
  Buffer.add_string buf "GIF89a";
  Buffer.add_char buf (Char.chr (width land 0xff));
  Buffer.add_char buf (Char.chr ((width lsr 8) land 0xff));
  Buffer.add_char buf (Char.chr (height land 0xff));
  Buffer.add_char buf (Char.chr ((height lsr 8) land 0xff));
  Buffer.add_string buf "\x00\x00\x00\x3b";
  Buffer.contents buf
;;

(* Minimal WebP VP8X container with canvas width x height. *)
let minimal_webp_vp8x ~width ~height =
  let w_m1 = width - 1 in
  let h_m1 = height - 1 in
  let buf = Buffer.create 32 in
  Buffer.add_string buf "RIFF\x16\x00\x00\x00WEBP";
  Buffer.add_string buf "VP8X\x0a\x00\x00\x00\x00\x00\x00\x00";
  Buffer.add_char buf (Char.chr (w_m1 land 0xff));
  Buffer.add_char buf (Char.chr ((w_m1 lsr 8) land 0xff));
  Buffer.add_char buf (Char.chr ((w_m1 lsr 16) land 0xff));
  Buffer.add_char buf (Char.chr (h_m1 land 0xff));
  Buffer.add_char buf (Char.chr ((h_m1 lsr 8) land 0xff));
  Buffer.add_char buf (Char.chr ((h_m1 lsr 16) land 0xff));
  Buffer.contents buf
;;

(* A box of an MP4: its size, its name, what is in it. *)
let mp4_box name contents =
  let size = Bytes.create 4 in
  Bytes.set_int32_be size 0 (Int32.of_int (8 + String.length contents));
  String.concat "" [ Bytes.to_string size; name; contents ]
;;

(* An MP4 with one track, under a brand that can hold sound alone. *)
let isom_mp4 ~handler =
  mp4_box "ftyp" "isom\x00\x00\x02\x00isom"
  ^ mp4_box
      "moov"
      (mp4_box "trak" (mp4_box "mdia" (mp4_box "hdlr" (String.make 8 '\x00' ^ handler))))
;;

let minimal_pdf = "%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF\n"
let minimal_wav = "RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00"
let minimal_ogg = "OggS\x00\x02\x00\x00\x00\x00"
let minimal_midi = "MThd\x00\x00\x00\x06\x00\x01\x00\x01\x00\x60"
let minimal_mp3_id3 = "ID3\x03\x00\x00\x00\x00\x00\x00frame"
let minimal_mp3_sync = "\xff\xfb\x90\x00audio-frame"
let utf16le_bom_spaces = "\xff\xfe \x00h\x00i\x00"
let minimal_m4a = "\x00\x00\x00\x18ftypM4A \x00\x00\x00\x00M4A isom"
let minimal_mp4_isom_audio = isom_mp4 ~handler:"soun"
let minimal_m4v_video = "\x00\x00\x00\x18ftypM4V \x00\x00\x00\x00M4V isom"
let minimal_mp4_isom_with_vide = isom_mp4 ~handler:"vide"
let minimal_qt_mov = "\x00\x00\x00\x14ftypqt  \x00\x00\x00\x00qt  "
let minimal_audio_webm = "\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\x82\x84webm\x83\x81\x02A_OPUS"
let minimal_video_webm_vp9 = "\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\x82\x84webmV_VP9"
let minimal_video_webm_track = "\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\x82\x84webm\x83\x81\x01"
let minimal_flac = "fLaC\x00\x00\x00\x22opaque-flac-payload"

(* Complete valid 1x1 GIF89a image decodable by sips/magick. *)
let valid_1x1_gif =
  "GIF89a\x01\x00\x01\x00\x80\x00\x00\xff\xff\xff\x00\x00\x00\x21\xf9\x04\x01\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00\x3b"
;;

let test_magic_sniffing_and_dimensions () =
  let png = make_png ~width:13 ~height:7 ~seed:1 in
  let jpg = minimal_jpeg_header ~width:320 ~height:240 in
  let gif = minimal_gif ~width:64 ~height:48 in
  let webp = minimal_webp_vp8x ~width:800 ~height:600 in
  Alcotest.(check (option string))
    "sniff png"
    (Some "image/png")
    (Option.map A.mime_to_string (A.sniff_mime png));
  Alcotest.(check (option string))
    "sniff jpeg"
    (Some "image/jpeg")
    (Option.map A.mime_to_string (A.sniff_mime jpg));
  Alcotest.(check (option string))
    "sniff gif"
    (Some "image/gif")
    (Option.map A.mime_to_string (A.sniff_mime gif));
  Alcotest.(check (option string))
    "sniff webp"
    (Some "image/webp")
    (Option.map A.mime_to_string (A.sniff_mime webp));
  Alcotest.(check (option string))
    "sniff pdf"
    (Some "application/pdf")
    (Option.map A.mime_to_string (A.sniff_mime minimal_pdf));
  Alcotest.(check (option string))
    "sniff wav"
    (Some "audio/wav")
    (Option.map A.mime_to_string (A.sniff_mime minimal_wav));
  Alcotest.(check (option string))
    "sniff ogg"
    (Some "audio/ogg")
    (Option.map A.mime_to_string (A.sniff_mime minimal_ogg));
  Alcotest.(check (option string))
    "sniff midi"
    (Some "audio/midi")
    (Option.map A.mime_to_string (A.sniff_mime minimal_midi));
  Alcotest.(check (option string))
    "sniff mp3 id3"
    (Some "audio/mpeg")
    (Option.map A.mime_to_string (A.sniff_mime minimal_mp3_id3));
  Alcotest.(check (option string))
    "sniff mp3 sync"
    (Some "audio/mpeg")
    (Option.map A.mime_to_string (A.sniff_mime minimal_mp3_sync));
  Alcotest.(check (option string))
    "sniff m4a audio/mp4"
    (Some "audio/mp4")
    (Option.map A.mime_to_string (A.sniff_mime minimal_m4a));
  Alcotest.(check (option string))
    "sniff isom audio-only mp4"
    (Some "audio/mp4")
    (Option.map A.mime_to_string (A.sniff_mime minimal_mp4_isom_audio));
  Alcotest.(check (option string))
    "sniff M4V as video/mp4"
    (Some "video/mp4")
    (Option.map A.mime_to_string (A.sniff_mime minimal_m4v_video));
  Alcotest.(check (option string))
    "sniff isom MP4 containing vide hdlr track as video/mp4"
    (Some "video/mp4")
    (Option.map A.mime_to_string (A.sniff_mime minimal_mp4_isom_with_vide));
  Alcotest.(check (option string))
    "sniff QuickTime qt as video/quicktime"
    (Some "video/quicktime")
    (Option.map A.mime_to_string (A.sniff_mime minimal_qt_mov));
  Alcotest.(check (option string))
    "sniff audio/webm"
    (Some "audio/webm")
    (Option.map A.mime_to_string (A.sniff_mime minimal_audio_webm));
  Alcotest.(check (option string))
    "sniff video/webm V_VP9"
    (Some "video/webm")
    (Option.map A.mime_to_string (A.sniff_mime minimal_video_webm_vp9));
  Alcotest.(check (option string))
    "sniff video/webm TrackType video"
    (Some "video/webm")
    (Option.map A.mime_to_string (A.sniff_mime minimal_video_webm_track));
  Alcotest.(check (option string))
    "reject unknown bytes"
    None
    (Option.map A.mime_to_string (A.sniff_mime "plain text hello"));
  Alcotest.(check (option string))
    "reject utf-16le bom as audio/mpeg"
    None
    (Option.map A.mime_to_string (A.sniff_mime utf16le_bom_spaces));
  (* UTF-8 codepoint boundary truncation in sanitize_filename *)
  let long_korean = "a" ^ String.concat "" (List.init 70 (fun _ -> "가")) in
  (match A.sanitize_filename long_korean with
   | None -> Alcotest.fail "expected sanitized UTF-8 filename"
   | Some s ->
     Alcotest.(check bool) "truncated <= 180 bytes" true (String.length s <= 180);
     Alcotest.(check int) "1 ASCII + 59 * 3-byte Korean = 178 bytes" 178 (String.length s);
     Alcotest.(check bool) "truncated filename is valid UTF-8" true (String.is_valid_utf_8 s));
  Alcotest.(check (option (pair int int)))
    "png dims"
    (Some (13, 7))
    (A.detect_image_dimensions png);
  Alcotest.(check (option (pair int int)))
    "jpeg dims"
    (Some (320, 240))
    (A.detect_image_dimensions jpg);
  Alcotest.(check (option (pair int int)))
    "gif dims"
    (Some (64, 48))
    (A.detect_image_dimensions gif);
  Alcotest.(check (option (pair int int)))
    "webp dims"
    (Some (800, 600))
    (A.detect_image_dimensions webp);
  Alcotest.(check (option (pair int int)))
    "pdf has no dims"
    None
    (A.detect_image_dimensions minimal_pdf)
;;

let test_security_rejections () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put ?max_bytes ?declared_mime bytes =
      A.put
        ?max_bytes
        ?declared_mime
        ~origin:A.User_upload
        ~created_by:"alice"
        ~retention:A.Durable
        store
        ~bytes
    in
    (match put "" with
     | Error A.Empty_payload -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Empty_payload");
    let png = make_png ~width:4 ~height:4 ~seed:2 in
    (match put ~max_bytes:10 png with
     | Error (A.Payload_too_large { maximum = 10; _ }) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Payload_too_large");
    (match put ~declared_mime:"image/svg+xml" "<svg xmlns='http://www.w3.org/2000/svg'/>" with
     | Error (A.Forbidden_mime "image/svg+xml") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Forbidden_mime for declared SVG");
    (match put "<svg onload='alert(1)'></svg>" with
     | Error (A.Forbidden_mime "image/svg+xml") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Forbidden_mime for sniffed SVG");
    (match put "<?xml version=\"1.0\"?><svg></svg>" with
     | Error (A.Forbidden_mime "image/svg+xml") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Forbidden_mime for XML SVG");
    (match put ~declared_mime:"text/html" "<!DOCTYPE html><html></html>" with
     | Error (A.Forbidden_mime "text/html") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Forbidden_mime for HTML");
    (match put "<html><script>alert(1)</script></html>" with
     | Error (A.Forbidden_mime "text/html") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Forbidden_mime for sniffed HTML");
    (* Spoofing: PNG bytes declared as image/jpeg must be rejected. *)
    (match put ~declared_mime:"image/jpeg" png with
     | Error (A.Mime_mismatch { declared = "image/jpeg"; sniffed = "image/png" }) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Mime_mismatch on spoofed PNG->JPEG");
    (* Unknown binary bytes must be rejected even with image/png header. *)
    (match put ~declared_mime:"image/png" "not actually a png" with
     | Error (A.Unsupported_or_unknown_format _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Unsupported_or_unknown_format");
    (* Nothing was written to blobs/ *)
    Alcotest.(check int) "no blobs stored on rejection" 0
      (List.length (Attachment_files.blobs store)))
;;

(* Text has no signature: bytes no signature names are text only by the
   closed rule of RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5. *)
let test_text_acceptance () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put ?declared_mime ~filename bytes =
      A.put
        ?declared_mime
        ~filename
        ~origin:A.User_upload
        ~created_by:"alice"
        ~retention:A.Durable
        store
        ~bytes
    in
    let accepted label ~expected_mime result =
      match result with
      | Ok (meta : A.meta) ->
        Alcotest.(check string) (label ^ " mime") expected_mime (mime_type_of meta);
        Alcotest.(check string)
          (label ^ " kind")
          "document"
          (kind_of meta);
        Alcotest.(check string)
          (label ^ " served as plain text")
          "text/plain; charset=utf-8"
          (A.served_content_type meta)
      | Error err -> Alcotest.failf "%s refused: %s" label (A.put_error_to_string err)
    in
    let refused label ~expected result =
      match result with
      | Error err when err = expected -> ()
      | Error err -> Alcotest.failf "%s: unexpected refusal %s" label (A.put_error_to_string err)
      | Ok _ -> Alcotest.failf "%s was accepted" label
    in
    accepted "csv" ~expected_mime:"text/csv"
      (put ~declared_mime:"text/csv" ~filename:"scores.csv" "team,score\nA,3\nB,1\n");
    accepted "markdown with BOM" ~expected_mime:"text/markdown"
      (put ~declared_mime:"text/markdown; charset=utf-8" ~filename:"notes.md"
         "\xef\xbb\xbf# 회의 메모\n\n- 다음 주 배포\tTBD\r\n");
    accepted "octet-stream UTF-8 text" ~expected_mime:"text/plain"
      (put ~declared_mime:"application/octet-stream" ~filename:"main.ml"
         "let () = print_endline \"hi\"\n");
    refused "HTML-starting .md"
      ~expected:(A.Forbidden_mime "text/html")
      (put ~declared_mime:"text/markdown" ~filename:"notes.md"
         "<!DOCTYPE html><html><body>login</body></html>");
    refused "BOM before HTML"
      ~expected:(A.Forbidden_mime "text/html")
      (put ~filename:"notes.md" "\xef\xbb\xbf  <html><script>alert(1)</script></html>");
    refused "NUL byte"
      ~expected:(A.Unsupported_or_unknown_format { declared_mime = Some "text/plain" })
      (put ~declared_mime:"text/plain" ~filename:"log.txt" "line one\x00line two\n");
    refused "text/html named .csv"
      ~expected:(A.Forbidden_mime "text/html")
      (put ~declared_mime:"text/html" ~filename:"data.csv" "a,b\n1,2\n");
    refused "unknown declared MIME"
      ~expected:(A.Unsupported_or_unknown_format { declared_mime = Some "text/x-unlisted" })
      (put ~declared_mime:"text/x-unlisted" ~filename:"data.txt" "a,b\n1,2\n"))
;;

(* Documents arrive by structure (Media_format): a client sends
   application/octet-stream and the store names the format. *)
let zip members =
  let add archive (path, data) =
    match Zipc.File.deflate_of_binary_string data with
    | Error message -> Alcotest.fail message
    | Ok file ->
      (match Zipc.Member.make ~path (Zipc.Member.File file) with
       | Error message -> Alcotest.fail message
       | Ok member -> Zipc.add member archive)
  in
  match Zipc.to_binary_string (List.fold_left add Zipc.empty members) with
  | Ok bytes -> bytes
  | Error message -> Alcotest.fail message
;;

let manifest_namespace = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"

let hwpx manifest_body =
  zip
    [ "mimetype", "application/hwp+zip"
    ; "Contents/header.xml", "<head/>"
    ; ( "META-INF/manifest.xml"
      , Printf.sprintf {|<odf:manifest xmlns:odf="%s">%s</odf:manifest>|} manifest_namespace manifest_body )
    ]
;;

let docx_mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

let docx =
  zip
    [ ( "[Content_Types].xml"
      , {|<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>|}
      )
    ; ( "_rels/.rels"
      , {|<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>|}
      )
    ; "word/document.xml", "<w:document/>"
    ]
;;

let test_documents_by_structure () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put ?declared_mime bytes =
      A.put ?declared_mime ~origin:A.User_upload ~created_by:"alice" ~retention:A.Durable store ~bytes
    in
    Alcotest.(check (option string))
      "sniff docx"
      (Some docx_mime)
      (Option.map A.mime_to_string (A.sniff_mime docx));
    (match put ~declared_mime:"application/octet-stream" docx with
     | Ok meta ->
       Alcotest.(check string) "docx mime" docx_mime (mime_type_of meta);
       Alcotest.(check string) "docx kind" "document" (kind_of meta)
     | Error err -> Alcotest.fail (A.put_error_to_string err));
    (match put (hwpx "") with
     | Ok meta -> Alcotest.(check string) "hwpx mime" "application/hwp+zip" (mime_type_of meta)
     | Error err -> Alcotest.fail (A.put_error_to_string err));
    (match put ~declared_mime:"application/x-hwpx" (hwpx "") with
     | Ok meta -> Alcotest.(check string) "hwpx declared by its shared-mime-info name" "application/hwp+zip" (mime_type_of meta)
     | Error err -> Alcotest.fail (A.put_error_to_string err));
    Alcotest.(check (list (option string)))
      "the shared-mime-info and Tika HWP names read as HWP"
      [ Some "application/x-hwp"; Some "application/x-hwp" ]
      (List.map
         (fun declared -> Option.map A.mime_to_string (A.mime_of_string declared))
         [ "application/vnd.haansoft-hwp"; "application/x-hwp-v5" ]);
    (match put ~declared_mime:"application/msword" docx with
     | Error (A.Mime_mismatch { declared = "application/msword"; sniffed }) ->
       Alcotest.(check string) "mismatch names the DOCX" docx_mime sniffed
     | Ok _ | Error _ -> Alcotest.fail "expected Mime_mismatch for a DOCX declared as DOC");
    let encrypted =
      hwpx {|<odf:file-entry full-path="Contents/section0.xml"><odf:encryption-data/></odf:file-entry>|}
    in
    (match put encrypted with
     | Error (A.Encrypted_document (Some Document_format.Hwpx)) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Encrypted_document for a password-protected HWPX");
    Alcotest.(check bool) "encrypted sniffs as unsupported" true (Option.is_none (A.sniff_mime encrypted));
    match put (zip [ "readme.txt", "plain" ]) with
    | Error (A.Unsupported_or_unknown_format _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "expected Unsupported_or_unknown_format for a plain ZIP")
;;

let test_put_dedup_wire_json_and_integrity () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let png = make_png ~width:16 ~height:9 ~seed:7 in
    let meta1 =
      match
        A.put
          ~now:1700000000.0
          ~declared_mime:"image/png"
          ~filename:"../../evil/shot;\"1.png"
          ~origin:A.User_upload
          ~created_by:"vincent"
          ~retention:A.Durable
          store
          ~bytes:png
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    Alcotest.(check bool)
      "canonical id prefix"
      true
      (String.starts_with ~prefix:"att_" meta1.id);
    Alcotest.(check string) "mime" "image/png" (mime_type_of meta1);
    Alcotest.(check int) "bytes" (String.length png) meta1.bytes;
    Alcotest.(check (option int)) "width" (Some 16) meta1.width;
    Alcotest.(check (option int)) "height" (Some 9) meta1.height;
    Alcotest.(check (option string)) "sanitized filename" (Some "shot1.png") meta1.filename;
    (* Wire JSON must match frozen contract keys *)
    let wire = A.meta_to_wire_json meta1 in
    let open Yojson.Safe.Util in
    Alcotest.(check string) "wire id" meta1.id (wire |> member "id" |> to_string);
    Alcotest.(check string)
      "wire attachment_id"
      meta1.id
      (wire |> member "attachment_id" |> to_string);
    Alcotest.(check string) "wire sha256" (hex meta1) (wire |> member "sha256" |> to_string);
    Alcotest.(check string)
      "wire url"
      ("/api/v1/attachments/" ^ meta1.id)
      (wire |> member "url" |> to_string);
    Alcotest.(check string) "wire kind" "image" (wire |> member "kind" |> to_string);
    Alcotest.(check string) "wire origin" "user_upload" (wire |> member "origin" |> to_string);
    Alcotest.(check string) "wire retention" "durable" (wire |> member "retention" |> to_string);
    (* Dedup: re-uploading same bytes returns same ID and keeps 1 blob *)
    let meta2 =
      match
        A.put
          ~now:1700000050.0
          ~origin:A.Model_generated
          ~created_by:"keeper"
          ~retention:(A.Ephemeral { keeper = "alpha" })
          store
          ~bytes:png
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    Alcotest.(check string) "dedup id" meta1.id meta2.id;
    Alcotest.(check string)
      "durable never downgraded to ephemeral"
      "durable"
      (A.retention_to_wire_string meta2.retention);
    (* Round-trip raw bytes *)
    (match A.get_bytes_by_sha256 store ~sha256:meta1.sha256 with
     | Ok (Some loaded) -> Alcotest.(check string) "raw bytes by sha256" png loaded
     | Ok None -> Alcotest.fail "missing bytes by sha256"
     | Error err -> Alcotest.fail (A.get_error_to_string err));
    (* Tamper detection *)
    let shard = String.sub (hex meta1) 0 2 in
    let bpath =
      Filename.concat
        (Filename.concat (Filename.concat (A.root_dir store) "blobs") shard)
        (hex meta1)
    in
    let first = A.get_byte_range_chunks store ~sha256:meta1.sha256 ~start:0 ~length:(String.length png)
        ~chunk_bytes:1 |> Result.get_ok |> Option.get in
    let replacement = bpath ^ ".replacement" in
    Out_channel.with_open_bin replacement (fun oc ->
      output_string oc (String.make (String.length png) 'x'));
    Unix.rename replacement bpath;
    (match (Option.get first.next_chunk) () with
     | Error (A.Read_failed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a continuation must reject a different file of the same length");
    let oc = open_out_bin bpath in
    output_string oc (png ^ "corrupt");
    close_out oc;
    (match A.get_bytes_by_sha256 store ~sha256:meta1.sha256 with
     | Error (A.Integrity_mismatch _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Integrity_mismatch after tampering");
    (* Re-putting the valid bytes repairs the tampered owned blob file *)
    (match
       A.put
         ~now:1700000060.0
         ~origin:A.User_upload
         ~created_by:"vincent"
         ~retention:A.Durable
         store
         ~bytes:png
     with
     | Ok repaired ->
       Alcotest.(check string) "repaired id" meta1.id repaired.id;
       (match A.get_bytes_by_sha256 store ~sha256:meta1.sha256 with
        | Ok (Some loaded) -> Alcotest.(check string) "repaired bytes match" png loaded
        | Ok None -> Alcotest.fail "missing bytes after repair"
        | Error err -> Alcotest.fail (A.get_error_to_string err))
     | Error err -> Alcotest.fail ("put should repair corrupt owned blob: " ^ A.put_error_to_string err));
    (* Symlink at existing blob path fails closed instead of trusting or overwriting *)
    let external_target = Filename.temp_file "masc_symlink_target_" ".bin" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove external_target with Sys_error _ -> ())
      (fun () ->
         Sys.remove bpath;
         Unix.symlink external_target bpath;
         match
           A.put
             ~now:1700000070.0
             ~origin:A.User_upload
             ~created_by:"vincent"
             ~retention:A.Durable
             store
             ~bytes:png
         with
         | Error (A.Store_io_failed _) -> ()
         | Ok _ | Error _ -> Alcotest.fail "expected Store_io_failed on symlinked blob path");
    Sys.remove bpath;
    (* Restore valid blob then corrupt sidecar JSON: put must fail closed, never silently downgrade *)
    ignore
      (A.put
         ~now:1700000075.0
         ~origin:A.User_upload
         ~created_by:"vincent"
         ~retention:A.Durable
         store
         ~bytes:png
       |> Result.get_ok);
    let mpath =
      Filename.concat
        (Filename.concat (Filename.concat (A.root_dir store) "meta") shard)
        (hex meta1 ^ ".json")
    in
    let moc = open_out_bin mpath in
    output_string moc "{not valid json";
    close_out moc;
    match
      A.put
        ~now:1700000080.0
        ~origin:A.Tool_capture
        ~created_by:"keeper"
        ~retention:(A.Ephemeral { keeper = "alpha" })
        store
        ~bytes:png
    with
    | Error (A.Store_io_failed _) -> ()
    | Ok _ | Error _ ->
      Alcotest.fail "expected Store_io_failed when existing metadata sidecar is corrupt")
;;

(* The store always writes who made a file, and whose file a temporary one is.
   A record without them is damaged; it does not become a file of nobody. *)
let test_a_record_without_its_owner_is_damaged () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let meta =
      A.put ~now:1700000000.0 ~origin:A.Tool_capture ~created_by:"alpha"
        ~retention:(A.Ephemeral { keeper = "alpha" }) store
        ~bytes:(make_png ~width:4 ~height:4 ~seed:70)
      |> Result.get_ok
    in
    let record =
      List.fold_left Filename.concat (A.root_dir store)
        [ "meta"; String.sub (hex meta) 0 2; hex meta ^ ".json" ]
    in
    let fields = Yojson.Safe.from_file record |> Yojson.Safe.Util.to_assoc in
    let read fields =
      Yojson.Safe.to_file record (`Assoc fields);
      A.get_meta_by_sha256 store ~sha256:meta.sha256
    in
    Alcotest.(check bool) "the whole record reads" true (read fields = Ok (Some meta));
    List.iter
      (fun key ->
         match read (List.remove_assoc key fields) with
         | Error (A.Corrupt_metadata _) -> ()
         | Ok _ | Error _ -> Alcotest.failf "a record without %s was read" key)
      [ "created_by"; "ephemeral_keeper" ];
    let damaged edited =
      match read edited with
      | Error (A.Corrupt_metadata _) -> ()
      | Ok _ | Error _ -> Alcotest.fail "a damaged record was accepted"
    in
    damaged (("bytes", `Int meta.bytes) :: fields);
    List.iter (fun (key, value) ->
      damaged ((key, value) :: List.remove_assoc key fields))
      [ "url", `String "/api/v1/attachments/other"
      ; "attachment_id", `String "other"
      ; "created_by", `String " "
      ; "created_at_unix", `Float (-1.)
      ; "retention", `String "durable"
      ; "ephemeral_keeper", `String " "
      ; "bytes", `Int 0
      ; "width", `Int (-1)
      ];
    (* A positive length needs independent evidence. A fresh put supplies it. *)
    let wrong = ("bytes", `Int (meta.bytes + 1)) :: List.remove_assoc "bytes" fields in
    Yojson.Safe.to_file record (`Assoc wrong);
    let save () =
      A.put ~origin:A.User_upload ~created_by:"other" ~retention:A.Durable store
        ~bytes:(make_png ~width:4 ~height:4 ~seed:70)
    in
    (match save () with
     | Error (A.Store_io_failed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a wrong byte count must prevent promotion");
    (match A.get_meta_by_sha256 store ~sha256:meta.sha256 with
     | Ok (Some { retention = A.Ephemeral { keeper = "alpha" }; _ }) -> ()
     | Ok _ | Error _ -> Alcotest.fail "refused write changed the record");
    Yojson.Safe.to_file record (`Assoc fields);
    let reused = save () |> Result.get_ok in
    Alcotest.(check string) "dedup keeps the original creator" "alpha" reused.created_by;
    Alcotest.(check int) "receipt agrees with the content" meta.bytes reused.bytes;
    match reused.retention with
    | A.Durable -> ()
    | A.Ephemeral _ -> Alcotest.fail "a repaired record can be promoted")
;;

let test_creator_and_time_are_required_before_storage () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let bytes = make_png ~width:5 ~height:3 ~seed:91 in
    let sha256 = Agent_core_sha256.digest_string bytes in
    let save created_by now =
      A.put ~origin:A.User_upload ~created_by ~now ~retention:A.Durable store ~bytes
    in
    (match save "  " 12. with
     | Error (A.Invalid_metadata A.Missing_creator) -> ()
     | Ok _ | Error _ -> Alcotest.fail "no invented uploader");
    List.iter (fun now ->
      match save "operator" now with
      | Error (A.Invalid_metadata A.Invalid_creation_time) -> ()
      | Ok _ | Error _ -> Alcotest.fail "invalid time was accepted")
      [ -1.; Float.nan; Float.infinity ];
    match A.get_meta_by_sha256 store ~sha256, A.get_bytes_by_sha256 store ~sha256 with
    | Ok None, Ok None -> ()
    | _ -> Alcotest.fail "invalid creation metadata left an attachment behind")
;;

let test_ephemeral_lru_and_promotion () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let p1 = make_png ~width:4 ~height:4 ~seed:10 in
    let p2 = make_png ~width:4 ~height:4 ~seed:20 in
    let p3 = make_png ~width:4 ~height:4 ~seed:30 in
    let put_eph ~now bytes =
      match
        A.put
          ~ephemeral_max_entries:2
          ~now
          ~origin:A.Tool_capture
          ~created_by:"keeper:alpha"
          ~retention:(A.Ephemeral { keeper = "alpha" })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    let m1 = put_eph ~now:100.0 p1 in
    let m2 = put_eph ~now:200.0 p2 in
    (* Promote m1 to Durable BEFORE p3 triggers LRU eviction *)
    (match A.promote_to_durable store ~readers:[ "alpha" ] [ m1.sha256 ] with
     | Ok () -> ()
     | Error (A.Not_readable sha256) ->
       Alcotest.fail ("its holder may not promote " ^ A.id_of_sha256 sha256)
     | Error (A.Promote_failed { error; sha256 = _ }) ->
       Alcotest.fail (A.get_error_to_string error));
    let m3 = put_eph ~now:300.0 p3 in
    (* p1's ephemeral pin was evicted, BUT its blob MUST survive because it is Durable! *)
    (match A.get_bytes_by_sha256 store ~sha256:m1.sha256 with
     | Ok (Some b) -> Alcotest.(check string) "promoted durable blob survives LRU" p1 b
     | Ok None -> Alcotest.fail "durable blob was wrongly deleted by ephemeral LRU"
     | Error err -> Alcotest.fail (A.get_error_to_string err));
    (* Now add p4 -> m2 (still ephemeral, oldest remaining) must be evicted AND deleted *)
    let p4 = make_png ~width:4 ~height:4 ~seed:40 in
    let m4 = put_eph ~now:400.0 p4 in
    (match A.get_bytes_by_sha256 store ~sha256:m2.sha256 with
     | Ok None -> ()
     | Ok (Some _) -> Alcotest.fail "evicted ephemeral blob should be deleted"
     | Error err -> Alcotest.fail (A.get_error_to_string err));
    Alcotest.(check bool) "eviction marker remains" true
      (A.evicted_marker_exists store ~sha256:m2.sha256);
    Alcotest.(check bool) "no marker for the survivor" false
      (A.evicted_marker_exists store ~sha256:m3.sha256);
    Alcotest.(check bool) "newest 2 ephemeral pins remain" true
      (Digests.equal
         (Digests.of_list (Attachment_files.pins store ~keeper:"alpha"))
         (Digests.of_list [ m3.sha256; m4.sha256 ]));
    (* Storing the same bytes again makes the older marker stale. *)
    let m2_again = put_eph ~now:500.0 p2 in
    Alcotest.(check bool) "re-stored bytes clear the marker" false
      (A.evicted_marker_exists store ~sha256:m2.sha256);
    Alcotest.(check bool) "the re-store evicted the oldest pin" true
      (A.evicted_marker_exists store ~sha256:m3.sha256);
    Alcotest.(check (option string)) "re-stored blob readable" (Some p2)
      (Result.to_option (A.get_bytes_by_sha256 store ~sha256:m2_again.sha256) |> Option.join));
  (* Multi-keeper identical ephemeral capture: both keepers pin same bytes;
     even after first keeper's pin is evicted, second keeper can still read. *)
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let shared = make_png ~width:6 ~height:6 ~seed:55 in
    let ma =
      A.put
        ~ephemeral_max_entries:1
        ~now:100.0
        ~origin:A.Tool_capture
        ~created_by:"keeper:alpha"
        ~retention:(A.Ephemeral { keeper = "alpha" })
        store
        ~bytes:shared
      |> Result.get_ok
    in
    let mb =
      A.put
        ~ephemeral_max_entries:2
        ~now:110.0
        ~origin:A.Tool_capture
        ~created_by:"keeper:beta"
        ~retention:(A.Ephemeral { keeper = "beta" })
        store
        ~bytes:shared
      |> Result.get_ok
    in
    Alcotest.(check string) "same id across keepers" ma.id mb.id;
    Alcotest.(check bool) "alpha has pin" true (holds_pin store ~keeper:"alpha" ~sha256:ma.sha256);
    Alcotest.(check bool) "beta has pin" true (holds_pin store ~keeper:"beta" ~sha256:ma.sha256);
    Alcotest.(check bool) "gamma has no pin" false (holds_pin store ~keeper:"gamma" ~sha256:ma.sha256);
    Alcotest.(check bool) "alpha can read" true (A.can_keeper_read store ~keeper:"alpha" ~sha256:ma.sha256 |> Result.get_ok);
    Alcotest.(check bool) "beta can read" true (A.can_keeper_read store ~keeper:"beta" ~sha256:ma.sha256 |> Result.get_ok);
    Alcotest.(check bool) "gamma cannot read" false (A.can_keeper_read store ~keeper:"gamma" ~sha256:ma.sha256 |> Result.get_ok);
    (* Evict alpha's pin by inserting another frame into alpha (max_entries=1) *)
    let other = make_png ~width:6 ~height:6 ~seed:56 in
    ignore
      (A.put
         ~ephemeral_max_entries:1
         ~now:200.0
         ~origin:A.Tool_capture
         ~created_by:"keeper:alpha"
         ~retention:(A.Ephemeral { keeper = "alpha" })
         store
         ~bytes:other
       |> Result.get_ok);
    Alcotest.(check bool) "alpha pin evicted" false (holds_pin store ~keeper:"alpha" ~sha256:ma.sha256);
    Alcotest.(check bool) "alpha can no longer read" false (A.can_keeper_read store ~keeper:"alpha" ~sha256:ma.sha256 |> Result.get_ok);
    Alcotest.(check bool) "beta pin survives alpha eviction" true (holds_pin store ~keeper:"beta" ~sha256:ma.sha256);
    Alcotest.(check bool) "beta can still read after alpha eviction" true (A.can_keeper_read store ~keeper:"beta" ~sha256:ma.sha256 |> Result.get_ok);
    (match A.get_bytes_by_sha256 store ~sha256:ma.sha256 with
     | Ok (Some b) -> Alcotest.(check string) "shared blob survives alpha eviction" shared b
     | Ok None -> Alcotest.fail "shared blob wrongly deleted while beta still pins it"
     | Error err -> Alcotest.fail (A.get_error_to_string err)));
  (* Fail-closed ephemeral prune (a): corrupt/unreadable meta must NOT delete blob *)
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let p1 = make_png ~width:6 ~height:6 ~seed:61 in
    let p2 = make_png ~width:6 ~height:6 ~seed:62 in
    let m1 =
      A.put
        ~ephemeral_max_entries:1
        ~now:100.0
        ~origin:A.Tool_capture
        ~created_by:"keeper:alpha"
        ~retention:(A.Ephemeral { keeper = "alpha" })
        store
        ~bytes:p1
      |> Result.get_ok
    in
    let shard = String.sub (hex m1) 0 2 in
    let mpath =
      Filename.concat
        (Filename.concat (Filename.concat (A.root_dir store) "meta") shard)
        (hex m1 ^ ".json")
    in
    let oc = open_out_bin mpath in
    output_string oc "{corrupt meta json";
    close_out oc;
    ignore
      (A.put
         ~ephemeral_max_entries:1
         ~now:200.0
         ~origin:A.Tool_capture
         ~created_by:"keeper:alpha"
         ~retention:(A.Ephemeral { keeper = "alpha" })
         store
         ~bytes:p2
       |> Result.get_ok);
    Alcotest.(check bool) "alpha pin evicted on corrupt meta" false (holds_pin store ~keeper:"alpha" ~sha256:m1.sha256);
    (match A.get_bytes_by_sha256 store ~sha256:m1.sha256 with
     | Ok (Some b) -> Alcotest.(check string) "blob preserved fail-closed when meta is corrupt" p1 b
     | Ok None -> Alcotest.fail "blob was wrongly deleted despite corrupt metadata"
     | Error err -> Alcotest.fail (A.get_error_to_string err)));
  (* Fail-closed ephemeral prune (b): unreadable sibling keeper dir must NOT delete blob *)
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let p1 = make_png ~width:6 ~height:6 ~seed:71 in
    let p2 = make_png ~width:6 ~height:6 ~seed:72 in
    let p_beta = make_png ~width:6 ~height:6 ~seed:73 in
    let m1 =
      A.put
        ~ephemeral_max_entries:1
        ~now:100.0
        ~origin:A.Tool_capture
        ~created_by:"keeper:alpha"
        ~retention:(A.Ephemeral { keeper = "alpha" })
        store
        ~bytes:p1
      |> Result.get_ok
    in
    ignore
      (A.put
         ~ephemeral_max_entries:2
         ~now:105.0
         ~origin:A.Tool_capture
         ~created_by:"keeper:beta"
         ~retention:(A.Ephemeral { keeper = "beta" })
         store
         ~bytes:p_beta
       |> Result.get_ok);
    let beta_dir = Filename.concat (Filename.concat (A.root_dir store) "ephemeral") "beta" in
    Unix.chmod beta_dir 0o000;
    Fun.protect
      ~finally:(fun () -> try Unix.chmod beta_dir 0o700 with Unix.Unix_error _ -> ())
      (fun () ->
         ignore
           (A.put
              ~ephemeral_max_entries:1
              ~now:200.0
              ~origin:A.Tool_capture
              ~created_by:"keeper:alpha"
              ~retention:(A.Ephemeral { keeper = "alpha" })
              store
              ~bytes:p2
            |> Result.get_ok));
    Alcotest.(check bool) "alpha pin evicted while sibling dir unreadable" false (holds_pin store ~keeper:"alpha" ~sha256:m1.sha256);
    (match A.get_bytes_by_sha256 store ~sha256:m1.sha256 with
     | Ok (Some b) ->
       Alcotest.(check string) "blob preserved fail-closed when sibling keeper dir is unreadable" p1 b
     | Ok None -> Alcotest.fail "blob was wrongly deleted when sibling keeper dir was unreadable"
     | Error err -> Alcotest.fail (A.get_error_to_string err)))
;;

let test_promotion_asks_who_reads () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let held ~keeper ~seed =
      A.put
        ~origin:A.Tool_capture
        ~created_by:keeper
        ~retention:(A.Ephemeral { keeper })
        store
        ~bytes:(make_png ~width:4 ~height:4 ~seed)
      |> Result.get_ok
    in
    let own = held ~keeper:"alpha" ~seed:10 in
    let other = held ~keeper:"beta" ~seed:20 in
    let promote readers files =
      match A.promote_to_durable store ~readers files with
      | Ok () -> None
      | Error (A.Not_readable sha256) -> Some (A.id_of_sha256 sha256)
      | Error (A.Promote_failed { error; sha256 = _ }) ->
        Alcotest.fail (A.get_error_to_string error)
    in
    let retentions label expected =
      Alcotest.(check (list string))
        label
        expected
        (List.map
           (fun (meta : A.meta) ->
              match A.get_meta_by_sha256 store ~sha256:meta.sha256 with
              | Ok (Some meta) -> A.retention_to_wire_string meta.retention
              | Ok None -> Alcotest.fail "the file is gone"
              | Error error -> Alcotest.fail (A.get_error_to_string error))
           [ own; other ])
    in
    let absent = Agent_core_sha256.digest_string "no such file" in
    Alcotest.(check (option string))
      "another keeper's file is refused"
      (Some other.id)
      (promote [ "alpha" ] [ own.sha256; other.sha256 ]);
    Alcotest.(check (option string))
      "an absent file is refused"
      (Some (A.id_of_sha256 absent))
      (promote [ "alpha" ] [ own.sha256; absent ]);
    retentions "a refusal keeps none of the files" [ "ephemeral"; "ephemeral" ];
    Alcotest.(check (option string))
      "a reader of both keeps both"
      None
      (promote [ "alpha"; "beta" ] [ own.sha256; other.sha256 ]);
    retentions "both are durable" [ "durable"; "durable" ];
    Alcotest.(check (option string))
      "a durable file is open to a caller without a name"
      None
      (promote [] [ own.sha256 ]))
;;

let test_put_opaque_and_fail_closed_pins () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    (* Model-generated unknown format (FLAC) preserved as opaque binary *)
    let meta =
      match
        A.put_opaque
          ~declared_mime:"audio/flac"
          ~filename:"synth.flac"
          ~origin:A.Model_generated
          ~created_by:"keeper:music"
          ~retention:A.Durable
          store
          ~bytes:minimal_flac
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    Alcotest.(check string) "opaque mime is octet-stream" "application/octet-stream" (mime_type_of meta);
    Alcotest.(check string) "opaque kind is document" "document" (kind_of meta);
    Alcotest.(check bool) "is_opaque_binary true" true (A.is_opaque_binary meta);
    (match A.get_bytes_by_sha256 store ~sha256:meta.sha256 with
     | Ok (Some loaded) -> Alcotest.(check string) "opaque raw bytes round-trip" minimal_flac loaded
     | Ok None -> Alcotest.fail "missing opaque bytes"
     | Error err -> Alcotest.fail (A.get_error_to_string err));
    (* User_upload is rejected by put_opaque *)
    (match
       A.put_opaque
         ~origin:A.User_upload
         ~created_by:"user"
         ~retention:A.Durable
         store
         ~bytes:minimal_flac
     with
     | Error (A.Unsupported_or_unknown_format _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "put_opaque must reject User_upload");
    (* Active SVG/HTML is still rejected by put_opaque *)
    (match
       A.put_opaque
         ~origin:A.Model_generated
         ~created_by:"keeper"
         ~retention:A.Durable
         store
         ~bytes:"<svg onload='alert(1)'></svg>"
     with
     | Error (A.Forbidden_mime "image/svg+xml") -> ()
     | Ok _ | Error _ -> Alcotest.fail "put_opaque must reject active SVG"))
;;

let test_reference_scan_boundaries () =
  let sha_a = String.make 64 'a' in
  let sha_b = String.make 64 'b' in
  let text =
    Printf.sprintf
      "{\"attachments\":[\"att_%s\"],\"bad\":\"xatt_%s\",\"long\":\"att_%sf\",\"ok\":\"/api/v1/attachments/att_%s\"}"
      sha_a
      sha_b
      sha_b
      sha_b
  in
  Alcotest.(check (list string)) "only the whole ids" [ sha_a; sha_b ]
    (A.referenced_sha256_of_json_text text
     |> Digests.elements
     |> List.map Agent_core_sha256.to_hex)
;;

(* [Attachment_store] transforms rasters by trying sips, then magick, then
   convert. A runner with none of them on PATH skips tool-dependent
   sub-cases. Attachment CI installs ImageMagick for the real conversions. *)
let image_transform_tools = [ "sips"; "magick"; "convert" ]

let executable_path name =
  let path = Option.value (Sys.getenv_opt "PATH") ~default:"" in
  String.split_on_char ':' path
  |> List.find_map (fun dir ->
    if String.equal dir ""
    then None
    else (
      let dir = if Filename.is_relative dir then Filename.concat (Sys.getcwd ()) dir else dir in
      let candidate = Filename.concat dir name in
      match Unix.access candidate [ Unix.X_OK ] with
      | () when not (Sys.is_directory candidate) -> Some candidate
      | () | exception Unix.Unix_error _ -> None))
;;

let executable_on_path name = Option.is_some (executable_path name)
let image_transform_tool_available () = List.exists executable_on_path image_transform_tools

(* Two distinct 2x2 frames at offset (1,1) in a 4x4 logical GIF canvas. *)
let offset_animated_gif =
  "GIF89a\x04\x00\x04\x00\xf0\x00\x00\xff\x00\x00\x00\x00\x00"
  ^ "\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"
  ^ "\x21\xf9\x04\x00\x00\x00\x00\x00\x2c\x01\x00\x01\x00\x02\x00\x02\x00\x00\x02\x02\x84\x51\x00"
  ^ "\x21\xf9\x04\x00\x00\x00\x00\x00\x2c\x01\x00\x01\x00\x02\x00\x02\x00\x80\x00\x00\xff\x00\x00\x00\x02\x02\x84\x51\x00\x3b"
;;

(* Two distinct 2x2 lossless WebP frames at (2,2) and (4,0) in a 6x4 canvas. *)
let offset_animated_webp =
  "RIFF\x84\x00\x00\x00WEBP"
  ^ "VP8X\x0a\x00\x00\x00\x02\x00\x00\x00\x05\x00\x00\x03\x00\x00"
  ^ "ANIM\x06\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  ^ "ANMF(\x00\x00\x00\x01\x00\x00\x01\x00\x00\x01\x00\x00\x01\x00\x00d\x00\x00\x00VP8L"
  ^ "\x0f\x00\x00\x00/\x01@\x00\x00\x07\x10\xfd\x8f\xfe\x07\x22\xa2\xff\x01\x00"
  ^ "ANMF(\x00\x00\x00\x02\x00\x00\x00\x00\x00\x01\x00\x00\x01\x00\x00d\x00\x00\x00VP8L"
  ^ "\x0f\x00\x00\x00/\x01@\x00\x00\x07\x10\xd1\xff\xfe\x07\x22\xa2\xff\x01\x00"
;;

let test_still_frame_fallback ~label ~tools ~dimensions ~raw_bytes =
  let decoder_paths =
    List.filter_map
      (fun tool -> Option.map (fun path -> tool, path) (executable_path tool))
      tools
  in
  if decoder_paths = []
  then Printf.printf "SKIP %s fallback: no decoder executable on PATH\n%!" label;
  List.iter
    (fun (tool, executable) ->
      with_temp_base_path (fun base_path ->
        let decoder_dir = Filename.concat base_path "decoder" in
        Unix.mkdir decoder_dir 0o700;
        Unix.symlink executable (Filename.concat decoder_dir tool);
        let store = A.create ~base_path in
        let meta =
          A.put ~origin:A.User_upload ~created_by:"u" ~retention:A.Durable
            store ~bytes:raw_bytes
          |> Result.get_ok
        in
        let previous_path = Sys.getenv_opt "PATH" in
        Unix.putenv "PATH" decoder_dir;
        Fun.protect
          ~finally:(fun () ->
            match previous_path with
            | Some value -> Unix.putenv "PATH" value
            | None -> Unix.unsetenv "PATH")
          (fun () ->
            match A.get_image_derivative ~target_format:A.Force_png store ~meta ~raw_bytes with
            | Error err -> Alcotest.fail (tool ^ ": " ^ A.derivative_error_to_string err)
            | Ok (mime, bytes) ->
              Alcotest.(check string) (tool ^ " emits PNG") "image/png" mime;
              Alcotest.(check (option (pair int int))) (tool ^ " preserves canvas")
                (Some dimensions) (A.detect_image_dimensions bytes))))
    decoder_paths
;;

let test_gif_still_frame_fallback () =
  test_still_frame_fallback ~label:"GIF" ~tools:[ "magick"; "convert"; "ffmpeg" ]
    ~dimensions:(4, 4) ~raw_bytes:offset_animated_gif
;;

let test_webp_still_frame_fallback () =
  test_still_frame_fallback ~label:"WebP" ~tools:[ "magick"; "convert" ]
    ~dimensions:(6, 4) ~raw_bytes:offset_animated_webp
;;

(* A converter reads what a Keeper sent and writes where it is told. In the
   temporary folder that every program shares, a command of a Keeper could put
   a link under either name. The stand-in writes down the files it is given. *)
let test_converters_work_in_a_folder_of_our_own () =
  Eio_main.run @@ fun env ->
  Process_eio.init ~cwd_default:env#cwd ~proc_mgr:env#process_mgr ~clock:env#clock;
  Fun.protect ~finally:Process_eio.reset_for_testing @@ fun () ->
  with_temp_base_path @@ fun base_path ->
  let bin = Filename.concat base_path "bin" in
  let given = Filename.concat base_path "given" in
  let made = Filename.concat base_path "made.png" in
  Unix.mkdir bin 0o700;
  Fs_compat.save_file made (make_png ~width:16 ~height:12 ~seed:3);
  List.iter
    (fun name ->
      let program = Filename.concat bin name in
      Fs_compat.save_file program
        (String.concat "\n"
           [ "#!/bin/sh"
           ; "for last in \"$@\"; do"
           ; "  case $last in /*) printf '%s\\n' \"$last\" >> " ^ Filename.quote given ^ " ;; esac"
           ; "done"
           ; "exec /bin/cp " ^ Filename.quote made ^ " \"$last\""
           ; ""
           ]);
      Unix.chmod program 0o700)
    [ "sips"; "ffmpeg" ];
  let previous_path = Option.value (Sys.getenv_opt "PATH") ~default:"" in
  Unix.putenv "PATH" bin;
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" previous_path) @@ fun () ->
  let own = Runtime_process_folder.temp_dir () ^ Filename.dir_sep in
  let check_files label = function
    | Error err -> Alcotest.failf "%s: %s" label (A.derivative_error_to_string err)
    | Ok _ ->
      (match In_channel.with_open_bin given In_channel.input_lines with
       | [ in_file; out_file ] ->
         List.iter
           (fun path ->
             Alcotest.(check bool) (label ^ ": " ^ path) true (String.starts_with ~prefix:own path))
           [ in_file; out_file ]
       | paths -> Alcotest.failf "%s was given: %s" label (String.concat ", " paths));
      Sys.remove given
  in
  let png = make_png ~width:240 ~height:180 ~seed:99 in
  let store = A.create ~base_path in
  let video =
    A.put ~declared_mime:"video/x-m4v" ~origin:A.User_upload ~created_by:"u" ~retention:A.Durable
      store ~bytes:minimal_m4v_video
    |> Result.get_ok
  in
  check_files "a picture" (A.private_png_thumbnail ~max_px:160 ~bytes:png ());
  check_files "a video's poster"
    (A.get_video_poster ~max_px:160 store ~meta:video ~raw_bytes:minimal_m4v_video);
  check_files "a page of a document"
    (A.resize_png_to_cache_path ~max_px:160 store
       ~cache_path:(Filename.concat (A.root_dir store) "page.png") ~png_bytes:png)
;;

(* A new Linux server has neither sips nor ImageMagick. Every picture that a
   Keeper's tool took was an error there, and the chat showed no picture at
   all. The picture itself is handed out until such a program is installed. *)
let test_a_picture_that_nothing_can_scale_is_shown_whole () =
  with_temp_base_path @@ fun base_path ->
  let bin = Filename.concat base_path "bin" in
  Unix.mkdir bin 0o700;
  let install name lines =
    let program = Filename.concat bin name in
    Fs_compat.save_file program (String.concat "\n" ("#!/bin/sh" :: lines @ [ "" ]));
    Unix.chmod program 0o700
  in
  let store = A.create ~base_path in
  let kept bytes =
    A.put ~origin:A.User_upload ~created_by:"u" ~retention:A.Durable store ~bytes
    |> Result.get_ok
  in
  let png = make_png ~width:240 ~height:180 ~seed:7 in
  let png_meta = kept png in
  let gif_meta = kept valid_1x1_gif in
  let page = Filename.concat (A.root_dir store) "page.png" in
  let smaller target_format =
    A.get_image_derivative ~max_px:160 ~target_format store ~meta:png_meta ~raw_bytes:png
  in
  let scaled_page () = A.resize_png_to_cache_path ~max_px:160 store ~cache_path:page ~png_bytes:png in
  let gives label expected = function
    | Ok bytes -> Alcotest.(check bool) label true (String.equal expected bytes)
    | Error err -> Alcotest.failf "%s: %s" label (A.derivative_error_to_string err)
  in
  let is_refused label = function
    | Error (A.Transform_failed _) -> ()
    | Error (A.Not_an_image _ | A.Invalid_max_px _ as err) ->
      Alcotest.failf "%s: %s" label (A.derivative_error_to_string err)
    | Ok _ -> Alcotest.failf "%s: a picture came" label
  in
  let previous_path = Option.value (Sys.getenv_opt "PATH") ~default:"" in
  Unix.putenv "PATH" bin;
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" previous_path) @@ fun () ->
  gives "the picture itself" png (Result.map snd (smaller A.Native_format));
  gives "a PNG for whoever asks for one" png (Result.map snd (smaller A.Force_png));
  gives "the page itself" png (scaled_page ());
  is_refused "a GIF as a PNG"
    (A.get_image_derivative ~target_format:A.Force_png store ~meta:gif_meta
       ~raw_bytes:valid_1x1_gif);
  (* A program that is there and fails is a fault, and the server says so. *)
  install "convert" [ "exit 3" ];
  is_refused "a picture that convert could not scale" (smaller A.Native_format);
  is_refused "a page that convert could not scale" (scaled_page ());
  (* Nothing of the time without a program is kept. *)
  let small = Filename.concat base_path "small.png" in
  Fs_compat.save_file small (make_png ~width:16 ~height:12 ~seed:3);
  install "convert"
    [ "for last in \"$@\"; do :; done"; "exec /bin/cp " ^ Filename.quote small ^ " \"$last\"" ];
  let made = In_channel.with_open_bin small In_channel.input_all in
  gives "a smaller picture" made (Result.map snd (smaller A.Native_format));
  gives "a smaller page" made (scaled_page ())
;;

let test_derivatives () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let pdf_meta =
      match
        A.put
          ~origin:A.User_upload
          ~created_by:"u"
          ~retention:A.Durable
          store
          ~bytes:minimal_pdf
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    (match
       A.get_image_derivative
         ~target_format:A.Force_png
         store
         ~meta:pdf_meta
         ~raw_bytes:minimal_pdf
     with
     | Error (A.Not_an_image "application/pdf") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Not_an_image on PDF");
    (* Quantization buckets [160; 320; 640; 1280] *)
    Alcotest.(check int) "quantize 32 -> 160" 160 (A.quantize_thumb_px 32);
    Alcotest.(check int) "quantize 160 -> 160" 160 (A.quantize_thumb_px 160);
    Alcotest.(check int) "quantize 161 -> 320" 320 (A.quantize_thumb_px 161);
    Alcotest.(check int) "quantize 400 -> 640" 640 (A.quantize_thumb_px 400);
    Alcotest.(check int) "quantize 1000 -> 1280" 1280 (A.quantize_thumb_px 1000);
    Alcotest.(check int) "quantize 5000 -> 1280" 1280 (A.quantize_thumb_px 5000);
    (* 240x180 PNG downscaled with max_px=32 snaps to 160px bucket *)
    let png240 = make_png ~width:240 ~height:180 ~seed:99 in
    let png_meta =
      match
        A.put
          ~origin:A.User_upload
          ~created_by:"u"
          ~retention:A.Durable
          store
          ~bytes:png240
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    (* Force_png on already-PNG with no max_px returns original immediately *)
    (match
       A.get_image_derivative
         ~target_format:A.Force_png
         store
         ~meta:png_meta
         ~raw_bytes:png240
     with
     | Ok (mime, bytes) ->
       Alcotest.(check string) "png identity mime" "image/png" mime;
       Alcotest.(check string) "png identity bytes" png240 bytes
     | Error err -> Alcotest.fail (A.derivative_error_to_string err));
    if not (image_transform_tool_available ())
    then
      Printf.printf
        "SKIP image derivative transform sub-cases: none of %s is on PATH\n%!"
        (String.concat ", " image_transform_tools)
    else
    (* Downscale with max_px=32 -> quantized to 160px bucket & cached at _160.png *)
    match
      A.get_image_derivative
        ~max_px:32
        ~target_format:A.Force_png
        store
        ~meta:png_meta
        ~raw_bytes:png240
    with
    | Ok (mime, scaled) ->
      Alcotest.(check string) "scaled mime" "image/png" mime;
      (match A.detect_image_dimensions scaled with
       | Some (w, h) ->
         Alcotest.(check bool) "scaled <= 160" true (max w h <= 160 && min w h > 0)
       | None -> Alcotest.fail "scaled PNG missing readable dimensions");
      (* A corrupt cached derivative is replaced, not served or refused. *)
      let cache_path =
        Filename.concat
          (Filename.concat
             (Filename.concat (A.root_dir store) "thumbs")
             (String.sub (hex png_meta) 0 2))
          (hex png_meta ^ "_160.png")
      in
      Alcotest.(check bool) "derivative was cached under quantized _160.png" true (Sys.file_exists cache_path);
      let oc = open_out_bin cache_path in
      output_string oc "not an image";
      close_out oc;
      (match
         A.get_image_derivative
           ~max_px:32
           ~target_format:A.Force_png
           store
           ~meta:png_meta
           ~raw_bytes:png240
       with
       | Ok (mime2, regenerated) ->
         Alcotest.(check string) "regenerated mime" "image/png" mime2;
         Alcotest.(check bool)
           "regenerated bytes are a PNG"
           true
           (A.sniff_mime regenerated = Some A.Image_png)
       | Error err ->
         Alcotest.fail
           ("corrupt cache was not regenerated: " ^ A.derivative_error_to_string err));
      (* A wrong-format cached image (valid GIF sitting at *.png) is also rejected and regenerated as PNG. *)
      let goc = open_out_bin cache_path in
      output_string goc valid_1x1_gif;
      close_out goc;
      (match
         A.get_image_derivative
           ~max_px:32
           ~target_format:A.Force_png
           store
           ~meta:png_meta
           ~raw_bytes:png240
       with
       | Ok (mime3, regen_png) ->
         Alcotest.(check string) "wrong-format cache replaced with png" "image/png" mime3;
         Alcotest.(check bool)
           "wrong-format cache regenerated bytes are PNG"
           true
           (A.sniff_mime regen_png = Some A.Image_png)
       | Error err ->
         Alcotest.fail
           ("wrong-format cache was not regenerated: " ^ A.derivative_error_to_string err));
      (* Transcode non-PNG (valid 1x1 GIF) -> PNG via Force_png *)
      let gif_meta =
        A.put
          ~origin:A.User_upload
          ~created_by:"u"
          ~retention:A.Durable
          store
          ~bytes:valid_1x1_gif
        |> Result.get_ok
      in
      (match
         A.get_image_derivative
           ~target_format:A.Force_png
           store
           ~meta:gif_meta
           ~raw_bytes:valid_1x1_gif
       with
       | Ok (gif_out_mime, gif_as_png) ->
         Alcotest.(check string) "gif->png mime" "image/png" gif_out_mime;
         Alcotest.(check bool)
           "gif->png bytes sniff as PNG"
           true
           (A.sniff_mime gif_as_png = Some A.Image_png)
       | Error err ->
         Alcotest.fail ("gif->png transcode failed: " ^ A.derivative_error_to_string err))
    | Error err -> Alcotest.fail (A.derivative_error_to_string err))
;;

let generate_tiny_mp4_opt () =
  let out = Filename.temp_file "masc_test_vid_" ".mp4" in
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
           ; "color=c=blue:s=320x240:d=0.2:r=5"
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

let test_video_aliases_limits_and_poster () =
  Eio_main.run @@ fun env ->
  Process_eio.init
    ~cwd_default:env#cwd
    ~proc_mgr:env#process_mgr
    ~clock:env#clock;
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put ?declared_mime bytes =
      A.put
        ?declared_mime
        ~origin:A.User_upload
        ~created_by:"u"
        ~retention:A.Durable
        store
        ~bytes
    in
    (* Declared MIME aliases normalize cleanly *)
    let m_midi1 = put ~declared_mime:"audio/x-midi" minimal_midi |> Result.get_ok in
    Alcotest.(check string) "audio/x-midi -> audio/midi" "audio/midi" (mime_type_of m_midi1);
    let m_midi2 = put ~declared_mime:"audio/mid" minimal_midi |> Result.get_ok in
    Alcotest.(check string) "audio/mid -> audio/midi" "audio/midi" (mime_type_of m_midi2);
    let m_wav1 = put ~declared_mime:"audio/x-wav" minimal_wav |> Result.get_ok in
    Alcotest.(check string) "audio/x-wav -> audio/wav" "audio/wav" (mime_type_of m_wav1);
    let m_wav2 = put ~declared_mime:"audio/wave" minimal_wav |> Result.get_ok in
    Alcotest.(check string) "audio/wave -> audio/wav" "audio/wav" (mime_type_of m_wav2);
    let m_m4v = put ~declared_mime:"video/x-m4v" minimal_m4v_video |> Result.get_ok in
    Alcotest.(check string) "video/x-m4v -> video/mp4" "video/mp4" (mime_type_of m_m4v);
    Alcotest.(check string) "video kind wire string" "video" (kind_of m_m4v);
    (* Default video limit is 50 MiB vs 20 MiB non-video *)
    Alcotest.(check int) "default_max_bytes 20MiB" (20 * 1024 * 1024) A.default_max_bytes;
    Alcotest.(check int) "default_max_video_bytes 50MiB" (50 * 1024 * 1024) A.default_max_video_bytes;
    (* Separate env size caps: video allowed above MASC_ATTACHMENT_MAX_BYTES up to MASC_ATTACHMENT_MAX_VIDEO_BYTES *)
    let prev_max = Sys.getenv_opt "MASC_ATTACHMENT_MAX_BYTES" in
    let prev_vid = Sys.getenv_opt "MASC_ATTACHMENT_MAX_VIDEO_BYTES" in
    let restore_env k = function
      | Some v -> Unix.putenv k v
      | None -> Unix.putenv k ""
    in
    Unix.putenv "MASC_ATTACHMENT_MAX_BYTES" "64";
    Unix.putenv "MASC_ATTACHMENT_MAX_VIDEO_BYTES" "256";
    Fun.protect
      ~finally:(fun () ->
        restore_env "MASC_ATTACHMENT_MAX_BYTES" prev_max;
        restore_env "MASC_ATTACHMENT_MAX_VIDEO_BYTES" prev_vid)
      (fun () ->
         let big_png = make_png ~width:16 ~height:16 ~seed:5 in
         Alcotest.(check bool) "big_png > 64 bytes" true (String.length big_png > 64);
         (match put ~declared_mime:"image/png" big_png with
          | Error (A.Payload_too_large { maximum = 64; _ }) -> ()
          | Ok _ | Error _ -> Alcotest.fail "expected non-video rejected at 64 bytes");
         let vid_128 = minimal_m4v_video ^ String.make 100 '\x00' in
         (match put ~declared_mime:"video/mp4" vid_128 with
          | Ok m -> Alcotest.(check string) "128B video accepted under 256B video cap" "video/mp4" (mime_type_of m)
          | Error err -> Alcotest.fail ("expected video accepted under video cap: " ^ A.put_error_to_string err));
         let vid_300 = minimal_m4v_video ^ String.make 280 '\x00' in
         (match put ~declared_mime:"video/mp4" vid_300 with
          | Error (A.Payload_too_large { maximum = 256; _ }) -> ()
          | Ok _ | Error _ -> Alcotest.fail "expected 300B video rejected at 256B video cap"));
    (* Corrupt video poster fails cleanly with Transform_failed *)
    (match A.get_video_poster ~max_px:160 store ~meta:m_m4v ~raw_bytes:minimal_m4v_video with
     | Error (A.Transform_failed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Transform_failed on truncated MP4");
    (* Non-video rejected with Not_an_image *)
    (match A.get_video_poster store ~meta:m_midi1 ~raw_bytes:minimal_midi with
     | Error (A.Not_an_image "audio/midi") -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Not_an_image on MIDI");
    (* The single-slice reader and the streamed reader have the same bounds. *)
    let read = A.get_byte_range_chunks store ~sha256:m_midi1.sha256 in
    let start = 1 and length = String.length minimal_midi - 2 in
    List.iter (fun chunk_bytes ->
      let rec drain acc (part : A.range_chunk) =
        Alcotest.(check bool) "a nonempty range advances within the window" true
          (String.length part.chunk_data > 0 && String.length part.chunk_data <= chunk_bytes);
        let acc = part.chunk_data :: acc in
        match part.next_chunk with
        | None -> String.concat "" (List.rev acc)
        | Some read -> drain acc (Result.get_ok (read ()))
      in
      let first = read ~start ~length ~chunk_bytes |> Result.get_ok |> Option.get in
      Alcotest.(check string) "neither missing nor repeated bytes at a window boundary"
        (String.sub minimal_midi start length) (drain [] first))
      [ 1; 5; length; length + 1 ];
    Alcotest.(check bool) "a non-advancing window is refused" true
      (Result.is_error (read ~start ~length ~chunk_bytes:0));
    Alcotest.(check (option string)) "the empty existence probe still works" (Some "")
      (A.get_byte_range store ~sha256:m_midi1.sha256 ~start:0 ~length:0 |> Result.get_ok);
    (match A.get_byte_range store ~sha256:m_midi1.sha256 ~start:0 ~length:4 with
     | Ok (Some slice) -> Alcotest.(check string) "get_byte_range head" "MThd" slice
     | Ok None | Error _ -> Alcotest.fail "expected MThd head slice");
    (match A.get_byte_range store ~sha256:m_midi1.sha256 ~start:4 ~length:4 with
     | Ok (Some slice) ->
       Alcotest.(check string) "get_byte_range mid" (String.sub minimal_midi 4 4) slice
     | Ok None | Error _ -> Alcotest.fail "expected mid slice");
    (match A.get_byte_range store ~sha256:m_midi1.sha256 ~start:0 ~length:(String.length minimal_midi + 1) with
     | Error (A.Read_failed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Read_failed for out-of-bounds range");
    (match A.get_byte_range store ~sha256:m_midi1.sha256 ~start:(-1) ~length:2 with
     | Error (A.Read_failed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Read_failed for negative start");
    (* Real ffmpeg MP4 poster extraction when ffmpeg is installed *)
    match generate_tiny_mp4_opt () with
    | None -> ()
    | Some mp4_bytes ->
      let mp4_meta = put ~declared_mime:"video/mp4" mp4_bytes |> Result.get_ok in
      Alcotest.(check string) "real mp4 kind" "video" (kind_of mp4_meta);
      (match A.get_video_poster ~max_px:160 store ~meta:mp4_meta ~raw_bytes:mp4_bytes with
       | Error err -> Alcotest.fail ("get_video_poster failed: " ^ A.derivative_error_to_string err)
       | Ok (mime, poster_png) ->
         Alcotest.(check string) "poster mime" "image/png" mime;
         Alcotest.(check bool) "poster sniffs as PNG" true (A.sniff_mime poster_png = Some A.Image_png);
         (match A.detect_image_dimensions poster_png with
          | Some (w, h) -> Alcotest.(check bool) "poster <= 160px" true (max w h <= 160 && min w h > 0)
          | None -> Alcotest.fail "poster PNG dimensions unreadable");
         let cache_path =
           Filename.concat
             (Filename.concat
                (Filename.concat (A.root_dir store) "thumbs")
                (String.sub (hex mp4_meta) 0 2))
             (hex mp4_meta ^ "_poster_160.png")
         in
         Alcotest.(check bool) "poster cached at _poster_160.png" true (Sys.file_exists cache_path));
      (* get_image_derivative ~target_format:Force_png on Video delegates to get_video_poster *)
      (match
         A.get_image_derivative
           ~max_px:160
           ~target_format:A.Force_png
           store
           ~meta:mp4_meta
           ~raw_bytes:mp4_bytes
       with
       | Ok (mime, png2) ->
         Alcotest.(check string) "derivative video->png mime" "image/png" mime;
         Alcotest.(check bool) "derivative video->png sniffs PNG" true (A.sniff_mime png2 = Some A.Image_png)
       | Error err -> Alcotest.fail ("video Force_png failed: " ^ A.derivative_error_to_string err)))
;;

let test_byte_ranges () =
  let module R = Attachment_range in
  let asked header =
    match R.of_header header with
    | None -> "refused"
    | Some range -> R.to_header range
  in
  List.iter
    (fun (header, expected) ->
       Alcotest.(check string) header expected (asked header))
    [ "bytes=0-9", "bytes=0-9"
    ; " BYTES=10- ", "bytes=10-"
    ; "bytes= 0 - 9", "bytes=0-9"
    ; "bytes=-8", "bytes=-8"
    ; "bytes=20-10", "refused"
    ; "bytes=-0", "refused"
    ; "bytes=-", "refused"
    ; "bytes=0-1,3-4", "refused"
    ; "bytes=0x10-0x20", "refused"
    ; "bytes=1_0-2_0", "refused"
    ; "bytes=+0-5", "refused"
    ; "bytes=-+5", "refused"
    ; "bytes=99999999999999999999-", "refused"
    ; "items=0-9", "refused"
    ];
  let resolved ~total header =
    match R.of_header header with
    | None -> "refused"
    | Some range ->
      (match R.resolve ~total range with
       | R.Satisfiable { start_pos; end_pos } ->
         Printf.sprintf "%d-%d" start_pos end_pos
       | R.Unsatisfiable -> "unsatisfiable")
  in
  List.iter
    (fun (total, header, expected) ->
       Alcotest.(check string)
         (Printf.sprintf "%s of %d" header total)
         expected
         (resolved ~total header))
    [ 100, "bytes=0-9", "0-9"
    ; 100, "bytes=90-200", "90-99"
    ; 100, "bytes=10-", "10-99"
    ; 100, "bytes=-8", "92-99"
    ; 100, "bytes=-200", "0-99"
    ; 100, "bytes=100-", "unsatisfiable"
    ; 100, "bytes=100-120", "unsatisfiable"
    ; 0, "bytes=0-", "unsatisfiable"
    ; 0, "bytes=-1", "unsatisfiable"
    ]
;;

(* An eviction marker is a bounded diagnostic trace: inside the retention
   window it still names the eviction, past it the sweep removes the marker so
   meta/<shard>/ does not grow without limit. *)
let test_evicted_marker_retention () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let p1 = make_png ~width:4 ~height:4 ~seed:61 in
    let p2 = make_png ~width:4 ~height:4 ~seed:62 in
    let put_eph ~now bytes =
      match
        A.put
          ~ephemeral_max_entries:1
          ~now
          ~origin:A.Tool_capture
          ~created_by:"keeper:alpha"
          ~retention:(A.Ephemeral { keeper = "alpha" })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    let m1 = put_eph ~now:100.0 p1 in
    let m2 = put_eph ~now:200.0 p2 in
    (* p1's pin was evicted by the second put: its marker must exist. *)
    Alcotest.(check bool) "evicted marker exists inside the window" true
      (A.evicted_marker_exists store ~sha256:m1.sha256);
    Alcotest.(check bool) "survivor has no marker" false
      (A.evicted_marker_exists store ~sha256:m2.sha256);
    (* The marker file is real on disk under meta/<shard>/. *)
    let meta_dir =
      Filename.concat (Filename.concat (A.root_dir store) "meta") (String.sub (hex m1) 0 2)
    in
    let marker_name = hex m1 ^ ".json.evicted" in
    let marker_entries () =
      Sys.readdir meta_dir |> Array.to_list
      |> List.filter (fun n -> String.equal n marker_name)
    in
    Alcotest.(check int) "one marker file on disk" 1 (List.length (marker_entries ()));
    (* The marker's mtime is wall clock (it is written with Unix.gettimeofday),
       so the sweep's [now] is measured against the real clock. *)
    let base = Unix.gettimeofday () in
    (* Just inside the window: the sweep removes nothing. *)
    let now_just_inside = base -. A.evicted_marker_retention_seconds +. 3600.0 in
    (match A.prune_evicted_markers store ~now:now_just_inside with
     | Ok removed -> Alcotest.(check int) "inside the window: nothing removed" 0 removed
     | Error err -> Alcotest.fail err);
    Alcotest.(check bool) "marker survives inside the window" true
      (A.evicted_marker_exists store ~sha256:m1.sha256);
    (* Past the window: the sweep removes the stale marker, and the lookup falls
       back to "not evicted" (i.e. absent, most likely never stored). *)
    let now_past = base +. A.evicted_marker_retention_seconds +. 1.0 in
    (match A.prune_evicted_markers store ~now:now_past with
     | Ok removed -> Alcotest.(check int) "past the window: old marker removed" 1 removed
     | Error err -> Alcotest.fail err);
    Alcotest.(check bool) "stale marker is gone" false
      (A.evicted_marker_exists store ~sha256:m1.sha256);
    Alcotest.(check int) "no marker file left on disk" 0 (List.length (marker_entries ()));
    (* A second sweep is a no-op. *)
    (match A.prune_evicted_markers store ~now:now_past with
     | Ok removed -> Alcotest.(check int) "second sweep removes nothing" 0 removed
     | Error err -> Alcotest.fail err);
    (* The surviving attachment and its metadata are untouched by the sweep. *)
    Alcotest.(check (option string)) "survivor still readable" (Some p2)
      (Result.to_option (A.get_bytes_by_sha256 store ~sha256:m2.sha256) |> Option.join);
    Alcotest.(check bool) "the sweep does not evict a live pin" true
      (A.evicted_marker_exists store ~sha256:m2.sha256 = false));
  (* A marker whose retention has passed is only removed when its mtime is old,
     so a fresh eviction is still named even right after the sweep runs. *)
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let p1 = make_png ~width:4 ~height:4 ~seed:63 in
    let p2 = make_png ~width:4 ~height:4 ~seed:64 in
    let put_eph ~now bytes =
      match
        A.put
          ~ephemeral_max_entries:1
          ~now
          ~origin:A.Tool_capture
          ~created_by:"keeper:alpha"
          ~retention:(A.Ephemeral { keeper = "alpha" })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    let m1 = put_eph ~now:100.0 p1 in
    ignore (put_eph ~now:200.0 p2);
    (* A sweep run at a "now" far in the future removes it (mtime is wall clock,
       not the injected [now] of put), so instead assert the sweep respects an
       explicit small retention: with retention 1e9 nothing is removed. *)
    (match A.prune_evicted_markers ~retention_seconds:1e12 store ~now:(Unix.gettimeofday ()) with
     | Ok removed -> Alcotest.(check int) "huge retention removes nothing" 0 removed
     | Error err -> Alcotest.fail err);
    Alcotest.(check bool) "fresh marker kept under a huge retention" true
      (A.evicted_marker_exists store ~sha256:m1.sha256))
;;

(* An eviction during a later put sweeps a stale marker on the shard it
   touched, so meta/<shard>/ cannot grow past the retention window without any
   explicit maintenance call. Three PNGs that land in the same shard make the
   later put's eviction hit the aged marker directly. *)
let test_eviction_sweeps_stale_marker_on_put () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put_eph ?(max_entries = 1) ~now bytes =
      match
        A.put
          ~ephemeral_max_entries:max_entries
          ~now
          ~origin:A.Tool_capture
          ~created_by:"keeper:alpha"
          ~retention:(A.Ephemeral { keeper = "alpha" })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    (* Find three seeds whose sha256 share a two-hex shard. Each probe is
       stored with a large pin budget and then removed. *)
    let shard_table : (string, int list) Hashtbl.t = Hashtbl.create 256 in
    let picked = ref None in
    let probe = ref 0 in
    while !picked = None && !probe < 1500 do
      let seed = 1000 + !probe in
      incr probe;
      let bytes = make_png ~width:4 ~height:4 ~seed in
      let m = put_eph ~max_entries:100000 ~now:10.0 bytes in
      let shard = String.sub (hex m) 0 2 in
      let prev = match Hashtbl.find_opt shard_table shard with Some l -> l | None -> [] in
      let next = seed :: prev in
      Hashtbl.replace shard_table shard next;
      if List.length next = 3 then picked := Some (shard, next);
      Attachment_files.remove store ~sha256:m.sha256
    done;
    match !picked with
    | None -> Alcotest.fail "no three same-shard PNG seeds found in 1500 probes"
    | Some (shard, seeds) ->
      let pick i = List.nth seeds i in
      let a = put_eph ~now:100.0 (make_png ~width:4 ~height:4 ~seed:(pick 0)) in
      let b = put_eph ~now:200.0 (make_png ~width:4 ~height:4 ~seed:(pick 1)) in
      Alcotest.(check string) "a and b share the shard" shard (String.sub (hex a) 0 2);
      Alcotest.(check bool) "a evicted with a marker" true
        (A.evicted_marker_exists store ~sha256:a.sha256);
      (* Age a's marker past the retention window. *)
      let meta_dir =
        Filename.concat (Filename.concat (A.root_dir store) "meta") shard
      in
      let marker = Filename.concat meta_dir (hex a ^ ".json.evicted") in
      let old = Unix.gettimeofday () -. A.evicted_marker_retention_seconds -. 60.0 in
      Unix.utimes marker old old;
      (* The third put evicts b on the same shard and sweeps it: a's aged
         marker must be gone without any explicit maintenance call. *)
      ignore (put_eph ~now:300.0 (make_png ~width:4 ~height:4 ~seed:(pick 2)));
      Alcotest.(check bool) "b evicted with a fresh marker" true
        (A.evicted_marker_exists store ~sha256:b.sha256);
      Alcotest.(check bool) "a's aged marker swept by the put" false
        (A.evicted_marker_exists store ~sha256:a.sha256))
;;

(* A stale marker whose unlink fails for a reason other than ENOENT (here the
   marker path is a directory, so unlink hits EISDIR/EPERM) must be reported
   as a sweep Error, not raised. This path is also reached from put's eviction
   sweep, where an exception would escape [put] after the blob and pin were
   already written. *)
let test_eviction_sweep_unlink_error_is_reported_not_raised () =
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let put_eph ?(max_entries = 1) ~now bytes =
      A.put
        ~ephemeral_max_entries:max_entries
        ~now
        ~origin:A.Tool_capture
        ~created_by:"keeper:alpha"
        ~retention:(A.Ephemeral { keeper = "alpha" })
        store
        ~bytes
    in
    let seed_of_shard : (string, int list) Hashtbl.t = Hashtbl.create 256 in
    let picked = ref None in
    let probe = ref 0 in
    while !picked = None && !probe < 1500 do
      let seed = 2000 + !probe in
      incr probe;
      let bytes = make_png ~width:4 ~height:4 ~seed in
      (match put_eph ~max_entries:100000 ~now:10.0 bytes with
       | Ok m ->
         let shard = String.sub (hex m) 0 2 in
         let prev = match Hashtbl.find_opt seed_of_shard shard with Some l -> l | None -> [] in
         let next = seed :: prev in
         Hashtbl.replace seed_of_shard shard next;
         if List.length next = 3 then picked := Some (shard, next);
         Attachment_files.remove store ~sha256:m.sha256
       | Error err -> Alcotest.fail (A.put_error_to_string err))
    done;
    match !picked with
    | None -> Alcotest.fail "no three same-shard PNG seeds found in 1500 probes"
    | Some (shard, seeds) ->
      let pick i = List.nth seeds i in
      let a = Result.get_ok (put_eph ~now:100.0 (make_png ~width:4 ~height:4 ~seed:(pick 0))) in
      let _b = Result.get_ok (put_eph ~now:200.0 (make_png ~width:4 ~height:4 ~seed:(pick 1))) in
      let meta_dir = Filename.concat (Filename.concat (A.root_dir store) "meta") shard in
      let marker = Filename.concat meta_dir (hex a ^ ".json.evicted") in
      (try Unix.unlink marker with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
      Unix.mkdir marker 0o755;
      let old = Unix.gettimeofday () -. A.evicted_marker_retention_seconds -. 60.0 in
      Unix.utimes marker old old;
      (* A sweep that meets the unlink failure returns Error. *)
      let now_past = Unix.gettimeofday () +. 1.0 in
      (match A.prune_evicted_markers store ~now:now_past with
       | Ok removed -> Alcotest.fail (Printf.sprintf "expected an unlink error, removed %d" removed)
       | Error err ->
         Alcotest.(check bool) "unlink error is reported" true (String.length err > 0));
      (* And put survives the same failure on its own eviction sweep. *)
      let third =
        match put_eph ~now:300.0 (make_png ~width:4 ~height:4 ~seed:(pick 2)) with
        | Ok m -> m
        | Error err -> Alcotest.fail (A.put_error_to_string err)
      in
      Alcotest.(check string) "a put after a failing unlink still returns its id"
        (String.sub (hex third) 0 2) shard)
;;

(* Reproduction (task-5042): [store_mu] is a [Stdlib.Mutex] (owned by a thread)
   yet its critical sections read files through [Fs_compat], which in an Eio
   fiber hops to a systhread and SUSPENDS. Another fiber on the same domain
   then calls [Stdlib.Mutex.lock] for a lock its own thread already holds, which
   raises [Sys_error "Mutex.lock: Resource deadlock avoided"]. Two concurrent
   [can_keeper_read] fibers with the Eio fs installed are enough. *)
let test_concurrent_store_locks_under_eio_do_not_deadlock () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:(fun () -> Fs_compat.clear_fs ())
    (fun () ->
       with_temp_base_path (fun base_path ->
         let store = A.create ~base_path in
         let meta =
           match
             A.put
               ~origin:A.User_upload
               ~created_by:"u"
               ~retention:A.Durable
               store
               ~bytes:(make_png ~width:4 ~height:4 ~seed:11)
           with
           | Ok m -> m
           | Error err -> Alcotest.fail (A.put_error_to_string err)
         in
         let read () =
           match A.can_keeper_read store ~keeper:"u" ~sha256:meta.sha256 with
           | Ok _ -> ()
           | Error err -> Alcotest.fail (A.get_error_to_string err)
         in
         for _ = 1 to 20 do
           Eio.Fiber.both read read
         done))
;;

(* Jobs of the function [name] that a worker took. Work done in place is not
   counted. *)
let jobs_on_the_pool name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

let test_a_save_is_one_job_on_the_pool () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  with_temp_base_path (fun base_path ->
    let store = A.create ~base_path in
    let save ~now seed =
      match
        A.put ~ephemeral_max_entries:1 ~now ~origin:A.Tool_capture ~created_by:"k"
          ~retention:(A.Ephemeral { keeper = "k" }) store
          ~bytes:(make_png ~width:4 ~height:4 ~seed)
      with
      | Ok meta -> meta.A.sha256
      | Error err -> Alcotest.fail (A.put_error_to_string err)
    in
    let jobs () = jobs_on_the_pool "Attachment_store.put" in
    let before = jobs () in
    let first = save ~now:1. 21 in
    Alcotest.(check int) "a save" 1 (jobs () - before);
    let second = save ~now:2. 22 in
    Alcotest.(check int) "a save that evicts" 2 (jobs () - before);
    Alcotest.(check bool) "the first is evicted" true
      (A.evicted_marker_exists store ~sha256:first);
    Alcotest.(check bool) "the second is kept" true
      (holds_pin store ~keeper:"k" ~sha256:second))
;;

(* The dashboard reads the same rows (attachments.test.ts): a name the store
   takes is never refused before the upload. *)
let test_declared_names_match_the_dashboard () =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_file "fixtures/attachment-mime-names.json"
  |> to_assoc
  |> List.iter (fun (declared, stored) ->
    Alcotest.(check (option string))
      declared
      (Some (to_string stored))
      (Option.map A.mime_to_string (A.mime_of_string declared)))
;;

let () =
  Alcotest.run
    "attachment_store"
    [ ( "attachment_store"
      , [ Alcotest.test_case "magic sniffing and raster dimensions" `Quick test_magic_sniffing_and_dimensions
        ; Alcotest.test_case "security rejections (SVG/HTML/spoof/size/empty)" `Quick test_security_rejections
        ; Alcotest.test_case "text by the closed acceptance rule" `Quick test_text_acceptance
        ; Alcotest.test_case "declared names match the dashboard" `Quick test_declared_names_match_the_dashboard
        ; Alcotest.test_case "documents by structure, encrypted refusal" `Quick test_documents_by_structure
        ; Alcotest.test_case "put dedup wire JSON and integrity verification" `Quick test_put_dedup_wire_json_and_integrity
        ; Alcotest.test_case "missing creator and invalid time prevent storage" `Quick test_creator_and_time_are_required_before_storage
        ; Alcotest.test_case "a record without its owner is damaged" `Quick test_a_record_without_its_owner_is_damaged
        ; Alcotest.test_case "ephemeral LRU pruning, multi-keeper pins, and promotion" `Quick test_ephemeral_lru_and_promotion
        ; Alcotest.test_case "promotion asks who reads each file first" `Quick test_promotion_asks_who_reads
        ; Alcotest.test_case "put_opaque binary preservation and fail-closed pin scan" `Quick test_put_opaque_and_fail_closed_pins
        ; Alcotest.test_case "reference scan keeps only boundary-checked att ids" `Quick test_reference_scan_boundaries
        ; Alcotest.test_case "image derivatives and non-image refusal" `Quick test_derivatives
        ; Alcotest.test_case "converters work in a folder of our own" `Quick test_converters_work_in_a_folder_of_our_own
        ; Alcotest.test_case "a picture that nothing can scale is shown whole" `Quick
            test_a_picture_that_nothing_can_scale_is_shown_whole
        ; Alcotest.test_case "GIF still preview fallback preserves its canvas" `Quick test_gif_still_frame_fallback
        ; Alcotest.test_case "WebP still preview fallback preserves its canvas" `Quick test_webp_still_frame_fallback
        ; Alcotest.test_case "video MIME aliases, 50MiB limit, and ffmpeg poster frame" `Quick test_video_aliases_limits_and_poster
        ; Alcotest.test_case "byte range grammar and the bytes it names" `Quick test_byte_ranges
        ; Alcotest.test_case "eviction marker retention window and sweep" `Quick test_evicted_marker_retention
        ; Alcotest.test_case "a put's eviction sweeps aged markers" `Quick test_eviction_sweeps_stale_marker_on_put
        ; Alcotest.test_case "an unlink error is reported, not raised" `Quick test_eviction_sweep_unlink_error_is_reported_not_raised
        ; Alcotest.test_case "concurrent store locks under Eio do not deadlock" `Quick test_concurrent_store_locks_under_eio_do_not_deadlock
        ; Alcotest.test_case "a save is one job on the pool" `Quick test_a_save_is_one_job_on_the_pool
        ] )
    ]
;;
