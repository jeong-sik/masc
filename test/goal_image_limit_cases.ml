open Alcotest
open Masc

module A = Attachment_store
module Evidence = Verification_collaboration_evidence
module Store = Workspace_verification_store

let one_pixel seed =
  match Rgb_png.encode ~width:1 ~height:1 ~rgb:(String.make 3 seed) with
  | Ok bytes -> bytes
  | Error why -> fail why

(* Insert a distinct tEXt chunk before IEND. The image remains a complete
   PNG at the byte boundary, without padding after the end of the file. *)
let png ~size seed =
  let source = one_pixel seed in
  let chunk_header_and_crc = 12 in
  let ending = String.length source - chunk_header_and_crc in
  let length = size - String.length source - chunk_header_and_crc in
  let comment = "Comment\000" in
  let chunk = "tEXt" ^ comment ^ String.make (length - String.length comment) seed in
  let crc = Checkseum.Crc32.digest_string chunk 0 (String.length chunk) Checkseum.Crc32.default in
  let buffer = Buffer.create size in
  Buffer.add_substring buffer source 0 ending;
  Buffer.add_int32_be buffer (Int32.of_int length);
  Buffer.add_string buffer chunk;
  Buffer.add_int32_be buffer (Checkseum.Crc32.to_int32 crc);
  Buffer.add_substring buffer source ending chunk_header_and_crc;
  let bytes = Buffer.contents buffer in
  check int "fixture byte count" size (String.length bytes);
  check bool "complete PNG chunks" true (Rgb_png.has_complete_chunks bytes);
  bytes

let post_bytes config ~retention ~content bytes =
  let store = A.create ~base_path:config.Workspace.base_path in
  let image = match A.put ~origin:A.User_upload ~created_by:"producer" ~retention store ~bytes with
    | Ok image -> image
    | Error why -> fail (A.put_error_to_string why) in
  let post = match Board_dispatch.create_post ~author:"producer" ~post_kind:Board.System_post
      ~content ~visibility:Board.Internal
      ~attachment_ids:[image.id] ~ttl_hours:0 () with
    | Ok post -> post
    | Error why -> fail (Board.Post_publication_failure.to_string why) in
  let id = Board.Post_id.to_string post.id in
  "board:" ^ id, "board-image:" ^ id ^ ":" ^ image.id, bytes

let post config ~retention ~size seed =
  post_bytes config ~retention ~content:(Printf.sprintf "Image %c" seed) (png ~size seed)

let capture ?(request_id = Random_id.hex ~bytes:16) config images =
  let references = List.concat_map (fun (source, image, _) -> [source; image]) images in
  Evidence.capture_goal ~config ~request_id ~references

let request_path config request_id =
  let base = Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path in
  Filename.concat (Filename.concat base Store.evidence_body_directory) request_id

let incomplete_images config =
  let post = post_bytes config ~retention:Durable in
  let intact = post ~content:"Complete image" (one_pixel 'n') in
  let reject content bytes =
    check (option (pair int int)) "the header still carries dimensions"
      (Some (1, 1)) (A.detect_image_dimensions bytes);
    let ((_, reference, _) as broken) = post ~content bytes in
    let request_id = Random_id.hex ~bytes:16 in
    (match capture ~request_id config [intact; broken] with
     | Error { source_reference; cause = Invalid_request _ } ->
       check (option string) "the broken image is identified" (Some reference) source_reference
     | Error failure -> fail (Evidence.capture_error_to_string failure)
     | Ok _ -> failf "%s was accepted for review" content);
    check bool "neither selected image was filed" false
      (Sys.file_exists (request_path config request_id))
  in
  let png = one_pixel 'p' in
  reject "PNG missing the last IEND byte" (String.sub png 0 (String.length png - 1));
  (* A one-component JPEG frame header, truncated before the first scan. *)
  reject "JPEG without an end marker" "\xff\xd8\xff\xc0\x00\x0b\x08\x00\x01\x00\x01\x01\x01\x11\x00"

let wrong_byte_count config =
  let bytes = one_pixel 'q' in
  let ((_, reference, _) as image) =
    post_bytes config ~retention:Durable ~content:"Changed size" bytes in
  let store = A.create ~base_path:config.Workspace.base_path in
  let hex = Agent_core_sha256.(to_hex (digest_string bytes)) in
  let path = List.fold_left Filename.concat (A.root_dir store)
      ["meta"; String.sub hex 0 2; hex ^ ".json"] in
  let fields = Yojson.Safe.from_file path |> Yojson.Safe.Util.to_assoc in
  Yojson.Safe.to_file path
    (`Assoc (("bytes", `Int (String.length bytes - 1)) :: List.remove_assoc "bytes" fields));
  let request_id = Random_id.hex ~bytes:16 in
  match capture ~request_id config [image] with
  | Error { source_reference; cause = Storage_failed _ } ->
    check (option string) "the mismatched image is identified" (Some reference) source_reference;
    check bool "incorrect byte count never enters the manifest" false
      (Sys.file_exists (request_path config request_id))
  | Error failure -> fail (Evidence.capture_error_to_string failure)
  | Ok _ -> fail "the byte count in the attachment record was trusted over the original"

let interrupted_filing config =
  let post = post_bytes config ~retention:Durable in
  let ((_, left, _) as first) = post ~content:"Left" (one_pixel 'l') in
  let ((_, right, _) as second) = post ~content:"Right" (one_pixel 'r') in
  let request_id = Random_id.hex ~bytes:16 in
  let path = request_path config request_id in
  (* Filing follows reference order. A directory blocks only the second
     atomic rename, after the first image has reached the request folder. *)
  Fs_compat.mkdir_p (Filename.concat path "1.bin");
  (match capture ~request_id config [first; second] with
   | Error { source_reference; cause = Storage_failed _ } ->
     let last = if String.compare left right > 0 then left else right in
     check (option string) "the failed write identifies the second image" (Some last) source_reference
   | Error failure -> fail (Evidence.capture_error_to_string failure)
   | Ok _ -> fail "a partially filed request was returned");
  check bool "the first copy and failed request directory are removed" false (Sys.file_exists path);
  match capture config [first; second] with
  | Ok _ -> ()
  | Error failure -> fail (Evidence.capture_error_to_string failure)

let at_capacity config =
  let size = Store.verification_evidence_max_bytes in
  let images = List.init 10 (fun i ->
    post config ~retention:Durable ~size (Char.chr (Char.code 'a' + i))) in
  let submitted = match capture config images with
    | Error failure -> fail (Evidence.capture_error_to_string failure)
    | Ok items -> items in
  let filed = List.filter_map (function
    | (Store.Evidence_artifact_binary { reference; bytes; _ } as item) ->
      let encoded = match Store.read_binary_body_base64 ~base_path:config.base_path item with
        | Ok data -> data
        | Error _ -> fail "image could not be read back" in
      check int "stored byte count" size bytes;
      Some (reference, encoded)
    | Evidence_collaboration _ -> None
    | Evidence_check _ | Evidence_note _ | Evidence_artifact _ | Evidence_artifact_body _
    | Evidence_invalid_reference | Evidence_artifact_unreadable _ -> fail "unexpected proof item")
    submitted in
  check int "all ten bodies reached the reader" 10 (List.length filed);
  List.iter (fun (_, image, bytes) ->
    match List.assoc_opt image filed with
    | None -> fail "a selected image was omitted"
    | Some encoded ->
      check bool "the complete original was retained" true (String.equal (Base64.decode_exn encoded) bytes))
    images;
  let total = List.fold_left (fun n (_, data) -> n + String.length data) 0 filed in
  check int "each image has its own base64 padding" (10 * 4 * ((size + 2) / 3)) total;
  let extra = post config ~retention:Durable ~size 'k' in
  match capture config (extra :: images) with
  | Error { source_reference = None; cause = Invalid_request _ } -> ()
  | Error failure -> fail (Evidence.capture_error_to_string failure)
  | Ok _ -> fail "an eleventh image was admitted"

let refused_images config =
  let limit = Store.verification_evidence_max_bytes in
  let check_source ~retention ~size seed =
    let ((_, reference, _) as entry) = post config ~retention ~size seed in
    match capture config [entry] with
    | Ok _ -> fail "unsuitable image was admitted"
    | Error { source_reference; cause } ->
      check (option string) "name the exact refused image" (Some reference) source_reference;
      match retention, cause with
      | A.Durable, Evidence.Invalid_request _ | Ephemeral _, Access_denied _ -> ()
      | Durable, (Access_denied _ | Storage_failed _ | Source_unavailable _)
      | Ephemeral _, (Invalid_request _ | Storage_failed _ | Source_unavailable _) ->
        fail (Evidence.error_to_string cause) in
  check_source ~retention:Durable ~size:(limit + 1) 'l';
  check_source ~retention:(Ephemeral { keeper = "producer" }) ~size:limit 'm'
