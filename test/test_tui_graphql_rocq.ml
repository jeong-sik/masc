(** Send the generated query through the server's authorized schema and
    its actual ATD client. Changes to the fixture span distinct requests. *)
open Alcotest
module Work = Masc_tui_protocol.Wire_work
module Query = Masc_tui_protocol.Verification_specs_graphql_query
module R = Work.Rocq

let with_checkout f =
  Eio_main.run @@ fun env ->
  let prior = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    match prior with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ()) @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "rocq-api" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Workspace_utils.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:None);
  let root = Filename.concat base_path "checkout" in
  Unix.mkdir root 0o700;
  let path = Filename.concat root in
  let write name data = Fs_compat.save_file (path name) data in
  Rocq_fixture.create ~root;
  Unix.mkdir (path "artifacts") 0o700;
  Unix.mkdir (path "artifacts/rocq") 0o700;
  Unix.mkdir (path "external") 0o700;
  Unix.mkdir (path "external/other") 0o700;
  List.iter (fun name -> write ("external/other/" ^ name) "MODULE External")
    [".tla"; "  .tla"; "Valid.tla"];
  Masc_test_deps.with_process_env "MASC_SPECS_DIR" (Some (path "external")) @@ fun () ->
  Masc_test_deps.with_process_env "MASC_LAUNCH_SOURCE_ROOT" (Some root) @@ fun () ->
  let fetch () =
    let reply = Masc.Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ~allow_mutations:false ~query:Query.compact_query () in
    match reply.status with
    | `Bad_request -> fail reply.body
    | `OK -> Yojson.Safe.from_string reply.body
  in
  f ~env ~base_path ~path ~write ~fetch
;;

let with_source f =
  with_checkout (fun ~env:_ ~base_path:_ ~path:_ ~write ~fetch -> f write fetch)
;;

let read reply =
  match Work.decode_verification_specs reply with
  | Ok { rocq = Some observation; _ } -> observation
  | Ok { rocq = None; _ } -> fail "selected Rocq evidence missing"
  | Error reason -> fail reason
;;

let report = Rocq_fixture.report

let test_publication () =
  let module Observer = Masc_tui_protocol.Wire_observer in
  with_checkout @@ fun ~env ~base_path ~path ~write ~fetch ->
  Masc_test_deps.ensure_rng_initialized ();
  let state = Masc.Mcp_server.For_testing.create_state ~base_path in
  let mono_clock = Eio.Stdenv.mono_clock env in
  let decoder = Observer.create_stream_decoder () in
  let signal = Eio.Condition.create () and count = ref 0 in
  let available = ref false in
  let coverage = function
    | Server_rocq_source_events.Available -> available := true
    | Starting | Stopped | Unavailable _ -> available := false
  in
  let callback (event : Masc.Sse.external_event) =
    Observer.feed_chunk decoder event.ext_frame |> List.iter (fun (delivery : Observer.delivery) ->
      match delivery.decoded with
      | Event (Observation_changed {topic = `Verification_specs; scope = `Workspace}) when !available ->
        incr count;
        Eio.Condition.broadcast signal
      | _ -> ())
  in
  let refresh action =
    let previous = !count in
    action ();
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      while !count = previous do Eio.Condition.await_no_mutex signal done);
    read (fetch ())
  in
  write "proofs/suites.tsv" Rocq_fixture.registry;
  Eio.Switch.run @@ fun sw ->
  let id = "rocq-publication:" ^ Random_id.uuid_v7 () in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id ~callback ();
  Eio.Switch.on_release sw (fun () -> Masc.Sse.unsubscribe_external id);
  Server_dashboard_observation_broadcast.install ~state ~sw ~mono_clock;
  (match refresh (fun () -> Server_rocq_source_events.start ~sw ~mono_clock ~report:coverage) with
   | R.Not_run [_] -> () | _ -> fail "publication has not happened");
  write "artifacts/rocq/next" report;
  let publish () = Unix.rename (path "artifacts/rocq/next") (path "artifacts/rocq/verified.json") in
  (match refresh publish with
   | R.Verified {results = [_, 3]; _} -> () | _ -> fail "published receipt");
  let proof = "proofs/demo/Demo.v" in
  (match refresh (fun () -> write proof "new proof") with
   | R.Stale (INPUTS_CHANGED, [_]) -> ()
   | _ -> fail "source edit invalidates the published result");
  match refresh (fun () -> write proof proof) with
  | R.Verified {results = [_, 3]; _} -> ()
  | _ -> fail "restoring the input suffices without republishing"
;;

let test_lifecycle () =
  with_source @@ fun write fetch ->
  (match read (fetch ()) with
   | R.Unavailable NO_REGISTRY -> () | _ -> fail "absent registry");
  write "proofs/suites.tsv" Rocq_fixture.registry;
  (match read (fetch ()) with
   | R.Not_run [{ name = "demo"; listed = 2; _ }] -> () | _ -> fail "registry alone");
  write "artifacts/rocq/verified.json" report;
  let both = fetch () in
  (match Work.decode_verification_specs both with
   | Ok { external_specs = External_specs { entries = [{ name = "Valid"; _ }]; _ }; _ } -> ()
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

let test_external_failure () =
  with_source @@ fun write fetch ->
  write "proofs/suites.tsv" Rocq_fixture.registry;
  write "artifacts/rocq/verified.json" report;
  let snapshot = Yojson.Safe.Util.(fetch () |> member "data" |> member "verificationSpecs"
                                   |> to_assoc) in
  let change key value = (key, value) :: List.remove_assoc key snapshot in
  let reply fields =
    `Assoc ["data", `Assoc ["verificationSpecs", `Assoc fields]]
  in
  let blank = `Assoc [ "name", `String " "; "path", `String "old.tla"; "category", `String "old"
                    ; "hasCleanCfg", `Bool false; "hasBuggyCfg", `Bool false
                    ; "mtime", `String "2026-01-01T00:00:00Z" ] in
  List.iter (fun fields ->
    match Work.decode_verification_specs (reply fields) with
    | Ok { rocq = Some (R.Verified { results = [_, 3]; _ });
           external_specs = Invalid_external_specs; _ } -> ()
    | Error msg -> fail msg
    | _ -> fail "valid Rocq evidence survives malformed external specs")
    [change "entries" (`List [blank]); change "entries" (`List [`Null]); change "specsDir" (`Int 0)];
  let fail_closed fields =
    check bool "do not recover malformed proof evidence" true
      (Result.is_error (Work.decode_verification_specs (reply fields)))
  in
  let legacy =
    change "generatedAt" (`String "2026-01-01T00:00:00.125+09:00")
    |> List.remove_assoc "rocq" in
  (match Work.decode_verification_specs (reply legacy) with
   | Ok { rocq = None; external_specs = External_specs { entries = [_]; _ }; _ } -> ()
   | _ -> fail "a legacy observation keeps offset precision and external entries");
  fail_closed (change "generatedAt" (`String "not-a-time"));
  fail_closed (change "rocq" `Null);
  fail_closed (("rocq", `Null) :: snapshot);
  fail_closed (("entries", `List [`Null]) ::
    List.remove_assoc "entries" (change "rocq" (`Assoc [])))
;;

let test_observed_before_whole_second () =
  with_source @@ fun write fetch ->
  write "proofs/suites.tsv" Rocq_fixture.registry;
  write "artifacts/rocq/verified.json" report;
  let snapshot = Yojson.Safe.Util.(fetch () |> member "data" |> member "verificationSpecs"
                                   |> to_assoc) in
  let run = List.assoc "rocq" snapshot |> Yojson.Safe.Util.to_assoc in
  let change key value data = (key, value) :: List.remove_assoc key data in
  let run = change "verifiedAt" (`String "2026-01-01T00:00:00Z") run in
  let observe at =
    let fields = snapshot |> change "rocq" (`Assoc run) |> change "generatedAt" (`String at) in
    Work.decode_verification_specs (`Assoc ["data", `Assoc ["verificationSpecs", `Assoc fields]])
  in
  check bool "fraction before the whole second stays earlier" true
    (Result.is_error (observe "2025-12-31T23:59:59.999999999Z"));
  match observe "2026-01-01T09:00:00.000000001+09:00" with
  | Ok { rocq = Some (R.Verified _); _ } -> ()
  | _ -> fail "an observation after the whole second is valid"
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
  let item ?(name = "demo") ?(namespace = "Demo") ?(proof = "proofs/demo/Demo.v")
      ?(extraction = "lib/demo/demo_laws") closed = `Assoc
      [ "name", `String name; "namespace", `String namespace; "proof", `String proof
      ; "extraction", `String extraction; "listed", `Int 3; "closed", closed ] in
  let details =
    [ "problem", `Null; "coqc", `String "Coq"; "ocaml", `String "5.3"
    ; "verifiedAt", `String "2026-01-01T00:00:00Z"; "inputsSha256", `String (String.make 64 'a') ] in
  let good = item (`Int 3) in
  let verified rows = ("status", `String "VERIFIED") :: ("suites", `List rows) :: details in
  let bad field value =
    malformed ((field, value) :: List.remove_assoc field (verified [good]))
  in
  malformed (verified [item ~proof:"proofs/other/Demo.v" (`Int 3)]);
  malformed (verified [item ~extraction:"lib/../demo_laws" (`Int 3)]);
  malformed (verified [good; item ~name:"next" ~namespace:"Next" ~proof:"proofs/next/Next.v"
                                ~extraction:"lib/other/demo_laws" (`Int 4)]);
  malformed (("status", `String "NOT_RUN") :: verified [good]);
  bad "coqc" (`String (String.make 201 'c'));
  bad "verifiedAt" (`String "2026-01-01T00:00:01Z");
  bad "verifiedAt" (`String "2026-01-01T00:00:00.000000001Z");
  bad "verifiedAt" (`String "1970-01-01T00:00:00Z");
  bad "verifiedAt" (`String "2025-02-29T00:00:00Z");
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
                   ; test_case "separate external data errors" `Quick test_external_failure
                   ; test_case "observation clock precision" `Quick test_observed_before_whole_second
                   ; test_case "inconsistent verification result" `Quick test_inconsistent
                   ; test_case "native change through observer SSE and authorized query" `Quick test_publication ] ]
;;
