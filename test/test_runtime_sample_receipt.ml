module Receipt = Masc.Runtime_sample_receipt

let ok = function Ok x -> x | Error _ -> Alcotest.fail "receipt operation failed"

let fixture f =
  let root = Filename.temp_dir ~perms:0o700 "sample-receipt-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () -> Eio_main.run (fun _ -> f root))

let state receipt =
  Yojson.Safe.Util.(Receipt.to_json receipt |> member "state" |> to_string)

let concurrent_admission () = fixture (fun root ->
  let id = Receipt.fresh_id () and input = Agent_core_sha256.digest_string "sample" in
  let submit () = ok (Receipt.admit ~root id ~input) in
  let ticket, observed = match Eio.Fiber.pair submit submit with
    | Receipt.Fresh ticket, Existing r | Existing r, Fresh ticket -> ticket, r
    | _ -> Alcotest.fail "expected exactly one dispatch ticket" in
  Alcotest.(check string) "second caller sees admission" "unsettled" (state observed);
  Alcotest.(check bool) "changed input conflicts" true
    (Receipt.admit ~root id ~input:(Agent_core_sha256.digest_string "changed") = Error Receipt.Different_input);
  ok (Receipt.finish ticket ~success:false);
  ok (Receipt.finish ticket ~success:false);
  Alcotest.(check bool) "terminal verdict cannot change" true (Result.is_error (Receipt.finish ticket ~success:true));
  match submit () with
  | Receipt.Existing r -> Alcotest.(check string) "failed sample remains recorded" "failed" (state r)
  | Fresh _ -> Alcotest.fail "terminal sample was admitted again")

let corrupt_receipt () = fixture (fun root ->
  let id = Receipt.fresh_id () and input = Agent_core_sha256.digest_string "sample" in
  let path = Filename.concat (Filename.concat root "runtime-sample-receipts") (Receipt.id_to_string id ^ ".jsonl") in
  let submit () = Receipt.admit ~root id ~input in
  Alcotest.(check bool) "lookup leaves missing record absent" true
    (ok (Receipt.find ~root id) = None && not (Sys.file_exists path));
  (match ok (submit ()) with Fresh _ -> () | Existing _ -> Alcotest.fail "fresh admission expected");
  List.iter (fun contents ->
    Out_channel.with_open_bin path (fun out -> output_string out contents);
    Alcotest.(check bool) "damaged receipt cannot be read" true (Receipt.find ~root id = Error Receipt.Storage_unavailable);
    Alcotest.(check bool) "damaged receipt cannot dispatch" true (submit () = Error Receipt.Storage_unavailable);
    Alcotest.(check string) "receipt was not rewritten" contents (In_channel.with_open_bin path In_channel.input_all))
    [""; "{"])

let wire_identity () =
  let module Sample = Masc.Runtime_token_sample in
  let source = {|{"system_prompt":"answer","prompts":["one"]}|} in
  let fields source runtimes =
    ["scenario_source", `String source; "runtime_ids", `List runtimes;
     "source_revision", `String "rev"; "source_path", `String "runtime.toml"] in
  let ids = [`String "a"; `String "b"] in
  let body = fields source ids in
  let generated, request = ok (Sample.of_json (`Assoc body)) in
  let id = Receipt.id_to_string generated in
  let restored, copy = ok (Sample.of_json (Sample.to_json ~request_id:generated request)) in
  Alcotest.(check string) "request ID survives the wire" id (Receipt.id_to_string restored);
  let digest input = Agent_core_sha256.to_hex (Sample.input_digest input) in
  Alcotest.(check string) "input survives the wire" (digest request) (digest copy);
  let _, another = ok (Sample.of_json (Sample.to_json ~request_id:(Receipt.fresh_id ()) request)) in
  Alcotest.(check string) "caller ID is outside the input digest" (digest request) (digest another);
  List.iter (fun body ->
    let _, changed = ok (Sample.of_json (`Assoc body)) in
    Alcotest.(check bool) "exact bytes and runtime order bind the ID" false (String.equal (digest request) (digest changed)))
    [fields (source ^ " ") ids; fields source (List.rev ids)];
  List.iter (fun extra ->
    Alcotest.(check bool) "invalid or duplicate request ID refused" true (Result.is_error (Sample.of_json (`Assoc (extra @ body)))))
    [["request_id", `Null]; ["request_id", `String "../outside"]; ["request_id", `String id; "request_id", `String id]]

let () =
  Alcotest.run "workspace sample receipts"
    ["admission", [Alcotest.test_case "concurrent submitters and terminal verdict" `Quick concurrent_admission;
                   Alcotest.test_case "missing and corrupt records" `Quick corrupt_receipt;
                   Alcotest.test_case "backward-compatible POST identity" `Quick wire_identity]]
