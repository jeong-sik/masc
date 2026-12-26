open Alcotest
open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_screens_core
open Masc_tui_screens_domain
open Masc_tui_screens_ops
open Masc_tui_app

let contains_sub ~needle ~haystack =
  let nl = String.length needle in
  let hl = String.length haystack in
  if nl = 0 then true
  else if nl > hl then false
  else
    let rec loop i =
      if i + nl > hl then false
      else if String.equal (String.sub haystack i nl) needle then true
      else loop (i + 1)
    in
    loop 0

let grid_all_text (grid : Cell_grid.t) =
  let buf = Buffer.create 1024 in
  for y = 0 to Cell_grid.rows grid - 1 do
    for x = 0 to Cell_grid.cols grid - 1 do
      match (Cell_grid.get grid ~x ~y).glyph with
      | Cell_grid.Ascii c -> Buffer.add_char buf c
      | Cell_grid.Utf8 s -> Buffer.add_string buf s
      | Cell_grid.Empty | Cell_grid.Continuation | Cell_grid.Braille _ ->
          Buffer.add_char buf ' '
    done;
    Buffer.add_char buf '\n'
  done;
  Buffer.contents buf

let make_test_png_2x2 () =
  (* Top row: red (255,0,0,255), green (0,255,0,255)
     Bottom row: blue (0,0,255,255), white (255,255,255,255) *)
  let rgba =
    "\255\000\000\255" ^ "\000\255\000\255"
    ^ "\000\000\255\255" ^ "\255\255\255\255"
  in
  match Rgb_png.encode_rgba ~width:2 ~height:2 ~rgba with
  | Ok png -> png
  | Error msg -> fail ("Rgb_png.encode_rgba failed: " ^ msg)

let with_temp_file ~suffix ~contents f =
  let path = Filename.temp_file "masc_tui_att_" suffix in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
      let oc = open_out_bin path in
      Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc contents);
      f path)

(* A box of an MP4: its size, its name, what is in it. *)
let mp4_box name contents =
  let size = Bytes.create 4 in
  Bytes.set_int32_be size 0 (Int32.of_int (8 + String.length contents));
  String.concat "" [ Bytes.to_string size; name; contents ]

(* A recording as a camera leaves it, under a brand that can hold sound alone.
   The movie header comes behind the media, and the sample tables behind the
   track's kind are long, so the kind is far from both ends of the file. *)
let recorded_mp4 ~handler =
  let long = String.make 300_000 '\000' in
  mp4_box "ftyp" "isom\000\000\002\000mp42"
  ^ mp4_box "mdat" long
  ^ mp4_box "moov"
      (mp4_box "trak"
         (mp4_box "mdia"
            (mp4_box "hdlr" (String.make 8 '\000' ^ handler)
            ^ mp4_box "minf" long)))

let sample_att_id = "att_" ^ String.make 64 'a'

let sample_attachment : Wire_attachment.t =
  {
    id = sample_att_id;
    attachment_id = sample_att_id;
    sha256 = Some (String.make 64 'a');
    url = "/api/v1/attachments/" ^ sample_att_id;
    mime_type = "image/png";
    kind = Wire_attachment.Kind_image;
    bytes = 4096;
    width = Some 1280;
    height = Some 720;
    filename = Some "screenshot.png";
    origin = Some "tui";
    retention = Some "session";
  }

let mk_key ?(ctrl = false) ?(alt = false) ?(shift = false) key =
  Keymap.Input.{ key; mods = { ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s = mk_key ?ctrl ?alt ?shift (Keymap.Input.Char s)

let t0 = Clock.Mono.of_ns 1_000_000_000L

(* --- 1. Wire_attachment: MIME sniffing, path normalization, codecs --- *)

let test_wire_attachment_sniff_and_paths () =
  let png = make_test_png_2x2 () in
  check (option string) "sniff PNG magic" (Some "image/png")
    (Wire_attachment.sniff_mime png);
  check (option string) "sniff JPEG magic" (Some "image/jpeg")
    (Wire_attachment.sniff_mime "\255\216\255\224\000\016JFIF");
  check (option string) "sniff GIF magic" (Some "image/gif")
    (Wire_attachment.sniff_mime "GIF89a\001\000\001\000");
  check (option string) "sniff WebP magic" (Some "image/webp")
    (Wire_attachment.sniff_mime "RIFF\024\000\000\000WEBPVP8 ");
  check (option string) "sniff PDF magic" (Some "application/pdf")
    (Wire_attachment.sniff_mime "%PDF-1.7\n");
  check (option string) "sniff MP3 ID3 magic" (Some "audio/mpeg")
    (Wire_attachment.sniff_mime "ID3\003\000\000\000");
  check (option string) "sniff MP3 MPEG frame sync" (Some "audio/mpeg")
    (Wire_attachment.sniff_mime "\255\251\144\000");
  check (option string) "sniff WAV magic" (Some "audio/wav")
    (Wire_attachment.sniff_mime "RIFF\036\000\000\000WAVEfmt ");
  check (option string) "sniff OGG magic" (Some "audio/ogg")
    (Wire_attachment.sniff_mime "OggS\000\002");
  check (option string) "sniff MIDI magic" (Some "audio/midi")
    (Wire_attachment.sniff_mime "MThd\000\000\000\006");
  let audio_m4a = "\000\000\000\020ftypM4A \000\000\000\000isom" in
  check (option string) "sniff audio/mp4 (M4A) magic" (Some "audio/mp4")
    (Wire_attachment.sniff_mime audio_m4a);
  let audio_webm = "\x1a\x45\xdf\xa3\x9f\x42\x82\x84webm\x00\x00\x00\x00" in
  check (option string) "sniff audio/webm (EBML) magic" (Some "audio/webm")
    (Wire_attachment.sniff_mime audio_webm);
  (* Distinguish video containers from audio-only containers *)
  let video_m4v = "\000\000\000\020ftypM4V \000\000\000\000isom" in
  check (option string) "sniff video/mp4 M4V brand" (Some "video/mp4")
    (Wire_attachment.sniff_mime video_m4v);
  check (option string) "sniff video/mp4 with hdlr vide track" (Some "video/mp4")
    (Wire_attachment.sniff_mime (recorded_mp4 ~handler:"vide"));
  let video_mov = "\000\000\000\020ftypqt  \000\000\000\000qt  " in
  check (option string) "sniff video/quicktime (qt  )" (Some "video/quicktime")
    (Wire_attachment.sniff_mime video_mov);
  let video_webm_vp9 = audio_webm ^ "V_VP9\x00\x00" in
  check (option string) "sniff video/webm (V_VP9)" (Some "video/webm")
    (Wire_attachment.sniff_mime video_webm_vp9);
  let video_webm_track = audio_webm ^ "\x83\x81\x01\x00" in
  check (option string) "sniff video/webm (TrackType=video)" (Some "video/webm")
    (Wire_attachment.sniff_mime video_webm_track);
  (* MIME alias normalization and per-kind upload caps *)
  check string "normalize audio/x-midi" "audio/midi"
    (Wire_attachment.normalize_mime "audio/x-midi");
  check string "normalize audio/x-wav" "audio/wav"
    (Wire_attachment.normalize_mime "audio/x-wav");
  check string "normalize video/x-m4v" "video/mp4"
    (Wire_attachment.normalize_mime "video/x-m4v");
  check string "normalize audio/x-m4a" "audio/mp4"
    (Wire_attachment.normalize_mime "audio/x-m4a");
  check string "normalize image/jpg" "image/jpeg"
    (Wire_attachment.normalize_mime "image/jpg");
  let limits =
    Yojson.Safe.from_string
      {|{"ok":true,"data":{"max_bytes":1024,"max_video_bytes":4096}}|}
  in
  check (result int string) "a document has the document limit" (Ok 1024)
    (Wire_attachment.decode_upload_limit ~filename:"report.hwpx" limits);
  check (result int string) "another file can be a video" (Ok 4096)
    (Wire_attachment.decode_upload_limit ~filename:"clip" limits);
  check string "a text file declares the format its name says" "text/markdown"
    (Wire_attachment.declared_upload_mime (Some "notes.md"));
  check string "other bytes leave the format to the server" "application/octet-stream"
    (Wire_attachment.declared_upload_mime (Some "photo.png"));
  check string "attachment_render_path replaces existing query cleanly"
    ("/api/v1/attachments/" ^ sample_att_id ^ "?format=png&max_px=240")
    (Wire_attachment.attachment_render_path ~format:"png" ~max_px:240
       ("/api/v1/attachments/" ^ sample_att_id ^ "?max_px=640&format=png"));
  check (option string) "reject SVG markup" None
    (Wire_attachment.sniff_mime "<svg></svg>");
  check (option string) "reject HTML markup" None
    (Wire_attachment.sniff_mime "<html></html>");
  check string "render path adds format and max_px"
    ("/api/v1/attachments/" ^ sample_att_id ^ "?format=png&max_px=160")
    (Wire_attachment.attachment_render_path ~format:"png" ~max_px:160
       sample_attachment.url);
  check string "render path adds download=1"
    ("/api/v1/attachments/" ^ sample_att_id ^ "?download=1")
    (Wire_attachment.attachment_render_path ~download:true sample_attachment.url);
  let legacy_media = "/api/v1/media/" ^ String.make 64 'b' in
  check bool "is_attachment_path accepts /api/v1/media/" true
    (Wire_attachment.is_attachment_path legacy_media);
  let served path =
    match Wire_attachment.served_path path with
    | Some (Wire_attachment.Attachment_id id) -> "attachment " ^ id
    | Some (Wire_attachment.Media_token token) -> "media " ^ token
    | None -> "none"
  in
  check (list string) "served_path names the route and keeps the rest"
    [ "attachment att_x"; "media " ^ String.make 64 'b'; "none" ]
    (List.map served
       [ "/api/v1/attachments/att_x"; legacy_media; "https://example.invalid/api/v1/media/x" ]);
  check string "render path rewrites /api/v1/media/ with ?format=png"
    (legacy_media ^ "?format=png")
    (Wire_attachment.attachment_render_path ~format:"png" legacy_media);
  let enc_kr =
    Wire_attachment.encode_filename_header "/tmp/스크린샷 100%.png"
  in
  check bool "X-Filename percent-encodes space, %, and UTF-8 bytes" true
    (contains_sub ~needle:"%20100%25.png" ~haystack:enc_kr
    && not (String.contains enc_kr ' ')
    && String.for_all (fun c -> Char.code c >= 0x21 && Char.code c <= 0x7E) enc_kr);
  let enc_crlf =
    Wire_attachment.encode_filename_header "bad\r\nX-Inject: 1.png"
  in
  check bool "X-Filename strips CR/LF control bytes" true
    ((not (contains_sub ~needle:"%0D" ~haystack:enc_crlf))
    && (not (contains_sub ~needle:"%0A" ~haystack:enc_crlf))
    && not (String.contains enc_crlf '\r')
    && not (String.contains enc_crlf '\n'));
  check (option string) "normalize Finder escaped path"
    (Some "/tmp/my photo.png")
    (Wire_attachment.normalize_pasted_path "  /tmp/my\\ photo.png \n");
  check (option string) "normalize single-quoted path"
    (Some "/tmp/shot 1.webp")
    (Wire_attachment.normalize_pasted_path "'/tmp/shot 1.webp'");
  check (option string) "normalize file:// URI"
    (Some "/tmp/my%20file.png" |> Option.map (fun _ -> "/tmp/my file.png"))
    (Wire_attachment.normalize_pasted_path "file:///tmp/my%20file.png");
  with_temp_file ~suffix:".png" ~contents:png (fun path ->
      let quoted = Printf.sprintf "'%s'" path in
      check (option string) "resolve_local_media_file detects quoted PNG"
        (Some path) (Wire_attachment.resolve_local_media_file quoted);
      check (option string) "plain non-file text is not a media file" None
        (Wire_attachment.resolve_local_media_file "hello world screenshot.png"));
  let upload_json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"ok":true,"data":{"id":"%s","attachment_id":"%s","sha256":"%s","url":"/api/v1/attachments/%s","mime_type":"image/png","kind":"image","bytes":2048,"width":640,"height":480,"filename":"cap.png"}}|}
         sample_att_id sample_att_id (String.make 64 'a') sample_att_id)
  in
  match Wire_attachment.decode_upload_response upload_json with
  | Error err -> fail ("decode_upload_response failed: " ^ err)
  | Ok att ->
      check string "decoded attachment_id" sample_att_id att.attachment_id;
      check (option int) "decoded width" (Some 640) att.width;
      check (option int) "decoded height" (Some 480) att.height;
      check string "format_chip includes name & dims"
        "[img: cap.png 640x480]" (Wire_attachment.format_chip att);
      (* Document chips name the format the server stored, not a file name. *)
      check (list string) "document chip labels"
        [ "pdf"; "docx"; "hwp"; "hwpx"; "file" ]
        (List.map Wire_attachment.document_chip_label
           [ "Application/PDF";
             "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
             "application/x-hwp";
             "application/hwp+zip";
             "application/zip" ]);
      (* A document without a file name is named by its format. *)
      check (list string) "document extensions"
        [ ".pdf"; ".docx"; ".hwp"; ".png"; ".bin" ]
        (List.map Wire_attachment.extension_of_mime
           [ "application/pdf";
             "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
             "application/x-hwp";
             "image/png";
             "application/zip" ])

(* --- 2. Chat wires: user_blocks + attachment_id, SSE media, history --- *)

let test_wire_fleet_bidirectional_media () =
  let req : Wire_chat_submit.chat_submit_request =
    {
      keeper_name = "alpha";
      message = "Describe this screenshot";
      request_id = "tui-1";
      origin = Wire_chat_submit.Origin_bare;
      mode = Wire_chat_submit.Follow_up;
      turn_instructions = None;
      since_seq = None;
      attachments = [ sample_attachment ];
    }
  in
  let body = Wire_chat_submit.encode_chat_submit_request req in
  let body_str = Yojson.Safe.to_string body in
  check bool "no inline base64 data field in submit payload" false
    (contains_sub ~needle:"data:image" ~haystack:body_str);
  let open Yojson.Safe.Util in
  let user_blocks = body |> member "user_blocks" |> to_list in
  check int "2 user_blocks (text + attachment)" 2 (List.length user_blocks);
  check string "block 0 is text" "text"
    (List.nth user_blocks 0 |> member "type" |> to_string);
  check string "block 1 is attachment" "attachment"
    (List.nth user_blocks 1 |> member "type" |> to_string);
  check string "block 1 references attachment_id" sample_att_id
    (List.nth user_blocks 1 |> member "attachment_id" |> to_string);
  let atts = body |> member "attachments" |> to_list in
  check int "1 lightweight attachment ref" 1 (List.length atts);
  check string "attachment ref has url" sample_attachment.url
    (List.hd atts |> member "url" |> to_string);

  (* Attachment-only send omits empty text block *)
  let img_only =
    Wire_chat_submit.encode_chat_submit_request { req with message = "   " }
    |> member "user_blocks" |> to_list
  in
  check int "attachment-only send emits 1 block (no empty text)" 1
    (List.length img_only);
  check string "attachment-only block type" "attachment"
    (List.hd img_only |> member "type" |> to_string);

  (* Live SSE canonical AG-UI CUSTOM envelopes for masc.KEEPER_ATTACHMENT and
     masc.KEEPER_MEDIA_DELTA decode cleanly and are never Chunk_ignored *)
  let custom_att_sse =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"type":"CUSTOM","name":"masc.KEEPER_ATTACHMENT","value":{"attachment_id":"%s","url":"/api/v1/attachments/%s","mime_type":"image/webp","kind":"image","width":1024,"height":768,"bytes":9999,"filename":"gen.webp"},"metadata":{"masc":{}}}|}
         sample_att_id sample_att_id)
  in
  (match Wire_chat_stream.decode_chat_stream_chunk custom_att_sse with
  | Ok (Wire_chat_stream.Chunk_attachment { attachment = att; _ }) ->
      check string "AG-UI CUSTOM KEEPER_ATTACHMENT id" sample_att_id
        att.attachment_id;
      check string "AG-UI CUSTOM KEEPER_ATTACHMENT mime" "image/webp"
        att.mime_type;
      check (option int) "AG-UI CUSTOM KEEPER_ATTACHMENT width" (Some 1024)
        att.width
  | Ok _ -> fail "expected Chunk_attachment for CUSTOM envelope"
  | Error err -> fail ("decode CUSTOM KEEPER_ATTACHMENT failed: " ^ err));

  let custom_media_delta_sse =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"type":"CUSTOM","name":"masc.KEEPER_MEDIA_DELTA","value":{"mime_type":"image/png","url":"/api/v1/attachments/%s","width":512,"height":512},"metadata":{"masc":{}}}|}
         sample_att_id)
  in
  (match Wire_chat_stream.decode_chat_stream_chunk custom_media_delta_sse with
  | Ok (Wire_chat_stream.Chunk_media_delta { mime_type; url; _ }) ->
      check (option string) "AG-UI CUSTOM KEEPER_MEDIA_DELTA url"
        (Some ("/api/v1/attachments/" ^ sample_att_id)) url;
      check string "AG-UI CUSTOM KEEPER_MEDIA_DELTA mime" "image/png" mime_type
  | Ok _ -> fail "expected Chunk_media_delta for CUSTOM envelope"
  | Error err -> fail ("decode CUSTOM KEEPER_MEDIA_DELTA failed: " ^ err));

  (* Non-AG-UI bare top-level type frames for CUSTOM names are refused *)
  let bare_att_sse =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"type":"masc.KEEPER_ATTACHMENT","attachment_id":"%s","url":"/api/v1/attachments/%s","mime_type":"image/webp","kind":"image","bytes":9999}|}
         sample_att_id sample_att_id)
  in
  (match Wire_chat_stream.decode_chat_stream_chunk bare_att_sse with
  | Error _ -> ()
  | Ok _ -> fail "expected bare top-level masc.KEEPER_ATTACHMENT type to be refused");

  let bare_media_delta_sse =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"type":"masc.KEEPER_MEDIA_DELTA","mime_type":"image/png","url":"/api/v1/attachments/%s","width":512,"height":512}|}
         sample_att_id)
  in
  (match Wire_chat_stream.decode_chat_stream_chunk bare_media_delta_sse with
  | Error _ -> ()
  | Ok _ -> fail "expected bare top-level masc.KEEPER_MEDIA_DELTA type to be refused");

  (* Chat history rows as the server sends them: [attachments] names a row's
     files, and an image block names the file it shows by its path. *)
  let att_u = "att_" ^ String.make 64 '1' in
  let att_t = "att_" ^ String.make 64 '2' in
  let att_a = "att_" ^ String.make 64 '3' in
  let hist_json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{
           "messages": [
             {
               "id": "m-user",
               "role": "user",
               "content": "Check this",
               "ts": 1795252000.0,
               "attachments": [
                 {"attachment_id": "%s", "url": "/api/v1/attachments/%s", "mime_type": "image/jpeg", "kind": "image", "bytes": 1200, "width": 800, "height": 600, "filename": "u.jpg"}
               ],
               "blocks": [
                 {"t": "p", "html": "Check this"},
                 {"t": "image", "src": "/api/v1/attachments/%s", "mimeType": "image/jpeg"}
               ]
             },
             {
               "id": "m-tool",
               "role": "tool",
               "content": "Screenshot captured",
               "ts": 1795252005.0,
               "attachments": [
                 {"attachment_id": "%s", "url": "/api/v1/attachments/%s", "mime_type": "image/png", "filename": "tool.png"}
               ]
             },
             {
               "id": "m-assistant",
               "role": "assistant",
               "content": "Generated chart",
               "ts": 1795252010.0,
               "attachments": [
                 {"attachment_id": "%s", "url": "/api/v1/attachments/%s", "mime_type": "image/webp", "kind": "image", "bytes": 5000, "filename": "gen.webp"}
               ],
               "blocks": [
                 {"t": "image", "src": "/api/v1/attachments/%s", "cap": "Chart", "mimeType": "image/webp"}
               ]
             }
           ],
           "has_more": false,
           "next_cursor": null
         }|}
         att_u att_u att_u att_t att_t att_a att_a att_a)
  in
  match Wire_chat_history.decode_chat_history_page hist_json with
  | Error err -> fail ("decode_chat_history failed: " ^ err)
  | Ok page ->
      check int "3 history rows" 3 (List.length page.messages);
      let m_user = List.nth page.messages 0 in
      let m_tool = List.nth page.messages 1 in
      let m_asst = List.nth page.messages 2 in
      check int "a file named twice in the user row is one picture" 1
        (List.length m_user.retained_images);
      check (option string) "user row mime is image/jpeg" (Some "image/jpeg")
        (List.hd m_user.retained_images).mime_type;
      check int "tool row keeps tool attachment" 1
        (List.length m_tool.retained_images);
      check string "tool row attachment path" ("/api/v1/attachments/" ^ att_t)
        (List.hd m_tool.retained_images).media_path;
      check int "a file named twice in the assistant row is one picture" 1
        (List.length m_asst.retained_images);
      let generated = List.hd m_asst.retained_images in
      check (option string) "with the caption of its block" (Some "Chart")
        generated.caption;
      check (option int) "and the size of its attachment" (Some 5000)
        generated.bytes

(* --- 3. Wire_chat_journal: preserves all 4 media event types --- *)

let test_wire_chat_journal_media_events () =
  let json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{
           "schema": "masc.keeper_chat_events.v2",
           "operation_id": "op-1",
           "has_more": false,
           "next_since_seq": null,
           "next_since_offset": 4,
           "events": [
             {"seq": 1, "event": {"type": "attachment_emitted", "attachment_id": "%s", "url": "/api/v1/attachments/%s", "mime_type": "image/png", "kind": "image", "bytes": 500}},
             {"seq": 2, "event": {"type": "agent_core_media_delta", "mime_type": "image/jpeg", "url": "/api/v1/attachments/%s"}},
             {"seq": 3, "event": {"type": "image_block", "mime_type": "image/webp", "url": "/api/v1/attachments/%s", "caption": "gen"}},
             {"seq": 4, "event": {"type": "audio_block", "mime_type": "audio/mpeg", "url": "/api/v1/attachments/%s"}}
           ]
         }|}
         sample_att_id sample_att_id sample_att_id sample_att_id sample_att_id)
  in
  match Wire_chat_journal.decode_page ~operation_id:"op-1" json with
  | Error err -> fail ("decode_page failed: " ^ err)
  | Ok page ->
      check int "4 journal events" 4 (List.length page.events);
      (match List.nth page.events 0 with
      | Wire_chat_journal.Attachment_emitted att ->
          check string "attachment_emitted id" sample_att_id att.attachment_id
      | _ -> fail "expected Attachment_emitted");
      (match List.nth page.events 1 with
      | Wire_chat_journal.Media_delta { mime_type; _ } ->
          check (option string) "agent_core_media_delta mime"
            (Some "image/jpeg") mime_type
      | _ -> fail "expected Media_delta");
      (match List.nth page.events 2 with
      | Wire_chat_journal.Image_block { mime_type; caption; _ } ->
          check (option string) "image_block mime" (Some "image/webp")
            mime_type;
          check (option string) "image_block caption" (Some "gen") caption
      | _ -> fail "expected Image_block");
      (match List.nth page.events 3 with
      | Wire_chat_journal.Audio_block { mime_type; _ } ->
          check (option string) "audio_block mime" (Some "audio/mpeg")
            mime_type
      | _ -> fail "expected Audio_block")

(* --- 4. Board attachments decode & create payload --- *)

let test_wire_knowledge_board_attachments () =
  let json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{
           "data": {
             "boardPost": {
               "__typename": "BoardPostFound",
               "post": {
                 "postId": "post-img",
                 "title": "Design Review",
                 "body": "Attached mockup",
                 "author": "alice",
                 "authorKarma": 0,
                 "postKind": "HUMAN",
                 "visibility": "PUBLIC",
                 "audience": null,
                 "isSignal": true,
                 "hearth": null,
                 "pinned": false,
                 "createdAt": 1795252000.0,
                 "updatedAt": 1795252000.0,
                 "votes": 3,
                 "replyCount": 1,
                 "closed": null,
                 "flair": null,
                 "reactions": [],
                 "metaJson": null,
                 "successionChainRootId": null,
                 "chainDepth": 0,
                 "attachments": [
                   {
                     "attachmentId": "%s",
                     "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                     "url": "/api/v1/attachments/%s",
                     "mimeType": "image/png",
                     "kind": "IMAGE",
                     "bytes": 4096,
                     "width": 800,
                     "height": 600,
                     "filename": "mock.png",
                     "origin": "USER_UPLOAD",
                     "retention": "durable"
                   }
                 ]
               },
               "comments": [
                 {
                   "commentId": "c-1",
                   "postId": "post-img",
                   "parentId": null,
                   "author": "bob",
                   "content": "Updated crop",
                   "audience": null,
                   "createdAt": 1795252100.0,
                   "votes": 1,
                   "attachments": [
                     {
                       "attachmentId": "%s",
                       "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                       "url": "/api/v1/attachments/%s",
                       "mimeType": "application/pdf",
                       "kind": "DOCUMENT",
                       "bytes": 8192,
                       "width": null,
                       "height": null,
                       "filename": "spec.pdf",
                       "origin": "USER_UPLOAD",
                       "retention": "durable"
                     }
                   ]
                 }
               ],
               "commentPage": {
                 "offset": 0,
                 "returned": 1,
                 "total": 1,
                 "nextOffset": null
               }
             }
           }
         }|}
         sample_att_id sample_att_id sample_att_id sample_att_id)
  in
  (match Wire_board.decode_board_thread ~observed_at:t0 json with
  | Error err -> fail ("decode_board_thread failed: " ^ err)
  | Ok (post, comments) ->
      check int "post has 1 attachment" 1 (List.length post.attachments);
      check string "post attachment mime" "image/png"
        (List.hd post.attachments).mime_type;
      check int "comment has 1 attachment" 1
        (List.length (List.hd comments).attachments);
      check string "comment attachment mime" "application/pdf"
        (List.hd (List.hd comments).attachments).mime_type);
  let create_json =
    Wire_board.encode_board_create ~title:"T" ~body:"B"
      ~attachment_ids:[ sample_att_id ] ()
  in
  let open Yojson.Safe.Util in
  let ids = create_json |> member "attachment_ids" |> to_list |> List.map to_string in
  check (list string) "encode_board_create sends attachment_ids"
    [ sample_att_id ] ids

(* --- 5. Runtime derived caps --- *)

let test_runtime_caps () =
  let runtime ~id ~provider_id ~model ~image_input ~image_output =
    Printf.sprintf
      {|{"runtimeId": %S, "provider": %S, "providerId": %S, "model": %S,
         "declaredReasoningEffort": null, "isLocal": false,
         "credentialState": "CONFIGURED", "supportsImageInput": %b,
         "supportsImageOutput": %b}|}
      id provider_id provider_id model image_input image_output
  in
  let resolved_json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"data": {"runtimeResolved": {
           "runtimes": [%s, %s],
           "lanes": [{"laneId": "primary", "runtimeIds": ["claude.sonnet", "gemini.img"]}]
         }}}|}
         (runtime ~id:"claude.sonnet" ~provider_id:"anthropic"
            ~model:"claude-sonnet-4-6" ~image_input:true ~image_output:false)
         (runtime ~id:"gemini.img" ~provider_id:"gemini"
            ~model:"gemini-3-pro-image" ~image_input:true ~image_output:true))
  in
  match Wire_runtime_resolved.decode_runtime_resolved resolved_json with
  | Error err -> fail ("decode_runtime_resolved failed: " ^ err)
  | Ok snap ->
      check int "2 runtimes decoded" 2 (List.length snap.runtimes);
      let r0 = List.nth snap.runtimes 0 in
      let r1 = List.nth snap.runtimes 1 in
      check (option bool) "r0 supports_image_input" (Some true)
        r0.supports_image_input;
      check (option bool) "r0 supports_image_output" (Some false)
        r0.supports_image_output;
      check (option bool) "r1 supports_image_input" (Some true)
        r1.supports_image_input;
      check (option bool) "r1 supports_image_output" (Some true)
        r1.supports_image_output

(* --- 6. Png_decode & Halfblock renderer --- *)

let test_png_decode_and_halfblock () =
  let png = make_test_png_2x2 () in
  check (option (pair int int)) "PNG dimensions 2x2" (Some (2, 2))
    (Png_decode.image_dimensions png);
  (* GIF89a minimal header: 320x240 LE *)
  let gif_hdr = "GIF89a\064\001\240\000" in
  check (option (pair int int)) "GIF dimensions 320x240" (Some (320, 240))
    (Png_decode.image_dimensions gif_hdr);
  (* JPEG minimal SOF0: height=480 (0x01E0), width=640 (0x0280) *)
  let jpeg_hdr =
    "\255\216\255\192\000\011\008\001\224\002\128\001\001\017\000"
  in
  check (option (pair int int)) "JPEG SOF0 dimensions 640x480" (Some (640, 480))
    (Png_decode.image_dimensions jpeg_hdr);
  match Png_decode.decode_rgba png with
  | Error err -> fail ("Png_decode.decode_rgba failed: " ^ err)
  | Ok img ->
      check int "decoded width" 2 img.width;
      check int "decoded height" 2 img.height;
      check int "decoded rgba bytes" 16 (Bytes.length img.rgba);
      let grid = Cell_grid.create ~cols:4 ~rows:2 in
      Halfblock.draw_rgba grid ~rect:(Rect.make ~x:0 ~y:0 ~w:2 ~h:1)
        ~bg_rgb:0x000000 img;
      let c0 = Cell_grid.get grid ~x:0 ~y:0 in
      let c1 = Cell_grid.get grid ~x:1 ~y:0 in
      check bool "cell (0,0) uses upper half-block ▀" true
        (match c0.glyph with
        | Cell_grid.Utf8 s -> String.equal s Halfblock.upper_half_block
        | _ -> false);
      check bool "cell (0,0) fg is red (top-left pixel)" true
        (Color.equal c0.style.fg (Color.rgb ~r:255 ~g:0 ~b:0));
      check bool "cell (0,0) bg is blue (bottom-left pixel)" true
        (Color.equal c0.style.bg (Color.rgb ~r:0 ~g:0 ~b:255));
      check bool "cell (1,0) fg is green (top-right pixel)" true
        (Color.equal c1.style.fg (Color.rgb ~r:0 ~g:255 ~b:0));
      check bool "cell (1,0) bg is white (bottom-right pixel)" true
        (Color.equal c1.style.bg (Color.rgb ~r:255 ~g:255 ~b:255))

(* --- 7. Multi-protocol Document_graphics (Kitty / iTerm2 / Halfblock) --- *)

let test_document_graphics_all_protocols () =
  let png = make_test_png_2x2 () in
  let jpg_path = "/api/v1/attachments/" ^ sample_att_id in
  let make_grid () =
    let g = Cell_grid.create ~cols:20 ~rows:4 in
    let rows =
      {
        Cell_grid.source =
          Cell_grid.Retained_image
            { path = jpg_path; mime_type = Some "image/jpeg" };
        count = 2;
      }
    in
    for i = 0 to 1 do
      Cell_grid.register_document_image_part g
        ~rect:(Rect.make ~x:0 ~y:i ~w:20 ~h:1)
        { Cell_grid.rows; index = i; left_inset = 0 }
    done;
    g
  in
  let endpoint =
    Masc_tui_net.Http_client.make_endpoint ~host:(Host_address.Host_name "localhost") ~port:1 ()
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  (* 7a. Kitty requests ?format=png for JPEG attachment and emits APC f=100 *)
  let kitty_doc = Document_graphics.create () in
  let kitty_paths = ref [] in
  let kitty_probe =
    { Probe.empty_observation with graphics = Some Probe.Graphics_supported }
  in
  let g_kitty = make_grid () in
  let ready_k, sig_k = Eio.Promise.create () in
  ignore
    (Document_graphics.prepare kitty_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path ~max_body_bytes:_ ->
         kitty_paths := path :: !kitty_paths;
         Ok png)
       ~on_ready:(fun () -> Eio.Promise.resolve sig_k ())
       ~probe:kitty_probe ~theme:Theme.default g_kitty);
  Eio.Time.with_timeout_exn env#clock 1.0 (fun () -> Eio.Promise.await ready_k);
  check (list string) "Kitty rewrites JPEG attachment to ?format=png"
    [ jpg_path ^ "?format=png" ] !kitty_paths;
  let kitty_pl =
    (Document_graphics.prepare kitty_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
       ~on_ready:(fun () -> ())
       ~probe:kitty_probe ~theme:Theme.default g_kitty)
      .placements
  in
  let kitty_out =
    Document_graphics.after_present kitty_doc ~in_tmux:false ~full_repaint:true
      kitty_pl
  in
  check bool "Kitty emits APC f=100 sequence" true
    (contains_sub ~needle:"\x1b_Gf=100" ~haystack:kitty_out);
  (* Kitty scroll moves placement with d=i + a=p without re-transmitting PNG f=100 bytes *)
  let g_kitty_scrolled = Cell_grid.create ~cols:20 ~rows:4 in
  let scrolled_rows =
    {
      Cell_grid.source =
        Cell_grid.Retained_image
          { path = jpg_path; mime_type = Some "image/jpeg" };
      count = 2;
    }
  in
  for i = 0 to 1 do
    Cell_grid.register_document_image_part g_kitty_scrolled
      ~rect:(Rect.make ~x:0 ~y:(i + 1) ~w:20 ~h:1)
      { Cell_grid.rows = scrolled_rows; index = i; left_inset = 0 }
  done;
  let kitty_scrolled_pl =
    (Document_graphics.prepare kitty_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
       ~on_ready:(fun () -> ())
       ~probe:kitty_probe ~theme:Theme.default g_kitty_scrolled)
      .placements
  in
  let kitty_move_pre =
    Document_graphics.before_present kitty_doc ~in_tmux:false kitty_scrolled_pl
  in
  check bool "Kitty scroll deletes old placement only (d=i)" true
    (contains_sub ~needle:"\x1b_Ga=d,d=i," ~haystack:kitty_move_pre.escape_bytes);
  check bool "Kitty scroll does not free image pixels (no d=I)" false
    (contains_sub ~needle:"\x1b_Ga=d,d=I," ~haystack:kitty_move_pre.escape_bytes);
  let kitty_move_post =
    Document_graphics.after_present kitty_doc ~in_tmux:false ~full_repaint:false
      kitty_scrolled_pl
  in
  check bool "Kitty scroll re-places with a=p" true
    (contains_sub ~needle:"\x1b_Ga=p," ~haystack:kitty_move_post);
  check bool "Kitty scroll avoids re-transmitting PNG bytes (no f=100)" false
    (contains_sub ~needle:"f=100" ~haystack:kitty_move_post);
  (* Kitty removal emits APC delete without unnecessary full screen invalidate *)
  let kitty_rm =
    Document_graphics.before_present kitty_doc ~in_tmux:false []
  in
  check bool "Kitty removal emits APC delete sequence" true
    (contains_sub ~needle:"\x1b_Ga=d,d=I," ~haystack:kitty_rm.escape_bytes);
  check bool "Kitty-only removal does not set invalidate_screen" false
    kitty_rm.invalidate_screen;

  (* 7a-2. Kitty requests ?format=png when mime_type=None on both /attachments/ and /media/ *)
  let media_path = "/api/v1/media/" ^ String.make 64 'd' in
  let unknown_doc = Document_graphics.create () in
  let unknown_paths = ref [] in
  let g_unknown = Cell_grid.create ~cols:20 ~rows:4 in
  List.iteri
    (fun idx p ->
      let rows =
        {
          Cell_grid.source = Cell_grid.Retained_image { path = p; mime_type = None };
          count = 1;
        }
      in
      Cell_grid.register_document_image_part g_unknown
        ~rect:(Rect.make ~x:0 ~y:idx ~w:20 ~h:1)
        { Cell_grid.rows; index = 0; left_inset = 0 })
    [ jpg_path; media_path ];
  let await_unknown () =
    let ready_u, sig_u = Eio.Promise.create () in
    ignore
      (Document_graphics.prepare unknown_doc ~sw ~now:t0 ~base_path:"" ~endpoint
         ~fetch_retained:(fun _ ~path ~max_body_bytes:_ ->
           unknown_paths := path :: !unknown_paths;
           Ok png)
         ~on_ready:(fun () -> Eio.Promise.resolve sig_u ())
         ~probe:kitty_probe ~theme:Theme.default g_unknown);
    Eio.Time.with_timeout_exn env#clock 1.0 (fun () -> Eio.Promise.await ready_u)
  in
  await_unknown ();
  await_unknown ();
  check (list string)
    "Kitty rewrites mime_type=None to ?format=png for both /attachments/ and /media/"
    [ jpg_path ^ "?format=png"; media_path ^ "?format=png" ]
    (List.rev !unknown_paths);

  (* 7b. iTerm2 uses Graphics.iterm2_place with native bytes *)
  let it2_doc = Document_graphics.create () in
  let it2_paths = ref [] in
  let g_it2 = make_grid () in
  let ready_i, sig_i = Eio.Promise.create () in
  ignore
    (Document_graphics.prepare it2_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path ~max_body_bytes:_ ->
         it2_paths := path :: !it2_paths;
         Ok png)
       ~on_ready:(fun () -> Eio.Promise.resolve sig_i ())
       ~term_program:(Some "iTerm.app") ~in_tmux:false
       ~probe:Probe.empty_observation ~theme:Theme.default g_it2);
  Eio.Time.with_timeout_exn env#clock 1.0 (fun () -> Eio.Promise.await ready_i);
  check (list string) "iTerm2 fetches original attachment path" [ jpg_path ]
    !it2_paths;
  let it2_pl =
    (Document_graphics.prepare it2_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
       ~on_ready:(fun () -> ())
       ~term_program:(Some "iTerm.app") ~in_tmux:false
       ~probe:Probe.empty_observation ~theme:Theme.default g_it2)
      .placements
  in
  let it2_out =
    Document_graphics.after_present it2_doc ~in_tmux:false ~full_repaint:true
      it2_pl
  in
  check bool "iTerm2 emits OSC 1337 inline image" true
    (contains_sub ~needle:"\x1b]1337;File=inline=1;" ~haystack:it2_out);
  (* iTerm2 unchanged placement does NOT trigger invalidate_screen *)
  let it2_same =
    Document_graphics.before_present it2_doc ~in_tmux:false it2_pl
  in
  check bool "iTerm2 unchanged placement has invalidate_screen=false" false
    it2_same.invalidate_screen;
  check string "iTerm2 unchanged placement emits 0 escape bytes" ""
    it2_same.escape_bytes;
  (* iTerm2 moved placement (y shifted 0 -> 1) triggers invalidate_screen=true *)
  let g_it2_moved = Cell_grid.create ~cols:20 ~rows:4 in
  let moved_rows =
    {
      Cell_grid.source =
        Cell_grid.Retained_image
          { path = jpg_path; mime_type = Some "image/jpeg" };
      count = 2;
    }
  in
  for i = 0 to 1 do
    Cell_grid.register_document_image_part g_it2_moved
      ~rect:(Rect.make ~x:0 ~y:(i + 1) ~w:20 ~h:1)
      { Cell_grid.rows = moved_rows; index = i; left_inset = 0 }
  done;
  let it2_moved_pl =
    (Document_graphics.prepare it2_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
       ~on_ready:(fun () -> ())
       ~term_program:(Some "iTerm.app") ~in_tmux:false
       ~probe:Probe.empty_observation ~theme:Theme.default g_it2_moved)
      .placements
  in
  let it2_move_eff =
    Document_graphics.before_present it2_doc ~in_tmux:false it2_moved_pl
  in
  check bool "iTerm2 moved placement triggers invalidate_screen=true" true
    it2_move_eff.invalidate_screen;
  check string "iTerm2 moved placement emits no Kitty delete bytes" ""
    it2_move_eff.escape_bytes;
  ignore
    (Document_graphics.after_present it2_doc ~in_tmux:false ~full_repaint:true
       it2_moved_pl);
  (* iTerm2 removed placement triggers invalidate_screen=true *)
  let it2_rm_eff =
    Document_graphics.before_present it2_doc ~in_tmux:false []
  in
  check bool "iTerm2 removed placement triggers invalidate_screen=true" true
    it2_rm_eff.invalidate_screen;
  check string "iTerm2 removed placement emits no Kitty delete bytes" ""
    it2_rm_eff.escape_bytes;

  (* 7c. Standard/non-graphics terminal requests ?format=png&max_px=240 and paints half-blocks *)
  let hb_doc = Document_graphics.create () in
  let hb_paths = ref [] in
  let g_hb = make_grid () in
  let ready_h, sig_h = Eio.Promise.create () in
  ignore
    (Document_graphics.prepare hb_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path ~max_body_bytes:_ ->
         hb_paths := path :: !hb_paths;
         Ok png)
       ~on_ready:(fun () -> Eio.Promise.resolve sig_h ())
       ~term_program:None ~in_tmux:true ~probe:Probe.empty_observation
       ~theme:Theme.default g_hb);
  Eio.Time.with_timeout_exn env#clock 1.0 (fun () -> Eio.Promise.await ready_h);
  check (list string) "Halfblock requests ?format=png&max_px=240"
    [ jpg_path ^ "?format=png&max_px=240" ] !hb_paths;
  let hb_pl =
    (Document_graphics.prepare hb_doc ~sw ~now:t0 ~base_path:"" ~endpoint
       ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
       ~on_ready:(fun () -> ())
       ~term_program:None ~in_tmux:true ~probe:Probe.empty_observation
       ~theme:Theme.default g_hb)
      .placements
  in
  List.iter
    (Document_graphics.mask_fallback ~bg_rgb:0x000000 g_hb
       ~style:(Style.make ()))
    hb_pl;
  let saw_halfblock = ref false in
  for y = 0 to 1 do
    for x = 0 to 19 do
      match (Cell_grid.get g_hb ~x ~y).glyph with
      | Cell_grid.Utf8 s when String.equal s Halfblock.upper_half_block ->
          saw_halfblock := true
      | _ -> ()
    done
  done;
  check bool "Halfblock fallback painted ▀ pixels directly onto Cell_grid" true
    !saw_halfblock

(* --- 8. Bidirectional Compose, Paste, Ctrl+V, Live SSE & Image Inspector --- *)

let test_compose_paste_and_inspector_flow () =
  let png = make_test_png_2x2 () in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
      ~cols:120 ~rows:36 ()
  in
  let keeper = "alpha" in
  let m1 =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers };
      drafts = Drafts.set_active_keeper keeper m0.drafts;
    }
  in
  (* 8a. Slash commands /attach, /detach, /paste-image *)
  check bool "Slash.parse /attach" true
    (Slash.parse "/attach /tmp/foo.png" = Ok (Slash.Attach "/tmp/foo.png"));
  check bool "Slash.parse /detach" true
    (Slash.parse "/detach" = Ok (Slash.Detach `Last));
  check bool "Slash.parse /detach all" true
    (Slash.parse "/detach all" = Ok (Slash.Detach `All));
  check bool "Slash.parse /paste-image" true
    (Slash.parse "/paste-image" = Ok Slash.Paste_image);
  check bool "Slash.parse /paste-img alias" true
    (Slash.parse "/paste-img" = Ok Slash.Paste_image);

  (* 8b. Smart apply_paste auto-attaches local PNG instead of inserting path text *)
  with_temp_file ~suffix:".png" ~contents:png (fun path ->
      let m_pasted, paste_cmds =
        Update.step ~now:t0 m1 (Msg.Paste_text ("'" ^ path ^ "'"))
      in
      check string "composer text stays empty on image path paste" ""
        (Drafts.current_draft m_pasted.drafts).text;
      check int "uploading_count incremented" 1
        (Drafts.current_draft m_pasted.drafts).uploading_count;
      check bool "emits Upload_attachment_file" true
        (List.exists
           (function
             | Cmd.Upload_attachment_file
                 { target = Cmd.Upload_for_keeper k; path = p; _ } ->
                 String.equal k keeper && String.equal p path
             | _ -> false)
           (Cmd.flatten paste_cmds));
      (* Complete upload -> chip appears *)
      let m_att, _ =
        Update.step ~now:t0 m_pasted
          (Msg.Attachment_uploaded
             {
               epoch = m_pasted.epoch;
               target = Cmd.Upload_for_keeper keeper;
               filename = Some "screenshot.png";
               result = Ok sample_attachment;
             })
      in
      check int "uploading_count returns to 0" 0
        (Drafts.current_draft m_att.drafts).uploading_count;
      check int "1 draft attachment chip ready" 1
        (List.length (Drafts.current_draft m_att.drafts).attachments);
      (* Attachment-only submit succeeds and sends attachment ref *)
      let m_sent, submit_cmds =
        Update.step ~now:t0 m_att (Msg.Key_event (mk_key Keymap.Input.Enter))
      in
      check int "draft attachments cleared on submit" 0
        (List.length (Drafts.current_draft m_sent.drafts).attachments);
      check bool "Http_post_stream carries attachment ref" true
        (List.exists
           (function
             | Cmd.Http_post_stream
                 {
                   req =
                     Cmd.Stream_keeper_chat
                       { request = { attachments = [ a ]; _ }; _ };
                   _;
                 } ->
                 String.equal a.attachment_id sample_att_id
             | _ -> false)
           (Cmd.flatten submit_cmds));
      (* Ctrl+V in focused composer emits Paste_clipboard_image *)
      let m_foc = { m1 with drafts = Drafts.set_focus true m1.drafts } in
      let _, cv_cmds =
        Update.step ~now:t0 m_foc (Msg.Key_event (char_key ~ctrl:true "v"))
      in
      check bool "Ctrl+V triggers Paste_clipboard_image" true
        (List.exists
           (function
             | Cmd.Paste_clipboard_image { target = Cmd.Upload_for_keeper k; _ } ->
                 String.equal k keeper
             | _ -> false)
           (Cmd.flatten cv_cmds));
      (* Backspace on empty text pops last attachment chip *)
      let m_pop, _ =
        Update.step ~now:t0
          { m_att with drafts = Drafts.set_focus true m_att.drafts }
          (Msg.Key_event (mk_key Keymap.Input.Backspace))
      in
      check int "Backspace on empty draft pops attachment" 0
        (List.length (Drafts.current_draft m_pop.drafts).attachments));

  (* 8c. Live SSE Chunk_attachment accumulates & Image Inspector opens via [M] *)
  let m_streaming =
    {
      m1 with
      fleet = Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-1" m1.fleet;
    }
  in
  let m_sse, _ =
    Update.step ~now:t0 m_streaming
      (Msg.Chat_stream_chunk
         {
           epoch = m_streaming.epoch;
           keeper;
           request_id = "req-1";
           is_btw = false;
           position = Some (Chat_frame_position.first ~seq:1);
           chunk =
             Wire_chat_stream.Chunk_attachment
               {
                 operation_id = None;
                 attachment = sample_attachment;
                 block_index = Some 0;
                 tool_call_id = None;
                 role = Some "assistant";
               };
         })
  in
  let collected = Chat_media.collect_chat_images ~model:m_sse ~keeper in
  check int "collect_chat_images finds live streamed attachment" 1
    (List.length collected);
  let m_insp, insp_cmds =
    Update.step ~now:t0 m_sse (Msg.Key_event (char_key "M"))
  in
  check bool "[M] opens Nav.Media_viewer with image_inspector" true
    (Option.equal Nav.equal_overlay m_insp.nav.overlay
       (Some (Nav.System_gate Nav.Media_viewer))
    && Option.is_some m_insp.image_inspector);
  check bool "[M] triggers Fetch_inspector_image with format_png=true" true
    (List.exists
       (function
         | Cmd.Fetch_inspector_image { url; format_png = true; _ } ->
             String.equal url sample_attachment.url
         | _ -> false)
       (Cmd.flatten insp_cmds));
  (* Deliver PNG bytes -> zoom, pan, copy, export, close *)
  let m_loaded, _ =
    Update.step ~now:t0 m_insp
      (Msg.Inspector_image_fetched
         {
           epoch = m_insp.epoch;
           url = sample_attachment.url;
           result = Ok (png, Some (2, 2), None);
         })
  in
  let m_zoomed, _ = Update.step ~now:t0 m_loaded (Msg.Key_event (char_key "+")) in
  let st_z = Option.get m_zoomed.image_inspector in
  check bool "[+] zooms in past 1.0" true (st_z.zoom > 1.0);
  let m_panned, _ = Update.step ~now:t0 m_zoomed (Msg.Key_event (char_key "l")) in
  let st_p = Option.get m_panned.image_inspector in
  check bool "[l] pans right" true (st_p.pan_x > 0.5);
  let _, copy_cmds = Update.step ~now:t0 m_panned (Msg.Key_event (char_key "y")) in
  check bool "[y] copies attachment_id" true
    (List.exists
       (function Cmd.Copy_clipboard s -> String.equal s sample_att_id | _ -> false)
       (Cmd.flatten copy_cmds));
  let _, exp_cmds = Update.step ~now:t0 m_panned (Msg.Key_event (char_key "e")) in
  check bool "[e] exports attachment (open_after=false)" true
    (List.exists
       (function
         | Cmd.Export_attachment { url; open_after = false; _ } ->
             String.equal url sample_attachment.url
         | _ -> false)
       (Cmd.flatten exp_cmds));
  let _, open_cmds = Update.step ~now:t0 m_panned (Msg.Key_event (char_key "o")) in
  check bool "[o] opens attachment externally (open_after=true)" true
    (List.exists
       (function
         | Cmd.Export_attachment { url; open_after = true; _ } ->
             String.equal url sample_attachment.url
         | _ -> false)
       (Cmd.flatten open_cmds));
  let m_closed, _ = Update.step ~now:t0 m_panned (Msg.Key_event (char_key "q")) in
  check bool "[q] closes inspector and clears image_inspector" true
    (Option.is_none m_closed.nav.overlay && Option.is_none m_closed.image_inspector)

(* --- 9. Board attachments register an inline image placement --- *)

let test_board_attachment_image_placement () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in

  (* Board preview renders raster attachment image placement *)
  let post : Wire_board.board_post =
    {
      id = "p-att";
      title = "Visual Report";
      body = "See screenshot below.";
      author = "alpha";
      hearth = Some "design";
      created_at_unix = 1795252000.0;
      updated_at_unix = None;
      score = 5;
      comment_count = 0;
      author_karma = Observed.known ~observed_at:t0 10;
      visibility = None;
      post_kind = None;
      succession_chain_root_id = None;
      chain_depth = None;
      is_signal = true;
      pinned = false;
      typed_media = [];
      attachments = [ sample_attachment ];
    }
  in
  let m_board =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_board
        |> Knowledge_board_store.apply_board ~observed_at:t0
             {
               Wire_board.posts = [ post ];
               count = 1;
               sort_by = "recent";
               signal_only = false;
             };
    }
  in
  let grid_b = Cell_grid.create ~cols:140 ~rows:36 in
  Screen_knowledge.render ~model:m_board ~cache:(Card.Cache.create ())
    ~rect:(Rect.make ~x:0 ~y:0 ~w:140 ~h:36) grid_b;
  let placements = Cell_grid.document_placements grid_b in
  check int "Board preview registers 1 inline Retained_image placement" 1
    (List.length placements)

(* --- 10. P1: Slash commands & @mention preserve/route draft attachments --- *)

let make_att suffix name : Wire_attachment.t =
  let id = "att_" ^ String.make 64 suffix in
  {
    sample_attachment with
    id;
    attachment_id = id;
    sha256 = Some (String.make 64 suffix);
    url = "/api/v1/attachments/" ^ id;
    filename = Some name;
  }

let fleet_with_alpha_and_beta () =
  let mk_keeper name =
    Printf.sprintf
      {|{"name":"%s","observation":{"__typename":"KeeperRosterReady","group":null,"meta":{"sandboxProfile":"docker"},"phase":"","health":"healthy","paused":false,"nextAction":null,"lastFailure":null,"runtimeBlockerSummary":null,"runtimeBlockerSignature":null,"bootRefusal":null,"attention":{"state":"CLEAR"},"runtimeLaneObservationJson":null,"runtimePathRest":{"status":"SERVING","runtimeId":"","releaseAt":null,"releaseBasis":null},"operatorDisposition":null,"operatorDispositionReason":null,"failingSince":null,"turnFailureStreak":null,"recentTurns":null,"keepaliveRunning":true,"activationMode":"autonomous","runtimeId":"claude.sonnet","context":{"contextRatio":null,"contextTokens":null,"contextMax":null,"provenance":"UNAVAILABLE","estimatedContextRatio":null,"metricsUnavailableReason":"context_measurement_missing","observedAt":null,"absoluteTurn":null},"candleBalanceMilli":null}}|}
      name
  in
  let json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"data":{"keepers":{"observerInstanceId":"obs-1","members":[%s,%s],"total":2,"truncated":false,"name":null,"candle":null}}}|}
         (mk_keeper "alpha") (mk_keeper "beta"))
  in
  match Wire_keepers_roster.decode_keepers_roster ~observed_at:t0 json with
  | Error err -> fail ("decode_keepers_roster failed: " ^ err)
  | Ok roster -> Fleet_roster.apply_keepers ~observed_at:t0 roster.keepers Fleet_state.empty

let type_and_enter (m : Model.t) text =
  let m0 = { m with drafts = Drafts.set_focus true m.drafts } in
  let m_typed, _ = Update.step ~now:t0 m0 (Msg.Paste_text text) in
  Update.step ~now:t0 m_typed (Msg.Key_event (mk_key Keymap.Input.Enter))

let test_slash_and_mention_preserve_attachments () =
  let att1 = make_att '1' "first.png" in
  let att2 = make_att '2' "second.png" in
  let att_beta = make_att 'b' "beta-wip.png" in
  let m0 =
    let base =
      Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
        ~cols:120 ~rows:36 ()
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers };
      fleet = fleet_with_alpha_and_beta ();
      drafts = Drafts.set_active_keeper "alpha" base.drafts;
    }
  in
  (* (a) /attach a.png -> upload -> /attach b.png -> upload keeps BOTH *)
  let m_u1, cmds_u1 = type_and_enter m0 "/attach /tmp/first.png" in
  check bool "/attach a.png emits Upload_attachment_file" true
    (List.exists
       (function
         | Cmd.Upload_attachment_file
             { target = Cmd.Upload_for_keeper "alpha"; path = "/tmp/first.png"; _ }
           -> true
         | _ -> false)
       (Cmd.flatten cmds_u1));
  let m_a1, _ =
    Update.step ~now:t0 m_u1
      (Msg.Attachment_uploaded
         {
           epoch = m_u1.epoch;
           target = Cmd.Upload_for_keeper "alpha";
           filename = Some "first.png";
           result = Ok att1;
         })
  in
  let m_u2, _ = type_and_enter m_a1 "/attach /tmp/second.png" in
  check int "/attach b.png preserves att1 before upload finishes" 1
    (List.length (Drafts.current_draft m_u2.drafts).attachments);
  let m_both, _ =
    Update.step ~now:t0 m_u2
      (Msg.Attachment_uploaded
         {
           epoch = m_u2.epoch;
           target = Cmd.Upload_for_keeper "alpha";
           filename = Some "second.png";
           result = Ok att2;
         })
  in
  check (list string) "both att1 and att2 present after sequential /attach"
    [ att1.attachment_id; att2.attachment_id ]
    (List.map
       (fun (a : Wire_attachment.t) -> a.attachment_id)
       (Drafts.current_draft m_both.drafts).attachments);

  (* (b) /help preserves draft attachments *)
  let m_help, _ = type_and_enter m_both "/help" in
  check bool "/help opens Help overlay" true
    (Option.equal Nav.equal_overlay m_help.nav.overlay (Some Nav.Help));
  check (list string) "/help preserves both draft attachments"
    [ att1.attachment_id; att2.attachment_id ]
    (List.map
       (fun (a : Wire_attachment.t) -> a.attachment_id)
       (Drafts.draft_for ~keeper:"alpha" m_help.drafts).attachments);
  let m_after_help, _ =
    Update.step ~now:t0 m_help (Msg.Key_event (mk_key Keymap.Input.Escape))
  in

  (* (c) Esc on bare '/' preserves draft attachments *)
  let m_slash_peek, _ =
    Update.step ~now:t0
      { m_after_help with drafts = Drafts.set_focus true m_after_help.drafts }
      (Msg.Key_event (char_key "/"))
  in
  let m_esc_slash, _ =
    Update.step ~now:t0 m_slash_peek (Msg.Key_event (mk_key Keymap.Input.Escape))
  in
  check string "Esc on bare '/' clears slash text" ""
    (Drafts.current_draft m_esc_slash.drafts).text;
  check int "Esc on bare '/' preserves both attachments" 2
    (List.length (Drafts.current_draft m_esc_slash.drafts).attachments);

  (* (d) /detach 2 removes ONLY second image, leaving image 1 *)
  let m_det2, _ = type_and_enter m_esc_slash "/detach 2" in
  check (list string) "/detach 2 leaves att1 intact" [ att1.attachment_id ]
    (List.map
       (fun (a : Wire_attachment.t) -> a.attachment_id)
       (Drafts.current_draft m_det2.drafts).attachments);

  (* (e) Bare @beta switch and mention popup completion preserve alpha's attachments *)
  let m_bare_switch, _ = type_and_enter m_det2 "@beta" in
  check (option string) "bare @beta switches active keeper" (Some "beta")
    m_bare_switch.drafts.active_keeper;
  check (list string) "bare @beta preserves alpha's att1" [ att1.attachment_id ]
    (List.map
       (fun (a : Wire_attachment.t) -> a.attachment_id)
       (Drafts.draft_for ~keeper:"alpha" m_bare_switch.drafts).attachments);
  let m_pop_src =
    {
      m_det2 with
      drafts =
        m_det2.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text "@be";
    }
  in
  let m_pop_done, _ =
    Update.step ~now:t0 m_pop_src (Msg.Key_event (mk_key Keymap.Input.Tab))
  in
  check (option string) "mention popup Tab completion switches active keeper"
    (Some "beta") m_pop_done.drafts.active_keeper;
  check (list string) "mention popup Tab completion preserves alpha's att1"
    [ att1.attachment_id ]
    (List.map
       (fun (a : Wire_attachment.t) -> a.attachment_id)
       (Drafts.draft_for ~keeper:"alpha" m_pop_done.drafts).attachments);

  (* (f) @beta look sends alpha's att1 to beta AND preserves beta's existing unsent draft *)
  let m_with_beta_wip =
    let d_beta =
      m_det2.drafts
      |> Drafts.set_keeper_draft_slot ~keeper:"beta" ~text:"beta wip" ~cursor:8
           ~attachments:[ att_beta ] ~uploading_count:0
    in
    { m_det2 with drafts = d_beta }
  in
  let m_mention_sent, mention_cmds = type_and_enter m_with_beta_wip "@beta look" in
  check bool "@beta look sends alpha's att1 to beta (not beta's att_beta)" true
    (List.exists
       (function
         | Cmd.Http_post_stream
             {
               req =
                 Cmd.Stream_keeper_chat
                   {
                     request =
                       {
                         keeper_name = "beta";
                         message = "look";
                         attachments = [ a ];
                         _;
                       };
                     _;
                   };
               _;
             } ->
             String.equal a.attachment_id att1.attachment_id
         | _ -> false)
       (Cmd.flatten mention_cmds));
  check int "alpha's attachments cleared after @beta look send" 0
    (List.length (Drafts.draft_for ~keeper:"alpha" m_mention_sent.drafts).attachments);
  let beta_after = Drafts.draft_for ~keeper:"beta" m_mention_sent.drafts in
  check string "beta's prior unsent draft text restored" "beta wip" beta_after.text;
  check (list string) "beta's prior unsent draft attachment restored"
    [ att_beta.attachment_id ]
    (List.map (fun (a : Wire_attachment.t) -> a.attachment_id) beta_after.attachments);

  (* (g) @beta /attach leaves its upload in flight for beta, whatever beta's
     slot and alpha's draft held *)
  let uploading keeper (m : Model.t) = (Drafts.draft_for ~keeper m.drafts).uploading_count in
  let m_beta_up, _ = type_and_enter m0 "@beta /attach /tmp/x.png" in
  check int "@beta /attach counts the upload for beta" 1 (uploading "beta" m_beta_up);
  let m_blocked, blocked_cmds = type_and_enter m_beta_up "see file" in
  check int "a message to beta waits for the upload" 0
    (List.length (Cmd.flatten blocked_cmds));
  check string "the waiting message stays in beta's draft" "see file"
    (Drafts.draft_for ~keeper:"beta" m_blocked.drafts).text;
  let with_beta_wip ~uploading_count (m : Model.t) =
    { m with
      drafts =
        Drafts.set_keeper_draft_slot ~keeper:"beta" ~text:"beta wip" ~cursor:8
          ~attachments:[] ~uploading_count m.drafts }
  in
  let m_wip_up, _ =
    type_and_enter (with_beta_wip ~uploading_count:1 m0) "@beta /attach /tmp/x.png"
  in
  check int "an upload already in flight for beta still counts" 2 (uploading "beta" m_wip_up);
  check string "beta's unsent text is put back" "beta wip"
    (Drafts.draft_for ~keeper:"beta" m_wip_up.drafts).text;
  let m_alpha_up, _ = type_and_enter m_det2 "@alpha /attach /tmp/x.png" in
  check int "@alpha /attach in alpha's own draft counts" 1 (uploading "alpha" m_alpha_up);

  (* (h) /clear clears both text and attachments *)
  let m_cleared, _ = type_and_enter m_det2 "/clear" in
  check int "/clear removes draft attachments" 0
    (List.length (Drafts.current_draft m_cleared.drafts).attachments)

(* --- 11. P2-1 & P2-2: Block submit while uploading + preserve board attachments on failure --- *)

let board_submission_id cmds =
  match Cmd.flatten cmds with
  | [ Cmd.Http_post { req = Cmd.Post_board_create { modal_submission_id; _ }; _ } ] ->
      modal_submission_id
  | _ -> fail "expected one Board POST"

let board_reply (m : Model.t) modal_submission_id result =
  Update.step ~now:t0 m
    (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_board_create { modal_submission_id; result } })

let board_upload_target cmds =
  match Cmd.flatten cmds with
  | [ Cmd.Upload_attachment_file { target = (Cmd.Upload_for_board _ as target); _ } ]
  | [ Cmd.Paste_clipboard_image { target = (Cmd.Upload_for_board _ as target); _ } ] -> target
  | _ -> fail "expected one Board attachment upload"

let board_files (m : Model.t) =
  Option.fold ~none:[] ~some:(fun (modal : Model.inline_modal_state) -> modal.board_attachments.files)
    m.inline_modal

let pending_board_uploads (m : Model.t) =
  Option.fold ~none:0 ~some:(fun (modal : Model.inline_modal_state) ->
    List.length modal.board_attachments.pending_uploads) m.inline_modal

let test_upload_in_flight_blocks_send_and_board_retry () =
  let png = make_test_png_2x2 () in
  let m0 =
    let base =
      Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
        ~cols:120 ~rows:36 ()
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers };
      fleet = fleet_with_alpha_and_beta ();
      drafts = Drafts.set_active_keeper "alpha" base.drafts;
    }
  in
  (* Keeper chat: in-flight upload blocks both enqueue_submission and Enter *)
  let d_up =
    m0.drafts
    |> Drafts.inc_uploading ~keeper:"alpha"
    |> Drafts.set_current_text "hello"
  in
  check bool "Drafts.enqueue_submission returns None while uploading_count > 0"
    true
    (Option.is_none
       (Drafts.enqueue_submission ~now:t0 ~keeper:"alpha"
          ~mode:Drafts.Mode_follow_up d_up));
  let m_up = { m0 with drafts = Drafts.set_focus true d_up } in
  let m_blocked, blocked_cmds =
    Update.step ~now:t0 m_up (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  check int "chat submit blocked while uploading emits 0 cmds" 0
    (List.length (Cmd.flatten blocked_cmds));
  check string "chat draft text preserved when blocked" "hello"
    (Drafts.current_draft m_blocked.drafts).text;
  (* Also block @mention send while source keeper is uploading *)
  let m_up_mention =
    {
      m0 with
      drafts =
        m0.drafts
        |> Drafts.inc_uploading ~keeper:"alpha"
        |> Drafts.set_current_text "@beta look"
        |> Drafts.set_focus true;
    }
  in
  let _, mention_blocked_cmds =
    Update.step ~now:t0 m_up_mention (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  check int "@mention submit blocked while uploading emits 0 cmds" 0
    (List.length (Cmd.flatten mention_blocked_cmds));

  (* Board_new_post: block submit while board_uploading_count > 0, keep attachments on failure, clear on Ok ack *)
  let m_modal0, _ = Nav_forms.open_inline_modal m0 Nav.Board_new_post in
  let m_filled =
    match m_modal0.inline_modal with
    | None -> fail "Board_new_post modal did not open"
    | Some modal ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "title" then
                { f with Model.value = "My Post" }
              else if String.equal f.key "body" then
                { f with Model.value = "Post body" }
              else f)
            modal.fields
        in
        { m_modal0 with inline_modal = Some { modal with fields } }
  in
  with_temp_file ~suffix:".png" ~contents:png (fun path ->
      let m_b_up, upload_cmds = Update.step ~now:t0 m_filled (Msg.Paste_text path) in
      check int "board_uploading_count incremented on paste" 1
        (pending_board_uploads m_b_up);
      let _, b_blocked_cmds =
        Update_nav_submit.submit_inline_modal ~now:t0 m_b_up
      in
      check int "Board_new_post blocked while board_uploading_count > 0" 0
        (List.length (Cmd.flatten b_blocked_cmds));
      (* Complete board upload *)
      let m_b_ready, _ =
        Update.step ~now:t0 m_b_up
          (Msg.Attachment_uploaded
             {
               epoch = m_b_up.epoch;
               target = board_upload_target upload_cmds;
               filename = Some "shot.png";
               result = Ok sample_attachment;
             })
      in
      check int "board_uploading_count returns to 0" 0
        (pending_board_uploads m_b_ready);
      check int "board_attachments has 1 chip" 1
        (List.length (board_files m_b_ready));
      (* Submit -> emits Post_board_create AND preserves board_attachments until ack *)
      let m_b_sub, b_sub_cmds =
        Update_nav_submit.submit_inline_modal ~now:t0 m_b_ready
      in
      check bool "Board_new_post submits attachment_ids" true
        (List.exists
           (function
             | Cmd.Http_post
                 {
                   req =
                     Cmd.Post_board_create
                       { attachment_ids = [ id ]; title = "My Post"; _ };
                   _;
                 } ->
                 String.equal id sample_att_id
             | _ -> false)
           (Cmd.flatten b_sub_cmds));
      check int "board_attachments preserved while awaiting server ack" 1
        (List.length (board_files m_b_sub));
      (* Simulated server error -> modal stays open AND board_attachments preserved for retry *)
      let m_b_fail, _ =
        board_reply m_b_sub (board_submission_id b_sub_cmds)
          (Error (Msg.Http_error { status = 500; body = "internal error"; api_error = None }))
      in
      check bool "failed board submit keeps modal open for retry" true
        (match m_b_fail.inline_modal with
        | Some { kind = Nav.Board_new_post; submitting = false; _ } -> true
        | _ -> false);
      check (list string) "failed board submit preserves board_attachments"
        [ sample_att_id ]
        (List.map
           (fun (a : Wire_attachment.t) -> a.attachment_id)
           (board_files m_b_fail));
      (* Retry succeeds -> modal closes AND board_attachments cleared *)
      let m_b_retry, retry_cmds =
        Update_nav_submit.submit_inline_modal ~now:t0 m_b_fail
      in
      check bool "retry emits Post_board_create with preserved attachment_ids"
        true
        (List.exists
           (function
             | Cmd.Http_post
                 { req = Cmd.Post_board_create { attachment_ids = [ id ]; _ }; _ }
               -> String.equal id sample_att_id
             | _ -> false)
           (Cmd.flatten retry_cmds));
      let m_b_ok, _ = board_reply m_b_retry (board_submission_id retry_cmds) (Ok ()) in
      check bool "successful ack closes Board_new_post modal" true
        (Option.is_none m_b_ok.inline_modal))

let test_board_reply_owns_the_submitted_form () =
  let initial = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en ~cols:120 ~rows:36 () in
  let press m key = Update.step ~now:t0 m (Msg.Key_event (mk_key key)) in
  let fill kind title m =
    let opened, _ = Nav_forms.open_inline_modal m kind in
    let titled, _ = Update.step ~now:t0 opened (Msg.Paste_text title) in
    let next, _ = press titled Keymap.Input.Tab in
    fst (Update.step ~now:t0 next (Msg.Paste_text "measure or body"))
  in
  let submit m =
    let waiting, cmds = press m Keymap.Input.Enter in
    waiting, board_submission_id cmds
  in
  let failure = Error (Msg.Http_error { status = 409; body = "write rejected"; api_error = None }) in
  let cases = [Nav.Board_new_post; Nav.Board_goal_proposal] in
  List.iter (fun old_kind ->
    let old, old_id = submit (fill old_kind "Original" initial) in
    let closed, _ = press old Keymap.Input.Escape in
    List.iter (fun new_kind ->
      let fresh = fill new_kind "Replacement" closed in
      let fresh =
        if Nav.equal_inline_action_kind new_kind Nav.Board_new_post then
          let uploading, upload_cmds = Update.step ~now:t0 fresh (Msg.Key_event (mk_key ~ctrl:true (Keymap.Input.Char "v"))) in
          fst (Update.step ~now:t0 uploading
            (Msg.Attachment_uploaded { epoch = uploading.epoch; target = board_upload_target upload_cmds;
                                       filename = sample_attachment.filename; result = Ok sample_attachment }))
        else fresh
      in
      let verify_replacement (form : Model.t) =
        List.iter (fun result ->
          let after, _ = board_reply form old_id result in
          check bool "old reply preserves the open form, including attachments" true
            (after.inline_modal = form.inline_modal))
          [Ok (); failure]
      in
      verify_replacement fresh;
      let submitting, new_id = submit fresh in
      check bool "reopened form receives a fresh submission id" false (Int.equal old_id new_id);
      verify_replacement submitting;
      let failed, _ = board_reply submitting new_id failure in
      check bool "own failure makes this form editable" true
        (match failed.inline_modal with
         | Some { submitting = false; error = Some _; _ } -> true
         | _ -> false);
      let saved, cmds = board_reply submitting new_id (Ok ()) in
      check bool "own success closes this form" true (Option.is_none saved.inline_modal);
      check bool "committed Board post refreshes the active view" true (Cmd.flatten cmds <> []);
      check bool "committed Board post shows the success toast" true
        (Option.fold ~none:false ~some:(fun (toast : Model.toast) -> toast.level = Model.Toast_success)
           saved.toast))
      cases)
    cases

let test_board_uploads_stay_with_their_form () =
  let initial = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en ~cols:120 ~rows:36 () in
  let open_board m = fst (Nav_forms.open_inline_modal m Nav.Board_new_post) in
  let complete (m : Model.t) target result =
    fst (Update.step ~now:t0 m
      (Msg.Attachment_uploaded { epoch = m.epoch; target; filename = Some "board.png"; result }))
  in
  with_temp_file ~suffix:".png" ~contents:(make_test_png_2x2 ()) (fun path ->
    let file m = Update.step ~now:t0 m (Msg.Paste_text path)
    and clipboard m = Update.step ~now:t0 m (Msg.Key_event (mk_key ~ctrl:true (Keymap.Input.Char "v"))) in
    List.iter (fun (old_upload, new_upload) ->
      let old, old_cmds = old_upload (open_board initial) in
      let old_target = board_upload_target old_cmds in
      let closed, _ = Update.step ~now:t0 old (Msg.Key_event (mk_key Keymap.Input.Escape)) in
      let fresh, new_cmds = new_upload (open_board closed) in
      let new_target = board_upload_target new_cmds in
      List.iter (fun result ->
        let after = complete fresh old_target result in
        check int "retired upload keeps the new upload pending" 1 (pending_board_uploads after);
        check int "retired upload cannot attach to the new post" 0 (List.length (board_files after));
        check bool "retired upload keeps the new form's notice" true (after.toast = fresh.toast))
        [Ok sample_attachment; Error "old upload refused"];
      let two, second_cmds = old_upload fresh in
      let second = board_upload_target second_cmds in
      let finished = complete two second (Ok sample_attachment) in
      check int "out-of-order completion settles one upload" 1 (pending_board_uploads finished);
      let repeated = complete finished second (Error "duplicate completion") in
      check int "a repeated completion leaves the other upload pending" 1 (pending_board_uploads repeated);
      let done_ = complete repeated new_target (Error "current upload refused") in
      check int "own failure settles the remaining upload" 0 (pending_board_uploads done_);
      check (list string) "own failure preserves completed attachments" [sample_att_id]
        (List.map (fun (a : Wire_attachment.t) -> a.attachment_id) (board_files done_)))
      [file, clipboard; clipboard, file])

(* --- 12. P2-3: Cached inspector RGBA decode & halfblock max_px=1280 fetch --- *)

let test_inspector_cached_decode_and_halfblock_max_px () =
  let url = sample_attachment.url in
  let kitty_probe =
    { Probe.empty_observation with graphics = Some Probe.Graphics_supported }
  in
  check string "Halfblock terminal requests ?format=png&max_px=1280"
    (url ^ "?format=png&max_px=1280")
    (Cmd_executor.inspector_fetch_path ~probe:Probe.empty_observation
       ~term_program:None ~in_tmux:false ~format_png:true url);
  check string "tmux without Kitty requests ?format=png&max_px=1280"
    (url ^ "?format=png&max_px=1280")
    (Cmd_executor.inspector_fetch_path ~probe:Probe.empty_observation
       ~term_program:(Some "iTerm.app") ~in_tmux:true ~format_png:true url);
  check string "Kitty terminal requests full-res ?format=png"
    (url ^ "?format=png")
    (Cmd_executor.inspector_fetch_path ~probe:kitty_probe
       ~term_program:None ~in_tmux:false ~format_png:true url);
  check string "iTerm2 direct requests full-res ?format=png"
    (url ^ "?format=png")
    (Cmd_executor.inspector_fetch_path ~probe:Probe.empty_observation
       ~term_program:(Some "iTerm.app") ~in_tmux:false ~format_png:true url);

  (* Prove Overlays.render uses cached decoded_rgba and never re-decodes png_bytes *)
  let cached_rgba : Png_decode.rgba_image =
    {
      width = 2;
      height = 2;
      rgba =
        Bytes.of_string
          ("\255\000\000\255" ^ "\000\255\000\255"
          ^ "\000\000\255\255" ^ "\255\255\255\255");
    }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
      ~cols:120 ~rows:36 ()
  in
  let img = Wire_chat_history.retained_image_of_attachment sample_attachment in
  let m1 = Image_inspector_model.open_image_inspector ~read:(Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0) ~images:[ img ] m0 in
  let m2, _ =
    Nav_open.open_overlay m1 (Nav.System_gate Nav.Media_viewer)
  in
  let m_cached, _ =
    Update.step ~now:t0 m2
      (Msg.Inspector_image_fetched
         {
           epoch = m2.epoch;
           url = img.media_path;
           result =
             Ok
               ( "corrupt-bytes-proving-render-never-calls-decode_rgba"
               , Some (2, 2)
               , Some (Ok cached_rgba) );
         })
  in
  let render_and_check label model =
    let grid = Cell_grid.create ~cols:120 ~rows:36 in
    Overlays.render ~model ~cache:(Card.Cache.create ())
      ~rect:(Rect.make ~x:0 ~y:1 ~w:120 ~h:34) grid;
    let txt = grid_all_text grid in
    check bool label true
      (contains_sub ~needle:Halfblock.upper_half_block ~haystack:txt)
  in
  render_and_check "100% frame renders from cached decoded_rgba" m_cached;
  let m_zoom, _ = Update.step ~now:t0 m_cached (Msg.Key_event (char_key "+")) in
  render_and_check "zoomed frame renders from cached decoded_rgba" m_zoom;
  let m_pan, _ = Update.step ~now:t0 m_zoom (Msg.Key_event (char_key "l")) in
  render_and_check "panned frame renders from cached decoded_rgba" m_pan

(* --- 13. P3: Early abort on inflate cap + 1/2/4-bit grayscale & indexed PNG --- *)

let png_crc32 s =
  let crc = ref 0xFFFFFFFFl in
  for i = 0 to String.length s - 1 do
    crc := Int32.logxor !crc (Int32.of_int (Char.code s.[i]));
    for _ = 0 to 7 do
      if Int32.logand !crc 1l <> 0l then
        crc := Int32.logxor (Int32.shift_right_logical !crc 1) 0xEDB88320l
      else crc := Int32.shift_right_logical !crc 1
    done
  done;
  Int32.logxor !crc 0xFFFFFFFFl

let add_be32 buf v =
  Buffer.add_char buf (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 24) 0xFFl)));
  Buffer.add_char buf (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 16) 0xFFl)));
  Buffer.add_char buf (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 8) 0xFFl)));
  Buffer.add_char buf (Char.chr (Int32.to_int (Int32.logand v 0xFFl)))

let make_png_chunk kind data =
  let buf = Buffer.create (12 + String.length data) in
  add_be32 buf (Int32.of_int (String.length data));
  Buffer.add_string buf kind;
  Buffer.add_string buf data;
  add_be32 buf (png_crc32 (kind ^ data));
  Buffer.contents buf

let zlib_stored_blocks raw =
  let len = String.length raw in
  let buf = Buffer.create (len + 64) in
  (* Zlib header: CMF=0x78 (deflate, 32K window), FLG=0x01 (check bits) *)
  Buffer.add_char buf '\x78';
  Buffer.add_char buf '\x01';
  let rec write_blocks off =
    let rem = len - off in
    let chunk = Int.min rem 65535 in
    let is_final = off + chunk >= len in
    Buffer.add_char buf (if is_final then '\x01' else '\x00');
    Buffer.add_char buf (Char.chr (chunk land 0xFF));
    Buffer.add_char buf (Char.chr ((chunk lsr 8) land 0xFF));
    let nlen = chunk lxor 0xFFFF in
    Buffer.add_char buf (Char.chr (nlen land 0xFF));
    Buffer.add_char buf (Char.chr ((nlen lsr 8) land 0xFF));
    Buffer.add_substring buf raw off chunk;
    if not is_final then write_blocks (off + chunk)
  in
  write_blocks 0;
  (* Adler-32 checksum *)
  let s1 = ref 1 in
  let s2 = ref 0 in
  for i = 0 to len - 1 do
    s1 := (!s1 + Char.code raw.[i]) mod 65521;
    s2 := (!s2 + !s1) mod 65521
  done;
  let adler = Int32.logor (Int32.shift_left (Int32.of_int !s2) 16) (Int32.of_int !s1) in
  add_be32 buf adler;
  Buffer.contents buf

let build_raw_png ~width ~height ~bit_depth ~color_type ?plte ?trns scanlines_raw =
  let ihdr = Buffer.create 13 in
  add_be32 ihdr (Int32.of_int width);
  add_be32 ihdr (Int32.of_int height);
  Buffer.add_char ihdr (Char.chr bit_depth);
  Buffer.add_char ihdr (Char.chr color_type);
  Buffer.add_char ihdr '\000';
  Buffer.add_char ihdr '\000';
  Buffer.add_char ihdr '\000';
  let out = Buffer.create 256 in
  Buffer.add_string out Rgb_png.signature;
  Buffer.add_string out (make_png_chunk "IHDR" (Buffer.contents ihdr));
  Option.iter (fun p -> Buffer.add_string out (make_png_chunk "PLTE" p)) plte;
  Option.iter (fun t -> Buffer.add_string out (make_png_chunk "tRNS" t)) trns;
  Buffer.add_string out (make_png_chunk "IDAT" (zlib_stored_blocks scanlines_raw));
  Buffer.add_string out (make_png_chunk "IEND" "");
  Buffer.contents out

let px_at (img : Png_decode.rgba_image) ~x ~y =
  let o = ((y * img.width) + x) * 4 in
  ( Char.code (Bytes.get img.rgba o)
  , Char.code (Bytes.get img.rgba (o + 1))
  , Char.code (Bytes.get img.rgba (o + 2))
  , Char.code (Bytes.get img.rgba (o + 3)) )

let test_png_decode_sub_byte_and_inflate_cap () =
  let rgba_t = testable (fun fmt (r, g, b, a) -> Format.fprintf fmt "(%d,%d,%d,%d)" r g b a) ( = ) in
  (* 13a. Oversized IDAT aborts immediately at inflate cap *)
  let oversized_png =
    build_raw_png ~width:1 ~height:1 ~bit_depth:8 ~color_type:6
      (String.make (256 * 1024) '\000')
  in
  (match Png_decode.decode_rgba oversized_png with
  | Error msg ->
      check bool "inflate cap rejects oversized IDAT" true
        (contains_sub ~needle:"exceeds expected decompressed size" ~haystack:msg)
  | Ok _ -> fail "expected oversized IDAT to fail at inflate cap");

  (* 13b. 1-bit grayscale 3x2 (odd width -> 5 trailing padding bits per row) *)
  (* Row 0: bits 1,0,1 -> 0b101_00000 = 0xA0; Row 1: bits 0,1,0 -> 0b010_00000 = 0x40 *)
  let gray1 =
    build_raw_png ~width:3 ~height:2 ~bit_depth:1 ~color_type:0
      "\x00\xA0\x00\x40"
  in
  (match Png_decode.decode_rgba gray1 with
  | Error err -> fail ("1-bit grayscale decode failed: " ^ err)
  | Ok img ->
      check rgba_t "gray1 (0,0)" (255, 255, 255, 255) (px_at img ~x:0 ~y:0);
      check rgba_t "gray1 (1,0)" (0, 0, 0, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "gray1 (2,0)" (255, 255, 255, 255) (px_at img ~x:2 ~y:0);
      check rgba_t "gray1 (0,1)" (0, 0, 0, 255) (px_at img ~x:0 ~y:1);
      check rgba_t "gray1 (1,1)" (255, 255, 255, 255) (px_at img ~x:1 ~y:1);
      check rgba_t "gray1 (2,1)" (0, 0, 0, 255) (px_at img ~x:2 ~y:1));

  (* 13c. 2-bit grayscale 3x2: [0,1,2] = 0b00_01_10_00 = 0x18; [3,2,1] = 0b11_10_01_00 = 0xE4 *)
  let gray2 =
    build_raw_png ~width:3 ~height:2 ~bit_depth:2 ~color_type:0
      "\x00\x18\x00\xE4"
  in
  (match Png_decode.decode_rgba gray2 with
  | Error err -> fail ("2-bit grayscale decode failed: " ^ err)
  | Ok img ->
      check rgba_t "gray2 (0,0)" (0, 0, 0, 255) (px_at img ~x:0 ~y:0);
      check rgba_t "gray2 (1,0)" (85, 85, 85, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "gray2 (2,0)" (170, 170, 170, 255) (px_at img ~x:2 ~y:0);
      check rgba_t "gray2 (0,1)" (255, 255, 255, 255) (px_at img ~x:0 ~y:1);
      check rgba_t "gray2 (1,1)" (170, 170, 170, 255) (px_at img ~x:1 ~y:1);
      check rgba_t "gray2 (2,1)" (85, 85, 85, 255) (px_at img ~x:2 ~y:1));

  (* 13d. 4-bit grayscale 3x1 + tRNS(15): nibbles [0,8,15] -> bytes 0x08, 0xF0 *)
  let gray4 =
    build_raw_png ~width:3 ~height:1 ~bit_depth:4 ~color_type:0
      ~trns:"\x00\x0F" "\x00\x08\xF0"
  in
  (match Png_decode.decode_rgba gray4 with
  | Error err -> fail ("4-bit grayscale decode failed: " ^ err)
  | Ok img ->
      check rgba_t "gray4 (0,0)" (0, 0, 0, 255) (px_at img ~x:0 ~y:0);
      check rgba_t "gray4 (1,0)" (136, 136, 136, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "gray4 (2,0) tRNS transparent" (255, 255, 255, 0) (px_at img ~x:2 ~y:0));

  (* 13e. 1-bit indexed 3x2 + PLTE + tRNS *)
  let plte2 = "\xFF\x00\x00" ^ "\x00\x00\xFF" in
  let idx1 =
    build_raw_png ~width:3 ~height:2 ~bit_depth:1 ~color_type:3
      ~plte:plte2 ~trns:"\xFF\x80" "\x00\xA0\x00\x40"
  in
  (match Png_decode.decode_rgba idx1 with
  | Error err -> fail ("1-bit indexed decode failed: " ^ err)
  | Ok img ->
      check rgba_t "idx1 (0,0) blue alpha=128" (0, 0, 255, 128) (px_at img ~x:0 ~y:0);
      check rgba_t "idx1 (1,0) red alpha=255" (255, 0, 0, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "idx1 (2,0) blue alpha=128" (0, 0, 255, 128) (px_at img ~x:2 ~y:0);
      check rgba_t "idx1 (1,1) blue alpha=128" (0, 0, 255, 128) (px_at img ~x:1 ~y:1));

  (* 13f. 2-bit indexed 3x1 + PLTE *)
  let plte4 =
    "\xFF\x00\x00" ^ "\x00\xFF\x00" ^ "\x00\x00\xFF" ^ "\xFF\xFF\x00"
  in
  let idx2 =
    build_raw_png ~width:3 ~height:1 ~bit_depth:2 ~color_type:3 ~plte:plte4
      "\x00\x6C" (* 0b01_10_11_00 -> indices 1, 2, 3 *)
  in
  (match Png_decode.decode_rgba idx2 with
  | Error err -> fail ("2-bit indexed decode failed: " ^ err)
  | Ok img ->
      check rgba_t "idx2 (0,0) green" (0, 255, 0, 255) (px_at img ~x:0 ~y:0);
      check rgba_t "idx2 (1,0) blue" (0, 0, 255, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "idx2 (2,0) yellow" (255, 255, 0, 255) (px_at img ~x:2 ~y:0));

  (* 13g. 4-bit indexed 3x2 + PLTE + tRNS (odd width -> 2 bytes/row) *)
  let idx4 =
    build_raw_png ~width:3 ~height:2 ~bit_depth:4 ~color_type:3
      ~plte:plte4 ~trns:"\xFF\xFF\x40\xFF"
      "\x00\x01\x20\x00\x32\x10"
  in
  match Png_decode.decode_rgba idx4 with
  | Error err -> fail ("4-bit indexed decode failed: " ^ err)
  | Ok img ->
      check rgba_t "idx4 (0,0) red" (255, 0, 0, 255) (px_at img ~x:0 ~y:0);
      check rgba_t "idx4 (1,0) green" (0, 255, 0, 255) (px_at img ~x:1 ~y:0);
      check rgba_t "idx4 (2,0) blue alpha=64" (0, 0, 255, 64) (px_at img ~x:2 ~y:0);
      check rgba_t "idx4 (0,1) yellow" (255, 255, 0, 255) (px_at img ~x:0 ~y:1);
      check rgba_t "idx4 (1,1) blue alpha=64" (0, 0, 255, 64) (px_at img ~x:1 ~y:1);
      check rgba_t "idx4 (2,1) green" (0, 255, 0, 255) (px_at img ~x:2 ~y:1)

(* --- 14. Rich Media: Pele Charts/SVG/Graph, AlphaTex, Video Posters, /play & /stop --- *)

let test_rich_media_pele_alphatex_and_playback () =
  (* 14a. All Pele chart families + structured chart/svg/graph attach Pele_scene >= 8 rows *)
  let pele_fences =
    [
      ("xychart-beta", Cell_grid.Pele_mermaid,
       "xychart-beta\n  title \"Throughput\"\n  x-axis [a, b, c]\n  bar [10, 20, 30]");
      ("pie", Cell_grid.Pele_mermaid,
       "pie title Share\n  \"A\" : 60\n  \"B\" : 40");
      ("quadrantChart", Cell_grid.Pele_mermaid,
       "quadrantChart\n  x-axis Low --> High\n  y-axis Low --> High\n  Item A: [0.3, 0.7]");
      ("radar-beta", Cell_grid.Pele_mermaid,
       "radar-beta\n  axis a, b, c\n  curve s1{1, 2, 3}");
      ("sankey-beta", Cell_grid.Pele_mermaid,
       "sankey-beta\nA,B,10\nB,C,5");
      ("treemap-beta", Cell_grid.Pele_mermaid,
       "treemap-beta\n\"Root\"\n  \"Leaf\": 10");
      ("gantt", Cell_grid.Pele_mermaid,
       "gantt\n  title Plan\n  section S\n  Task A :a1, 2026-01-01, 2d");
      ("timeline", Cell_grid.Pele_mermaid,
       "timeline\n  title History\n  2025 : Start\n  2026 : Scale");
      ("venn-beta", Cell_grid.Pele_mermaid,
       "venn-beta\n  set A\n  set B");
      (* A name the dashboard drew before the TUI did; one list now. *)
      ("sankey", Cell_grid.Pele_mermaid,
       "sankey-beta\nA,B,10\nB,C,5");
      ("chart", Cell_grid.Pele_chart,
       {|{"type":"bar","title":"Scores","labels":["Q1","Q2"],"series":[{"label":"Now","values":[12,18]}]}|});
      ("svg", Cell_grid.Pele_svg,
       {|<svg viewBox="0 0 100 40"><rect width="100" height="40" fill="#224466"/></svg>|});
      ("graph", Cell_grid.Pele_graph,
       {|{"nodes":[{"id":"a","label":"Start"},{"id":"b","label":"End"}],"edges":[{"from":"a","to":"b"}]}|});
    ]
  in
  List.iter
    (fun (tag, expected_fmt, body) ->
      let md = Printf.sprintf "```%s\n%s\n```" tag body in
      let lines = Markdown.render_lines ~theme:Theme.default ~width:80 md in
      let scene_rows =
        List.filter_map
          (fun (line : Markdown.rendered_line) ->
            match line.image_part with
            | Some { Cell_grid.rows = { source = Cell_grid.Pele_scene { format; _ }; count }; _ }
              when format = expected_fmt ->
                Some count
            | _ -> None)
          lines
      in
      check bool (Printf.sprintf "fence %s produces >= 8 Pele_scene rows" tag)
        true
        (List.length scene_rows >= 8
        && List.for_all (fun c -> c >= 8) scene_rows))
    pele_fences;
  (* A ```flowchart fence was code here while the dashboard drew it. The TUI's
     own Mermaid renderer draws a flowchart, so it attaches a Mermaid image,
     not a Pele scene. *)
  let flowchart_images =
    Markdown.render_lines ~theme:Theme.default ~width:80
      "```flowchart\nflowchart LR\n  A --> B\n```"
    |> List.filter (fun (line : Markdown.rendered_line) ->
         match line.image_part with
         | Some { Cell_grid.rows = { source = Cell_grid.Mermaid _; _ }; _ } -> true
         | Some _ | None -> false)
  in
  check bool "fence flowchart attaches a Mermaid image" true
    (flowchart_images <> []);

  (* 14b. AlphaTex extended directives (\tempo with label, \key, \instrument, \capo, \album) *)
  let atex_src =
    {|
\title "Autumn Study"
\album "Sketches"
\tempo 120 "Allegro"
\key am
\instrument "electric_guitar_clean"
\tuning E4 B3 G3 D3 A2 E2
\capo 2
.
0.1.4 2.1.4 3.1.4 0.2.4 |
|}
  in
  (match Alphatex_score.read atex_src with
  | Error _ -> fail "Alphatex_score.read failed on extended directives"
  | Ok score ->
      check (option string) "AlphaTex title" (Some "Autumn Study") score.title;
      check (option int) "AlphaTex tempo with trailing label" (Some 120) score.tempo;
      check int "AlphaTex parsed 1 measure" 1 (List.length score.measures));
  let atex_leading_tempo = "\\tempo \"Moderato\" 96\n.\n0.1.4 2.1.4 |" in
  (match Alphatex_score.read atex_leading_tempo with
  | Error _ -> fail "Alphatex_score.read failed on leading tempo label"
  | Ok score ->
      check (option int) "AlphaTex leading tempo label" (Some 96) score.tempo);

  (* 14c. Video poster frame rendering + collect_chat_playable_media *)
  let vid_id = "att_" ^ String.make 64 'v' in
  let mid_id = "att_" ^ String.make 64 'm' in
  let wav_id = "att_" ^ String.make 64 'w' in
  let vid_img : Wire_chat_history.retained_image =
    {
      media_path = "/api/v1/attachments/" ^ vid_id;
      caption = None;
      mime_type = Some "video/mp4";
      attachment_id = Some vid_id;
      width = Some 1280;
      height = Some 720;
      bytes = Some (2 * 1024 * 1024);
      filename = Some "demo.mp4";
      kind = Wire_attachment.Kind_video;
    }
  in
  let mid_img : Wire_chat_history.retained_image =
    {
      media_path = "/api/v1/attachments/" ^ mid_id;
      caption = None;
      mime_type = Some "audio/midi";
      attachment_id = Some mid_id;
      width = None;
      height = None;
      bytes = Some 4096;
      filename = Some "melody.mid";
      kind = Wire_attachment.Kind_audio;
    }
  in
  let wav_img : Wire_chat_history.retained_image =
    {
      media_path = "/api/v1/attachments/" ^ wav_id;
      caption = None;
      mime_type = Some "audio/wav";
      attachment_id = Some wav_id;
      width = None;
      height = None;
      bytes = Some 16384;
      filename = Some "clip.wav";
      kind = Wire_attachment.Kind_audio;
    }
  in
  let vid_rows =
    Chat_media.retained_image_rows ~theme:Theme.default ~lang:Say.Lang_en
      ~width:80 ~height:6 [ vid_img ]
  in
  let has_poster_path =
    List.exists
      (fun (l : Markdown.rendered_line) ->
        match l.image_part with
        | Some
            {
              Cell_grid.rows =
                {
                  source =
                    Cell_grid.Retained_image
                      { path; mime_type = Some "image/png" };
                  _;
                };
              _;
            } ->
            String.equal path
              ("/api/v1/attachments/" ^ vid_id ^ "?format=png&max_px=640")
        | _ -> false)
      vid_rows
  in
  check bool "video attachment renders poster frame via ?format=png&max_px=640"
    true has_poster_path;

  (* 14d. /play & /stop Slash parsing + Update.step dispatch *)
  check bool "Slash.parse /play" true (Slash.parse "/play" = Ok (Slash.Play None));
  check bool "Slash.parse /play 2" true
    (Slash.parse "/play 2" = Ok (Slash.Play (Some "2")));
  check bool "Slash.parse /stop" true (Slash.parse "/stop" = Ok Slash.Stop);
  let keeper = "alpha" in
  let hist_msg : Wire_chat_history.chat_message =
    {
      id = "msg-rich-1";
      role = Wire_chat_history.Role_assistant;
      content = "Here are your files";
      ts_unix = 1764288000.0;
      turn_ref = None;
      model_used = None;
      tool_call_id = None;
      tool_call_name = None;
      execution_id = None;
      provenance = None;
      failure_kind = None;
      thinking = None;
      retained_images = [ vid_img; mid_img; wav_img ];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let page : Wire_chat_history.chat_history_page =
    {
      messages = [ hist_msg ];
      has_more = false;
      next_cursor = None;
    }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
      ~cols:120 ~rows:36 ()
  in
  let m_hist, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = Msg.Reply_chat_history { keeper; result = Ok page } })
  in
  let submit_line m line =
    let m_txt, _ = Update.step ~now:t0 m (Msg.Paste_text line) in
    Update.step ~now:t0 m_txt (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  let m_chat, _ =
    submit_line
      {
        m_hist with
        nav = { m_hist.nav with workspace = Nav.Keepers };
        drafts = Drafts.set_active_keeper keeper m_hist.drafts;
      }
      ("/keeper " ^ keeper)
  in
  let playable = Chat_media.collect_chat_playable_media ~model:m_chat ~keeper in
  check int "collect_chat_playable_media finds all 3 media items" 3
    (List.length playable);
  let _, play_cmds = submit_line m_chat "/play" in
  let played_latest =
    List.exists
      (function
        | Cmd.Play_media { source = `Remote (url, _); label; _ } ->
            String.equal url wav_img.media_path && String.equal label "clip.wav"
        | _ -> false)
      (Cmd.flatten play_cmds)
  in
  check bool "/play emits Cmd.Play_media for newest attachment (clip.wav)" true
    played_latest;
  let _, play2_cmds = submit_line m_chat "/play 2" in
  let played_second =
    List.exists
      (function
        | Cmd.Play_media { source = `Remote (url, _); label; _ } ->
            String.equal url mid_img.media_path && String.equal label "melody.mid"
        | _ -> false)
      (Cmd.flatten play2_cmds)
  in
  check bool "/play 2 emits Cmd.Play_media for 2nd newest (melody.mid)" true
    played_second;
  let played_file handler =
    with_temp_file ~suffix:".mp4" ~contents:(recorded_mp4 ~handler) (fun path ->
        let _, cmds = submit_line m_chat ("/play " ^ path) in
        List.find_map
          (function
            | Cmd.Play_media { source = `Local played; mime_type; _ }
              when String.equal played path ->
                mime_type
            | _ -> None)
          (Cmd.flatten cmds))
  in
  check (option string) "/play hands a recording with a picture on as a video"
    (Some "video/mp4") (played_file "vide");
  check (option string) "/play hands a recording of sound alone on as sound"
    (Some "audio/mp4") (played_file "soun");
  let _, stop_cmds = submit_line m_chat "/stop" in
  let stopped =
    List.exists
      (function Cmd.Stop_media_playback -> true | _ -> false)
      (Cmd.flatten stop_cmds)
  in
  check bool "/stop emits Cmd.Stop_media_playback" true stopped;

  (* 14e. Media_player.plan_playback & find_soundfont *)
  let resolve_macos = function
    | "afplay" -> Some "/usr/bin/afplay"
    | "open" -> Some "/usr/bin/open"
    | "fluidsynth" -> Some "/opt/homebrew/bin/fluidsynth"
    | _ -> None
  in
  (match
     Media_player.plan_playback ~os:Media_player.Os_macos ~resolve:resolve_macos
       ~mime_type:"audio/wav" ~path:"/tmp/a.wav" ()
   with
  | Ok (Media_player.Audio_spawn { executable = "/usr/bin/afplay"; args = [ "/tmp/a.wav" ] }) -> ()
  | _ -> fail "expected afplay for audio/wav on macOS");
  (match
     Media_player.plan_playback ~os:Media_player.Os_macos ~resolve:resolve_macos
       ~soundfont:"/opt/sf/sonivox.sf2" ~mime_type:"audio/x-midi" ~path:"/tmp/b.mid" ()
   with
  | Ok (Media_player.Midi_fluidsynth { executable = "/opt/homebrew/bin/fluidsynth"; args }) ->
      check bool "fluidsynth args include soundfont and midi path" true
        (List.mem "/opt/sf/sonivox.sf2" args && List.mem "/tmp/b.mid" args)
  | _ -> fail "expected Midi_fluidsynth when fluidsynth + soundfont present");
  (match
     Media_player.plan_playback ~os:Media_player.Os_macos
       ~resolve:(fun _ -> None) ~mime_type:"audio/midi" ~path:"/tmp/b.mid" ()
   with
  | Ok (Media_player.Midi_handoff_alphatex "/tmp/b.mid") -> ()
  | _ -> fail "expected Midi_handoff_alphatex when fluidsynth unavailable");
  (match
     Media_player.plan_playback ~os:Media_player.Os_macos ~resolve:resolve_macos
       ~mime_type:"video/mp4" ~path:"/tmp/v.mp4" ()
   with
  | Ok (Media_player.Video_open { executable = "/usr/bin/open"; args = [ "/tmp/v.mp4" ] }) -> ()
  | _ -> fail "expected open for video/mp4 on macOS");
  let resolve_linux = function
    | "ffplay" -> Some "/usr/bin/ffplay"
    | "xdg-open" -> Some "/usr/bin/xdg-open"
    | _ -> None
  in
  (match
     Media_player.plan_playback ~os:Media_player.Os_linux ~resolve:resolve_linux
       ~mime_type:"audio/ogg" ~path:"/tmp/c.ogg" ()
   with
  | Ok (Media_player.Audio_spawn { executable = "/usr/bin/ffplay"; args }) ->
      check bool "ffplay linux audio uses -nodisp -autoexit" true
        (List.mem "-nodisp" args && List.mem "-autoexit" args)
  | _ -> fail "expected ffplay for audio/ogg on Linux");
  check (option string) "find_soundfont respects MASC_SOUNDFONT"
    (Some "/custom/sonivox.sf2")
    (Media_player.find_soundfont
       ~getenv:(function "MASC_SOUNDFONT" -> Some "/custom/sonivox.sf2" | _ -> None)
       ~file_exists:(String.equal "/custom/sonivox.sf2") ());
  (* P2: Video_open with temp_cleanup:true retains temp file while running and removes it on shutdown *)
  let true_bin =
    if Sys.file_exists "/usr/bin/true" then "/usr/bin/true" else "/bin/true"
  in
  let tmp_video = Filename.temp_file "masc-test-video-" ".mp4" in
  let player = Media_player.create () in
  Fun.protect
    ~finally:(fun () ->
      Media_player.shutdown player;
      if Sys.file_exists tmp_video then
        try Sys.remove tmp_video with Sys_error _ -> ())
    (fun () ->
      (match
         Media_player.play_file player
           ~resolve:(fun _ -> Some true_bin)
           ~temp_cleanup:true ~mime_type:"video/mp4" ~label:"clip.mp4"
           ~path:tmp_video ()
       with
      | Ok (Media_player.Opened_external "clip.mp4") -> ()
      | Ok _ -> fail "expected Opened_external for video/mp4"
      | Error msg -> fail ("expected Video_open Ok, got Error: " ^ msg));
      check bool "external video temp file is retained while session runs" true
        (Sys.file_exists tmp_video);
      Media_player.shutdown player;
      check bool "external video temp file is removed on Media_player.shutdown"
        false (Sys.file_exists tmp_video));
  (* 14f. Media_player.active_playback idle & plan_youtube_open strict validation *)
  check bool "idle player reports active_playback = None" true
    (Option.is_none (Media_player.active_playback player));
  (match
     Media_player.plan_youtube_open ~os:Media_player.Os_macos ~resolve:resolve_macos
       ~video_id:"dQw4w9WgXcQ" ~start_s:90 ()
   with
  | Ok
      (Media_player.Video_open
        {
          executable = "/usr/bin/open";
          args = [ "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=90s" ];
        }) ->
      ()
  | _ -> fail "expected Video_open for valid YouTube id + start_s");
  check bool "plan_youtube_open rejects invalid video id" true
    (Result.is_error
       (Media_player.plan_youtube_open ~os:Media_player.Os_macos
          ~resolve:resolve_macos ~video_id:"bad" ()));
  check bool "plan_youtube_open rejects negative start_s" true
    (Result.is_error
       (Media_player.plan_youtube_open ~os:Media_player.Os_macos
          ~resolve:resolve_macos ~video_id:"dQw4w9WgXcQ" ~start_s:(-5) ()))

(* --- 15. Wave 2 A-L3 L1: 9-format Media_format sniffing, rendition wire decoders, Embed_document --- *)

let make_test_zip members =
  let add archive (path, data) =
    match Zipc.File.deflate_of_binary_string data with
    | Error msg -> fail ("zipc deflate failed: " ^ msg)
    | Ok file -> (
        match Zipc.Member.make ~path (Zipc.Member.File file) with
        | Error msg -> fail ("zipc member failed: " ^ msg)
        | Ok member -> Zipc.add member archive)
  in
  match Zipc.to_binary_string (List.fold_left add Zipc.empty members) with
  | Ok bytes -> bytes
  | Error msg -> fail ("zipc encode failed: " ^ msg)

let make_ooxml_zip ~part ~content_type =
  make_test_zip
    [
      ( "[Content_Types].xml",
        Printf.sprintf
          {|<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Override PartName="/%s" ContentType="%s"/></Types>|}
          part content_type );
      ( "_rels/.rels",
        Printf.sprintf
          {|<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="%s"/></Relationships>|}
          part );
      (part, "<root/>");
    ]

let make_hwpx_zip manifest_body =
  make_test_zip
    [
      ("mimetype", "application/hwp+zip");
      ("Contents/header.xml", "<head/>");
      ( "META-INF/manifest.xml",
        Printf.sprintf
          {|<odf:manifest xmlns:odf="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0">%s</odf:manifest>|}
          manifest_body );
    ]

let test_9format_documents_sniff_rendition_wire_and_markdown_embed () =
  let docx_bytes =
    make_ooxml_zip ~part:"word/document.xml"
      ~content_type:
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
  in
  let xlsx_bytes =
    make_ooxml_zip ~part:"xl/workbook.xml"
      ~content_type:
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
  in
  let pptx_bytes =
    make_ooxml_zip ~part:"ppt/presentation.xml"
      ~content_type:
        "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
  in
  let hwpx_bytes = make_hwpx_zip "" in
  let encrypted_hwpx_bytes =
    make_hwpx_zip
      {|<odf:file-entry full-path="Contents/section0.xml"><odf:encryption-data/></odf:file-entry>|}
  in
  let plain_zip_bytes = make_test_zip [ ("readme.txt", "plain") ] in
  (* Content-based detection strictly inspects bytes without filename fallback. *)
  check (option string) "DOCX detects by content"
    (Some
       "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    (Wire_attachment.sniff_mime docx_bytes);
  check (option string) "XLSX detects by content"
    (Some "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
    (Wire_attachment.sniff_mime xlsx_bytes);
  check (option string) "PPTX detects by content"
    (Some
       "application/vnd.openxmlformats-officedocument.presentationml.presentation")
    (Wire_attachment.sniff_mime pptx_bytes);
  check (option string) "HWPX detects by content" (Some "application/hwp+zip")
    (Wire_attachment.sniff_mime hwpx_bytes);
  (* Encrypted documents, plain ZIPs, and non-magic bytes NEVER fall back to extensions. *)
  check bool "expected Sniff_encrypted (Some Doc_hwpx)" true
    (match Wire_attachment.sniff_attachment encrypted_hwpx_bytes with
    | Wire_attachment.Sniff_encrypted (Some fmt) ->
        Wire_attachment.equal_document_format fmt Wire_attachment.Doc_hwpx
    | Wire_attachment.Sniff_encrypted None
    | Wire_attachment.Sniff_ok _
    | Wire_attachment.Sniff_forbidden_markup
    | Wire_attachment.Sniff_unsupported ->
        false);
  check (option string) "sniff_mime rejects encrypted HWPX" None
    (Wire_attachment.sniff_mime encrypted_hwpx_bytes);
  (match Wire_attachment.sniff_attachment plain_zip_bytes with
  | Wire_attachment.Sniff_unsupported -> ()
  | Wire_attachment.Sniff_ok _
  | Wire_attachment.Sniff_encrypted _
  | Wire_attachment.Sniff_forbidden_markup ->
      fail "expected Sniff_unsupported for plain ZIP");
  List.iter
    (fun (label, payload) ->
      (match Wire_attachment.sniff_attachment payload with
      | Wire_attachment.Sniff_unsupported -> ()
      | Wire_attachment.Sniff_ok _
      | Wire_attachment.Sniff_encrypted _
      | Wire_attachment.Sniff_forbidden_markup ->
          fail ("expected Sniff_unsupported for " ^ label));
      check (option string) ("sniff_mime returns None for " ^ label) None
        (Wire_attachment.sniff_mime payload))
    [
      ("non-PDF bytes", "not actually a pdf");
      ("non-PNG bytes", "not actually a png");
      ("non-WAV bytes", "not actually a wav");
      ("non-MP4 bytes", "not actually an mp4");
    ];
  (* Supported extensions cover all 9 document formats + raster/audio/video candidate checks,
     while rejecting web-active markup; extensionless DOCX resolves via content. *)
  List.iter
    (fun ext ->
      check bool ("supported extension " ^ ext) true
        (Wire_attachment.has_supported_media_extension ("media" ^ ext)))
    [
      ".png";
      ".jpg";
      ".wav";
      ".mp3";
      ".mid";
      ".mp4";
      ".webm";
      ".pdf";
      ".hwp";
      ".hwpx";
      ".doc";
      ".docx";
      ".xls";
      ".xlsx";
      ".ppt";
      ".pptx";
      ".txt";
      ".md";
      ".csv";
    ];
  List.iter
    (fun ext ->
      check bool ("unsupported extension " ^ ext) false
        (Wire_attachment.has_supported_media_extension ("file" ^ ext)))
    [ ".svg"; ".html"; ".exe" ];
  with_temp_file ~suffix:"" ~contents:docx_bytes (fun path ->
      check (option string) "extensionless DOCX resolves via content"
        (Some path) (Wire_attachment.resolve_local_media_file path));
  (* Normalized HWP/HWPX aliases and document format helpers. *)
  check bool "is_document_mime recognizes HWP alias" true
    (Wire_attachment.is_document_mime "application/vnd.haansoft-hwp");
  check bool "is_document_mime recognizes HWPX alias" true
    (Wire_attachment.is_document_mime "application/x-hwpx");
  check string "document_format_badge for HWPX alias" "HWPX"
    (Wire_attachment.document_format_badge "application/x-hwpx");
  check bool "is_document_mime rejects PNG" false
    (Wire_attachment.is_document_mime "image/png");
  (* Rendition URL builders and page path classifier. *)
  let att_base = "/api/v1/attachments/" ^ sample_att_id in
  check string "canonical_attachment_base_path strips sub-route & query"
    att_base
    (Wire_attachment.canonical_attachment_base_path
       (att_base ^ "/pages/3?max_px=240"));
  check string "canonical_attachment_base_path builds path from raw id" att_base
    (Wire_attachment.canonical_attachment_base_path sample_att_id);
  check string "attachment_rendition_path" (att_base ^ "/rendition")
    (Wire_attachment.attachment_rendition_path sample_att_id);
  check string "attachment_page_path clamps < 1 to 1" (att_base ^ "/pages/1")
    (Wire_attachment.attachment_page_path ~page:0 sample_att_id);
  check string "attachment_page_path with max_px"
    (att_base ^ "/pages/4?max_px=320")
    (Wire_attachment.attachment_page_path ~max_px:320 ~page:4 att_base);
  check string "attachment_rendition_pdf_path download"
    (att_base ^ "/rendition.pdf?download=1")
    (Wire_attachment.attachment_rendition_pdf_path ~download:true att_base);
  check string "attachment_text_path" (att_base ^ "/text")
    (Wire_attachment.attachment_text_path att_base);
  check bool "is_document_page_path accepts /pages/2?max_px=240" true
    (Wire_attachment.is_document_page_path (att_base ^ "/pages/2?max_px=240"));
  check bool "is_document_page_path rejects /pages/0" false
    (Wire_attachment.is_document_page_path (att_base ^ "/pages/0"));
  check bool "is_document_page_path rejects bare attachment" false
    (Wire_attachment.is_document_page_path att_base);
  check bool "is_attachment_store_path accepts /api/v1/attachments/<id>" true
    (Wire_attachment.is_attachment_store_path att_base);
  check bool "is_attachment_store_path accepts query & sub-route" true
    (Wire_attachment.is_attachment_store_path (att_base ^ "/pages/2?max_px=240"));
  check bool "is_attachment_store_path rejects /api/v1/media/<tok>" false
    (Wire_attachment.is_attachment_store_path "/api/v1/media/tok_abc123");
  check bool "is_attachment_store_path rejects empty attachment id" false
    (Wire_attachment.is_attachment_store_path "/api/v1/attachments/");
  check bool "is_attachment_store_path rejects external URL" false
    (Wire_attachment.is_attachment_store_path "https://example.com/spec.pdf");
  (* Document page PNG fetches use document_rendition_timeout_sec (90s), not 10s. *)
  check (float 0.001) "raw_timeout_sec_for_path uses 90s for /pages/1"
    Masc_tui_net.Http_client.document_rendition_timeout_sec
    (Masc_tui_net.Http_client.raw_timeout_sec_for_path (att_base ^ "/pages/1"));
  check (float 0.001) "raw_timeout_sec_for_path uses 90s for /pages/2?max_px=240"
    Masc_tui_net.Http_client.document_rendition_timeout_sec
    (Masc_tui_net.Http_client.raw_timeout_sec_for_path
       (att_base ^ "/pages/2?max_px=240"));
  check (float 0.001) "raw_timeout_sec_for_path keeps 10s for raster attachment"
    10.0
    (Masc_tui_net.Http_client.raw_timeout_sec_for_path (att_base ^ "?format=png"));
  check (float 0.001) "raw_timeout_sec_for_path keeps 10s for /api/v1/media/<tok>"
    10.0
    (Masc_tui_net.Http_client.raw_timeout_sec_for_path "/api/v1/media/tok_abc123");
  (* Cmarkit-exact standalone_image_targets excludes multi-inline, fenced, and callout-header images. *)
  check (list string) "standalone_image_targets detects standalone paragraph & list item"
    [ att_base; att_base ]
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "![spec](%s)\n\n- ![item](%s)" att_base att_base));
  check (list string) "standalone_image_targets excludes adjacent text line without blank"
    []
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "See attached:\n![spec](%s)" att_base));
  check (list string) "standalone_image_targets excludes two images on one line"
    []
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "![a](%s) ![b](%s)" att_base "/api/v1/attachments/att_other"));
  check (list string) "standalone_image_targets excludes fenced code block"
    []
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "```md\n![spec](%s)\n```" att_base));
  check (list string) "standalone_image_targets excludes callout first paragraph"
    []
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "> [!NOTE]\n> ![spec](%s)" att_base));
  check (list string) "standalone_image_targets includes callout subsequent paragraph"
    [ att_base ]
    (Markdown_source.standalone_image_targets
       (Printf.sprintf "> [!NOTE]\n>\n> ![spec](%s)" att_base));
  (* Strict rendition JSON decoders: rendered (from_pdf & prerendered), refused, unavailable. *)
  let sha64 c = String.make 64 c in
  let rendered_docx_json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"ok":true,"data":{"status":"rendered","rendition":{"source_sha256":"%s","renderer":{"runtime":"docker","image_digest":"sha256:abc","revision":"1"},"format":"docx","page_count":2,"pages":{"kind":"from_pdf","boxes":[{"index":1,"width_pt":595,"height_pt":842},{"index":2,"width_pt":595.5,"height_pt":842.5}],"first":{"index":1,"png_sha256":"%s","width_px":900,"height_px":1270}},"pdf":{"kind":"ready","sha256":"%s"},"text":{"kind":"extracted","sha256":"%s"}}}}|}
         (sha64 'a') (sha64 'b') (sha64 'c') (sha64 'd'))
  in
  (match Wire_attachment.decode_rendition_response rendered_docx_json with
  | Ok (Wire_attachment.Rendition_rendered r) ->
      check bool "decoded format is Doc_docx" true
        (Wire_attachment.equal_document_format r.format Wire_attachment.Doc_docx);
      check int "decoded page_count" 2 r.page_count
  | Ok (Wire_attachment.Rendition_refused _ | Wire_attachment.Rendition_unavailable _) ->
      fail "expected Rendition_rendered for docx"
  | Error msg -> fail ("decode_rendition_response docx failed: " ^ msg));
  let rendered_hwpx_json =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"status":"rendered","rendition":{"source_sha256":"%s","renderer":{"runtime":"docker","image_digest":"sha256:abc","revision":"1"},"format":"hwpx","page_count":1,"pages":{"kind":"prerendered","images":[{"index":1,"png_sha256":"%s","width_px":910,"height_px":1287}]},"pdf":{"kind":"on_request"},"text":{"kind":"extracted","sha256":"%s"}}}|}
         (sha64 'e') (sha64 'f') (sha64 '0'))
  in
  (match Wire_attachment.decode_rendition_response rendered_hwpx_json with
  | Ok (Wire_attachment.Rendition_rendered r) ->
      check bool "decoded format is Doc_hwpx" true
        (Wire_attachment.equal_document_format r.format Wire_attachment.Doc_hwpx);
      check int "decoded hwpx page_count" 1 r.page_count
  | Ok (Wire_attachment.Rendition_refused _ | Wire_attachment.Rendition_unavailable _) ->
      fail "expected Rendition_rendered for hwpx"
  | Error msg -> fail ("decode_rendition_response hwpx failed: " ^ msg));
  let refused_json =
    Yojson.Safe.from_string
      {|{"ok":true,"data":{"status":"refused","refusal":{"kind":"corrupt","evidence":"soffice exited 1"}}}|}
  in
  check bool "decode Refusal_corrupt" true
    (match Wire_attachment.decode_rendition_response refused_json with
    | Ok outcome ->
        Wire_attachment.equal_rendition_outcome outcome
          (Wire_attachment.Rendition_refused
             (Wire_attachment.Refusal_corrupt { evidence = "soffice exited 1" }))
    | Error _ -> false);
  let missing_img_json =
    Yojson.Safe.from_string
      {|{"ok":true,"data":{"status":"unavailable","unavailable":{"kind":"image_missing","setup_command":"masc document-renderer-setup"}}}|}
  in
  check bool "decode Unavailable_image_missing" true
    (match Wire_attachment.decode_rendition_response missing_img_json with
    | Ok outcome ->
        Wire_attachment.equal_rendition_outcome outcome
          (Wire_attachment.Rendition_unavailable
             (Wire_attachment.Unavailable_image_missing
                { setup_command = "masc document-renderer-setup" }))
    | Error _ -> false);
  (* Strict rejection of unknown status, unknown format, and page_count mismatch. *)
  check bool "reject unknown rendition status" true
    (Result.is_error
       (Wire_attachment.decode_rendition_response
          (Yojson.Safe.from_string {|{"status":"pending"}|})));
  check bool "reject unknown document format token" true
    (Result.is_error
       (Wire_attachment.decode_rendition_response
          (Yojson.Safe.from_string
             (Printf.sprintf
                {|{"status":"rendered","rendition":{"source_sha256":"%s","renderer":{"runtime":"docker","image_digest":"sha256:a","revision":"1"},"format":"odt","page_count":1,"pages":{"kind":"prerendered","images":[{"index":1,"png_sha256":"%s","width_px":910,"height_px":1287}]},"pdf":{"kind":"on_request"},"text":{"kind":"builtin_pdf_reader"}}}|}
                (sha64 'a') (sha64 'b')))));
  check bool "reject page_count mismatch" true
    (Result.is_error
       (Wire_attachment.decode_rendition_response
          (Yojson.Safe.from_string
             (Printf.sprintf
                {|{"status":"rendered","rendition":{"source_sha256":"%s","renderer":{"runtime":"docker","image_digest":"sha256:a","revision":"1"},"format":"hwp","page_count":3,"pages":{"kind":"prerendered","images":[{"index":1,"png_sha256":"%s","width_px":910,"height_px":1287}]},"pdf":{"kind":"on_request"},"text":{"kind":"extracted","sha256":"%s"}}}|}
                (sha64 'a') (sha64 'b') (sha64 'c')))));
  (* Markdown standalone Embed_document reserves Document_graphics page PNG rows. *)
  let page1_url = Wire_attachment.attachment_page_path ~page:1 sample_att_id in
  let embeds : Markdown.embed list =
    [
      {
        raw = "![[doc:" ^ sample_att_id ^ "]]";
        shown =
          Markdown.Embed_document
            {
              label = "spec.docx";
              attachment = att_base;
              format_badge = "DOCX";
              preview =
                Some
                  {
                    Markdown.label = "[DOCX] spec.docx · 1쪽";
                    path = page1_url;
                    rows = 5;
                    fallback = "Loading page 1...";
                  };
            };
      };
    ]
  in
  let md_lines =
    Markdown.render_lines ~theme:Theme.default ~width:80 ~embeds
      ("![[doc:" ^ sample_att_id ^ "]]")
  in
  let attached_page_rows =
    List.filter
      (fun (l : Markdown.rendered_line) ->
        match l.image_part with
        | Some
            {
              Cell_grid.rows =
                { source = Cell_grid.Retained_image { path; _ }; _ };
              _;
            } ->
            String.equal path page1_url
        | Some
            {
              Cell_grid.rows =
                {
                  source =
                    ( Cell_grid.Mermaid _
                    | Cell_grid.Pele_scene _
                    | Cell_grid.Embedded_png _
                    | Cell_grid.Retained_png _ );
                  _;
                };
              _;
            }
        | None ->
            false)
      md_lines
  in
  check int "Embed_document attaches 5 Document_graphics preview rows" 5
    (List.length attached_page_rows)

(* --- 16. Wave 2 A-L3 L2: Inline document page preview, Embed_document dedupe, /page <n> --- *)

let test_9format_document_preview_and_slash_page () =
  (* Slash /page parsing: valid & invalid forms. *)
  check bool "Slash.parse /page 1" true
    (Slash.parse "/page 1" = Ok (Slash.Page { page = 1; target = None }));
  check bool "Slash.parse /page 4 spec.docx" true
    (Slash.parse "/page 4 spec.docx"
    = Ok (Slash.Page { page = 4; target = Some "spec.docx" }));
  check bool "Slash.parse /page rejects missing arg" true
    (Result.is_error (Slash.parse "/page"));
  check bool "Slash.parse /page 0 rejected" true
    (Result.is_error (Slash.parse "/page 0"));
  check bool "Slash.parse /page abc rejected" true
    (Result.is_error (Slash.parse "/page abc"));
  check bool "RBAC allows /page for single-user local admin" true
    (Rbac_policy.can_run_slash_command_id Rbac.admin_session
       Slash.Cmd_page);
  let docx_id = "att_" ^ String.make 64 'd' in
  let hwpx_id = "att_" ^ String.make 64 'e' in
  let docx_url = "/api/v1/attachments/" ^ docx_id in
  let hwpx_url = "/api/v1/attachments/" ^ hwpx_id in
  let docx_img : Wire_chat_history.retained_image =
    {
      media_path = docx_url;
      caption = None;
      mime_type =
        Some
          "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
      attachment_id = Some docx_id;
      width = None;
      height = None;
      bytes = Some 48_000;
      filename = Some "spec.docx";
      kind = Wire_attachment.Kind_document;
    }
  in
  let hwpx_img : Wire_chat_history.retained_image =
    {
      media_path = hwpx_url;
      caption = None;
      mime_type = Some "application/hwp+zip";
      attachment_id = Some hwpx_id;
      width = None;
      height = None;
      bytes = Some 24_000;
      filename = Some "plan.hwpx";
      kind = Wire_attachment.Kind_document;
    }
  in
  let page_paths_of_rows rows =
    List.filter_map
      (fun (l : Markdown.rendered_line) ->
        match l.image_part with
        | Some
            {
              Cell_grid.rows =
                { source = Cell_grid.Retained_image { path; _ }; _ };
              _;
            } ->
            Some path
        | Some
            {
              Cell_grid.rows =
                {
                  source =
                    ( Cell_grid.Mermaid _
                    | Cell_grid.Pele_scene _
                    | Cell_grid.Embedded_png _
                    | Cell_grid.Retained_png _ );
                  _;
                };
              _;
            }
        | None ->
            None)
      rows
  in
  (* Default page 1 preview slots for DOCX attachment. *)
  let rows_p1 =
    Chat_media.retained_image_rows ~theme:Theme.default ~lang:Say.Lang_en
      ~width:80 ~height:6 [ docx_img ]
  in
  let p1_paths = page_paths_of_rows rows_p1 in
  check int "DOCX attaches 5 page-1 preview rows" 5 (List.length p1_paths);
  check bool "page-1 slots request /pages/1" true
    (List.for_all (String.equal (docx_url ^ "/pages/1")) p1_paths);
  (* Switching active page to 3 updates preview slots to /pages/3. *)
  let fleet_p3 =
    Fleet_transcript_view.set_document_page ~url:docx_url ~page:3 Fleet_state.empty
  in
  check int "Fleet_transcript_view.document_page_for returns 3" 3
    (Fleet_transcript_view.document_page_for ~url:docx_url fleet_p3);
  let rows_p3 =
    Chat_media.retained_image_rows ~theme:Theme.default ~lang:Say.Lang_en
      ~width:80 ~height:6 ~document_pages:fleet_p3.document_pages [ docx_img ]
  in
  let p3_paths = page_paths_of_rows rows_p3 in
  check int "DOCX page-3 attaches 5 preview rows" 5 (List.length p3_paths);
  check bool "page-3 slots request /pages/3" true
    (List.for_all (String.equal (docx_url ^ "/pages/3")) p3_paths);
  (* Standalone Markdown embed deduplicates against retained_image_rows. *)
  let md_content = "Review:\n\n![spec.docx](" ^ docx_url ^ ")" in
  let embeds, remaining =
    Chat_media.document_embeds_for_message ~lang:Say.Lang_en ~height:6
      ~document_pages:fleet_p3.document_pages ~content:md_content
      [ docx_img; hwpx_img ]
  in
  check int "1 standalone Embed_document produced" 1 (List.length embeds);
  check int "1 non-embedded document remains for attachment strip" 1
    (List.length remaining);
  (* Non-standalone Markdown references (adjacent line, multi-image line, fenced code,
     callout header, height <= 1) MUST keep the attachment in remaining so previews never drop. *)
  List.iter
    (fun (label, content, imgs, height) ->
      let e, r =
        Chat_media.document_embeds_for_message ~lang:Say.Lang_en ~height
          ~document_pages:fleet_p3.document_pages ~content imgs
      in
      check int (label ^ ": 0 embeds") 0 (List.length e);
      check int (label ^ ": all attachments remain") (List.length imgs)
        (List.length r))
    [
      ("adjacent text line without blank", "See:\n![spec.docx](" ^ docx_url ^ ")", [ docx_img ], 6);
      ( "two images on one line",
        "![a](" ^ docx_url ^ ") ![b](" ^ hwpx_url ^ ")",
        [ docx_img; hwpx_img ],
        6 );
      ( "fenced code block",
        "```md\n![spec.docx](" ^ docx_url ^ ")\n```",
        [ docx_img ],
        6 );
      ( "callout first paragraph",
        "> [!NOTE]\n> ![spec.docx](" ^ docx_url ^ ")",
        [ docx_img ],
        6 );
      ("height <= 1 disables inline embed dedupe", "![spec.docx](" ^ docx_url ^ ")", [ docx_img ], 1);
    ];
  (* /api/v1/media/<tok> documents stay 1-row chips and NEVER synthesize /pages/1. *)
  let media_pdf_img : Wire_chat_history.retained_image =
    {
      media_path = "/api/v1/media/tok_flat_pdf_123";
      caption = None;
      mime_type = Some "application/pdf";
      attachment_id = None;
      width = None;
      height = None;
      bytes = Some 12_000;
      filename = Some "legacy.pdf";
      kind = Wire_attachment.Kind_document;
    }
  in
  let media_rows =
    Chat_media.retained_image_rows ~theme:Theme.default ~lang:Say.Lang_en
      ~width:80 ~height:6 [ media_pdf_img ]
  in
  check int "/api/v1/media/<tok> PDF stays a single chip row" 1
    (List.length media_rows);
  check int "/api/v1/media/<tok> PDF attaches 0 page image_parts" 0
    (List.length (page_paths_of_rows media_rows));
  let media_embeds, media_rem =
    Chat_media.document_embeds_for_message ~lang:Say.Lang_en ~height:6
      ~document_pages:Fleet_state.String_map.empty
      ~content:"![legacy.pdf](/api/v1/media/tok_flat_pdf_123)" [ media_pdf_img ]
  in
  check int "/api/v1/media/<tok> PDF produces 0 Embed_document entries" 0
    (List.length media_embeds);
  check int "/api/v1/media/<tok> PDF remains in attachment strip" 1
    (List.length media_rem);
  (* /page <n> via Update.step updates model.fleet.document_pages for latest & named docs. *)
  let keeper = "alpha" in
  let hist_msg : Wire_chat_history.chat_message =
    {
      id = "msg-docs-1";
      role = Wire_chat_history.Role_assistant;
      content = "Attached two documents";
      ts_unix = 1764288100.0;
      turn_ref = None;
      model_used = None;
      tool_call_id = None;
      tool_call_name = None;
      execution_id = None;
      provenance = None;
      failure_kind = None;
      thinking = None;
      retained_images = [ media_pdf_img; hwpx_img; docx_img ];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let page : Wire_chat_history.chat_history_page =
    { messages = [ hist_msg ]; has_more = false; next_cursor = None }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
      ~cols:120 ~rows:36 ()
  in
  let m_hist, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply = Msg.Reply_chat_history { keeper; result = Ok page };
         })
  in
  let submit_line m line =
    let m_txt, _ = Update.step ~now:t0 m (Msg.Paste_text line) in
    Update.step ~now:t0 m_txt (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  let m_chat, _ =
    submit_line
      {
        m_hist with
        nav = { m_hist.nav with workspace = Nav.Keepers };
        drafts = Drafts.set_active_keeper keeper m_hist.drafts;
      }
      ("/keeper " ^ keeper)
  in
  let docs = Chat_media.collect_chat_documents ~model:m_chat ~keeper in
  check int "collect_chat_documents finds both documents" 2 (List.length docs);
  (* /page 3 targets latest document (docx_img). *)
  let m2, cmds2 = submit_line m_chat "/page 3" in
  check int "/page 3 emits no extra network cmd" 0
    (List.length (Cmd.flatten cmds2));
  check int "/page 3 updates latest doc (docx) to page 3" 3
    (Fleet_transcript_view.document_page_for ~url:docx_url m2.fleet);
  check int "/page 3 leaves other doc (hwpx) at page 1" 1
    (Fleet_transcript_view.document_page_for ~url:hwpx_url m2.fleet);
  (* /page 2 plan.hwpx targets hwpx_img explicitly by filename. *)
  let m4, _ = submit_line m2 "/page 2 plan.hwpx" in
  check int "/page 2 plan.hwpx updates hwpx to page 2" 2
    (Fleet_transcript_view.document_page_for ~url:hwpx_url m4.fleet);
  check int "docx remains at page 3" 3
    (Fleet_transcript_view.document_page_for ~url:docx_url m4.fleet);
  (* Role_tool messages do not render msg.content via markdown embeds, so standalone
     image syntax in tool content must still keep the document preview in remaining_media. *)
  let make_tool_model retained =
    let tool_msg : Wire_chat_history.chat_message =
      {
        hist_msg with
        id = "msg-tool-doc";
        role = Wire_chat_history.Role_tool;
        content = "![spec.docx](" ^ docx_url ^ ")";
        tool_call_name = Some "read_doc";
        retained_images = retained;
      }
    in
    let tool_page : Wire_chat_history.chat_history_page =
      { messages = [ tool_msg ]; has_more = false; next_cursor = None }
    in
    let m_t, _ =
      Update.step ~now:t0 m0
        (Msg.Http_reply
           {
             epoch = m0.epoch;
             reply = Msg.Reply_chat_history { keeper; result = Ok tool_page };
           })
    in
    m_t
  in
  let m_tool_empty = make_tool_model [] in
  let m_tool_doc = make_tool_model [ docx_img ] in
  let expected_doc_h =
    Chat_media.retained_image_height ~model:m_tool_doc ~keeper ~width:80
  in
  let rows_empty =
    Chat_transcript.count_transcript_rows ~model:m_tool_empty ~keeper ~width:80
  in
  let rows_with_doc =
    Chat_transcript.count_transcript_rows ~model:m_tool_doc ~keeper ~width:80
  in
  check bool "Role_tool retained document preview height > 1" true
    (expected_doc_h > 1);
  check int "Role_tool retains full document preview rows despite standalone md content"
    expected_doc_h (rows_with_doc - rows_empty)

(* --- 17. HTML Artifact Workspace <img src> -> Screen_knowledge -> Document_graphics --- *)

let test_html_artifact_workspace_images_and_graphics () =
  let png = make_test_png_2x2 () in
  let hex_a = String.make 64 'a' in
  let hex_b = String.make 64 'b' in
  let att_path = "/api/v1/attachments/att_" ^ hex_a in
  let media_path = "/api/v1/media/" ^ hex_b in
  (* Enough text below the images to scroll both of them away. *)
  let text = String.concat "" (List.init 60 (Printf.sprintf "<p>Line %d</p>")) in
  let html_body =
    Printf.sprintf
      {|<html><body>
          <h1>Telemetry Artifact</h1>
          <img alt="Telemetry" src="%s?max_px=640" />
          <img alt="MediaPlot" src="./api/v1/media/%s" />
          <img alt="BlockedExt" src="https://evil.invalid/leak.png" />
          <img alt="BlockedTrav" src="../api/v1/attachments/att_%s" />
          %s
        </body></html>|}
      att_path hex_b hex_a text
  in
  let art_entry : Wire_artifacts.artifact_entry =
    {
      id = "artifact-0123456789abcdef0123456789abcdef";
      revision = 2;
      title = "Telemetry Report";
      summary = "HTML report with workspace images";
      author = "keeper-a";
      created_at_unix = 1700000000.0;
      body =
        {
          sha256 = hex_a;
          bytes = String.length html_body;
          mime = "text/html";
        };
    }
  in
  let rev_summary : Wire_artifacts.artifact_revision_summary =
    {
      revision = 2;
      title = "Telemetry Report";
      summary = "HTML report with workspace images";
      format = `Html;
      author = "keeper-a";
      created_at_unix = Some 1700000000.0;
      sha256 = hex_a;
      bytes = String.length html_body;
      mime_type = "text/html";
      preview = None;
      task_id = None;
      goal_id = None;
    }
  in
  let detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = art_entry;
      content = html_body;
      revisions = [ rev_summary ];
      sharing = None;
    }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en
      ~cols:140 ~rows:40 ()
  in
  let m_html =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_entry ]
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 detail;
    }
  in
  let render_artifact model =
    let g = Cell_grid.create ~cols:140 ~rows:40 in
    Screen_knowledge.render ~model ~cache:(Card.Cache.create ())
      ~rect:(Rect.make ~x:0 ~y:0 ~w:140 ~h:40) g;
    g
  in
  let retained_paths_of grid =
    Cell_grid.document_placements grid
    |> List.filter_map (fun (p : Cell_grid.document_placement) ->
           match p.image with
           | Cell_grid.Retained_image { path; mime_type = _ } ->
               Some (path, p.rect.h)
           | Cell_grid.Mermaid _
           | Cell_grid.Pele_scene _
           | Cell_grid.Embedded_png _
           | Cell_grid.Retained_png _ ->
               None)
  in
  let g_doc = render_artifact m_html in
  check (list (pair string int))
    "HTML artifact registers exactly the 2 canonical workspace images"
    [
      (att_path, Html_doc.default_workspace_image_rows);
      (media_path, Html_doc.default_workspace_image_rows);
    ]
    (retained_paths_of g_doc);

  (* Raw source mode clears inline placements *)
  let m_raw =
    {
      m_html with
      knowledge = Knowledge_documents_store.toggle_artifact_view_mode m_html.knowledge;
    }
  in
  check int "Raw_source mode registers 0 image placements" 0
    (List.length (Cell_grid.document_placements (render_artifact m_raw)));

  (* Scrolling past the first image keeps only the second canonical image *)
  let m_mid_scroll =
    {
      m_html with
      knowledge = { m_html.knowledge with detail_scroll_offset = 10 };
    }
  in
  check (list (pair string int))
    "Scrolling past first image retains only second workspace image"
    [ (media_path, Html_doc.default_workspace_image_rows) ]
    (retained_paths_of (render_artifact m_mid_scroll));

  (* Scrolling past both images leaves 0 placements *)
  let m_scrolled =
    {
      m_html with
      knowledge = { m_html.knowledge with detail_scroll_offset = 40 };
    }
  in
  check int "Scrolled-past HTML artifact registers 0 image placements" 0
    (List.length (Cell_grid.document_placements (render_artifact m_scrolled)));

  (* Defense-in-depth Document_graphics transport guard *)
  check bool "is_safe_retained_path accepts /api/v1/attachments/" true
    (Document_graphics.is_safe_retained_path att_path);
  check bool "is_safe_retained_path accepts /api/v1/media/" true
    (Document_graphics.is_safe_retained_path media_path);
  check bool "is_safe_retained_path rejects https://" false
    (Document_graphics.is_safe_retained_path "https://evil.invalid/x.png");
  check bool "is_safe_retained_path rejects .. traversal" false
    (Document_graphics.is_safe_retained_path "/api/v1/attachments/../secret");
  check bool "is_safe_retained_path rejects whitespace/control" false
    (Document_graphics.is_safe_retained_path (media_path ^ " evil"));

  let endpoint =
    Masc_tui_net.Http_client.make_endpoint ~host:(Host_address.Host_name "localhost") ~port:1 ()
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let kitty_probe =
    { Probe.empty_observation with graphics = Some Probe.Graphics_supported }
  in
  let drain_two doc ~probe ~term_program ~in_tmux grid =
    let fetched = ref [] in
    let step () =
      let ready, sig_u = Eio.Promise.create () in
      ignore
        (Document_graphics.prepare doc ~sw ~now:t0 ~base_path:"" ~endpoint
           ~fetch_retained:(fun _ ~path ~max_body_bytes:_ ->
             fetched := path :: !fetched;
             Ok png)
           ~on_ready:(fun () -> Eio.Promise.resolve sig_u ())
           ~term_program ~in_tmux ~probe ~theme:Theme.default grid);
      Eio.Time.with_timeout_exn env#clock 1.0 (fun () ->
          Eio.Promise.await ready)
    in
    step ();
    step ();
    let prepared =
      Document_graphics.prepare doc ~sw ~now:t0 ~base_path:"" ~endpoint
        ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ -> Ok png)
        ~on_ready:(fun () -> ())
        ~term_program ~in_tmux ~probe ~theme:Theme.default grid
    in
    (List.rev !fetched, prepared.placements)
  in

  (* Kitty mode *)
  let kitty_doc = Document_graphics.create () in
  let kitty_paths, kitty_pl =
    drain_two kitty_doc ~probe:kitty_probe ~term_program:None ~in_tmux:false
      g_doc
  in
  check (list string) "HTML artifact Kitty fetches ?format=png for both images"
    [ att_path ^ "?format=png"; media_path ^ "?format=png" ]
    kitty_paths;
  check int "Kitty prepares 2 placements" 2 (List.length kitty_pl);
  let kitty_out =
    Document_graphics.after_present kitty_doc ~in_tmux:false ~full_repaint:true
      kitty_pl
  in
  check bool "Kitty emits APC f=100 for HTML artifact images" true
    (contains_sub ~needle:"\x1b_Gf=100" ~haystack:kitty_out);

  (* iTerm2 mode *)
  let it2_doc = Document_graphics.create () in
  let it2_paths, it2_pl =
    drain_two it2_doc ~probe:Probe.empty_observation
      ~term_program:(Some "iTerm.app") ~in_tmux:false g_doc
  in
  check (list string) "HTML artifact iTerm2 fetches canonical paths"
    [ att_path; media_path ] it2_paths;
  check int "iTerm2 prepares 2 placements" 2 (List.length it2_pl);
  let it2_out =
    Document_graphics.after_present it2_doc ~in_tmux:false ~full_repaint:true
      it2_pl
  in
  check bool "iTerm2 emits OSC 1337 File sequence" true
    (contains_sub ~needle:"\x1b]1337;File=" ~haystack:it2_out);

  (* Halfblock fallback mode *)
  let g_hb = render_artifact m_html in
  let hb_doc = Document_graphics.create () in
  let hb_paths, hb_pl =
    drain_two hb_doc ~probe:Probe.empty_observation ~term_program:None
      ~in_tmux:true g_hb
  in
  check (list string)
    "HTML artifact Halfblock fetches ?format=png&max_px=240 for both images"
    [
      att_path ^ "?format=png&max_px=240";
      media_path ^ "?format=png&max_px=240";
    ]
    hb_paths;
  check int "Halfblock prepares 2 placements" 2 (List.length hb_pl);
  List.iter
    (Document_graphics.mask_fallback ~bg_rgb:0x000000 g_hb
       ~style:(Style.make ()))
    hb_pl;
  check bool "Halfblock paints Unicode upper half-block glyphs onto grid" true
    (contains_sub ~needle:Halfblock.upper_half_block ~haystack:(grid_all_text g_hb));

  (* Bogus external Retained_image placed directly on grid must never fetch *)
  let g_unsafe = Cell_grid.create ~cols:20 ~rows:4 in
  let unsafe_rows =
    {
      Cell_grid.source =
        Cell_grid.Retained_image
          { path = "https://evil.invalid/ssrf.png"; mime_type = None };
      count = 1;
    }
  in
  Cell_grid.register_document_image_part g_unsafe
    ~rect:(Rect.make ~x:0 ~y:0 ~w:20 ~h:1)
    { Cell_grid.rows = unsafe_rows; index = 0; left_inset = 0 };
  let unsafe_doc = Document_graphics.create () in
  let unsafe_fetches = ref 0 in
  let unsafe_prepared =
    Document_graphics.prepare unsafe_doc ~sw ~now:t0 ~base_path:"" ~endpoint
      ~fetch_retained:(fun _ ~path:_ ~max_body_bytes:_ ->
        incr unsafe_fetches;
        Ok png)
      ~on_ready:(fun () -> ())
      ~probe:kitty_probe ~theme:Theme.default g_unsafe
  in
  check int "Unsafe external Retained_image triggers 0 fetches" 0
    !unsafe_fetches;
  check int "Unsafe external Retained_image yields 0 placements" 0
    (List.length unsafe_prepared.placements)

let () =
  run "masc_tui_v2_vision_attachments"
    [
      ( "vision_and_attachments",
        [
          test_case "Wire_attachment MIME sniff, paths, upload decode" `Quick
            test_wire_attachment_sniff_and_paths;
          test_case "Chat user_blocks, live SSE media, user/tool/asst history" `Quick
            test_wire_fleet_bidirectional_media;
          test_case "Wire_chat_journal preserves all 4 media events" `Quick
            test_wire_chat_journal_media_events;
          test_case "Board post & comment attachments" `Quick
            test_wire_knowledge_board_attachments;
          test_case "Runtime derived caps" `Quick test_runtime_caps;
          test_case "Png_decode multi-format headers & Halfblock 24-bit RGB" `Quick
            test_png_decode_and_halfblock;
          test_case "Document_graphics Kitty ?format=png, iTerm2, Halfblock" `Quick
            test_document_graphics_all_protocols;
          test_case "Compose /attach, apply_paste, Ctrl+V, SSE, Image Inspector" `Quick
            test_compose_paste_and_inspector_flow;
          test_case "Board inline image placement" `Quick
            test_board_attachment_image_placement;
          test_case "P1: Slash commands & @mention preserve/route attachments" `Quick
            test_slash_and_mention_preserve_attachments;
          test_case "P2-1/P2-2: Upload blocks submit & board attachments survive failure" `Quick
            test_upload_in_flight_blocks_send_and_board_retry;
          test_case "Board replies settle only the submitted post or proposal" `Quick
            test_board_reply_owns_the_submitted_form;
          test_case "Board uploads stay with the form that started them" `Quick
            test_board_uploads_stay_with_their_form;
          test_case "P2-3: Inspector caches decoded RGBA & halfblock max_px=1280" `Quick
            test_inspector_cached_decode_and_halfblock_max_px;
          test_case "P3: Png_decode early inflate cap abort & 1/2/4-bit PNGs" `Quick
            test_png_decode_sub_byte_and_inflate_cap;
          test_case "Rich media: Pele charts/svg/graph, AlphaTex, video poster, /play & /stop" `Quick
            test_rich_media_pele_alphatex_and_playback;
          test_case "9-format content sniffing, rendition wire decoders, Embed_document" `Quick
            test_9format_documents_sniff_rendition_wire_and_markdown_embed;
          test_case "9-format inline document preview, Embed_document dedupe, /page <n>" `Quick
            test_9format_document_preview_and_slash_page;
          test_case "HTML artifact workspace <img src> -> Screen_knowledge -> Document_graphics" `Quick
            test_html_artifact_workspace_images_and_graphics;
        ] );
    ]
