open Alcotest
open Masc
module Store = Lane_addon_store
module Types = Lane_addon_types
let unwrap = function Ok value -> value | Error message -> fail message
let append_observation store ~instance_id ~seq ~sources output =
  Store.append_observation store ~instance_id ~seq ~sources output
  |> Result.map_error Store.observation_write_error_to_string
let rec remove path =
  if Sys.is_directory path then (Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path)
  else Sys.remove path
let with_store f =
  let root = Filename.temp_dir "lane-query-" "" in
  Fun.protect ~finally:(fun () -> remove root) (fun () -> f root (Store.create ~root))
let instance_id = "test-instance"
let row seq payload : Types.row = {
  id = Printf.sprintf "%s/%d/row" instance_id seq;
  lane_id = instance_id ^ "/source"; kind = Types.Event; title = "retained observation";
  observed_at = float_of_int seq; subject_id = "existing-target";
  clock = None; actor = None; fields = ["payload", `String payload];
  evidence = []; related_ids = [];
}
let source seq detail : Types.coverage = {
  source_id = "msx"; incarnation = "existing-machine";
  cursor = Some (string_of_int seq); complete = true; detail;
}
let append ?(coverage = []) store seq payload =
  unwrap (append_observation store ~instance_id ~seq ~sources:(`List [])
    { rows = [row seq payload]; coverage })
let query store ~expected_seq ~max_bytes ?since ?until ?lane_id ?from_seq () =
  unwrap (Store.query_observations store ~instance_id ~expected_seq ~max_bytes ~since ~until ~lane_id ?from_seq)
let complete output = List.for_all (fun (coverage : Types.coverage) -> coverage.complete) output.Types.coverage
let receipt output = List.find (fun (coverage : Types.coverage) ->
  coverage.source_id = "retained:" ^ instance_id) output.Types.coverage
let check_bound max_bytes output =
  check bool "encoded response fits its declared bound" true
    (String.length (Yojson.Safe.to_string (Types.output_to_json output)) <= max_bytes)
let binding ~seq max_bytes = `Assoc ["observation_seq", `Int seq;
  "package", `Assoc ["resources", `Assoc ["max_reply_bytes", `Int max_bytes]]]
let record root seq = Filename.concat root (Printf.sprintf "observations/%s/%020d.json" (Store.digest instance_id) seq)
let write path text = let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel text)

let bounded_history () = with_store (fun _root store ->
  for seq = 1 to 24 do append store seq (String.make 1000 'x') done;
  let max_bytes = 4096 in
  let output = query store ~expected_seq:24 ~max_bytes () in
  check bool "some history fits" true (output.rows <> []);
  check bool "large history is explicitly partial" false (complete output);
  check_bound max_bytes output;
  let late = query store ~expected_seq:24 ~max_bytes ~since:24. () in
  check int "window selection does not retain earlier bodies" 1 (List.length late.rows);
  check bool "complete filtered scan" true (complete late))
let latest_generation_survives_a_full_history_envelope () = with_store (fun root store ->
  for seq = 1 to 24 do append store seq (String.make 1000 'x') done;
  let max_bytes = 4096 in
  let history = query store ~expected_seq:24 ~max_bytes () in
  check bool "the old prefix scan is already incomplete" false (complete history);
  write (record root 1) "{broken earlier observation";
  let latest = query store ~expected_seq:24 ~max_bytes ~from_seq:24 () in
  check (list string) "the committed generation crosses the full history envelope"
    [(row 24 "").id] (List.map (fun (row : Types.row) -> row.id) latest.rows);
  check bool "an earlier corrupt record cannot veto the committed generation" true (complete latest);
  check (option string) "the receipt names the exact committed range"
    (Some "sequence window 24..24; window [unbounded, unbounded]; rows and source coverage inspected through 24/of:24; no matching row records omitted; all inspected source coverage returned; retained observations readable")
    (receipt latest).detail;
  check_bound max_bytes latest;
  let empty = query store ~expected_seq:0 ~max_bytes ~from_seq:1 () in
  check int "an uncommitted binding has an empty latest generation" 0 (List.length empty.rows);
  check bool "the empty committed range is complete" true (complete empty))
let sequence_range_boundaries () = with_store (fun _root store ->
  List.iter (fun (expected_seq, from_seq) ->
    check bool (Printf.sprintf "range %d..%d is refused" from_seq expected_seq) true
      (Result.is_error (Store.query_observations store ~instance_id ~expected_seq ~from_seq
        ~max_bytes:4096 ~since:None ~until:None ~lane_id:None)))
    [0, 0; 2, 3; -1, 1; 0, 2];
  append store max_int "latest";
  let latest = query store ~expected_seq:max_int ~max_bytes:4096 ~from_seq:max_int () in
  check (list string) "the maximum sequence terminates after its own record"
    [(row max_int "").id] (List.map (fun (row : Types.row) -> row.id) latest.rows);
  check bool "the maximum sequence is complete" true (complete latest))
let covered_history ~count ~detail () = with_store (fun _root store ->
  for seq = 1 to count do append ~coverage:[source seq detail] store seq "observation" done;
  let max_bytes = 4096 in
  let output = query store ~expected_seq:count ~max_bytes ~since:(float_of_int count) () in
  check (list string) "recent matching row survives older source coverage"
    [(row count "").id] (List.map (fun (row : Types.row) -> row.id) output.rows);
  (match output.coverage with
   | first :: _ -> check bool "selected record's source coverage has priority" true (first = source count detail)
   | [] -> fail "selected source coverage is missing");
  let retained = receipt output in
  check (option string) "row scan reaches the binding sequence"
    (Some (Printf.sprintf "scanned:%d/of:%d" count count)) retained.cursor;
  check bool "coverage omission is explicitly partial" false retained.complete;
  check (option string) "receipt distinguishes coverage omission from an incomplete row scan"
    (Some (Printf.sprintf
      "window [%s, unbounded]; rows and source coverage inspected through %d/of:%d; no matching row records omitted; source coverage omitted by byte envelope; retained observations readable"
      (string_of_float (float_of_int count)) count count)) retained.detail;
  check_bound max_bytes output)
let lane_selection_with_covered_history () = with_store (fun _root store ->
  let count = 40 in
  for seq = 1 to count do
    let observed = row seq "observation" in
    let observed = if seq = count then observed else { observed with lane_id = "other/source" } in
    unwrap (append_observation store ~instance_id ~seq ~sources:(`List [])
      { rows = [observed]; coverage = [source seq None] })
  done;
  let max_bytes = 4096 in
  let output = query store ~expected_seq:count ~max_bytes ~lane_id:(row count "").lane_id () in
  check (list string) "another lane's coverage cannot hide the selected lane"
    [(row count "").id] (List.map (fun (row : Types.row) -> row.id) output.rows);
  check bool "selected lane's source remains available" true
    (List.mem (source count None) output.coverage);
  check bool "omitted source coverage is reported" false (receipt output).complete;
  check_bound max_bytes output)
let large_selected_coverage () = with_store (fun _root store ->
  let max_bytes = 4096 in
  let observation detail : Types.output = { rows = [row 1 "selected"]; coverage = [source 1 (Some detail)] } in
  let base_size = String.length (Yojson.Safe.to_string (Types.output_to_json (observation ""))) in
  let original = observation (String.make (max_bytes - base_size) 'x') in
  check int "source output itself respects the package envelope" max_bytes
    (String.length (Yojson.Safe.to_string (Types.output_to_json original)));
  unwrap (append_observation store ~instance_id ~seq:1 ~sources:(`List []) original);
  let unavailable : Types.coverage = { (source 2 (Some "machine unavailable")) with complete = false } in
  unwrap (append_observation store ~instance_id ~seq:2 ~sources:(`List [])
    { rows = []; coverage = [unavailable] });
  let output = query store ~expected_seq:2 ~max_bytes () in
  check (list string) "source coverage cannot displace a fitting selected row"
    [(row 1 "").id] (List.map (fun (row : Types.row) -> row.id) output.rows);
  check bool "oversized coverage does not suppress a later unavailable source" true
    (List.mem unavailable output.coverage);
  check bool "omitted selected coverage is explicit" false (receipt output).complete;
  check_bound max_bytes output)
let missing_record () = with_store (fun root store ->
  append store 1 "one"; append store 2 "two"; append store 3 "three";
  Sys.remove (record root 2);
  let output = query store ~expected_seq:3 ~max_bytes:4096 () in
  check int "readable records retained" 2 (List.length output.rows);
  check bool "missing interval is not complete" false (complete output);
  write (record root 1) "{broken retained observation";
  let corrupt = query store ~expected_seq:3 ~max_bytes:4096 () in
  check (list string) "a corrupt earlier record does not hide later observations"
    [(row 3 "").id] (List.map (fun (row : Types.row) -> row.id) corrupt.rows);
  check bool "corrupt and missing intervals remain partial" false (receipt corrupt).complete;
  Sys.remove (record root 3);
  Sys.remove (record root 1);
  let empty = query store ~expected_seq:3 ~max_bytes:4096 () in
  check bool "the binding sequence exposes missing entire history" false (complete empty))
let coverage_without_rows () = with_store (fun _root store ->
  append store 1 "outside the selected window";
  let source : Types.coverage = { source_id = "msx"; incarnation = "unobserved";
    cursor = None; complete = false; detail = Some "machine unavailable" } in
  unwrap (append_observation store ~instance_id ~seq:2 ~sources:(`List [])
    { rows = []; coverage = [source] });
  let output = query store ~expected_seq:2 ~max_bytes:4096 ~since:3. () in
  check int "unavailable source has no fabricated rows" 0 (List.length output.rows);
  check bool "empty output does not erase missing source coverage" false (complete output);
  check bool "source's reason remains in the query" true
    (List.exists (fun (coverage : Types.coverage) -> coverage = source) output.coverage);
  check bool "retained scan completeness is separate from unavailable source" true (receipt output).complete)
(* The binding replace commits an observation, so a file above the binding's
   sequence is not committed. Binding reads report the binding's own sequence
   and history readers stop there. *)
let uncommitted_records_are_not_read () = with_store (fun _root store ->
  append store 1 "one"; append store 2 "two"; append store 3 "uncommitted";
  unwrap (Store.save_binding store ~instance_id (`Assoc ["instance_id", `String instance_id;
    "observation_seq", `Int 2]));
  let stored = unwrap (Store.bindings store) |> List.find (fun json ->
    Yojson.Safe.Util.(member "instance_id" json |> to_string) = instance_id) in
  check int "a binding read reports the binding's own sequence" 2
    Yojson.Safe.Util.(member "observation_seq" stored |> to_int);
  let output = query store ~expected_seq:2 ~max_bytes:4096 () in
  check (list string) "history stops at the committed sequence"
    [(row 1 "").id; (row 2 "").id] (List.map (fun (row : Types.row) -> row.id) output.rows);
  check (option string) "the receipt names the committed sequence"
    (Some "scanned:2/of:2") (receipt output).cursor;
  check bool "the committed history is complete" true (complete output);
  check int "named records stop at the committed sequence" 2
    (List.length (unwrap (Store.observations store ~instance_id ~through:2))))

(* A caller that needs one instance opens only that instance's binding file:
   a damaged sibling the whole reading reports does not appear, and the file
   itself is classified by the same rules. *)
let single_binding_reading_reads_one_file () = with_store (fun root store ->
  let binding id seq = `Assoc ["instance_id", `String id; "observation_seq", `Int seq] in
  unwrap (Store.save_binding store ~instance_id (binding instance_id 2));
  unwrap (Store.save_binding store ~instance_id:"sibling" (binding "sibling" 1));
  let path id = Filename.concat root (Printf.sprintf "bindings/%s.json" (Store.digest id)) in
  write (path "sibling") "{damaged sibling";
  let whole = unwrap (Store.read_bindings store) in
  check int "the whole reading reports the damaged sibling" 1 (List.length whole.unreadable);
  let single = unwrap (Store.read_binding store ~instance_id) in
  check int "the single reading returns its own binding" 1 (List.length single.readable);
  check int "the single reading never opens the sibling" 0 (List.length single.unreadable);
  let absent = unwrap (Store.read_binding store ~instance_id:"absent") in
  check bool "an absent binding is an empty reading" true (absent.readable = [] && absent.unreadable = []);
  write (path instance_id) "{damaged own binding";
  let damaged = unwrap (Store.read_binding store ~instance_id) in
  check int "a damaged binding is unreadable, not absent" 1 (List.length damaged.unreadable))

let targeted_evidence () = with_store (fun root store ->
  append store 1 "unrelated"; append store 2 "selected";
  write (record root 1) "{broken unrelated observation";
  let frozen = Store.freeze store ~instance_id ~binding:(binding ~seq:2 4096)
    ~row_ids:[(row 2 "").id] in
  check bool "selected evidence does not scan corrupt unrelated history" true (Result.is_ok frozen);
  let receipt = unwrap frozen in
  check string "receipt identifies the exact selected owner" instance_id
    (Yojson.Safe.Util.member "instance_id" receipt |> Yojson.Safe.Util.to_string);
  check (list string) "receipt keeps the exact validated selected rows" [(row 2 "").id]
    (Yojson.Safe.Util.member "row_ids" receipt |> Yojson.Safe.Util.to_list
     |> List.map Yojson.Safe.Util.to_string);
  check bool "different instance rejected" true
    (Result.is_error (Store.freeze store ~instance_id ~binding:(binding ~seq:2 4096) ~row_ids:["other/2/row"]));
  check bool "evidence envelope enforced" true
    (Result.is_error (Store.freeze store ~instance_id ~binding:(binding ~seq:2 64) ~row_ids:[(row 2 "").id]));
  check bool "a row above the binding is not evidence" true
    (Result.is_error (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096) ~row_ids:[(row 2 "").id])))
let separate_source_and_output_envelopes () = with_store (fun root store ->
  let max_bytes = 4096 in
  let sources = `List [`String (String.make 3000 's')] in
  let output : Types.output = { rows = [row 1 (String.make 3000 'o')]; coverage = [] } in
  unwrap (append_observation store ~instance_id ~seq:1 ~sources output);
  let original = In_channel.with_open_bin (record root 1) In_channel.input_all in
  check bool "valid record exceeds one component envelope" true (String.length original > max_bytes);
  let queried = query store ~expected_seq:1 ~max_bytes () in
  check int "both bounded components remain queryable" 1 (List.length queried.rows);
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 max_bytes) ~row_ids:[(row 1 "").id]) in
  let open Yojson.Safe.Util in
  let bundle_path = frozen |> member "evidence" |> member "path" |> to_string in
  let bundle = In_channel.with_open_bin bundle_path In_channel.input_all |> Yojson.Safe.from_string in
  let retained = bundle |> member "observations" |> to_list |> List.hd in
  Sys.remove (record root 1);
  let retained_bytes = In_channel.with_open_bin (retained |> member "path" |> to_string) In_channel.input_all in
  check string "exact record bytes survive original history deletion" original retained_bytes;
  check string "retained record digest matches" (Store.digest original) (retained |> member "sha256" |> to_string))

let artifact_of_json json = match Tool_output.normalized_artifact_ref_of_json json with
  | Tool_output.Decoded_normalized_artifact_ref reference -> reference
  | _ -> fail "expected a normalized artifact reference"
let read_as_keeper ~base_path (reference : Tool_output.artifact_ref) =
  let _, page = Keeper_artifact_read.handle_with_page ~base_path
    ~args:(`Assoc ["sha256", `String reference.sha256]) in
  match page with
  | None -> fail "Keeper could not read published evidence"
  | Some page ->
      check bool "fixture fits one reader page" true page.eof;
      check bool "fixture preserves UTF-8 bytes" true (page.encoding = Keeper_artifact_read.Utf_8);
      check string "reader content keeps its SHA-256" reference.sha256 (Store.digest page.content);
      page.content
let retained_json (reference : Types.evidence) = `Assoc [
  "uri", `String reference.uri;
  "sha256", Option.fold ~none:`Null ~some:(fun value -> `String value) reference.sha256]
let published_evidence_is_readable_by_keeper () = with_store (fun root store ->
  let open Yojson.Safe.Util in
  let external_bytes = "external reference must not become an artifact" in
  let external_path = Filename.concat root "unselected-file" in
  write external_path external_bytes;
  (* The copied source body is opaque even when its JSON contains another
     apparent reference. Only the record's retained references are followed. *)
  let source_bytes = " \n{\"uri\":\"lane-evidence:" ^ String.make 64 'a'
    ^ "\",\"sha256\":\"" ^ String.make 64 'a' ^ "\",\"value\": 17}\n" in
  let source = unwrap (Store.write_blob store source_bytes) in
  let sources = `List [`Assoc ["snapshot_evidence", retained_json source;
    "external", `Assoc ["uri", `String ("file://" ^ external_path);
      "path", `String external_path; "sha256", `String (Store.digest external_bytes)]]] in
  unwrap (append_observation store ~instance_id ~seq:1 ~sources
    { rows = [row 1 "separate assertion"]; coverage = [] });
  let record_bytes = In_channel.with_open_bin (record root 1) In_channel.input_all in
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096) ~row_ids:[(row 1 "").id]) in
  let bundle_bytes = frozen |> member "evidence" |> member "path" |> to_string
    |> fun path -> In_channel.with_open_bin path In_channel.input_all in
  let published = unwrap (Store.publish_for_keeper ~base_path:root store frozen) in
  List.iter (fun key -> check bool ("publication retains " ^ key) true
    (Yojson.Safe.Util.member key published = Yojson.Safe.Util.member key frozen)) ["instance_id";"row_ids"];
  let root_reference = artifact_of_json (published |> member "keeper_artifact") in
  let prompt = published |> member "message" |> to_string in
  check string "delivery contains exactly the retention marker"
    (Tool_output.encode_for_agent_core (Tool_output.Stored root_reference)) prompt;
  (match Tool_output.decode_from_agent_core prompt with
   | Tool_output.Decoded reference -> check string "retention recognizes root" root_reference.sha256 reference.sha256
   | _ -> fail "delivered prompt is not a retention root");
  check string "typed manifest enables child retention" Tool_output.artifact_manifest_mime root_reference.mime;
  remove (Filename.concat root "evidence");
  remove (Filename.concat root "observations");
  let manifest = read_as_keeper ~base_path:root root_reference |> Yojson.Safe.from_string in
  (match Tool_output.artifact_manifest_of_json manifest with
   | Tool_output.Decoded_artifact_manifest { structured_content; artifact_refs; _ } ->
       check int "manifest retains bundle, record, and original source" 3 (List.length artifact_refs);
       check (list string) "manifest names addresses and repeats no body text" ["";"";""]
         (List.map (fun (reference : Tool_output.artifact_ref) -> reference.preview) artifact_refs);
       let original_bundle = artifact_of_json (structured_content |> member "bundle") in
       check string "original bundle is readable after Lane files disappear" bundle_bytes
         (read_as_keeper ~base_path:root original_bundle);
       List.iter (fun original ->
         let reference = List.find (fun (reference : Tool_output.artifact_ref) ->
           reference.sha256 = Store.digest original) artifact_refs in
         check string "selected raw bytes cross the Keeper boundary unchanged" original
           (read_as_keeper ~base_path:root reference)) [record_bytes; source_bytes]
   | _ -> fail "invalid published artifact manifest");
  check bool "external URI was never imported" false
    (List.mem (Store.digest external_bytes) (Tool_blob_store.list_all (Tool_blob_store.create ~base_path:root))))
(* RFC "The DOS and MSX viewers play the sound each move made" §6: a Keeper
   is given no sound. A record that names a machine's WAV crosses with its
   other retained sources; the WAV itself stays in the Lane store. *)
let a_keeper_is_given_no_machine_sound () = with_store (fun root store ->
  let open Yojson.Safe.Util in
  let wav =
    let data = "\000\032\000\224" in
    let b = Buffer.create 48 in
    let add32 n = Buffer.add_int32_le b (Int32.of_int n) and add16 n = Buffer.add_uint16_le b n in
    Buffer.add_string b "RIFF"; add32 (36 + String.length data); Buffer.add_string b "WAVEfmt ";
    add32 16; add16 1; add16 1; add32 49716; add32 (49716 * 2); add16 2; add16 16;
    Buffer.add_string b "data"; add32 (String.length data); Buffer.add_string b data;
    Buffer.contents b in
  let sound = unwrap (Store.write_wav_blob store wav) in
  let screen = unwrap (Store.write_blob store "{\"screen\":1}") in
  unwrap (append_observation store ~instance_id ~seq:1
    ~sources:(`List [retained_json screen; retained_json sound]) { rows = [row 1 "machine"]; coverage = [] });
  let record_bytes = In_channel.with_open_bin (record root 1) In_channel.input_all in
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096) ~row_ids:[(row 1 "").id]) in
  let published = unwrap (Store.publish_for_keeper ~base_path:root store frozen) in
  let manifest = read_as_keeper ~base_path:root (artifact_of_json (published |> member "keeper_artifact"))
    |> Yojson.Safe.from_string in
  match Tool_output.artifact_manifest_of_json manifest with
  | Tool_output.Decoded_artifact_manifest { structured_content; artifact_refs; _ } ->
      let lane_uris = structured_content |> member "artifacts" |> to_list
        |> List.map (fun entry -> entry |> member "lane_uri" |> to_string) in
      check bool "the record that names the sound crosses" true
        (List.exists (fun (reference : Tool_output.artifact_ref) ->
           reference.sha256 = Store.digest record_bytes) artifact_refs);
      check bool "its other source crosses" true (List.mem screen.uri lane_uris);
      check bool "the WAV does not" false (List.mem sound.uri lane_uris);
      check bool "nor do its bytes reach the Keeper store" false
        (List.mem (Store.digest wav) (Tool_blob_store.list_all (Tool_blob_store.create ~base_path:root)))
  | _ -> fail "invalid published artifact manifest")
let corrupted_source_is_not_delivered () = with_store (fun root store ->
  let source = unwrap (Store.write_blob store "original source bytes") in
  unwrap (append_observation store ~instance_id ~seq:1
    ~sources:(`List [retained_json source]) { rows = [row 1 "assertion"]; coverage = [] });
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096) ~row_ids:[(row 1 "").id]) in
  let hash = Option.get source.sha256 in
  write (Filename.concat root ("evidence/" ^ hash ^ ".json")) "changed bytes";
  check bool "corrupt raw source prevents publication" true
    (Result.is_error (Store.publish_for_keeper ~base_path:root store frozen)))
let retained_sequences_grow_only_with_new_records () = with_store (fun root store ->
  let encoded = ref 0 and entries = ref [] and snapshots = ref [] in
  let encode entry = incr encoded;
    Yojson.Safe.to_string (`Assoc ["value", `String (Printf.sprintf "%04d" entry ^ String.make 256 'x')]) ^ "\n" in
  for count = 1 to 128 do
    entries := count :: !entries;
    let snapshot = unwrap (Store.retain_jsonl store ~history:"machine-A" ~entry_count:count
      ~newest_first:!entries ~encode) in
    snapshots := snapshot :: !snapshots;
    check int "only the newly appended record was encoded" count !encoded;
    let unchanged = unwrap (Store.retain_jsonl store ~history:"machine-A" ~entry_count:count
      ~newest_first:!entries ~encode:(fun _ -> fail "unchanged cursor encoded history")) in
    check bool "unchanged capture reuses its root" true (snapshot = unchanged)
  done;
  let newest = List.hd !snapshots and oldest = List.hd (List.rev !snapshots) in
  let node_size snapshot = String.length (unwrap (Store.read_blob store snapshot.Store.reference)) in
  check int "node growth is only the count's decimal width" 2 (node_size newest - node_size oldest);
  check int "one immutable node per input plus the empty root" 129
    (Array.length (Sys.readdir (Filename.concat root "sequences")));
  let late = unwrap (Store.retain_jsonl store ~history:"machine-A" ~entry_count:1
    ~newest_first:[1] ~encode:(fun _ -> fail "late capture encoded history")) in
  check bool "out-of-order capture gets its original prefix" true (late = oldest);
  let restored = unwrap (Store.retain_jsonl store ~history:"machine-B" ~entry_count:128
    ~newest_first:!entries ~encode) in
  check bool "restored saved inputs share content, not machine incarnation" true (restored = newest);
  check int "restore does not duplicate already retained nodes" 129
    (Array.length (Sys.readdir (Filename.concat root "sequences")));
  let cold = Store.create ~root in
  let expected = List.rev !entries |> List.map encode |> String.concat "" in
  check string "all records survive a cold reader" expected (unwrap (Store.read_jsonl cold newest.reference)))

let sequence_graph_is_published_and_rejects_nonlocal_or_broken_links () = with_store (fun root store ->
  let snapshot = unwrap (Store.retain_jsonl store ~history:"captured" ~entry_count:2
    ~newest_first:["second\n"; "first\n"] ~encode:Fun.id) in
  unwrap (append_observation store ~instance_id ~seq:1
    ~sources:(`List [`Assoc ["evidence", `List [retained_json snapshot.reference]]])
    {rows=[row 1 "ledger"];coverage=[]});
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096)
    ~row_ids:[(row 1 "").id]) in
  let delivered = unwrap (Store.publish_for_keeper ~base_path:root store frozen) in
  let manifest = read_as_keeper ~base_path:root
      (artifact_of_json (Yojson.Safe.Util.member "keeper_artifact" delivered))
      |> Yojson.Safe.from_string in
  let artifacts = match Tool_output.artifact_manifest_of_json manifest with
    | Tool_output.Decoded_artifact_manifest {structured_content; _} ->
        structured_content |> Yojson.Safe.Util.member "artifacts" |> Yojson.Safe.Util.to_list
    | _ -> fail "invalid published artifact manifest" in
  let rec read count reference acc =
    let artifact = List.find (fun value ->
      Yojson.Safe.Util.member "lane_uri" value = `String reference.Types.uri) artifacts
      |> Yojson.Safe.Util.member "artifact" |> artifact_of_json in
    let node = read_as_keeper ~base_path:root artifact |> Yojson.Safe.from_string in
    check int "published predecessor count" count
      (Yojson.Safe.Util.member "entry_count" node |> Yojson.Safe.Util.to_int);
    if count = 0 then String.concat "" acc
    else let previous = unwrap (Types.evidence_of_json (Yojson.Safe.Util.member "previous" node)) in
      read (count - 1) previous
        ((Yojson.Safe.Util.member "record" node |> Yojson.Safe.Util.to_string) :: acc) in
  check string "Keeper artifact reads recover the complete history" "first\nsecond\n"
    (read 2 snapshot.reference []);
  let opaque = unwrap (Store.write_blob store
      {|{"schema":"masc.lane-jsonl-sequence.v1","entry_count":1,"previous":{"uri":"file:///must-not-read","sha256":null},"record":"untrusted"}|}) in
  check bool "ordinary source JSON never becomes a host-owned sequence" true
    (Result.is_error (Store.read_jsonl store opaque));
  let forge fields =
    let bytes = Yojson.Safe.to_string (`Assoc fields) in
    let hash = Store.digest bytes in
    write (Filename.concat root ("sequences/" ^ hash ^ ".json")) bytes;
    {Types.uri="lane-sequence:" ^ hash; sha256=Some hash} in
  let fields count previous = ["schema", `String "masc.lane-jsonl-sequence.v1";
    "entry_count", `Int count; "previous", previous; "record", `String "forged\n"] in
  let nonlocal = forge (fields 1 (`Assoc ["uri", `String "file:///must-not-read"; "sha256", `Null])) in
  check bool "host sequence rejects nonlocal predecessor" true
    (Result.is_error (Store.read_jsonl store nonlocal));
  let increasing = forge (fields 1 (retained_json snapshot.reference)) in
  check bool "count must strictly decrease, including cyclic graph attempts" true
    (Result.is_error (Store.read_jsonl store increasing));
  let unknown = forge (("schema", `String "unknown") :: List.remove_assoc "schema"
    (fields 3 (retained_json snapshot.reference))) in
  check bool "unknown sequence schema is rejected" true
    (Result.is_error (Store.read_jsonl store unknown));
  let corrupt = forge (fields 3 (retained_json snapshot.reference)) in
  write (Filename.concat root ("sequences/" ^ Option.get corrupt.sha256 ^ ".json")) "changed";
  check bool "corrupt sequence bytes are rejected" true
    (Result.is_error (Store.read_jsonl store corrupt));
  unwrap (append_observation store ~instance_id ~seq:2
    ~sources:(`Assoc ["arbitrary_plugin_field", retained_json corrupt])
    {rows=[row 2 "untrusted field"];coverage=[]});
  let opaque_frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:2 4096)
    ~row_ids:[(row 2 "").id]) in
  ignore (unwrap (Store.publish_for_keeper ~base_path:root store opaque_frozen));
  unwrap (append_observation store ~instance_id ~seq:3
    ~sources:(`Assoc ["evidence", `List [retained_json corrupt]])
    {rows=[row 3 "unrelated corrupt sequence"];coverage=[]});
  let healthy_frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:3 4096)
    ~row_ids:[(row 1 "").id]) in
  ignore (unwrap (Store.publish_for_keeper ~base_path:root store healthy_frozen));
  check bool "selecting the corrupt sequence still refuses complete evidence" true
    (Result.is_error (Store.freeze store ~instance_id ~binding:(binding ~seq:3 4096)
      ~row_ids:[(row 3 "").id]));
  let head = unwrap (Store.read_blob store snapshot.reference) |> Yojson.Safe.from_string in
  let previous = unwrap (Types.evidence_of_json (Yojson.Safe.Util.member "previous" head)) in
  Sys.remove (Filename.concat root ("sequences/" ^ Option.get previous.sha256 ^ ".json"));
  check bool "missing ancestor refuses complete history" true
    (Result.is_error (Store.read_jsonl store snapshot.reference));
  check bool "missing ancestor refuses publication of a frozen root" true
    (Result.is_error (Store.publish_for_keeper ~base_path:root store frozen));
  check bool "missing ancestor refuses a new freeze" true
    (Result.is_error (Store.freeze store ~instance_id ~binding:(binding ~seq:3 4096) ~row_ids:[(row 1 "").id])))

let original_evidence_addresses_cross_feed_boundaries () = with_store (fun _root store ->
  List.iter (fun (length, expected) ->
    let original = String.init length (fun index -> Char.chr (index mod 251)) in
    let reference = unwrap (Store.write_blob store original) in
    check (option string) "standard SHA-256 address is preserved" (Some expected) reference.sha256;
    check string "complete retained bytes remain readable" original
      (unwrap (Store.read_blob store reference)))
    [0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
     65535, "dda402a2c028f0cbbdbc5c6ebae965eed9c75f71236e7022b0386d3455d5ae2f";
     65536, "4b640d85ab3ba30fd02c9fc9db4a8928f416322ad27022ea58a65aaee68a4df2";
     131089, "1ec3437cee3cccf3647e130524ade52848571960a3340ae33573beef17d330b3"])

let () = run "bounded Lane history" ["queries", [
  test_case "original evidence addresses survive internal hash feeds" `Quick
    original_evidence_addresses_cross_feed_boundaries;
  test_case "captured histories retain only new records" `Quick retained_sequences_grow_only_with_new_records;
  test_case "typed sequence graph crosses Keeper evidence boundary intact" `Quick
    sequence_graph_is_published_and_rejects_nonlocal_or_broken_links;
  test_case "history growth and explicit window" `Quick bounded_history;
  test_case "latest generation survives a full history envelope" `Quick latest_generation_survives_a_full_history_envelope;
  test_case "sequence range boundaries terminate" `Quick sequence_range_boundaries;
  test_case "recent window crosses a long covered history" `Quick (covered_history ~count:40 ~detail:None);
  test_case "selected coverage precedes deferred coverage within one reply" `Quick
    (covered_history ~count:3 ~detail:(Some (String.make 1100 'x')));
  test_case "lane selection crosses unrelated source coverage" `Quick lane_selection_with_covered_history;
  test_case "large coverage preserves fitting rows and later diagnostics" `Quick large_selected_coverage;
  test_case "missing persisted intervals" `Quick missing_record;
  test_case "source absence survives a query with no rows" `Quick coverage_without_rows;
  test_case "uncommitted records are not read" `Quick uncommitted_records_are_not_read;
  test_case "a single binding reading reads one file" `Quick single_binding_reading_reads_one_file;
  test_case "targeted bounded evidence" `Quick targeted_evidence;
  test_case "separate ingress and egress envelopes remain preservable" `Quick separate_source_and_output_envelopes;
  test_case "selected evidence crosses the existing Keeper artifact boundary" `Quick published_evidence_is_readable_by_keeper;
  test_case "changed source bytes prevent publication" `Quick corrupted_source_is_not_delivered;
  test_case "a Keeper is given no machine sound" `Quick a_keeper_is_given_no_machine_sound]]
