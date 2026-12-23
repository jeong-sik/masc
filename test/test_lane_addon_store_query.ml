open Alcotest
open Masc
module Store = Lane_addon_store
module Types = Lane_addon_types
let unwrap = function Ok value -> value | Error message -> fail message
let append_observation store ~instance_id ~seq ~sources output =
  Store.append_observation store ~instance_id ~seq ~sources output
  |> Result.map_error Store.observation_write_error_to_string
let rec remove path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
    Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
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
let query store ~expected_seq ~max_bytes ?since ?until ?lane_id () =
  unwrap (Store.query_observations store ~instance_id ~expected_seq ~max_bytes ~since ~until ~lane_id)
let complete output = List.for_all (fun (coverage : Types.coverage) -> coverage.complete) output.Types.coverage
let receipt output = List.find (fun (coverage : Types.coverage) ->
  coverage.source_id = "retained:" ^ instance_id) output.Types.coverage
let check_bound max_bytes output =
  check bool "encoded response fits its declared bound" true
    (String.length (Yojson.Safe.to_string (Types.output_to_json output)) <= max_bytes)
let binding ~seq max_bytes = `Assoc ["observation_seq", `Int seq;
  "package", `Assoc ["resources", `Assoc ["max_reply_bytes", `Int max_bytes]]]
let record root seq = Filename.concat root (Printf.sprintf "observations/%s/%020d.json" (Agent_core_sha256.hex instance_id) seq)
let write path text =
  let rec mkdir_p dir =
    if dir = "" || dir = Filename.dirname dir then ()
    else if not (Sys.file_exists dir) then (
      mkdir_p (Filename.dirname dir);
      try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  mkdir_p (Filename.dirname path);
  let channel = open_out_bin path in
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
  let path id = Filename.concat root (Printf.sprintf "bindings/%s.json" (Agent_core_sha256.hex id)) in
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

(* The same value, not an equal one: an unchanged file was not parsed again. *)
let same_values left right =
  List.length left = List.length right && List.for_all2 (fun a b -> a == b) left right
let unchanged_bindings_are_not_parsed_again () = with_store (fun root store ->
  let path id = Filename.concat root (Printf.sprintf "bindings/%s.json" (Agent_core_sha256.hex id)) in
  let bytes id seq = Printf.sprintf {|{"instance_id":"%s","observation_seq":%d}|} id seq in
  (* More than the 256 entries a cache holds by default. *)
  let ids = List.init 300 (Printf.sprintf "binding-%d") in
  List.iter (fun id -> write (path id) (bytes id 1)) ids;
  let reading () = (unwrap (Store.read_bindings store)).readable in
  let inventory () = List.map snd (Store.binding_inventory ~root).records in
  let first = reading () and first_inventory = inventory () in
  check int "every binding is read" 300 (List.length first);
  check int "the inventory reads every binding" 300 (List.length first_inventory);
  check bool "the reading takes the values it has" true (same_values first (reading ()));
  check bool "the inventory takes the values it has" true (same_values first_inventory (inventory ()));
  let changed = List.hd ids in
  unwrap (Store.save_binding store ~instance_id:changed (Yojson.Safe.from_string (bytes changed 2)));
  let sequences values = List.filter (fun json ->
    Yojson.Safe.Util.member "observation_seq" json = `Int 2) values |> List.length in
  check int "a replaced binding is read again" 1 (sequences (reading ()));
  check int "the inventory reads the replaced binding again" 1 (sequences (inventory ()));
  write (path changed) "{damaged";
  check int "a binding damaged later is reported" 1
    (List.length (unwrap (Store.read_bindings store)).unreadable);
  check int "the inventory reports it too" 1 (List.length (Store.binding_inventory ~root).issues);
  Unix.unlink (path changed);
  check int "a removed binding is absent" 299 (List.length (reading ()));
  check int "the inventory drops it" 299 (List.length (inventory ())))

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
  check string "retained record digest matches" (Agent_core_sha256.hex original) (retained |> member "sha256" |> to_string))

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
      check string "reader content keeps its SHA-256" reference.sha256 (Agent_core_sha256.hex page.content);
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
      "path", `String external_path; "sha256", `String (Agent_core_sha256.hex external_bytes)]]] in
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
           reference.sha256 = Agent_core_sha256.hex original) artifact_refs in
         check string "selected raw bytes cross the Keeper boundary unchanged" original
           (read_as_keeper ~base_path:root reference)) [record_bytes; source_bytes]
   | _ -> fail "invalid published artifact manifest");
  check bool "external URI was never imported" false
    (List.mem (Agent_core_sha256.hex external_bytes) (Tool_blob_store.list_all (Tool_blob_store.create ~base_path:root))))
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
           reference.sha256 = Agent_core_sha256.hex record_bytes) artifact_refs);
      check bool "its other source crosses" true (List.mem screen.uri lane_uris);
      check bool "the WAV does not" false (List.mem sound.uri lane_uris);
      check bool "nor do its bytes reach the Keeper store" false
        (List.mem (Agent_core_sha256.hex wav) (Tool_blob_store.list_all (Tool_blob_store.create ~base_path:root)))
  | _ -> fail "invalid published artifact manifest")
let corrupted_source_is_not_delivered () = with_store (fun root store ->
  let source = unwrap (Store.write_blob store "original source bytes") in
  unwrap (append_observation store ~instance_id ~seq:1
    ~sources:(`List [retained_json source]) { rows = [row 1 "assertion"]; coverage = [] });
  let frozen = unwrap (Store.freeze store ~instance_id ~binding:(binding ~seq:1 4096) ~row_ids:[(row 1 "").id]) in
  let hash = Option.get source.sha256 in
  write (Filename.concat root ("evidence/" ^ String.sub hash 0 2 ^ "/" ^ hash ^ ".json")) "changed bytes";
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
  let count_files dir =
    let rec walk acc path =
      Array.fold_left (fun acc entry ->
        let full = Filename.concat path entry in
        if Sys.is_directory full then walk acc full else acc + 1)
        acc (Sys.readdir path)
    in
    walk 0 dir
  in
  check int "one immutable node per input plus the empty root" 129
    (count_files (Filename.concat root "sequences"));
  let late = unwrap (Store.retain_jsonl store ~history:"machine-A" ~entry_count:1
    ~newest_first:[1] ~encode:(fun _ -> fail "late capture encoded history")) in
  check bool "out-of-order capture gets its original prefix" true (late = oldest);
  let restored = unwrap (Store.retain_jsonl store ~history:"machine-B" ~entry_count:128
    ~newest_first:!entries ~encode) in
  check bool "restored saved inputs share content, not machine incarnation" true (restored = newest);
  check int "restore does not duplicate already retained nodes" 129
    (count_files (Filename.concat root "sequences"));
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
    let hash = Agent_core_sha256.hex bytes in
    write (Filename.concat root ("sequences/" ^ String.sub hash 0 2 ^ "/" ^ hash ^ ".json")) bytes;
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
  let chash = Option.get corrupt.sha256 in
  write (Filename.concat root ("sequences/" ^ String.sub chash 0 2 ^ "/" ^ chash ^ ".json")) "changed";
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
  let phash = Option.get previous.sha256 in
  Sys.remove (Filename.concat root ("sequences/" ^ String.sub phash 0 2 ^ "/" ^ phash ^ ".json"));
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

let shard_file root dir hash ext =
  Filename.concat root (dir ^ "/" ^ String.sub hash 0 2 ^ "/" ^ hash ^ ext)
let flat_file root dir hash ext =
  Filename.concat root (dir ^ "/" ^ hash ^ ext)
let demote_to_flat root dir hash ext =
  let src = shard_file root dir hash ext in
  let dst = flat_file root dir hash ext in
  Unix.rename src dst;
  let shard_dir = Filename.dirname src in
  (try Unix.rmdir shard_dir with Unix.Unix_error (Unix.ENOTEMPTY, _, _) -> ())
let is_missing path =
  match Unix.lstat path with
  | _ -> false
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
let is_regular path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_REG -> true
  | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
  | exception Unix.Unix_error _ -> false
let is_symlink path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_LNK -> true
  | Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> false
  | exception Unix.Unix_error _ -> false
let minimal_wav () =
  let data = "\000\032\000\224" in
  let b = Buffer.create 48 in
  let add32 n = Buffer.add_int32_le b (Int32.of_int n)
  and add16 n = Buffer.add_uint16_le b n in
  Buffer.add_string b "RIFF"; add32 (36 + String.length data); Buffer.add_string b "WAVEfmt ";
  add32 16; add16 1; add16 1; add32 49716; add32 (49716 * 2); add16 2; add16 16;
  Buffer.add_string b "data"; add32 (String.length data); Buffer.add_string b data;
  Buffer.contents b

let flat_retained_files_promote_on_access () = with_store (fun root store ->
  let json_bytes = "{\"kind\":\"flat-json\"}" in
  let json_ref = unwrap (Store.write_blob store json_bytes) in
  let json_hash = Option.get json_ref.sha256 in
  demote_to_flat root "evidence" json_hash ".json";
  check bool "flat json staged" true (is_regular (flat_file root "evidence" json_hash ".json"));
  check bool "shard json absent before read" true (is_missing (shard_file root "evidence" json_hash ".json"));
  check string "read_blob promotes and returns flat json" json_bytes
    (unwrap (Store.read_blob store json_ref));
  check bool "flat json removed after promotion" true (is_missing (flat_file root "evidence" json_hash ".json"));
  check bool "shard json present after promotion" true (is_regular (shard_file root "evidence" json_hash ".json"));

  let slice_bytes = "{\"kind\":\"flat-slice\"}" in
  let slice_ref = unwrap (Store.write_blob store slice_bytes) in
  let slice_hash = Option.get slice_ref.sha256 in
  demote_to_flat root "evidence" slice_hash ".json";
  let first = unwrap (Store.read_blob_slice store slice_ref ~offset:1 ~max_bytes:6) in
  check string "read_blob_slice promotes and reads slice" (String.sub slice_bytes 1 6) first.content;
  check bool "flat slice removed after promotion" true (is_missing (flat_file root "evidence" slice_hash ".json"));
  check bool "shard slice present after promotion" true (is_regular (shard_file root "evidence" slice_hash ".json"));
  let second = unwrap (Store.read_blob_slice ~snapshot:first.snapshot store slice_ref ~offset:7 ~max_bytes:4) in
  check string "follow-up slice succeeds with captured snapshot" (String.sub slice_bytes 7 4) second.content;

  let png_bytes = unwrap (Rgb_png.encode ~width:1 ~height:1 ~rgb:"\255\000\000") in
  let png_ref = unwrap (Store.write_png_blob store png_bytes) in
  let png_hash = Option.get png_ref.sha256 in
  demote_to_flat root "evidence" png_hash ".png";
  check string "read_png_blob promotes and returns flat png" png_bytes
    (unwrap (Store.read_png_blob store png_ref));
  check bool "flat png removed after promotion" true (is_missing (flat_file root "evidence" png_hash ".png"));
  check bool "shard png present after promotion" true (is_regular (shard_file root "evidence" png_hash ".png"));

  let wav_bytes = minimal_wav () in
  let wav_ref = unwrap (Store.write_wav_blob store wav_bytes) in
  let wav_hash = Option.get wav_ref.sha256 in
  demote_to_flat root "evidence" wav_hash ".wav";
  check string "read_wav_blob promotes and returns flat wav" wav_bytes
    (unwrap (Store.read_wav_blob store wav_ref));
  check bool "flat wav removed after promotion" true (is_missing (flat_file root "evidence" wav_hash ".wav"));
  check bool "shard wav present after promotion" true (is_regular (shard_file root "evidence" wav_hash ".wav"));

  let snapshot = unwrap (Store.retain_jsonl store ~history:"flat-seq" ~entry_count:1
    ~newest_first:["entry-1\n"] ~encode:Fun.id) in
  let seq_hash = Option.get snapshot.reference.sha256 in
  let head_json = unwrap (Store.read_blob store snapshot.reference) |> Yojson.Safe.from_string in
  let empty_ref = unwrap (Types.evidence_of_json (Yojson.Safe.Util.member "previous" head_json)) in
  let empty_hash = Option.get empty_ref.sha256 in
  demote_to_flat root "sequences" seq_hash ".json";
  demote_to_flat root "sequences" empty_hash ".json";
  let cold = Store.create ~root in
  check string "read_jsonl promotes all flat sequence nodes" "entry-1\n"
    (unwrap (Store.read_jsonl cold snapshot.reference));
  List.iter (fun hash ->
    check bool "flat sequence node removed" true (is_missing (flat_file root "sequences" hash ".json"));
    check bool "shard sequence node present" true (is_regular (shard_file root "sequences" hash ".json")))
    [seq_hash; empty_hash];

  let re_snapshot = unwrap (Store.retain_jsonl store ~history:"flat-seq-write" ~entry_count:1
    ~newest_first:["entry-2\n"] ~encode:Fun.id) in
  let re_head = unwrap (Store.read_blob store re_snapshot.reference) |> Yojson.Safe.from_string in
  let re_empty = unwrap (Types.evidence_of_json (Yojson.Safe.Util.member "previous" re_head)) in
  let re_empty_hash = Option.get re_empty.sha256 in
  demote_to_flat root "sequences" re_empty_hash ".json";
  let cold_write = Store.create ~root in
  let _ = unwrap (Store.retain_jsonl cold_write ~history:"flat-seq-write-2" ~entry_count:0
    ~newest_first:[] ~encode:Fun.id) in
  check bool "write_sequence_node promotes existing valid flat empty node" true
    (is_missing (flat_file root "sequences" re_empty_hash ".json"));
  check bool "write_sequence_node keeps sharded empty node" true
    (is_regular (shard_file root "sequences" re_empty_hash ".json")))

let duplicate_flat_and_sharded_files_deduplicate_idempotently () = with_store (fun root store ->
  let bytes = "{\"kind\":\"dup\"}" in
  let reference = unwrap (Store.write_blob store bytes) in
  let hash = Option.get reference.sha256 in
  let dup_flat = flat_file root "evidence" hash ".json" in
  let dup_shard = shard_file root "evidence" hash ".json" in
  write dup_flat bytes;
  let snapshot = unwrap (Store.retain_jsonl store ~history:"dup-seq" ~entry_count:1
    ~newest_first:["dup\n"] ~encode:Fun.id) in
  let seq_hash = Option.get snapshot.reference.sha256 in
  let seq_shard = shard_file root "sequences" seq_hash ".json" in
  let seq_flat = flat_file root "sequences" seq_hash ".json" in
  write seq_flat (In_channel.with_open_bin seq_shard In_channel.input_all);
  check int "migrate deduplicates both matching flat copies" 2
    (unwrap (Store.migrate_flat_retained_files store));
  check bool "duplicate flat blob unlinked" true (is_missing dup_flat);
  check bool "sharded blob retained" true (is_regular dup_shard);
  check bool "duplicate flat sequence unlinked" true (is_missing seq_flat);
  check bool "sharded sequence retained" true (is_regular seq_shard);
  check string "blob readable after deduplication" bytes (unwrap (Store.read_blob store reference));
  check string "sequence readable after deduplication" "dup\n"
    (unwrap (Store.read_jsonl store snapshot.reference));
  check int "second migrate is idempotent" 0 (unwrap (Store.migrate_flat_retained_files store)))

let corrupt_and_symlink_flat_files_fail_closed () = with_store (fun root store ->
  let good_bytes = "{\"kind\":\"expected\"}" in
  let good_ref = Store.blob_reference good_bytes in
  let good_hash = Option.get good_ref.sha256 in
  let corrupt_flat = flat_file root "evidence" good_hash ".json" in
  let corrupt_shard = shard_file root "evidence" good_hash ".json" in
  write corrupt_flat "{\"kind\":\"corrupted\"}";
  check bool "read_blob rejects corrupt flat file" true
    (Result.is_error (Store.read_blob store good_ref));
  check bool "migrate rejects corrupt flat file" true
    (Result.is_error (Store.migrate_flat_retained_files store));
  check bool "corrupt flat file not promoted into shard" true (is_missing corrupt_shard);
  check bool "corrupt flat file does not create shard dir" true
    (is_missing (Filename.dirname corrupt_shard));
  Sys.remove corrupt_flat;

  let seq_bytes = "{\"schema\":\"masc.lane-jsonl-sequence.v1\",\"entry_count\":0,\"previous\":null,\"record\":null}" in
  let seq_hash = Agent_core_sha256.hex seq_bytes in
  let seq_ref = { Types.uri = "lane-sequence:" ^ seq_hash; sha256 = Some seq_hash } in
  let corrupt_seq_flat = flat_file root "sequences" seq_hash ".json" in
  let corrupt_seq_shard = shard_file root "sequences" seq_hash ".json" in
  write corrupt_seq_flat "not-matching-digest";
  check bool "read_jsonl rejects corrupt flat sequence" true
    (Result.is_error (Store.read_jsonl store seq_ref));
  check bool "migrate rejects corrupt flat sequence" true
    (Result.is_error (Store.migrate_flat_retained_files store));
  check bool "corrupt flat sequence not promoted" true (is_missing corrupt_seq_shard);
  Sys.remove corrupt_seq_flat;

  let target_path = Filename.concat root "external-target.json" in
  write target_path good_bytes;
  let symlink_flat = flat_file root "evidence" good_hash ".json" in
  Unix.symlink target_path symlink_flat;
  check bool "read_blob rejects symlink flat file" true
    (Result.is_error (Store.read_blob store good_ref));
  check bool "migrate rejects symlink flat file" true
    (Result.is_error (Store.migrate_flat_retained_files store));
  check bool "symlink flat file left untouched" true (is_symlink symlink_flat);
  check bool "symlink target still present" true (is_regular target_path);
  check bool "symlink never promoted into shard" true (is_missing corrupt_shard);
  Unix.unlink symlink_flat;

  let seq_target = Filename.concat root "external-seq.json" in
  write seq_target seq_bytes;
  let symlink_seq_flat = flat_file root "sequences" seq_hash ".json" in
  Unix.symlink seq_target symlink_seq_flat;
  check bool "read_jsonl rejects symlink flat sequence" true
    (Result.is_error (Store.read_jsonl store seq_ref));
  check bool "migrate rejects symlink flat sequence" true
    (Result.is_error (Store.migrate_flat_retained_files store));
  check bool "symlink flat sequence left untouched" true (is_symlink symlink_seq_flat);
  check bool "symlink flat sequence never promoted" true (is_missing corrupt_seq_shard))

let batch_migrate_flat_retained_files_preserves_unrelated_entries () = with_store (fun root store ->
  check int "missing evidence and sequences dirs yield 0" 0
    (unwrap (Store.migrate_flat_retained_files store));
  let json_bytes = "{\"kind\":\"batch-json\"}" in
  let json_ref = unwrap (Store.write_blob store json_bytes) in
  let json_hash = Option.get json_ref.sha256 in
  let png_bytes = unwrap (Rgb_png.encode ~width:1 ~height:1 ~rgb:"\000\255\000") in
  let png_ref = unwrap (Store.write_png_blob store png_bytes) in
  let png_hash = Option.get png_ref.sha256 in
  let wav_bytes = minimal_wav () in
  let wav_ref = unwrap (Store.write_wav_blob store wav_bytes) in
  let wav_hash = Option.get wav_ref.sha256 in
  let seq_bytes = "{\"schema\":\"masc.lane-jsonl-sequence.v1\",\"entry_count\":0,\"previous\":null,\"record\":null}" in
  let seq_hash = Agent_core_sha256.hex seq_bytes in
  let seq_ref = { Types.uri = "lane-sequence:" ^ seq_hash; sha256 = Some seq_hash } in
  demote_to_flat root "evidence" json_hash ".json";
  demote_to_flat root "evidence" png_hash ".png";
  demote_to_flat root "evidence" wav_hash ".wav";
  write (flat_file root "sequences" seq_hash ".json") seq_bytes;
  let upper_name = Filename.concat root ("evidence/" ^ String.make 64 'A' ^ ".json") in
  let note_name = Filename.concat root "evidence/notes.txt" in
  let bad_hash = Filename.concat root "evidence/not-a-hash.json" in
  let tmp_name = Filename.concat root ("evidence/" ^ json_hash ^ ".tmp") in
  let other_dir_file = Filename.concat root "evidence/zz/keep.txt" in
  let seq_readme = Filename.concat root "sequences/README.md" in
  List.iter (fun path -> write path "keep")
    [upper_name; note_name; bad_hash; tmp_name; other_dir_file; seq_readme];
  check int "migrates exactly the 4 matching flat files" 4
    (unwrap (Store.migrate_flat_retained_files store));
  List.iter (fun (dir, hash, ext) ->
    check bool "flat file removed" true (is_missing (flat_file root dir hash ext));
    check bool "shard file present" true (is_regular (shard_file root dir hash ext)))
    ["evidence", json_hash, ".json";
     "evidence", png_hash, ".png";
     "evidence", wav_hash, ".wav";
     "sequences", seq_hash, ".json"];
  List.iter (fun path -> check bool "non-matching entry untouched" true (is_regular path))
    [upper_name; note_name; bad_hash; tmp_name; other_dir_file; seq_readme];
  check string "migrated json readable" json_bytes (unwrap (Store.read_blob store json_ref));
  check string "migrated png readable" png_bytes (unwrap (Store.read_png_blob store png_ref));
  check string "migrated wav readable" wav_bytes (unwrap (Store.read_wav_blob store wav_ref));
  check string "migrated empty sequence readable" "" (unwrap (Store.read_jsonl store seq_ref)))

let () = run "bounded Lane history" ["queries", [
  test_case "flat retained files promote atomically on access" `Quick
    flat_retained_files_promote_on_access;
  test_case "duplicate flat and sharded files deduplicate idempotently" `Quick
    duplicate_flat_and_sharded_files_deduplicate_idempotently;
  test_case "corrupt and symlink flat files fail closed without promoting" `Quick
    corrupt_and_symlink_flat_files_fail_closed;
  test_case "batch migrate promotes matching flat files and preserves others" `Quick
    batch_migrate_flat_retained_files_preserves_unrelated_entries;
  test_case "original evidence addresses survive internal hash feeds" `Quick
    original_evidence_addresses_cross_feed_boundaries;
  test_case "captured histories retain only new records" `Quick retained_sequences_grow_only_with_new_records;
  test_case "typed sequence graph crosses Keeper evidence boundary intact" `Quick
    sequence_graph_is_published_and_rejects_nonlocal_or_broken_links;
  test_case "history growth and explicit window" `Quick bounded_history;
  test_case "recent window crosses a long covered history" `Quick (covered_history ~count:40 ~detail:None);
  test_case "selected coverage precedes deferred coverage within one reply" `Quick
    (covered_history ~count:3 ~detail:(Some (String.make 1100 'x')));
  test_case "lane selection crosses unrelated source coverage" `Quick lane_selection_with_covered_history;
  test_case "large coverage preserves fitting rows and later diagnostics" `Quick large_selected_coverage;
  test_case "missing persisted intervals" `Quick missing_record;
  test_case "source absence survives a query with no rows" `Quick coverage_without_rows;
  test_case "uncommitted records are not read" `Quick uncommitted_records_are_not_read;
  test_case "a single binding reading reads one file" `Quick single_binding_reading_reads_one_file;
  test_case "unchanged bindings are not parsed again" `Quick unchanged_bindings_are_not_parsed_again;
  test_case "targeted bounded evidence" `Quick targeted_evidence;
  test_case "separate ingress and egress envelopes remain preservable" `Quick separate_source_and_output_envelopes;
  test_case "selected evidence crosses the existing Keeper artifact boundary" `Quick published_evidence_is_readable_by_keeper;
  test_case "changed source bytes prevent publication" `Quick corrupted_source_is_not_delivered;
  test_case "a Keeper is given no machine sound" `Quick a_keeper_is_given_no_machine_sound]]
