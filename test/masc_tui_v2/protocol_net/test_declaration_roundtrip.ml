(** Run the declaration editor against its own directory. No worker starts. *)
module Editor = Masc.Lane_addon_declaration
module Wire = Masc_tui_protocol.Wire_lane_addons

let server = function Ok v -> v | Error (e : Editor.error) -> Alcotest.fail e.message
let client = function Ok v -> v | Error detail -> Alcotest.fail detail
let write path text = Out_channel.with_open_bin path (fun ch -> output_string ch text)

let check_publication () =
  let workspace = Filename.temp_dir "tui-declaration-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree workspace) @@ fun () ->
  let packages = Filename.concat workspace "packages" in
  let directory = Filename.concat workspace "lane-addons" in
  let file_name = "observer.toml" in
  let source_path = Filename.concat directory file_name in
  write (Filename.concat workspace "lane.toml") {|id="editor-test"
revision="1"
title="Declaration round trip"
contributions=["observe"]
image="fixture/image"
command=["fixture"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
|};
  let source_text = {|id="observer"
run_id="editor-world"
manifest_path="../lane.toml"
[binding]
sources=[]
|} in
  let request mode expected_source_revision text =
    Wire.encode_addon_declaration_save ~mode ~file_name ~source_text:text ~expected_source_revision
    |> Editor.write_request |> server
  in
  let publish request = Editor.write ~packages ~workspace ~directory request |> server in
  let decode ?(name = file_name) mode expected_source_revision text =
    Wire.decode_addon_declaration_receipt ~mode ~file_name:name ~source_text:text ~expected_source_revision
  in
  let published = function
    | Wire.Declaration_published { state; document; durability; owner_recheck_required } ->
        state, document, durability, owner_recheck_required
    | Wire.Declaration_withheld -> Alcotest.fail "expected the returned file"
  in
  let created = publish (request `Create None source_text) in
  let first = Editor.receipt_to_json created in
  let state, document, durability, recheck =
    client (decode `Create None source_text first) |> published
  in
  Alcotest.(check bool) "a durable new file" true
    (state = Wire.Declaration_created && durability = Wire.Declaration_durable && not recheck);
  Alcotest.(check string) "created document is what was written"
    (In_channel.with_open_bin source_path In_channel.input_all) document.source_text;
  let revision = Some document.source_revision in
  let reject label reply = Alcotest.(check bool) label true (Result.is_error reply) in
  reject "unrelated document" (decode ~name:"other.toml" `Create None source_text first);
  reject "unrelated text" (decode `Create None (source_text ^ "\n") first);
  reject "cannot confirm a save with a create" (decode `Save revision source_text first);
  let unchanged = publish (request `Save revision source_text) |> Editor.receipt_to_json in
  let state, _, _, _ = client (decode `Save revision source_text unchanged) |> published in
  Alcotest.(check bool) "same bytes" true (state = Wire.Declaration_unchanged);
  let edited = source_text ^ "value=\"edited\"\n" in
  let latest = publish (request `Save revision edited) in
  let next_revision = Some (Agent_core_sha256.to_hex latest.document.source_revision) in
  let saved = Editor.receipt_to_json latest in
  reject "a purported modification must change the text" (decode `Save next_revision edited saved);
  let state, document, _, _ = client (decode `Save revision edited saved) |> published in
  Alcotest.(check bool) "modified file" true (state = Wire.Declaration_saved);
  Alcotest.(check (option string)) "new revision" next_revision (Some document.source_revision);
  let hidden = Editor.receipt_to_json ~owner_recheck_required:true ~include_document:false latest in
  Alcotest.(check bool) "an owner check can withhold the document" true
    (client (decode `Save revision edited hidden) = Wire.Declaration_withheld);
  let replace_file path text =
    Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
      ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", directory))) path text
  in
  let uncertain =
    Editor.For_testing.write ~replace_file ~packages ~workspace ~directory
      (request `Save next_revision source_text)
    |> server |> Editor.receipt_to_json ~owner_recheck_required:true
    |> decode `Save next_revision source_text |> client
  in
  let _, _, durability, recheck = published uncertain in
  Alcotest.(check bool) "owner and directory sync warnings are independent" true
    (recheck && match durability with
     | Wire.Declaration_unconfirmed _ -> true
     | Wire.Declaration_durable -> false);
  let modify key fn json =
    let fields = Yojson.Safe.Util.to_assoc json in
    `Assoc ((key, fn (List.assoc key fields)) :: List.remove_assoc key fields)
  in
  let drop key json = `Assoc (List.remove_assoc key (Yojson.Safe.Util.to_assoc json)) in
  let malformed label reply = reject label (decode `Save revision edited reply) in
  malformed "missing owner check" (modify "write" (drop "owner_recheck_required") saved);
  malformed "missing write result" (modify "write" (drop "state") saved);
  malformed "missing application state" (drop "application" saved);
  malformed "missing validation" (modify "document" (drop "validation") saved);
  malformed "missing verdict" (modify "document" (modify "validation" (drop "valid")) saved);
  malformed "conflicting validation" (modify "document"
    (modify "validation" (modify "valid" (fun _ -> `Bool false))) saved);
  malformed "wrong source revision" (modify "document"
    (modify "source_revision" (fun _ -> `String (Agent_core_sha256.hex "other"))) saved);
  let remove =
    Editor.write_request
      (`Assoc [ "mode", `String "remove"; "file_name", `String file_name;
                "expected_source_revision", `String (Agent_core_sha256.hex source_text) ])
    |> server |> publish |> Editor.receipt_to_json
  in
  reject "a deletion of matching bytes did not save them" (decode `Save next_revision source_text remove);
  write source_path "broken = [";
  let broken = Editor.read ~packages ~workspace ~directory ~source_path |> server
               |> Editor.document_to_json |> Wire.decode_addon_declaration_document |> client in
  Alcotest.(check bool) "the broken file can still be edited" true
    (not broken.valid && broken.messages <> [] && String.equal broken.source_text "broken = [")

let test () = Eio_unix.run_in_systhread check_publication
