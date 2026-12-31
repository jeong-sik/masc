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

(* The cleanup of old tool results deletes nothing while a name directly below
   [.masc] is unknown to it. *)
let results_are_cleaned_up_beside_receipts () = fixture (fun base_path ->
  let root = Filename.concat base_path ".masc" in
  Unix.mkdir root 0o700;
  (match ok (Receipt.admit ~root (Receipt.fresh_id ()) ~input:(Agent_core_sha256.digest_string "sample")) with
   | Fresh _ -> () | Existing _ -> Alcotest.fail "fresh admission expected");
  let (_ : Tool_output.artifact_ref) =
    Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
      ~bytes:"a result no record names" ~mime:"text/plain" in
  let _, deletion = Tool_result_sweep.sweep_ok ~base_path ~scope:Server_tool_blob_scope.scope in
  Alcotest.(check int) "the unused result is deleted" 1 deletion.Tool_blob_sweep.deleted)

let source_revision =
  `String
    Runtime_config_projection.(config_source_revision_to_string (config_source_revision_of_text "[runtime]\n"))

let wire_identity () =
  let module Sample = Masc.Runtime_token_sample in
  let source = {|{"system_prompt":"answer","prompts":["one"]}|} in
  let fields source runtimes =
    ["scenario_source", `String source; "runtime_ids", `List runtimes;
     "source_revision", source_revision; "source_path", `String "runtime.toml"] in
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
    [["request_id", `Null]; ["request_id", `String "../outside"]; ["request_id", `String id; "request_id", `String id]];
  (* A cut revision is a request that does not read. It was a conflict, as if runtime.toml had changed. *)
  let cut = ("source_revision", `String (String.sub (digest request) 0 63)) :: List.remove_assoc "source_revision" body in
  Alcotest.(check bool) "a cut revision is refused" true (Result.is_error (Sample.of_json (`Assoc cut)))

let interrupted_stream () = fixture (fun root ->
  let module Client = Masc.Runtime_sample_client in
  let module Sample = Masc.Runtime_token_sample in
  let module Pool = Masc_http_client.Pool in
  let id, request = ok (Sample.of_json (`Assoc [
    "scenario_source", `String {|{"system_prompt":"sample","prompts":["go"]}|};
    "runtime_ids", `List [`String "a"]; "source_revision", source_revision;
    "source_path", `String "runtime.toml"])) in
  let input = Sample.input_digest request in
  let ticket = match ok (Receipt.admit ~root id ~input) with
    | Fresh ticket -> ticket | Existing _ -> Alcotest.fail "unexpected previous submission" in
  let read id = match ok (Receipt.find ~root id) with
    | Some receipt -> Ok (Yojson.Safe.to_string (Receipt.to_json receipt))
    | None -> Error "missing receipt" in
  let run_id = Receipt.id_to_string id in
  let manifest = `Assoc ["kind", `String "manifest"; "run_id", `String run_id] in
  let started = `Assoc ["status", `String "started"; "run_id", `String run_id] in
  let samples = List.map (fun row -> Sse_wire.format_event_yojson ~event_type:"sample" row) [manifest; started] in
  let final success = Sse_wire.format_event_yojson ~event_type:"finished" (`Bool success) in
  let eof = Ok (Pool.Streamed { status = 200; headers = []; body = (); progress = Pool.empty_body_progress }) in
  let disconnected = Error (Masc_http_client.Request_failed (Pool.Exchange_failed "connection reset")) in
  let buffered status body = Ok (Pool.Buffered { status; headers = []; body }) in
  let run ?(lookup=read) ~expect_reads ~chunks reply =
    let posts = ref 0 and reads = ref 0 and rows = ref [] in
    let post ~body ~on_chunk =
      incr posts;
      let posted, submitted = ok (Sample.of_json (Yojson.Safe.from_string body)) in
      Alcotest.(check string) "posted ID" run_id (Receipt.id_to_string posted);
      Alcotest.(check bool) "posted input" true (Agent_core_sha256.equal input (Sample.input_digest submitted));
      List.iter on_chunk chunks;
      reply in
    let outcome = Client.submit ~request_id:id ~request ~post
      ~emit:(fun row -> rows := row :: !rows)
      ~lookup:(fun requested ->
        incr reads;
        Alcotest.(check string) "lookup uses submitted ID" run_id (Receipt.id_to_string requested);
        lookup requested) in
    Alcotest.(check int) "exactly one POST" 1 !posts;
    Alcotest.(check int) "receipt reads" expect_reads !reads;
    outcome, List.rev !rows in
  let recovered expected (outcome, rows) =
    match outcome with
    | Ok (Client.Interrupted { receipt; _ }) ->
      Alcotest.(check string) "authoritative state" expected (state receipt);
      rows
    | Ok (Client.Executed _ | Previously_submitted _) | Error _ ->
      Alcotest.fail "expected a receipt for incomplete output" in
  let rows = recovered "unsettled" (run ~expect_reads:1 ~chunks:samples disconnected) in
  Alcotest.(check bool) "already delivered rows retained" true (rows = [manifest; started]);
  ok (Receipt.finish ticket ~success:true);
  let partial = "event: finished\ndata: true\n" in
  ignore (recovered "succeeded" (run ~expect_reads:1 ~chunks:(samples @ [partial]) eof));
  ignore (recovered "succeeded" (run ~expect_reads:1 ~chunks:[] (buffered 502 "")));
  let complete = samples @ [final true] in
  List.iter (fun transport ->
    match fst (run ~expect_reads:0 ~chunks:complete transport) with
    | Ok (Client.Executed true) -> ()
    | Ok (Client.Executed false | Previously_submitted _ | Interrupted _) | Error _ ->
      Alcotest.fail "complete terminal event lost its verdict") [eof; disconnected];
  (match fst (run ~expect_reads:0 ~chunks:(samples @ [final false]) disconnected) with
   | Ok (Client.Executed false) -> ()
   | Ok (Client.Executed true | Previously_submitted _ | Interrupted _) | Error _ ->
     Alcotest.fail "a failed terminal verdict must remain failed");
  let body = ok (read id) in
  (match fst (run ~expect_reads:0 ~chunks:[] (buffered 303 body)) with
   | Ok (Client.Previously_submitted receipt) ->
     Alcotest.(check string) "duplicate keeps its original verdict" "succeeded" (state receipt)
   | Ok (Client.Executed _ | Interrupted _) | Error _ ->
     Alcotest.fail "duplicate did not return its receipt");
  let replace field value =
    match Yojson.Safe.from_string body with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((field, `String value) :: List.remove_assoc field fields))
    | _ -> Alcotest.fail "expected receipt object" in
  List.iter (fun answer ->
    Alcotest.(check bool) "missing, foreign or mismatched receipt stays an error" true
      (Result.is_error (fst (run ~lookup:(fun _ -> answer) ~expect_reads:1 ~chunks:[] disconnected))))
    [Error "workspace offline"; Ok (replace "request_id" (Receipt.id_to_string (Receipt.fresh_id ())));
     Ok (replace "input_sha256" (Agent_core_sha256.hex "other"))];
  List.iter (fun (chunks, reply) ->
    Alcotest.(check bool) "refusal or invalid stream stays an error" true
      (Result.is_error (fst (run ~expect_reads:0 ~chunks reply))))
    [[], buffered 409 ""; [final true], eof; [], Error Masc_http_client.Pool_unavailable])

let () =
  Alcotest.run "workspace sample receipts"
    ["admission", [Alcotest.test_case "concurrent submitters and terminal verdict" `Quick concurrent_admission;
                   Alcotest.test_case "missing and corrupt records" `Quick corrupt_receipt;
                   Alcotest.test_case "old results are cleaned up beside receipts" `Quick results_are_cleaned_up_beside_receipts;
                   Alcotest.test_case "backward-compatible POST identity" `Quick wire_identity;
                   Alcotest.test_case "hosted sample recovery after a lost stream" `Quick interrupted_stream]]
