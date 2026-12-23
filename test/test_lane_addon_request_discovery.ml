open Masc
module Owner = Lane_addon_tool_request_owner
module Store = Lane_addon_store
module Progress = Lane_addon_request_progress
let get = function Ok value -> value | Error detail -> Alcotest.fail detail
let owned value = get (Result.map_error Owner.error_to_string value)
let some = function Some value -> value | None -> Alcotest.fail "missing original request"
let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let scope = "workspace-curator"
let request = `Assoc ["input",`String "complete original evidence"]
let with_parent f =
  let parent = Filename.temp_dir "addon-discovery" "" in
  let rec remove path = match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR -> Unix.chmod path 0o700;
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
    | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Sys.remove path in
  Fun.protect ~finally:(fun () -> remove parent) (fun () -> f parent)
let with_store f = with_parent (fun parent ->
  let root = Filename.concat parent "store" in f root (Store.create ~root))
let retain ?(scope=scope) store id = owned (Owner.retain ~store ~scope ~request_id:id
  ~installation_id:"original-installation" ~package_id:"curator" ~tool:"classify" ~summary:`Null ~request)
let load store id = Owner.load ~store ~scope ~request_id:id
let directory root = Filename.concat root (Filename.concat "tool-request-owners" (Agent_core_sha256.hex scope))
let path root id = Filename.concat (directory root) (Agent_core_sha256.hex id ^ ".json")
let save path bytes = get (Fs_compat.save_file_atomic_strict path bytes)
let fail_inventory value = match value with Error _ -> () | Ok _ -> Alcotest.fail "failed inventory became complete"
let fail_load value = match value with Error _ -> () | Ok _ -> Alcotest.fail "unsafe original became valid or absent"
let inventory ?(after_listing=fun _ -> ()) ?(sync_file=Unix.fsync) ?(sync_parent=Unix.fsync) store =
  Store.For_testing.tool_request_owner_inventory ~after_listing ~sync_file ~sync_parent store ~scope
let test_restart_discovers_original_input_progress_and_scope () = with_store (fun root store ->
  retain store "a";retain store "b";retain ~scope:"other-owner" store "outside";
  let original = some (owned (load store "a")) in
  let pending = match get (Result.map_error Owner.update_error_to_string
      (Owner.advance ~store ~expected:original ~event:Progress.Dispatch_intended)) with
    | Owner.Stored value -> value
    | Owner.Already_stored _ | Owner.Unconfirmed _ -> Alcotest.fail "dispatch intent not stored" in
  let records = owned (Owner.discover ~store:(Store.create ~root) ~scope) in
  let expected = ["a";"b"] |> List.sort (fun a b -> String.compare (Agent_core_sha256.hex a) (Agent_core_sha256.hex b)) in
  Alcotest.(check (list string)) "only original scope in stable filename order" expected
    (List.map Owner.Record.request_id records);
  let restored = List.find (fun record -> Owner.Record.request_id record="a") records in
  Alcotest.check json "original progress survives restart discovery"
    (Progress.to_json pending.progress) (Progress.to_json (Owner.Record.progress restored));
  Alcotest.check json "complete original input survives a load of what discovery found" request
    (some (owned (load store (Owner.Record.request_id restored)))).request;
  Alcotest.(check string) "destination is the original installation" "original-installation"
    (Owner.Record.installation_id restored))

(* One read of a scope carries every record with the body it names. *)
let is_digest digest =
  String.length digest = 64
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) digest
let request_digest_of = function
  | `Assoc fields -> (match List.assoc_opt "request_digest" fields with
      | Some (`String digest) when is_digest digest -> Ok digest
      | Some _ | None -> Error "original request record names no request digest")
  | _ -> Error "invalid original request record"
let body_path store digest =
  Filename.concat (Store.root store)
    (Filename.concat "tool-request-bodies" (Filename.concat (Agent_core_sha256.hex scope) (digest ^ ".json")))
let scope_rows ?(scope=scope) ?digest_of store () =
  Store.tool_request_scope_with_bodies store ~scope
    ~request_digest_of:(Option.value digest_of ~default:request_digest_of)
let test_a_scope_is_read_in_one_read_with_its_bodies () = with_store (fun root store ->
  retain store "a";
  let other = `Assoc ["input", `String "another body"] in
  owned (Owner.retain ~store ~scope ~request_id:"b" ~installation_id:"original-installation"
    ~package_id:"curator" ~tool:"classify" ~summary:`Null ~request:other);
  let records = owned (Owner.discover ~store ~scope) in
  let digest_of id =
    Owner.Record.request_digest
      (List.find (fun (record : Owner.Record.t) -> Owner.Record.request_id record = id) records)
  in
  let sorted = ["a";"b"] |> List.sort (fun a b -> String.compare (Agent_core_sha256.hex a) (Agent_core_sha256.hex b)) in
  let body_of id rows = match List.find (fun (name, _, _) -> name = Agent_core_sha256.hex id ^ ".json") rows with
    | _, _, body -> body in
  (match get (scope_rows store ()) with
   | None -> Alcotest.fail "a scope with two records read as absent"
   | Some rows ->
     Alcotest.(check (list string)) "both records, in filename order"
       (List.map (fun id -> Agent_core_sha256.hex id ^ ".json") sorted)
       (List.map (fun (name, _, _) -> name) rows);
     let body_as_json id rows = match body_of id rows with
       | Some body -> Yojson.Safe.from_string body
       | None -> Alcotest.fail ("record " ^ id ^ " came back without its body") in
     Alcotest.check json "the first record's body is its request as stored" request (body_as_json "a" rows);
     Alcotest.check json "the second record's body is its own" other (body_as_json "b" rows));
  let originals = owned (Owner.load_scope ~store ~scope) in
  Alcotest.(check (list string)) "load_scope reads the same scope" sorted
    (List.map (fun (original : Owner.retained) -> original.request_id) originals);
  let original_of id = List.find (fun (original : Owner.retained) -> original.request_id = id) originals in
  Alcotest.check json "with each request" request (original_of "a").request;
  Alcotest.check json "with each request" other (original_of "b").request;
  (* A staged entry is not a record. *)
  let stage = Filename.concat (directory root) ".atomic_incomplete.tmp" in
  save stage "incomplete unpublished bytes";
  (match get (scope_rows store ()) with
   | Some rows -> Alcotest.(check int) "two records" 2 (List.length rows)
   | None -> Alcotest.fail "a scope with a staged entry read as absent");
  Sys.remove stage;
  (* A scope with no directory is absent. *)
  Alcotest.(check bool) "no directory is absence" true (get (scope_rows ~scope:"no-such-scope" store ()) = None);
  Alcotest.(check int) "and load_scope reads nothing" 0
    (List.length (owned (Owner.load_scope ~store ~scope:"no-such-scope")));
  (match Owner.load_scope ~store ~scope:" " with
   | Error (Owner.Invalid_identity "scope") -> ()
   | Ok _ -> Alcotest.fail "a blank scope read as a scope"
   | Error error -> Alcotest.fail ("wrong refusal for a blank scope: " ^ Owner.error_to_string error));
  (* A record whose body is gone is neither an original nor absence. *)
  Sys.remove (body_path store (digest_of "a"));
  (match get (scope_rows store ()) with
   | None -> Alcotest.fail "a scope with a record read as absent"
   | Some rows ->
     Alcotest.(check bool) "the record is still there, without a body" true (body_of "a" rows = None);
     Alcotest.(check bool) "the other record keeps its body" true (body_of "b" rows <> None));
  fail_load (Owner.load_scope ~store ~scope);
  Unix.mkdir (body_path store (digest_of "a")) 0o700;
  fail_inventory (scope_rows store ());
  Unix.rmdir (body_path store (digest_of "a"));
  fail_load (Owner.load_scope ~store ~scope);
  (* An unknown entry, or a digest the reader refuses, rejects the whole scope. *)
  let unknown = Filename.concat (directory root) "unknown-entry" in
  save unknown "not a record";
  fail_inventory (scope_rows store ());
  Sys.remove unknown;
  (match scope_rows ~digest_of:(fun _ -> Error "refused digest") store () with
   | Error "refused digest" -> ()
   | Ok _ -> Alcotest.fail "a refused digest read a scope"
   | Error detail -> Alcotest.fail ("wrong refusal: " ^ detail)))

(* A consumer that numbers its records reads its own chain and nothing else. *)
let test_a_chain_is_read_to_its_first_missing_number () = with_store (fun root store ->
  let link name number = Printf.sprintf "%s-%d" name number in
  let input name number = `Assoc ["input", `String (link name number)] in
  let retain name number = owned (Owner.retain ~store ~scope ~request_id:(link name number)
    ~installation_id:"original-installation" ~package_id:"curator" ~tool:"classify" ~summary:`Null
    ~request:(input name number)) in
  let chain name = Owner.load_chain ~store ~scope ~request_id_at:(link name) in
  let ids name = List.map (fun (original : Owner.retained) -> original.request_id) (owned (chain name)) in
  Alcotest.(check (list string)) "a scope with no directory has no chain" [] (ids "a");
  List.iter (retain "a") [0; 1; 2; 4];
  retain "b" 0;
  Alcotest.(check (list string)) "in number order, up to the first missing one"
    [link "a" 0; link "a" 1; link "a" 2] (ids "a");
  List.iteri (fun number (original : Owner.retained) ->
    Alcotest.check json "each with its own request" (input "a" number) original.request) (owned (chain "a"));
  Alcotest.(check (list string)) "no first record is no chain" [] (ids "c");
  (match Owner.load_chain ~store ~scope:" " ~request_id_at:(link "a") with
   | Error (Owner.Invalid_identity "scope") -> ()
   | Ok _ | Error _ -> Alcotest.fail "a blank scope must be refused");
  (* Records of other keys are not read: neither a broken one nor an entry the
     namespace does not know stops this chain. *)
  let record name number = Filename.concat (directory root) (Agent_core_sha256.hex (link name number) ^ ".json") in
  save (record "b" 0) "{";
  save (Filename.concat (directory root) "unknown-entry") "not a record";
  Alcotest.(check (list string)) "another chain's broken record changes nothing"
    [link "a" 0; link "a" 1; link "a" 2] (ids "a");
  fail_load (chain "b");
  fail_load (Owner.load_scope ~store ~scope);
  (* A record of the chain that is there and cannot be read is not its end. *)
  let second = List.nth (owned (chain "a")) 1 in
  Sys.remove (body_path store second.request_digest);
  fail_load (chain "a");
  save (record "a" 1) "{";
  fail_load (chain "a"))

let test_reload_keeps_the_verified_body_and_refuses_another_digest () = with_store (fun root store ->
  retain store "a";
  owned (Owner.retain ~store ~scope ~request_id:"b" ~installation_id:"original-installation"
    ~package_id:"curator" ~tool:"classify" ~summary:`Null ~request:(`Assoc ["input",`String "another body"]));
  let original = some (owned (load store "a")) in
  let pending = match get (Result.map_error Owner.update_error_to_string
      (Owner.advance ~store ~expected:original ~event:Progress.Dispatch_intended)) with
    | Owner.Stored value -> value
    | Owner.Already_stored _ | Owner.Unconfirmed _ -> Alcotest.fail "dispatch intent not stored" in
  let reloaded = some (owned (Owner.reload ~store original)) in
  Alcotest.check json "reload reads the record's current progress"
    (Progress.to_json pending.progress) (Progress.to_json reloaded.progress);
  Alcotest.check json "reload carries the body the first load verified" request reloaded.request;
  let other = some (owned (load store "b")) in
  Alcotest.(check bool) "the other original names another body" false
    (String.equal other.request_digest original.request_digest);
  let record = Yojson.Safe.from_file (path root "a") in
  let renamed = match record with
    | `Assoc fields -> `Assoc (List.map (fun (key,value) ->
        if key="request_digest" then key,`String other.request_digest else key,value) fields)
    | _ -> Alcotest.fail "original record is not an object" in
  save (path root "a") (Yojson.Safe.to_string renamed);
  (match Owner.reload ~store original with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a record naming another body kept the earlier body");
  Sys.remove (path root "a");
  match owned (Owner.reload ~store original) with
  | None -> ()
  | Some _ -> Alcotest.fail "a removed original reloaded")
let test_initial_absence_requires_existing_safe_anchor_without_creation () = with_store (fun root store ->
  Alcotest.(check int) "absent descendant is an empty observation" 0 (List.length (owned (Owner.discover ~store ~scope)));
  Alcotest.(check bool) "known absent key" true (owned (load store "missing")=None);
  Alcotest.(check bool) "read created no store" false (Sys.file_exists root);
  let missing_parent = Filename.concat (Filename.dirname root) "missing-parent" in
  let missing_store = Store.create ~root:(Filename.concat missing_parent "store") in
  fail_inventory (Owner.discover ~store:missing_store ~scope);
  fail_load (load missing_store "missing");
  Alcotest.(check bool) "missing authority is not recreated" false (Sys.file_exists missing_parent);
  let parent = Filename.dirname root in
  Unix.chmod parent 0o777;
  fail_inventory (Owner.discover ~store ~scope);fail_load (load store "missing");
  Unix.chmod parent 0o700;
  fail_inventory (inventory store ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync","injected"))));
  Alcotest.(check bool) "failed absence settlement created nothing" false (Sys.file_exists root);
  save root "not a directory";
  fail_inventory (Owner.discover ~store ~scope);fail_load (load store "missing"))

let test_bad_record_or_unknown_name_never_returns_a_partial_inventory () = with_store (fun root store ->
  retain store "valid";retain store "damaged";
  let record = Fs_compat.load_file (path root "damaged") in
  save (path root "damaged") "{invalid JSON";
  fail_inventory (Owner.discover ~store ~scope);
  fail_load (load store "damaged");
  save (path root "damaged") record;
  let wrong = Filename.concat (directory root) "wrong-key.json" in
  Unix.rename (path root "damaged") wrong;
  fail_inventory (Owner.discover ~store ~scope);
  Unix.rename wrong (path root "damaged");
  let unknown = Filename.concat (directory root) "unrecognized-file" in
  save unknown record;fail_inventory (Owner.discover ~store ~scope);Sys.remove unknown;
  let stage = Filename.concat (directory root) ".atomic_incomplete.tmp" in
  save stage "incomplete unpublished bytes";
  Alcotest.(check int) "canonical unpublished stage is not a request" 2
    (List.length (owned (Owner.discover ~store ~scope)));
  let parsed = Yojson.Safe.from_string record in
  let bad_scope = match parsed with `Assoc fields ->
    `Assoc (List.map (fun (key,value) -> key,if key="scope" then `String "other-owner" else value) fields)
    | _ -> Alcotest.fail "original owner object" in
  save (path root "damaged") (Yojson.Safe.to_string bad_scope);
  fail_inventory (Owner.discover ~store ~scope);
  (* The same summary with its keys out of canonical order is refused, not
     normalized on read. *)
  let unordered = match parsed with `Assoc fields ->
    `Assoc (List.map (fun (key,value) -> key,if key="summary" then `Assoc ["z",`Int 1;"a",`Int 2] else value) fields)
    | _ -> Alcotest.fail "original owner object" in
  save (path root "damaged") (Yojson.Safe.to_string unordered);
  fail_inventory (Owner.discover ~store ~scope);
  fail_load (load store "damaged"))

let test_partial_observation_keeps_verified_metadata_only () = with_store (fun root store ->
  retain store "valid"; retain store "damaged";
  let damaged_path = path root "damaged" in
  let original = Fs_compat.load_file damaged_path in
  let expect_partial () =
    let observation = owned (Owner.observe ~store ~scope) in
    Alcotest.(check (list string)) "the unrelated valid record remains observable"
      ["valid"] (List.map Owner.Record.request_id observation.records);
    Alcotest.(check int) "malformed metadata remains an unattributable issue" 1
      (List.length observation.issues);
    fail_inventory (Owner.discover ~store ~scope) in
  save damaged_path "{invalid JSON";
  expect_partial ();
  let malformed_schema = match Yojson.Safe.from_string original with
    | `Assoc fields -> `Assoc (List.map (fun (key,value) ->
        if key="schema" then key,`String "unknown-schema" else key,value) fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "fixture original record is not an object" in
  save damaged_path (Yojson.Safe.to_string malformed_schema);
  expect_partial ();
  let mismatched_key = match Yojson.Safe.from_string original with
    | `Assoc fields -> `Assoc (List.map (fun (key,value) ->
        if key="request_id" then key,`String "other-id" else key,value) fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "fixture original record is not an object" in
  save damaged_path (Yojson.Safe.to_string mismatched_key);
  fail_inventory (Owner.observe ~store ~scope);
  let fields = match Yojson.Safe.from_string original with
    | `Assoc fields -> fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "fixture original record is not an object" in
  let conflicting_claims =
    [ `Assoc ["scope",`String "other-scope"]
    ; `Assoc ["request_id",`String "other-id"]
    ; `Assoc (fields @ ["scope",`String "other-scope"])
    ; `Assoc (fields @ ["request_id",`String "other-id"])
    ] in
  List.iter (fun json ->
    save damaged_path (Yojson.Safe.to_string json);
    fail_inventory (Owner.observe ~store ~scope)) conflicting_claims;
  save damaged_path original;
  let wrong_filename = Filename.concat (directory root) "wrong-key.json" in
  save wrong_filename "{invalid JSON";
  fail_inventory (Owner.observe ~store ~scope);
  Sys.remove wrong_filename;
  let unknown = Filename.concat (directory root) "unknown-entry" in
  save unknown original;
  fail_inventory (Owner.observe ~store ~scope);
  Sys.remove unknown;
  let observe ?(after_listing=fun _ -> ()) ?(sync_file=Unix.fsync) ?(sync_parent=Unix.fsync) () =
    Store.For_testing.observe_tool_request_owner_metadata ~after_listing ~sync_file ~sync_parent store ~scope in
  let fail_sync _ = raise (Unix.Unix_error (Unix.EIO,"fsync","fixture")) in
  fail_inventory (observe ~sync_file:fail_sync ());
  fail_inventory (observe ~sync_parent:fail_sync ());
  fail_inventory (observe ~after_listing:(fun _ -> Sys.remove damaged_path) ()))
;;

let test_listed_disappearance_and_same_name_directory_replacement_are_errors () =
  with_store (fun root store -> retain store "original";
    fail_inventory (inventory store ~after_listing:(fun _ -> Sys.remove (path root "original"))));
  with_store (fun root store -> retain store "original";
    let bytes = Fs_compat.load_file (path root "original") in
    fail_inventory (inventory store ~after_listing:(fun directory ->
      Unix.rename directory (directory ^ "-original");Unix.mkdir directory 0o700;
      save (path root "original") bytes)));
  with_store (fun root store -> retain store "original";
    fail_inventory (inventory store ~after_listing:(fun _ ->
      Unix.rename root (root ^ "-original");
      (* The held old scope still contains readable bytes, but its store parent
         has vanished. It cannot become a complete discovery of the new path. *)
      Unix.mkdir root 0o700)))

let test_symlink_hardlink_and_nonregular_records_are_refused () =
  with_store (fun root store -> retain store "original";
    let original = path root "original" and outside = Filename.concat (Filename.dirname root) "outside.json" in
    Unix.rename original outside;Unix.symlink outside original;
    fail_inventory (Owner.discover ~store ~scope);fail_load (load store "original"));
  with_store (fun root store -> retain store "original";
    Unix.link (path root "original") (Filename.concat (Filename.dirname root) "outside-hardlink.json");
    fail_inventory (Owner.discover ~store ~scope);fail_load (load store "original"));
  with_store (fun root store -> retain store "original";
    Sys.remove (path root "original");Unix.mkfifo (path root "original") 0o600;
    fail_inventory (Owner.discover ~store ~scope);fail_load (load store "original"));
  with_store (fun root store -> retain store "original";
    let moved = directory root ^ "-original" in
    Unix.rename (directory root) moved;Unix.symlink moved (directory root);
    fail_inventory (Owner.discover ~store ~scope);fail_load (load store "original"))

let body_path root = Filename.concat root
    (Store.tool_request_body_path ~scope ~request_digest:(get (Owner.request_digest request)))
(* A load reads the body through the same owned descriptors as the record,
   so the same file shapes are refused there. Discovery reads records only. *)
let test_symlink_hardlink_nonregular_and_writable_bodies_are_refused () =
  let refused _ store = fail_load (load store "original") in
  with_store (fun root store -> retain store "original";
    let body = body_path root and outside = Filename.concat (Filename.dirname root) "outside-body.json" in
    Unix.rename body outside;Unix.symlink outside body;
    refused root store);
  with_store (fun root store -> retain store "original";
    Unix.link (body_path root) (Filename.concat (Filename.dirname root) "outside-body-hardlink.json");
    refused root store);
  with_store (fun root store -> retain store "original";
    Sys.remove (body_path root);Unix.mkfifo (body_path root) 0o600;
    refused root store);
  with_store (fun root store -> retain store "original";
    let bodies = Filename.dirname (body_path root) in
    let moved = bodies ^ "-original" in
    Unix.rename bodies moved;Unix.symlink moved bodies;
    refused root store);
  with_store (fun root store -> retain store "original";
    Unix.chmod (body_path root) 0o666;
    refused root store)

let test_sync_failure_and_actual_replacement_preserve_original_read_boundary () =
  with_store (fun _ store -> retain store "original";
    fail_inventory (inventory store ~sync_file:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync","injected"))));
    fail_inventory (inventory store ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync","injected")))));
  with_store (fun root store -> retain store "original";
    let bytes = Fs_compat.load_file (path root "original") in
    fail_inventory (inventory store ~sync_file:(fun fd -> Unix.fsync fd;save (path root "original") bytes)));
  with_store (fun root store -> retain store "original";
    fail_inventory (inventory store ~sync_file:(fun fd ->
      Unix.fsync fd;
      let directory = directory root in
      let moved = directory ^ "-original" in
      Unix.rename directory moved;Unix.symlink moved directory)))

let test_large_original_reverification_checks_every_chunk_and_eof () =
  with_store (fun root store ->
    let payload=String.init (5 * Sys.io_buffer_size + 17)
      (fun index -> Char.chr (Char.code 'A' + index / Sys.io_buffer_size)) in
    owned (Owner.retain ~store ~scope ~request_id:"large-original"
      ~installation_id:"original-installation" ~package_id:"curator" ~tool:"classify"
      ~summary:(`String payload) ~request);
    let original_path=path root "large-original" in
    let bytes=Fs_compat.load_file original_path in
    let expected=get (inventory store) in
    let payload_offset=String.index bytes 'A' in
    List.iter (fun offset ->
      save original_path bytes;
      fail_inventory (inventory store ~sync_file:(fun fd ->
        Unix.fsync fd;
        let writing=Unix.openfile original_path [Unix.O_WRONLY;Unix.O_CLOEXEC] 0 in
        Fun.protect ~finally:(fun () -> Unix.close writing) (fun () ->
          ignore (Unix.lseek writing offset Unix.SEEK_SET);
          Alcotest.(check int) "changed one still-valid JSON string byte" 1
            (Unix.write_substring writing "Z" 0 1)))))
      [payload_offset; payload_offset + Sys.io_buffer_size; payload_offset + String.length payload - 1];
    save original_path bytes;
    fail_inventory (inventory store ~sync_file:(fun fd ->
      Unix.fsync fd; Unix.truncate original_path (String.length bytes - 1)));
    save original_path bytes;
    fail_inventory (inventory store ~sync_file:(fun fd ->
      Unix.fsync fd;
      Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600 original_path
        (fun channel -> output_char channel ' ')));
    save original_path bytes;
    Alcotest.check (Alcotest.list (Alcotest.pair Alcotest.string json))
      "large complete original survives a fresh verified read" expected (get (inventory store)))

let test_fresh_ancestor_and_file_permissions_are_checked_after_io () =
  with_store (fun root store -> retain store "original";
    fail_inventory (inventory store ~sync_file:(fun fd -> Unix.fsync fd;Unix.chmod root 0o777)));
  with_store (fun root store -> retain store "original";
    fail_inventory (inventory store ~sync_file:(fun fd -> Unix.fsync fd;Unix.chmod (path root "original") 0o666)));
  with_store (fun root store -> retain store "original";
    let relative = get (Fs_compat.owned_relative_path
      [Filename.basename root; "tool-request-owners"; Agent_core_sha256.hex scope; Agent_core_sha256.hex "original" ^ ".json"]) in
    let result = Fs_compat.with_owned_inventory_root (Filename.dirname root) (fun held ->
      Fs_compat.with_owned_inventory_regular_file ~owner_uid:(Unix.geteuid () + 1) held
        relative (fun ~file:_ ~parent:_ ~stat:_ -> ())) in
    fail_inventory result)

let test_original_publication_waits_for_actual_read_across_store_aliases () =
  with_store (fun root store ->
    retain store "original";
    let original=some (owned (load store "original")) in
    let original_json=some (get (Store.load_tool_request_owner store ~scope ~request_id:"original")) in
    let alias=Filename.concat (Filename.dirname root) "parent-alias" in
    Unix.symlink (Filename.dirname root) alias;
    let writer=Store.create ~root:(Filename.concat alias (Filename.basename root)) in
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let gate=Stdlib.Mutex.create () and changed=Condition.create () and released=ref false in
      let release ()=Stdlib.Mutex.protect gate (fun () -> released:=true;Condition.broadcast changed) in
      let entered,entered_resolver=Eio.Promise.create () in
      let reading,reading_resolver=Eio.Promise.create () in
      let writing,writing_resolver=Eio.Promise.create () in
      (* The real descriptor stays open across sync and final verification.
         The timeout is a hang guard; the lock's actual waiter state orders the
         actors, rather than a sleep or an expected elapsed-time threshold. *)
      Fun.protect ~finally:release (fun () ->
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
          Eio.Fiber.fork ~sw (fun () ->
            let result=Eio_unix.run_in_systhread (fun () ->
              inventory store ~sync_file:(fun fd ->
                Unix.fsync fd;
                Eio.Promise.resolve entered_resolver ();
                Stdlib.Mutex.protect gate (fun () ->
                  while not !released do Condition.wait changed gate done))) in
            Eio.Promise.resolve reading_resolver result);
          Eio.Promise.await entered;
          Eio.Fiber.fork ~sw (fun () ->
            let result=Eio_unix.run_in_systhread (fun () ->
              Owner.advance ~store:writer ~expected:original ~event:Progress.Dispatch_intended) in
            Eio.Promise.resolve writing_resolver result);
          let key=directory (Unix.realpath root) in
          let rec await_writer ()=
            if File_lock_eio.For_testing.holders_and_waiters ~lock_path:key=2 then ()
            else (Eio.Fiber.yield ();await_writer ()) in
          await_writer ();
          Eio_unix.run_in_systhread (fun () -> retain ~scope:"unrelated-scope" writer "independent");
          release ();
          let read=get (Eio.Promise.await reading) in
          Alcotest.check json "held original inventory confirms the pre-publication bytes" original_json
            (match read with [(_,record)] -> record | [] | _::_::_ -> Alcotest.fail "one original required");
          (match Eio.Promise.await writing |> Result.map_error Owner.update_error_to_string |> get with
           | Owner.Stored _ -> ()
           | Already_stored _ | Unconfirmed _ -> Alcotest.fail "original progress must be durably published");
          let fresh=some (owned (load store "original")) in
          Alcotest.(check bool) "fresh known-ID read sees the exact new original progress" true
            (Progress.phase fresh.progress=Progress.Dispatch_pending None))))))

let test_owned_relative_path_refuses_non_names () =
  List.iter (fun components ->
    Alcotest.(check bool) (String.concat "|" components ^ " is refused") true
      (Result.is_error (Fs_compat.owned_relative_path components)))
    [[]; [""]; ["."]; [".."]; ["a/b"]; ["a"; ".."]];
  Alcotest.(check string) "names join below the root" "a/b"
    (Fs_compat.owned_relative_path_to_string (get (Fs_compat.owned_relative_path ["a"; "b"])))

(* #45130: the held root is canonical. A root reached through a symbolic link
   (macOS /var is /private/var) must still read its entries. *)
let test_held_root_through_a_symlink_reads_entries_by_relative_path () =
  with_store (fun root store -> retain store "original";
    let parent = Filename.dirname root in
    let alias = Filename.concat parent "alias" in
    Unix.symlink parent alias;
    let relative = get (Fs_compat.owned_relative_path
      [Filename.basename root; "tool-request-owners"; Agent_core_sha256.hex scope; Agent_core_sha256.hex "original" ^ ".json"]) in
    let read = Fs_compat.with_owned_inventory_root alias (fun held ->
      Fs_compat.with_owned_inventory_regular_file ~owner_uid:(Unix.geteuid ()) held relative
        (fun ~file:_ ~parent:_ ~stat -> stat.Unix.st_size)) in
    match read with
    | Ok bytes -> Alcotest.(check int) "the entry is read below the canonical root"
        (String.length (Fs_compat.load_file (path root "original"))) bytes
    | Error error -> Alcotest.fail (Fs_compat.owned_regular_file_read_error_to_string error))

(* Each original with its own body, so settling one removes no body another
   record names. *)
let request_of id = `Assoc ["input",`String ("original evidence of " ^ id)]
let retain_own store id = owned (Owner.retain ~store ~scope ~request_id:id
  ~installation_id:"original-installation" ~package_id:"curator" ~tool:"classify" ~summary:`Null
  ~request:(request_of id))
let own_body root id = Filename.concat root
    (Store.tool_request_body_path ~scope ~request_digest:(get (Owner.request_digest (request_of id))))
let day = "2026-10-23"
let settled_path root id = Filename.concat root (Store.tool_request_archive_record_path ~scope ~date:day ~request_id:id)
(* What the settled day holds: only records, never a body. *)
let settled_day_entries root id =
  Sys.readdir (Filename.dirname (Filename.dirname (settled_path root id))) |> Array.to_list
let listed store id = match List.find_opt (fun record -> Owner.Record.request_id record=id)
    (owned (Owner.discover ~store ~scope)) with
  | Some record -> record | None -> Alcotest.fail "the original is not in its scope"
let settle ?(date=day) store record = Owner.settle ~store ~date record
let settled_ok value = match value with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Owner.settle_error_to_string error)
let is_settled ?(date=day) store id = owned (Owner.settled ~store ~scope ~date ~request_id:id)

let test_a_settled_original_leaves_the_scope_and_its_body_is_removed () = with_store (fun root store ->
  retain_own store "settled";retain_own store "kept";
  let record = listed store "settled" in
  let record_bytes = Fs_compat.load_file (path root "settled") in
  settled_ok (settle store record);
  Alcotest.(check (list string)) "discovery no longer lists it" ["kept"]
    (List.map Owner.Record.request_id (owned (Owner.discover ~store ~scope)));
  Alcotest.(check bool) "a load finds no original" true (owned (load store "settled")=None);
  Alcotest.(check bool) "its record is under the date" true (is_settled store "settled");
  Alcotest.(check bool) "and under no other date" false (is_settled ~date:"2026-10-24" store "settled");
  Alcotest.(check string) "the record moved unchanged" record_bytes (Fs_compat.load_file (settled_path root "settled"));
  Alcotest.(check (list string)) "the day keeps no body" ["records"] (settled_day_entries root "settled");
  Alcotest.(check bool) "no body is left beside the scope" false (Sys.file_exists (own_body root "settled"));
  Alcotest.check json "the other original keeps its body" (request_of "kept") (some (owned (load store "kept"))).request;
  settled_ok (settle store record);
  Alcotest.(check string) "settling again finds it settled and changes nothing" record_bytes
    (Fs_compat.load_file (settled_path root "settled")))

let test_a_changed_record_is_not_settled () = with_store (fun root store ->
  retain_own store "original";
  let read = listed store "original" in
  (match get (Result.map_error Owner.update_error_to_string
      (Owner.advance ~store ~expected:(some (owned (load store "original"))) ~event:Progress.Dispatch_intended)) with
   | Owner.Stored _ -> ()
   | Owner.Already_stored _ | Owner.Unconfirmed _ -> Alcotest.fail "dispatch intent not stored");
  (match settle store read with
   | Error Owner.Settle_changed -> ()
   | Error (Owner.Settle_unavailable detail) -> Alcotest.fail detail
   | Ok () -> Alcotest.fail "a record that changed after it was read was settled");
  Alcotest.(check bool) "the record stays in its scope" true (Sys.file_exists (path root "original"));
  Alcotest.(check bool) "its body stays" true (Sys.file_exists (own_body root "original"));
  Alcotest.(check bool) "nothing is under the date" false (is_settled store "original"))

let test_archived_metadata_preserves_the_complete_record_without_a_body () = with_store (fun root store ->
  Alcotest.(check bool) "an absent archive is absent" true
    (owned (Owner.load_settled ~store ~scope ~date:day ~request_id:"original")=None);
  Alcotest.(check bool) "observation creates no store" false (Sys.file_exists root);
  retain_own store "original";
  let original=some (owned (load store "original")) in
  let advanced=match get (Result.map_error Owner.update_error_to_string
    (Owner.advance ~store ~expected:original ~event:Progress.Dispatch_intended)) with
    | Owner.Stored value -> value
    | Owner.Already_stored _ | Owner.Unconfirmed _ -> Alcotest.fail "intent was not stored" in
  let expected=Owner.listed advanced in
  settled_ok (settle store expected);
  let actual=some (owned (Owner.load_settled ~store:(Store.create ~root) ~scope ~date:day ~request_id:"original")) in
  Alcotest.check json "all original metadata and progress survive"
    (Owner.record_to_json expected) (Owner.record_to_json actual);
  Alcotest.(check bool) "metadata does not reconstruct a removed body" false
    (Sys.file_exists (own_body root "original"));
  Alcotest.(check bool) "another date grants no archive observation" true
    (owned (Owner.load_settled ~store ~scope ~date:"2026-10-24" ~request_id:"original")=None))

let test_archived_metadata_refuses_changed_schema_and_binding () = with_store (fun root store ->
  retain_own store "original";
  let original=listed store "original" in
  settled_ok (settle store original);
  let record=Owner.record_to_json original in
  let fields=Yojson.Safe.Util.to_assoc record in
  List.iter (fun (key,value) ->
    save (settled_path root "original") (Yojson.Safe.to_string
      (`Assoc (List.map (fun (name,old) -> name,if name=key then value else old) fields)));
    fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original"))
    ["schema",`String "old-owner-schema";"scope",`String "another-owner";
     "request_id",`String "another-original";"request_digest",`String "not-a-digest";
     "progress",`List [`Assoc ["event",`String "unknown"]]];
  save (settled_path root "original") "{broken";
  fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original"))

let test_archived_metadata_refuses_unsafe_files_and_dates () = with_store (fun root store ->
  retain_own store "original";
  settled_ok (settle store (listed store "original"));
  let archive=settled_path root "original" in
  let bytes=Fs_compat.load_file archive in
  let alias=Filename.concat root "archive-alias" in
  Unix.link archive alias;
  fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original");
  Sys.remove alias;
  Sys.remove archive;
  save alias bytes;
  Unix.symlink alias archive;
  fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original");
  Sys.remove archive;
  Unix.mkfifo archive 0o600;
  fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original");
  Sys.remove archive;
  save archive bytes;
  Unix.chmod archive 0o666;
  fail_load (Owner.load_settled ~store ~scope ~date:day ~request_id:"original");
  Unix.chmod archive 0o600;
  List.iter (fun date -> fail_load (Owner.load_settled ~store ~scope ~date ~request_id:"original"))
    ["../escaped";"2026-10-23/x";"2026-10-2"])

let test_settling_again_removes_a_body_left_after_the_record_moved () = with_store (fun root store ->
  retain_own store "original";
  let record = listed store "original" in
  let body_bytes = Fs_compat.load_file (own_body root "original") in
  settled_ok (settle store record);
  Alcotest.(check bool) "removing the last body removes its empty scope dir" false
    (Sys.file_exists (Filename.dirname (own_body root "original")));
  (* What a settle interrupted between the record move and the body removal
     leaves: the record under the date, the body still beside the scope. *)
  Fs_compat.mkdir_p (Filename.dirname (own_body root "original"));
  save (own_body root "original") body_bytes;
  Alcotest.(check int) "the scope no longer lists it" 0 (List.length (owned (Owner.discover ~store ~scope)));
  settled_ok (settle store record);
  Alcotest.(check bool) "the body is gone from beside the scope" false (Sys.file_exists (own_body root "original"));
  Alcotest.(check bool) "the empty scope dir is removed on retry too" false
    (Sys.file_exists (Filename.dirname (own_body root "original")));
  Alcotest.(check (list string)) "and the day still keeps no body" ["records"] (settled_day_entries root "original"))

let test_body_inventory_is_read_only_and_prune_removes_empty_scope_dirs () =
  with_store (fun root store ->
    Alcotest.(check int) "absent bodies dir prunes zero scopes" 0
      (get (Store.prune_empty_tool_request_body_scopes store));
    retain_own store "live";
    let bodies_root = Filename.concat root "tool-request-bodies" in
    let empty_scope_dir = Filename.concat bodies_root (Agent_core_sha256.hex "settled-empty-scope") in
    let staged_scope_dir = Filename.concat bodies_root (Agent_core_sha256.hex "staged-scope") in
    let staged_file = Filename.concat staged_scope_dir ".atomic_incomplete.tmp" in
    Unix.mkdir empty_scope_dir 0o700;
    Unix.mkdir staged_scope_dir 0o700;
    save staged_file "incomplete unpublished bytes";
    let entries = get (Store.tool_request_body_inventory_all store) in
    let expected_digest = get (Owner.request_digest (request_of "live")) in
    Alcotest.(check (list string)) "live body is inventoried" [expected_digest]
      (List.map (fun (entry : Store.tool_request_body_entry) -> entry.request_digest) entries);
    Alcotest.(check bool) "read-only inventory keeps empty scope dir" true
      (Sys.file_exists empty_scope_dir);
    Alcotest.(check int) "prune removes one empty scope dir" 1
      (get (Store.prune_empty_tool_request_body_scopes store));
    Alcotest.(check int) "repeat prune removes zero scopes" 0
      (get (Store.prune_empty_tool_request_body_scopes store));
    Alcotest.(check bool) "empty scope dir is removed" false (Sys.file_exists empty_scope_dir);
    Alcotest.(check bool) "staged scope dir is kept" true (Sys.file_exists staged_scope_dir);
    Alcotest.(check bool) "staged atomic orphan is kept" true (Sys.file_exists staged_file);
    Alcotest.(check bool) "live body remains on disk" true (Sys.file_exists (own_body root "live")))

(* The record moves first, so a settle that cannot move it moves nothing:
   the original stays whole in its scope, never a record without its body. *)
let test_a_settle_that_cannot_move_the_record_moves_nothing () = with_store (fun root store ->
  retain_own store "earlier";retain_own store "original";
  settled_ok (settle store (listed store "earlier"));
  let records = Filename.dirname (settled_path root "original") in
  Unix.chmod records 0o500;
  let result = settle store (listed store "original") in
  Unix.chmod records 0o700;
  (match result with
   | Error (Owner.Settle_unavailable _) -> ()
   | Error Owner.Settle_changed | Ok () -> Alcotest.fail "a settle that could not move its record succeeded");
  Alcotest.check json "the original still loads with its body" (request_of "original")
    (some (owned (load store "original"))).request)

let test_a_settle_refuses_a_date_that_is_not_a_day_and_a_missing_original () = with_store (fun root store ->
  retain_own store "original";
  let record = listed store "original" in
  List.iter (fun date ->
    (match settle ~date store record with
     | Error (Owner.Settle_unavailable _) -> ()
     | Error Owner.Settle_changed | Ok () -> Alcotest.fail ("a settle under " ^ date ^ " was not refused"));
    match Owner.settled ~store ~scope ~date ~request_id:"original" with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail ("a lookup under " ^ date ^ " was not refused"))
    ["2026-10-2";"../escaped";"2026/10/23";"2026-10-23/x"];
  Alcotest.(check bool) "nothing moved" true (Sys.file_exists (path root "original"));
  Sys.remove (path root "original");Sys.remove (own_body root "original");
  match settle store record with
  | Error (Owner.Settle_unavailable _) -> ()
  | Error Owner.Settle_changed | Ok () -> Alcotest.fail "an original in neither place was settled")

let test_all_scopes_survive_restart_without_metadata () = with_store (fun root store ->
  retain store "original-a";
  retain ~scope:"history-physical-owner" store "original-b";
  let records=owned (Owner.discover_all ~store:(Store.create ~root)) in
  let folded=owned (Owner.fold_all ~store:(Store.create ~root) ~init:[]
    ~f:(fun acc (record:Owner.retained) -> (record.scope,record.request_id)::acc)) in
  Alcotest.(check (list string)) "every actual scope is discovered without a Keeper/profile index"
    ["original-a";"original-b"]
    (List.map (fun (record:Owner.retained) -> record.request_id) records |> List.sort String.compare);
  Alcotest.(check (list (pair string string))) "fold_all visits the exact validated originals across all scopes"
    (List.sort Stdlib.compare [scope,"original-a";"history-physical-owner","original-b"])
    (List.sort Stdlib.compare folded);
  List.iter (fun (record:Owner.retained) ->
    Alcotest.check json "original evidence and destination survive the sweep" request record.request;
    Alcotest.(check bool) "the original scope remains its own binding" true
      (record.scope=(if record.request_id="original-a" then scope else "history-physical-owner"))) records)

let test_sweep_barrier_serializes_settlement_across_store_aliases () = with_store (fun root store ->
  retain_own store "original"; retain_own store "kept";
  let record = listed store "original" in
  let alias = Filename.concat (Filename.dirname root) "parent-alias" in
  Unix.symlink (Filename.dirname root) alias;
  let writer = Store.create ~root:(Filename.concat alias (Filename.basename root)) in
  let other = Store.create ~root:(Filename.concat (Filename.dirname root) "independent-store") in
  retain_own other "independent";
  let other_record = listed other "independent" in
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let gate = Stdlib.Mutex.create () and changed = Condition.create () and released = ref false in
    let release () = Stdlib.Mutex.protect gate (fun () -> released:=true; Condition.broadcast changed) in
    let inventoried, inventoried_resolver = Eio.Promise.create () in
    let reading, reading_resolver = Eio.Promise.create () in
    let moving, moving_resolver = Eio.Promise.create () in
    Fun.protect ~finally:release (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
        Eio.Fiber.fork ~sw (fun () ->
          let result = Store.with_tool_request_settlement_barrier store (fun () ->
              Owner.For_testing.fold_all ~store ~init:[]
                ~after_inventory:(fun () ->
                  Eio.Promise.resolve inventoried_resolver ();
                  Stdlib.Mutex.protect gate (fun () ->
                    while not !released do Condition.wait changed gate done))
                ~f:(fun found (original:Owner.retained) ->
                  (* Wake's admission callback re-enters this scope. *)
                  let nested = owned (Owner.load_scope ~store ~scope) in
                  Alcotest.(check int) "nested scope read remains available" 2 (List.length nested);
                  original.request_id :: found)) in
          Eio.Promise.resolve reading_resolver result);
        Eio.Promise.await inventoried;
        let key = Filename.concat (Unix.realpath root) "tool-request-settlement-barrier" in
        let rec await_mover () =
          if File_lock_eio.For_testing.holders_and_waiters ~lock_path:key=2 then ()
          else (Eio.Fiber.yield (); await_mover ()) in
        let context,resolve_context=Eio.Promise.create () in
        let cancelled=Eio.Fiber.fork_promise ~sw (fun () -> Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve resolve_context context;
          settle writer record)) in
        let context=Eio.Promise.await context in
        await_mover ();
        Eio.Cancel.cancel context Exit;
        (match Eio.Promise.await cancelled with
         | Error (Eio.Cancel.Cancelled _) -> ()
         | Error exn -> raise exn
         | Ok _ -> Alcotest.fail "cancelled waiter performed a settle");
        Alcotest.(check bool) "cancelled settle leaves the original active" true
          (Sys.file_exists (path root "original"));
        Eio.Fiber.fork ~sw (fun () ->
          let result = settle writer record in
          Eio.Promise.resolve moving_resolver result);
        await_mover ();
        Alcotest.(check bool) "inventoried original has not moved" true (Sys.file_exists (path root "original"));
        Eio_unix.run_in_systhread (fun () -> settled_ok (settle other other_record));
        release ();
        let found = Eio.Promise.await reading |> get |> owned |> List.sort String.compare in
        Alcotest.(check (list string)) "both originals reach the completed sweep" ["kept";"original"] found;
        settled_ok (Eio.Promise.await moving);
        Alcotest.(check bool) "the waiting settle completes after the sweep" true (is_settled store "original"))))))

let test_barrier_does_not_hide_an_external_disappearance () = with_store (fun root store ->
  retain_own store "lost";
  let result = Store.with_tool_request_settlement_barrier store (fun () ->
    Owner.For_testing.fold_all ~store ~init:[]
      ~after_inventory:(fun () -> Sys.remove (path root "lost"))
      ~f:(fun found original -> original::found)) |> get in
  fail_inventory result)

(* The listing and each read after it hold the scope serializer on their own,
   so another review can advance a listed record in between. *)
let test_a_listing_returns_progress_written_after_it () = with_store (fun _root store ->
  retain_own store "listed";
  retain_own store "advanced";
  let advance () =
    match Owner.advance ~store ~expected:(some (owned (load store "advanced")))
            ~event:Progress.Dispatch_intended with
    | Ok (Owner.Stored _) -> ()
    | Ok (Owner.Already_stored _ | Owner.Unconfirmed _) -> Alcotest.fail "dispatch intent not stored"
    | Error error -> Alcotest.fail (Owner.update_error_to_string error) in
  let found = owned (Owner.For_testing.fold_all ~store ~init:[] ~after_inventory:advance
      ~f:(fun found original -> original :: found)) in
  Alcotest.(check (list string)) "both listed originals are returned" ["advanced"; "listed"]
    (List.sort String.compare (List.map (fun (original : Owner.retained) -> original.request_id) found));
  let read = some (List.find_opt (fun (original : Owner.retained) -> original.request_id = "advanced") found) in
  let now = some (owned (load store "advanced")) in
  Alcotest.check json "the listing returns the record's progress as read now"
    (Progress.to_json now.progress) (Progress.to_json read.progress))

let test_a_listing_refuses_a_record_whose_identity_changed_after_it () = with_store (fun root store ->
  retain_own store "original";
  let resummarize () =
    let renamed = match Yojson.Safe.from_file (path root "original") with
      | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
          if key = "summary" then key, `String "another subject" else key, value) fields)
      | _ -> Alcotest.fail "original record is not an object" in
    save (path root "original") (Yojson.Safe.to_string renamed) in
  match Owner.For_testing.fold_all ~store ~init:[] ~after_inventory:resummarize
          ~f:(fun found original -> original :: found) with
  | Error (Owner.Store_unavailable detail) ->
    Alcotest.(check string) "the changed identity is the refusal" "an inventoried original changed" detail
  | Error error -> Alcotest.fail (Owner.error_to_string error)
  | Ok _ -> Alcotest.fail "a record whose identity changed after the listing was returned")

let test_admitted_barrier_survives_cancellation () = with_store (fun root store ->
  retain_own store "original";
  let record = listed store "original" in
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let gate=Stdlib.Mutex.create () and changed=Condition.create () and released=ref false in
    let release ()=Stdlib.Mutex.protect gate (fun () -> released:=true; Condition.broadcast changed) in
    let entered,resolve_entered=Eio.Promise.create () in
    let context,resolve_context=Eio.Promise.create () in
    let moved,resolve_moved=Eio.Promise.create () in
    let completed=Atomic.make false in
    Fun.protect ~finally:release (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
        let admitted=Eio.Fiber.fork_promise ~sw (fun () -> Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve resolve_context context;
          Store.with_tool_request_settlement_barrier store (fun () ->
            Eio.Promise.resolve resolve_entered ();
            Stdlib.Mutex.protect gate (fun () ->
              while not !released do Condition.wait changed gate done);
            Atomic.set completed true))) in
        let context=Eio.Promise.await context in
        Eio.Promise.await entered;
        Eio.Cancel.cancel context Exit;
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve_moved (settle store record));
        let key=Filename.concat (Unix.realpath root) "tool-request-settlement-barrier" in
        let rec await_mover () =
          if File_lock_eio.For_testing.holders_and_waiters ~lock_path:key=2 then ()
          else (Eio.Fiber.yield (); await_mover ()) in
        await_mover ();
        Alcotest.(check bool) "cancelled admitted work remains protected" false (Atomic.get completed);
        Alcotest.(check bool) "settle still waits for admitted work" true (Sys.file_exists (path root "original"));
        release ();
        (match Eio.Promise.await admitted with
         | Error (Eio.Cancel.Cancelled _) -> ()
         | Error exn -> raise exn
         | Ok _ -> Alcotest.fail "pending cancellation did not propagate");
        Alcotest.(check bool) "admitted work finished before release" true (Atomic.get completed);
        settled_ok (Eio.Promise.await moved))))))

let test_barrier_released_after_exception () = with_store (fun _root store ->
  Eio_main.run (fun _env ->
    (try ignore (Store.with_tool_request_settlement_barrier store (fun () -> raise Exit));
         Alcotest.fail "exception did not escape"
     with Exit -> ());
    ignore (get (Store.with_tool_request_settlement_barrier store (fun () -> ())))))

let test_all_scope_refusals_never_become_partial_success () =
  with_store (fun root store ->
    Alcotest.(check int) "initial absence is read-only" 0 (List.length (owned (Owner.discover_all ~store)));
    Alcotest.(check bool) "the sweep creates no store" false (Sys.file_exists root);
    retain store "valid";
    retain ~scope:"another-scope" store "bad";
    let namespace=Filename.concat root Store.tool_request_owners_directory in
    let other=Filename.concat namespace (Agent_core_sha256.hex "another-scope") in
    let original=Filename.concat other (Agent_core_sha256.hex "bad" ^ ".json") in
    let wrong=Filename.concat other (Agent_core_sha256.hex "another-id" ^ ".json") in
    Unix.rename original wrong;
    fail_inventory (Owner.discover_all ~store);
    fail_inventory (Owner.fold_all ~store ~init:[] ~f:(fun acc r -> r::acc));
    Unix.rename wrong original;
    let moved=Filename.concat (Filename.dirname root) "original-scope-moved" in
    Unix.rename other moved;
    Unix.symlink moved other;
    fail_inventory (Owner.discover_all ~store);
    fail_inventory (Owner.fold_all ~store ~init:[] ~f:(fun acc r -> r::acc)))

(* The work under test can block inside a system-thread mutex. An Eio timeout
   cannot join a truly deadlocked system thread, so run this one scenario in
   its own process group and kill it if the outer hang guard expires. *)
let run_guarded_scenario key =
  let program = "import os,signal,subprocess,sys\n" ^
    "env=os.environ.copy(); env[sys.argv[2]]='1'\n" ^
    "child=subprocess.Popen([sys.argv[1]],env=env,start_new_session=True)\n" ^
    "try: code=child.wait(timeout=180)\n" ^
    "except subprocess.TimeoutExpired:\n" ^
    " os.killpg(child.pid,signal.SIGKILL); child.wait(); sys.exit(124)\n" ^
    "sys.exit(code if code>=0 else 128-code)\n" in
  let exe = Unix.realpath Sys.executable_name in
  let pid=Unix.create_process "python3" [|"python3";"-c";program;exe;key|]
    Unix.stdin Unix.stdout Unix.stderr in
  match snd (Masc_test_deps.waitpid_nointr pid) with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED 124 -> Alcotest.fail "scenario exceeded the process hang guard"
  | Unix.WEXITED code -> Alcotest.fail (Printf.sprintf "scenario exited %d" code)
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
    Alcotest.fail (Printf.sprintf "scenario ended with signal %d" signal)

let () =
  if Sys.getenv_opt "MASC_TEST_46252_SWEEP" = Some "1" then (
    test_sweep_barrier_serializes_settlement_across_store_aliases (); exit 0);
  if Sys.getenv_opt "MASC_TEST_46252_ADMITTED" = Some "1" then (
    test_admitted_barrier_survives_cancellation (); exit 0);
  if Sys.getenv_opt "MASC_TEST_46252_EXCEPTION" = Some "1" then (
    test_barrier_released_after_exception (); exit 0);
  Alcotest.run "Original Add-on request discovery" ["inventory",[
  Alcotest.test_case "all original scopes survive restart without a metadata index" `Quick
    test_all_scopes_survive_restart_without_metadata;
  Alcotest.test_case "sweep barrier waits for settle across store aliases" `Quick
    (fun () -> run_guarded_scenario "MASC_TEST_46252_SWEEP");
  Alcotest.test_case "barrier does not hide external disappearance" `Quick
    test_barrier_does_not_hide_an_external_disappearance;
  Alcotest.test_case "a listing returns progress another review wrote after it" `Quick
    test_a_listing_returns_progress_written_after_it;
  Alcotest.test_case "a listing refuses a record whose identity changed after it" `Quick
    test_a_listing_refuses_a_record_whose_identity_changed_after_it;
  Alcotest.test_case "admitted barrier finishes before cancellation releases it" `Quick
    (fun () -> run_guarded_scenario "MASC_TEST_46252_ADMITTED");
  Alcotest.test_case "barrier is released after an exception" `Quick
    (fun () -> run_guarded_scenario "MASC_TEST_46252_EXCEPTION");
  Alcotest.test_case "all-scope key and symlink refusals never return partial success" `Quick
    test_all_scope_refusals_never_become_partial_success;
  Alcotest.test_case "owned relative paths are names only" `Quick test_owned_relative_path_refuses_non_names;
  Alcotest.test_case "a held root reached through a symlink reads by relative path" `Quick
    test_held_root_through_a_symlink_reads_entries_by_relative_path;
  Alcotest.test_case "restart discovers original input and progress" `Quick test_restart_discovers_original_input_progress_and_scope;
  Alcotest.test_case "a scope is read in one read with its bodies" `Quick
    test_a_scope_is_read_in_one_read_with_its_bodies;
  Alcotest.test_case "a chain is read to its first missing number" `Quick
    test_a_chain_is_read_to_its_first_missing_number;
  Alcotest.test_case "reload keeps the verified body and refuses another digest" `Quick
    test_reload_keeps_the_verified_body_and_refuses_another_digest;
  Alcotest.test_case "absence requires owned settled authority and creates nothing" `Quick test_initial_absence_requires_existing_safe_anchor_without_creation;
  Alcotest.test_case "bad record and unknown entry refuse complete inventory" `Quick test_bad_record_or_unknown_name_never_returns_a_partial_inventory;
  Alcotest.test_case "partial metadata observation keeps verified records and refuses unsafe reads" `Quick
    test_partial_observation_keeps_verified_metadata_only;
  Alcotest.test_case "listed disappearance and directory replacement" `Quick test_listed_disappearance_and_same_name_directory_replacement_are_errors;
  Alcotest.test_case "symlink hardlink and nonregular records" `Quick test_symlink_hardlink_and_nonregular_records_are_refused;
  Alcotest.test_case "symlink hardlink nonregular and writable bodies" `Quick
    test_symlink_hardlink_nonregular_and_writable_bodies_are_refused;
  Alcotest.test_case "sync failure and replacement through actual descriptors" `Quick test_sync_failure_and_actual_replacement_preserve_original_read_boundary;
  Alcotest.test_case "large originals verify every chunk and EOF" `Quick
    test_large_original_reverification_checks_every_chunk_and_eof;
  Alcotest.test_case "fresh ownership and permissions after I/O" `Quick test_fresh_ancestor_and_file_permissions_are_checked_after_io;
  Alcotest.test_case "actual held read serializes aliased publication without blocking other scopes" `Quick
    test_original_publication_waits_for_actual_read_across_store_aliases];
  "settle",[
  Alcotest.test_case "archived metadata preserves the complete original without its body" `Quick
    test_archived_metadata_preserves_the_complete_record_without_a_body;
  Alcotest.test_case "archived metadata refuses changed schema and binding" `Quick
    test_archived_metadata_refuses_changed_schema_and_binding;
  Alcotest.test_case "archived metadata refuses unsafe files and dates" `Quick
    test_archived_metadata_refuses_unsafe_files_and_dates;
  Alcotest.test_case "a settled original leaves the scope and its body is removed" `Quick
    test_a_settled_original_leaves_the_scope_and_its_body_is_removed;
  Alcotest.test_case "a changed record is not settled" `Quick test_a_changed_record_is_not_settled;
  Alcotest.test_case "settling again removes a body left after the record moved" `Quick
    test_settling_again_removes_a_body_left_after_the_record_moved;
  Alcotest.test_case "body inventory stays read-only and prune removes empty scope dirs" `Quick
    test_body_inventory_is_read_only_and_prune_removes_empty_scope_dirs;
  Alcotest.test_case "a settle that cannot move the record moves nothing" `Quick
    test_a_settle_that_cannot_move_the_record_moves_nothing;
  Alcotest.test_case "a date that is not a day and a missing original are refused" `Quick
    test_a_settle_refuses_a_date_that_is_not_a_day_and_a_missing_original]]
