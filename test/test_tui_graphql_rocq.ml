(** Send the generated query through the server's authorized schema and
    its actual ATD client. Changes to the fixture span distinct requests. *)
open Alcotest
module Work = Masc_tui_protocol.Wire_work
module Query = Masc_tui_protocol.Verification_specs_graphql_query
module R = Work.Rocq

let with_env key value f =
  let saved = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect ~finally:(fun () -> Unix.putenv key (Option.value ~default:"" saved)) f
;;

let with_source f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "rocq-api" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Workspace_utils.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:None);
  let root = Filename.concat base_path "checkout" in
  Unix.mkdir root 0o700;
  let path = Filename.concat root in
  let write name data = Fs_compat.save_file (path name) data in
  List.iter (fun name -> Unix.mkdir (path name) 0o700) ["proofs"; "proofs/demo"; "lib"; "lib/demo"; "artifacts"; "artifacts/rocq"];
  List.iter (fun name -> write name name)
    [ "lib/demo/demo_laws.ml"; "lib/demo/demo_laws.mli"; "proofs/demo/Assumptions.v"
    ; "proofs/demo/Composition.v"; "proofs/demo/Demo.v"; "proofs/demo/Extract.v"
    ; "proofs/proof_inventory.py"; "proofs/verification_report.py"; "proofs/verify.sh" ];
  Unix.mkdir (path "external") 0o700;
  Unix.mkdir (path "external/other") 0o700;
  List.iter (fun name -> write ("external/other/" ^ name) "MODULE External")
    [".tla"; "  .tla"; "Valid.tla"];
  with_env "MASC_SPECS_DIR" (path "external") @@ fun () ->
  with_env "MASC_LAUNCH_SOURCE_ROOT" root @@ fun () ->
  let fetch () =
    let reply = Masc.Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ~allow_mutations:false ~query:Query.compact_query () in
    match reply.status with
    | `Bad_request -> fail reply.body
    | `OK -> Yojson.Safe.from_string reply.body
  in
  f write fetch
;;

let read reply =
  match Work.decode_verification_specs reply with
  | Ok { rocq = Some observation; _ } -> observation
  | Ok { rocq = None; _ } -> fail "selected Rocq evidence missing"
  | Error reason -> fail reason
;;

let report = {|{
  "schema":"masc.rocq.verification.v1","verified_at":100,"coqc":"Coq 8.20.1","ocaml":"5.3.0",
  "inputs_sha256":"ac33f49c3e0485615f0e363fd57af79a9d491ac24aefe1681846208442afbe14",
  "suites":[{"suite":"demo","namespace":"MascDemo","proof":"proofs/demo/Demo.v",
    "extraction":"lib/demo/demo_laws","listed":2,"closed":3}]
}|}

let test_lifecycle () =
  with_source @@ fun write fetch ->
  (match read (fetch ()) with
   | R.Unavailable NO_REGISTRY -> () | _ -> fail "absent registry");
  write "proofs/suites.tsv" "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n";
  (match read (fetch ()) with
   | R.Not_run [{ name = "demo"; listed = 2; _ }] -> () | _ -> fail "registry alone");
  write "artifacts/rocq/verified.json" report;
  let both = fetch () in
  (match Work.decode_verification_specs both with
   | Ok { entries = [{ name = "Valid"; _ }]; _ } -> ()
   | Error msg -> fail msg
   | Ok _ -> fail "only named external modules are listed");
  (match read both with
   | R.Verified { results = [suite, n]; verified_at; _ } ->
     check string "decision" "proofs/demo/Demo.v" suite.proof;
     check string "extraction" "lib/demo/demo_laws" suite.extraction;
     check (pair int int) "listed and total" (2, 3) (suite.listed, n);
     check string "verification instant" "1970-01-01T00:01:40Z" verified_at
   | _ -> fail "verified snapshot");
  write "lib/demo/demo_laws.ml" "newer bytes";
  (match read (fetch ()) with
   | R.Stale (INPUTS_CHANGED, [_]) -> () | _ -> fail "changed extraction");
  write "artifacts/rocq/verified.json" "{";
  match read (fetch ()) with
  | R.Stale (INVALID_REPORT, [_]) -> () | _ -> fail "truncated report"
;;

let test_inconsistent () =
  let malformed fields =
    let snapshot = `Assoc
        [ "generatedAt", `String "2026-01-01T00:00:00Z"; "specsDir", `Null
        ; "entries", `List []; "rocq", `Assoc fields ] in
    let reply = `Assoc ["data", `Assoc ["verificationSpecs", snapshot]] in
    check bool "discard incompatible proof evidence" true
      (Result.is_error (Work.decode_verification_specs reply))
  in
  let item closed = `Assoc
      [ "name", `String "demo"; "namespace", `String "Demo"; "proof", `String "Demo.v"
      ; "extraction", `String "demo_laws"; "listed", `Int 3; "closed", closed ] in
  let details =
    [ "problem", `Null; "coqc", `String "Coq"; "ocaml", `String "5.3"
    ; "verifiedAt", `String "2026-01-01T00:00:00Z"; "inputsSha256", `String (String.make 64 'a') ] in
  let good = item (`Int 3) in
  malformed (("status", `String "VERIFIED") :: ("suites", `List [item (`Int 2)]) :: details);
  malformed (("status", `String "VERIFIED") :: ("suites", `List [good; good]) :: details);
  malformed (("status", `String "VERIFIED") :: ("suites", `List []) :: details);
  let no_run = [ "verifiedAt", `Null; "inputsSha256", `Null; "coqc", `Null; "ocaml", `Null ] in
  let suite = "suites", `List [item `Null] in
  malformed (("status", `String "NOT_RUN") :: suite :: details);
  malformed (("status", `String "NOT_RUN") :: ("problem", `Null)
             :: ("suites", `List [good]) :: no_run);
  malformed (("status", `String "STALE") :: ("problem", `String "NO_REGISTRY") :: suite :: no_run);
  malformed (("status", `String "UNAVAILABLE") :: ("problem", `String "INPUTS_CHANGED")
             :: ("suites", `List []) :: no_run)
;;

let () =
  run "tui_graphql_rocq"
    [ "roundtrip", [ test_case "registry, result, drift, read failure" `Quick test_lifecycle
                   ; test_case "inconsistent verification result" `Quick test_inconsistent ] ]
;;
