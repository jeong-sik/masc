open Alcotest
module R = Dashboard_rocq

let registry = "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n"
let digest = "ac33f49c3e0485615f0e363fd57af79a9d491ac24aefe1681846208442afbe14"
let files =
  [ "lib/demo/demo_laws.ml"; "lib/demo/demo_laws.mli"; "proofs/demo/Assumptions.v"
  ; "proofs/demo/Composition.v"; "proofs/demo/Demo.v"; "proofs/demo/Extract.v"
  ; "proofs/proof_inventory.py"; "proofs/verification_report.py"; "proofs/verify.sh" ]
;;

let entry =
  [ "suite", `String "demo"; "namespace", `String "MascDemo"; "proof", `String "proofs/demo/Demo.v"
  ; "extraction", `String "lib/demo/demo_laws"; "listed", `Int 2; "closed", `Int 3 ]
;;

let receipt =
  [ "schema", `String "masc.rocq.verification.v1"; "verified_at", `Int 100
  ; "coqc", `String "Coq 8.20.1"; "ocaml", `String "5.3.0"; "inputs_sha256", `String digest
  ; "suites", `List [`Assoc entry] ]
;;

let change key value row = (key, value) :: List.remove_assoc key row

let fixture test =
  let root = Filename.temp_dir "masc-rocq" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let file = Filename.concat root in
  List.iter (fun name -> Unix.mkdir (file name) 0o700) ["proofs"; "proofs/demo"; "lib"; "lib/demo"];
  List.iter (fun name -> Fs_compat.save_file (file name) name) files;
  let report = file "report.json" in
  let read () = R.read ~root ~report ~now:101. in
  let publish fields = Fs_compat.save_file report (Yojson.Safe.to_string (`Assoc fields)) in
  test file publish read
;;

let require_problem expected = function
  | R.Stale ([_], code) -> check string "typed failure" expected (R.problem_code code)
  | _ -> fail ("expected a registry without a current proof result: " ^ expected)
;;

let available () =
  fixture @@ fun file publish read ->
  (match read () with R.Unavailable R.No_registry -> () | _ -> fail "missing registry");
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  (match read () with
   | R.Not_run [s] -> check int "declared only" 2 s.listed
   | _ -> fail "a registry alone is not a verification");
  let root = file "" in
  (match R.read ~root ~report:(file "artifacts/rocq/verified.json") ~now:101. with
   | R.Not_run [_] -> ()
   | R.Stale (_, code) | Unavailable code -> fail ("missing artifacts: " ^ R.problem_code code)
   | _ -> fail "missing artifacts directory");
  publish receipt;
  let cwd = Sys.getcwd () in
  Fun.protect ~finally:(fun () -> Sys.chdir cwd) (fun () ->
    Sys.chdir root;
    (match R.read ~root:"." ~report:"report.json" ~now:101. with
     | R.Verified _ -> () | _ -> fail "relative paths from the launch directory");
    Sys.chdir "proofs";
    match R.read ~root:".." ~report:"../report.json" ~now:101. with
    | R.Verified _ -> () | _ -> fail "report relative to the parent of the launch directory");
  (match R.read ~root ~report:(file "report.json") ~now:101. with
   | R.Verified _ -> () | _ -> fail "trailing slash on the source root");
  match read () with
  | R.Verified { results = [s, closed]; verified_at; inputs_sha256; _ } ->
    check string "suite" "demo" s.name;
    check (pair int int) "listed and closed counts" (2, 3) (s.listed, closed);
    check string "timestamp" "1970-01-01T00:01:40Z" verified_at;
    check string "Python digest" digest inputs_sha256
  | R.Stale (_, code) | Unavailable code -> fail (R.problem_code code)
  | _ -> fail "expected a verified result"
;;

let deleted_directory () =
  fixture @@ fun file _ _ ->
  let dir = file "vanishing" and saved = Sys.getcwd () in
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Sys.chdir saved) @@ fun () ->
  Sys.chdir dir;
  Unix.rmdir dir;
  match R.read ~root:"." ~report:"report.json" ~now:101. with
  | R.Unavailable Unreadable_source -> ()
  | _ -> fail "relative paths from an unlinked working directory"
;;

let malformed_registry () =
  let second = "proofs/two\tOther\tDemo.v\tother_laws\tlib/demo\t1\n" in
  check bool "no trailing newline" true
    (Result.is_ok (Rocq_registry.decode (String.trim registry)));
  check bool "ordered independent suites" true (Result.is_ok (Rocq_registry.decode (registry ^ second)));
  List.iter (fun body -> check bool "reject invalid TSV" true (Result.is_error (Rocq_registry.decode body)))
    [ ""; registry ^ "\n"; registry ^ registry
    ; String.trim registry ^ "\000\n"; String.trim registry ^ "\r\n"
    ; registry ^ "proofs/two\tMascDemo\tDemo.v\tother_laws\tlib/demo\t1\n"
    ; registry ^ "proofs/two\tOther\tDemo.v\tdemo_laws\tlib/other\t1\n"
    ; "proofs/demo\tDemo\tComposition.v\tdemo_laws\tlib/demo\t1"
    ; "proofs/../demo\tDemo\tDemo.v\tdemo_laws\tlib/demo\t1"
    ; "proofs/demo\tDemo\tDemo.v\tdemo_laws\tlib/../escape\t1"
    ; "proofs/demo|Demo|Demo.v|demo_laws|lib/demo|1"
    ; "proofs/demo\tDemo\tDemo.v\tdemo_laws\tlib/demo\t0"
    ; "proofs/demo\tDemo\tDemo.v\tdemo_laws\tlib/demo\t1_000" ]
;;

let malformed_report () =
  fixture @@ fun file publish read ->
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  let check_bad body =
    publish body;
    require_problem "invalid_report" (read ())
  in
  List.iter check_bad
    [ ("coqc", `String "again") :: receipt; List.remove_assoc "ocaml" receipt
    ; change "schema" (`String "unrelated") receipt; change "coqc" (`String "\027[31m") receipt
    ; change "verified_at" (`Int 102) receipt; change "verified_at" (`Float 100.) receipt
    ; change "inputs_sha256" (`String (String.make 64 'z')) receipt
    ; change "suites" (`List [`Null]) receipt
    ; change "suites" (`List [`Assoc (("closed", `Int 3) :: entry)]) receipt
    ; change "suites" (`List [`Assoc (change "closed" (`Int 1) entry)]) receipt
    ; change "suites" (`List [`Assoc (change "closed" (`Int Int.max_int) entry)]) receipt ];
  Fs_compat.save_file (file "report.json") "{";
  require_problem "invalid_report" (read ());
  List.iter (fun entries ->
    publish (change "suites" (`List entries) receipt);
    require_problem "inventory_changed" (read ()))
    [ []; [`Assoc entry; `Assoc entry]; [`Assoc (change "namespace" (`String "Other") entry)] ]
;;

let json_syntax () =
  fixture @@ fun file publish read ->
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  let json = Yojson.Safe.to_string (`Assoc receipt) in
  let bad bytes =
    Fs_compat.save_file (file "report.json") bytes;
    require_problem "invalid_report" (read ())
  in
  bad ("/* earlier run */" ^ json);
  bad ("{schema" ^ String.drop_first 9 json);
  bad (json ^ "// done");
  let version = {|compiler "/* a */" at C:\tools|} in
  publish (change "coqc" (`String version) receipt);
  match read () with
  | R.Verified run -> check string "quoted data" version run.coqc
  | _ -> fail "valid punctuation inside a string"
;;

let full_registry () =
  fixture @@ fun file publish read ->
  let second = "proofs/two\tOther\tDemo.v\tother_laws\tlib/demo\t1\n" in
  Fs_compat.save_file (file "proofs/suites.tsv") (registry ^ second);
  Unix.mkdir (file "proofs/two") 0o700;
  List.iter (fun n -> Fs_compat.save_file (file n) n)
    [ "proofs/two/Assumptions.v"; "proofs/two/Demo.v"; "proofs/two/Extract.v"
    ; "lib/demo/other_laws.ml"; "lib/demo/other_laws.mli" ];
  let second_entry =
    [ "suite", `String "two"; "namespace", `String "Other"; "proof", `String "proofs/two/Demo.v"
    ; "extraction", `String "lib/demo/other_laws"; "listed", `Int 1; "closed", `Int 7 ] in
  let report entries =
    let hash = "09818897b991edf01c37d2f536bd8e00eb36f88930b1175a0afe06b83260bf45" in
    receipt |> change "inputs_sha256" (`String hash)
            |> change "suites" (`List (List.map (fun row -> `Assoc row) entries))
            |> publish
  in
  report [entry; second_entry];
  (match read () with
   | R.Verified { results; _ } ->
      check (list (pair string int)) "counts stay with their registered suites"
        ["demo", 3; "two", 7] (List.map (fun ((s : R.suite), n) -> s.name, n) results)
   | _ -> fail "complete receipt");
  let reject code entries =
    report entries;
    match R.read ~root:(file "") ~report:(file "report.json") ~now:101. with
    | R.Stale ([_; _], reason) -> check string "no partial successes" code (R.problem_code reason)
    | _ -> fail "stale report expected"
  in
  (* A valid row set would fail on the missing library. Alignment
     failures must take precedence, before reading any inputs. *)
  let library = file "lib" and hidden = file "hidden" in
  Unix.rename library hidden;
  Fun.protect ~finally:(fun () -> Unix.rename hidden library) (fun () ->
    reject "unreadable_source" [entry; second_entry];
    List.iter (reject "inventory_changed")
      [ [entry]; [entry; second_entry; entry]; [second_entry; entry]; [entry; entry] ];
    reject "invalid_report" [entry; change "closed" (`Int 0) second_entry]);
  List.iter (fun field ->
    reject "inventory_changed" [entry; change field (List.assoc field entry) second_entry])
    ["suite"; "namespace"; "proof"; "extraction"; "listed"];
  List.iter (fun count ->
    reject "invalid_report" [entry; change "closed" (`Int count) second_entry])
    [-1; 0; 2_147_483_648];
  report [entry; change "closed" (`Int 2_147_483_647) second_entry];
  match read () with
  | R.Verified { results = [_; _, 2_147_483_647]; _ } -> ()
  | _ -> fail "GraphQL Int upper bound"
;;

let invalid_clock () =
  fixture @@ fun file publish _ ->
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  publish receipt;
  let read now = R.read ~now ~root:(file "") ~report:(file "report.json") in
  List.iter (fun now ->
    match read now with R.Verified _ -> () | _ -> fail "receipt at the boundary")
    [100.; 253_402_300_799.5];
  List.iter (fun now -> require_problem "invalid_report" (read now))
    [99.999; Float.nan; Float.neg_infinity; Float.infinity; 253_402_300_800.]
;;

let replaced_report () =
  fixture @@ fun file publish read ->
  let report = file "report.json" in
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  let replace fields =
    let tmp = file "next.json" in
    Fs_compat.save_file tmp (Yojson.Safe.to_string (`Assoc fields));
    Unix.rename tmp report
  in
  let race after_hash =
    publish receipt;
    let pending = R.scan ~root:(file "") ~report ~now:101. in
    after_hash ();
    R.finish pending
  in
  require_problem "invalid_report" (race (fun () ->
    replace (change "suites" (`List [`Assoc (change "closed" (`Int 4) entry)]) receipt)));
  (match read () with
   | R.Verified { results = [_, 4]; _ } -> ()
   | _ -> fail "new request reads a coherent replacement");
  require_problem "invalid_report" (race (fun () -> Unix.unlink report));
  require_problem "invalid_report" (race (fun () ->
    Unix.unlink report;
    Unix.mkfifo report 0o600));
  Unix.unlink report;
  match race (fun () -> replace receipt) with
  | R.Verified _ -> () | _ -> fail "republishing identical bytes is harmless"
;;

let changed_during_verification () =
  fixture @@ fun file publish read ->
  let report = file "report.json" in
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  publish receipt;
  let race action =
    let pending = R.scan ~root:(file "") ~report ~now:101. in
    action ();
    R.finish pending
  in
  let replace name =
    let staged = file "staged" in
    Fs_compat.save_file staged (String.uppercase_ascii name);
    Unix.rename staged (file name)
  in
  List.iter (fun name ->
    require_problem "inputs_changed" (race (fun () -> replace name));
    Fs_compat.save_file (file name) name)
    ["proofs/demo/Demo.v"; "lib/demo/demo_laws.ml"; "proofs/verify.sh"];
  let added = file "proofs/demo/Late.v" in
  require_problem "inventory_changed" (race (fun () -> Fs_compat.save_file added "Proof."));
  Unix.unlink added;
  let proof = "proofs/demo/Demo.v" in
  require_problem "invalid_report" (race (fun () -> replace proof; Unix.unlink report));
  publish receipt;
  Fs_compat.save_file (file proof) proof;
  require_problem "inputs_changed" (race (fun () ->
    let staged = file "identical" in
    Fs_compat.save_file staged proof;
    Unix.rename staged (file proof)));
  match read () with
  | R.Verified _ -> ()
  | _ -> fail "recheck restored inputs"
;;

let changed () =
  fixture @@ fun file publish read ->
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  publish receipt;
  List.iter (fun name ->
    Fs_compat.save_file (file name) (name ^ "x");
    require_problem "inputs_changed" (read ());
    Fs_compat.save_file (file name) name) files;
  List.iter (fun name ->
    Fs_compat.save_file (file name) "new";
    require_problem "inventory_changed" (read ());
    Unix.unlink (file name))
    [ "proofs/demo/Extra.v"; "proofs/.v"; "lib/demo/extra_laws.ml" ];
  List.iter (fun name -> Fs_compat.save_file (file name) "ignored")
    ["lib/demo/extra_laws.ml.bak.ml"; "lib/demo/other_laws.mli.old.mli"];
  List.iter (fun name ->
    Unix.mkdir (file name) 0o700;
    (match read () with R.Verified _ -> () | _ -> fail "directories are not source files");
    Unix.rmdir (file name)) ["proofs/demo/Extra.v"; "lib/demo/extra_laws.ml"];
  Unix.chmod (file "proofs/demo") 0o775;
  Fs_compat.save_file (file "lib/demo/demo_laws.ml.bak") "ignored";
  Fs_compat.save_file (file "lib/demo/demo_laws.txt.ml") "ignored";
  (match read () with
   | R.Verified _ -> () | _ -> fail "same visibility for initial and final reads");
  Unix.unlink (file "lib/demo/demo_laws.mli");
  require_problem "inventory_changed" (read ())
;;

let non_regular () =
  fixture @@ fun file publish read ->
  Fs_compat.save_file (file "proofs/suites.tsv") registry;
  let report = file "report.json" in
  Unix.mkfifo report 0o600;
  require_problem "invalid_report" (read ());
  Unix.unlink report;
  Unix.symlink (file "proofs/demo/Demo.v") report;
  require_problem "invalid_report" (read ());
  Unix.unlink report;
  Fs_compat.save_file report (String.make 1_048_577 ' ');
  require_problem "invalid_report" (read ());
  publish receipt;
  let alias = file "lib/alias" in
  Unix.symlink (file "lib/demo") alias;
  require_problem "inventory_changed" (read ());
  Unix.unlink alias;
  Unix.mkfifo alias 0o600;
  require_problem "inventory_changed" (read ());
  Unix.unlink alias;
  let proof = file "proofs/demo/Demo.v" in
  Unix.unlink proof;
  Unix.mkfifo proof 0o600;
  require_problem "inventory_changed" (read ())
;;

let () =
  Alcotest.run "dashboard_rocq"
    [ "read", [test_case "registry, missing report and matching receipt" `Quick available
             ; test_case "deleted launch directory" `Quick deleted_directory
             ; test_case "registry shape and unique paths" `Quick malformed_registry
             ; test_case "incomplete results cannot grant a verdict" `Quick malformed_report
             ; test_case "JSON string and integer syntax" `Quick json_syntax
             ; test_case "ordered complete registry" `Quick full_registry
             ; test_case "finite verification clock" `Quick invalid_clock
             ; test_case "report replacement during source checks" `Quick replaced_report
             ; test_case "source changes between hashing and publication" `Quick changed_during_verification
             ; test_case "both directions of the manifest" `Quick changed
             ; test_case "bounded regular files only" `Quick non_regular] ]
;;
