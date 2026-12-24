(** Runtime-observables GraphQL read surface (masc#29023 follow-up).

    The store writer landing cells is only half the feature:
    [Query.runtimeObservables] must serve every family the writer lands, or a
    sample ships invisible. Coverage is asserted structurally — every sample
    name the writer produces must be in
    [Masc.Graphql_mounted_fields.runtime_observable_served_metric_names] — and
    behaviorally: after one writer pass the GraphQL snapshot carries the
    written values. *)

open Alcotest
module Obs = Masc.Otel_runtime_observables
module Graphql_mounted_fields = Masc.Graphql_mounted_fields
module Graphql_api = Masc.Graphql_api

(* The operator caller {!Masc_test_deps.operator_caller} builds. This suite
   does not link masc_test_deps, whose start publishes a test access. *)
let operator_caller () : Masc.Auth_gate.authenticated =
  let id label = function
    | Ok id -> id
    | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
  in
  { Masc.Auth_gate.principal =
      Authz_types.Principal.Human
        (id "user id" (Authz_types.User_id.of_string "test-operator"))
  ; binding =
      Masc.Auth_gate.Session
        (id "session id" (Authz_types.Session_id.of_string "test-operator-session"))
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Admin
  ; narrowing = Auth.Unnarrowed
  }
;;

let member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let runtime_observables_query =
  {|{
      runtimeObservables {
        lastWriteUnixtime
        ageSeconds
        providerDiagnosticFailuresTotal
        consoleSink { queueDepth droppedTotal }
        transitionAudit { queueDepth }
        stores {
          store
          observedAt
          read {
            __typename
            ... on RuntimeStoreComplete { bytes files }
            ... on RuntimeStorePartial { observedBytes observedFiles reasons }
            ... on RuntimeStoreMissing { missing }
            ... on RuntimeStoreUnavailable { reason }
          }
        }
      }
    }|}
;;

let fetch_runtime_observables ~root =
  let config = Masc.Workspace.default_config root in
  let resp =
    Graphql_api.handle_query ~config ~caller:(operator_caller ())
      ~allow_mutations:false ~query:runtime_observables_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> failf "expected HTTP 200 OK, got 400: %s" resp.body);
  let envelope = Yojson.Safe.from_string resp.body in
  (match member "errors" envelope with
   | Some (`List (_ :: _)) -> failf "unexpected GraphQL errors: %s" resp.body
   | Some _ | None -> ());
  match Option.bind (member "data" envelope) (member "runtimeObservables") with
  | Some (`Assoc _ as snap) -> snap
  | Some _ | None -> failf "missing data.runtimeObservables in: %s" resp.body
;;

let with_temp_masc_root f =
  let root =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "runtime-obs-endpoint-%d" (Unix.getpid ()))
  in
  let store = Filename.concat root "logs" in
  Unix.mkdir root 0o755;
  Unix.mkdir store 0o755;
  let oc = open_out (Filename.concat store "runtime.log") in
  output_string oc "one line of log payload\n";
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
      Sys.remove (Filename.concat store "runtime.log");
      Unix.rmdir store;
      Unix.rmdir root)
    (fun () -> f root)
;;

(* Drift guard: a new sample family in the writer without a matching row in
   Query.runtimeObservables fails here, not silently in production. *)
let test_every_sample_name_is_served () =
  List.iter
    (fun (s : Otel_metrics.sample) ->
       check bool (Printf.sprintf "sample %s has a GraphQL projection" s.name) true
         (List.exists (String.equal s.name)
            Graphql_mounted_fields.runtime_observable_served_metric_names))
    (Obs.For_testing.samples ())
;;

let store_entry id json =
  match member "stores" json with
  | Some (`List entries) ->
    (match List.find_opt (fun entry -> member "store" entry = Some (`String id)) entries with
     | Some entry -> entry
     | None -> failf "store %s missing from observations" id)
  | Some _ | None -> fail "stores block missing"
;;

let store_read_of id entry =
  match member "read" entry with
  | Some (`Assoc _ as read) -> read
  | Some _ | None -> failf "store %s missing read union" id
;;

let test_diagnostic_failures_follow_the_sample () =
  let module Diag = Llm_provider.Diag in
  with_temp_masc_root (fun root ->
    let read () =
      match member "providerDiagnosticFailuresTotal" (fetch_runtime_observables ~root) with
      | Some (`String value) -> value
      | Some _ | None -> fail "expected a decimal diagnostic failure count" in
    let write () =
      ignore (Obs.For_testing.write_samples_to_store ~masc_root:root () : int) in
    let initial = Diag.delivery_failure_count () in
    let before = string_of_int initial and after = string_of_int (initial + 1) in
    write ();
    check string "the first sample reflects the current count" before (read ());
    Diag.with_sink (fun _ ~ctx:_ _ -> failwith "fixture sink unavailable")
      (fun () -> Diag.warn "test" "one delivery");
    check string "reads retain the last sample" before (read ());
    write ();
    check string "failed delivery reaches GraphQL" after (read ());
    write ();
    check string "a refresh does not double count" after (read ()))
;;

let test_large_samples_respect_graphql_types () =
  let module Store = Masc.Otel_metric_store in
  with_temp_masc_root @@ fun root ->
  let diagnostic = Store.metric_provider_diag_delivery_failures in
  let queue = Store.metric_console_sink_queue_depth in
  let row name metric_type value : Store.metric = {name;help=name;labels=[];metric_type;value} in
  let project value =
    (match Store.replace_runtime_observations [row diagnostic Counter value; row queue Gauge value] with
     | Error detail -> fail detail
     | Ok () -> ());
    let json = fetch_runtime_observables ~root in
    member "providerDiagnosticFailuresTotal" json, Option.bind (member "consoleSink" json) (member "queueDepth") in
  Fun.protect
    ~finally:(fun () -> ignore (Obs.For_testing.write_samples_to_store ~masc_root:root () : int))
    (fun () ->
      let max_int32 = Int32.to_float Int32.max_int in
      let diagnostic, queue = project max_int32 in
      check bool "the final valid GraphQL Int is preserved" true
        (diagnostic = Some (`String "2147483647") && queue = Some (`Int 2147483647));
      let diagnostic, queue = project (max_int32 +. 1.) in
      check bool "wide counter retains its value and the Int field stays in range" true
        (diagnostic = Some (`String "2147483648") && queue = Some `Null);
      let diagnostic, queue = project 0.5 in
      check bool "fractional samples are not truncated into counts" true
        (diagnostic = Some `Null && queue = Some `Null))
;;

let test_endpoint_serves_written_cells () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    let written = Obs.For_testing.write_samples_to_store ~masc_root:root () in
    check bool "writer landed at least the core samples" true (written >= 3);
    let json = fetch_runtime_observables ~root in
    (match member "consoleSink" json with
     | Some console ->
       (match member "queueDepth" console with
        | Some (`Int depth) -> check bool "console queue depth is an int" true (depth >= 0)
        | Some _ | None -> fail "consoleSink.queueDepth missing or null after a write")
     | None -> fail "consoleSink block missing");
    (match member "transitionAudit" json with
     | Some audit ->
       (match member "queueDepth" audit with
        | Some (`Int depth) -> check bool "audit queue depth is an int" true (depth >= 0)
        | Some _ | None -> fail "transitionAudit.queueDepth missing or null after a write")
     | None -> fail "transitionAudit block missing");
    let logs_read = store_read_of "logs" (store_entry "logs" json) in
    (match member "bytes" logs_read with
     | Some (`String raw_bytes) ->
       check bool "walked store reports its payload bytes as decimal string" true
         (int_of_string raw_bytes > 0)
     | Some _ | None -> fail "stores.logs.read.bytes missing or not a string");
    match member "lastWriteUnixtime" json, member "ageSeconds" json with
    | Some (`Float t), Some (`Float age) ->
      check bool "last write stamp is a real unix time" true (t > 0.0);
      check bool "age is non-negative" true (age >= 0.0)
    | _ -> fail "freshness stamp missing after a write")
;;

let test_store_coverage_is_explicit () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    let make_tree components =
      List.fold_left
        (fun parent segment ->
           let path = Filename.concat parent segment in
           if not (Sys.file_exists path) then Unix.mkdir path 0o755;
           path)
        root components
    in
    let empty = make_tree ["tool_calls"] in
    let keeper = make_tree ["keepers"; "example"] in
    let target = make_tree ["keepers"; "nested"; "target"] in
    let depth = List.init 34 (fun _ -> "child") in
    let deepest = make_tree ("telemetry" :: depth) in
    let link = Filename.concat root "tool_blobs" in
    Unix.symlink keeper link;
    let payloads =
      [ Filename.concat keeper "meta", "12345678"
      ; Filename.concat target "profile", String.make 65_536 'x'
      ; Filename.concat deepest "unseen", "truncated"
      ]
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter (fun (path, _) -> Sys.remove path) payloads;
        Unix.unlink link;
        Unix.rmdir empty;
        Unix.rmdir target;
        Unix.rmdir (Filename.dirname target);
        Unix.rmdir keeper;
        Unix.rmdir (Filename.dirname keeper);
        List.fold_left
          (fun path _ -> Unix.rmdir path; Filename.dirname path)
          deepest ("telemetry" :: depth)
        |> ignore)
      (fun () ->
         List.iter
           (fun (path, contents) -> Out_channel.with_open_bin path (fun oc -> output_string oc contents))
           payloads;
         ignore (Obs.For_testing.write_samples_to_store
                   ~elapsed:(fun () -> 100.0) ~wall_time:(fun () -> 100.0) ~masc_root:root () : int);
         let json = fetch_runtime_observables ~root in
         let expect_typename name expected =
           let entry = store_entry name json in
           let read = store_read_of name entry in
           (match member "__typename" read with
            | Some (`String observed) -> check string name expected observed
            | Some _ | None -> failf "%s read has no __typename" name);
           read
         in
         let keepers = expect_typename "keepers" "RuntimeStoreComplete" in
         check bool "a target directory contributes to logical bytes" true
           (member "bytes" keepers = Some (`String "65544")
            && member "files" keepers = Some (`Int 2));
         let empty_read = expect_typename "tool_calls" "RuntimeStoreComplete" in
         check bool "a measured empty directory yields zero" true
           (member "bytes" empty_read = Some (`String "0"));
         let missing = expect_typename "agent-core-events" "RuntimeStoreMissing" in
         check bool "an absent root yields no total" true
           (member "missing" missing = Some (`Bool true)
            && member "bytes" missing = None);
         let unavailable = expect_typename "tool_blobs" "RuntimeStoreUnavailable" in
         check bool "a wrong kind yields no total" true
           (member "reason" unavailable = Some (`String "NOT_A_DIRECTORY")
            && member "bytes" unavailable = None);
         let partial = expect_typename "telemetry" "RuntimeStorePartial" in
         check bool "a depth-limited directory yields a lower bound" true
           (member "bytes" partial = None
            && member "observedBytes" partial = Some (`String "0")
            && member "reasons" partial = Some (`List [`String "DEPTH_LIMIT"]));
         let path = Filename.concat root "logs" in
         let moved = Filename.concat root "moved-logs" in
         Unix.rename path moved;
         Fun.protect ~finally:(fun () -> Unix.rename moved path) (fun () ->
           ignore (Obs.For_testing.write_samples_to_store
                     ~elapsed:(fun () -> 200.0) ~wall_time:(fun () -> 200.0) ~masc_root:root () : int);
           let log_entry = store_entry "logs" (fetch_runtime_observables ~root) in
           let log_read = store_read_of "logs" log_entry in
           check bool "the API retires stale log bytes" true
             (member "__typename" log_read = Some (`String "RuntimeStoreMissing")
              && member "bytes" log_read = None
              && member "observedAt" log_entry = Some (`Float 200.0)))))
;;

let () =
  run
    "server_dashboard_runtime_observables"
    [ ( "Query.runtimeObservables read surface"
      , [ test_case
            "every writer sample name is served"
            `Quick
            test_every_sample_name_is_served
        ; test_case "diagnostic failures follow committed samples" `Quick
            test_diagnostic_failures_follow_the_sample
        ; test_case "GraphQL count boundaries" `Quick test_large_samples_respect_graphql_types
        ; test_case
            "GraphQL serves written cells"
            `Quick
            test_endpoint_serves_written_cells
        ; test_case "store coverage and removal are explicit" `Quick test_store_coverage_is_explicit
        ] )
    ]
;;
