(** Runtime-observables read surface (masc#29023 follow-up).

    The store writer landing cells is only half the feature: the dashboard
    endpoint must serve every family the writer lands, or a sample ships
    invisible. Coverage is asserted structurally — every sample name the
    writer produces must be in [served_metric_names] — and behaviorally:
    after one writer pass the endpoint JSON carries the written values. *)

open Alcotest
module Obs = Masc.Otel_runtime_observables
module Endpoint = Server_dashboard_http_runtime_observables

let member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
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
   the endpoint fails here, not silently in production. *)
let test_every_sample_name_is_served () =
  List.iter
    (fun (s : Otel_metrics.sample) ->
       check bool (Printf.sprintf "sample %s has an endpoint row" s.name) true
         (List.exists (String.equal s.name) Endpoint.served_metric_names))
    (Obs.For_testing.samples ())
;;

let test_endpoint_serves_written_cells () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    let written = Obs.For_testing.write_samples_to_store ~masc_root:root () in
    check bool "writer landed at least the core samples" true (written >= 3);
    let json = Endpoint.runtime_observables_http_json () in
    (match member "console_sink" json with
     | Some console ->
       (match member "queue_depth" console with
        | Some (`Int depth) -> check bool "console queue depth is an int" true (depth >= 0)
        | _ -> fail "console_sink.queue_depth missing or null after a write")
     | None -> fail "console_sink block missing");
    (match member "transition_audit" json with
     | Some audit ->
       (match member "queue_depth" audit with
        | Some (`Int depth) -> check bool "audit queue depth is an int" true (depth >= 0)
        | _ -> fail "transition_audit.queue_depth missing or null after a write")
     | None -> fail "transition_audit block missing");
    (match member "stores" json with
     | Some (`List entries) ->
       let logs_entry =
         List.find_opt
           (fun entry ->
              match member "store" entry with
              | Some (`String store) -> String.equal store "logs"
              | _ -> false)
           entries
       in
       (match logs_entry with
        | Some entry ->
          (match member "bytes" entry with
           | Some (`Int bytes) ->
             check bool "walked store reports its payload bytes" true (bytes > 0)
           | _ -> fail "stores.logs.bytes missing")
        | None -> fail "written watched store missing from stores block")
     | _ -> fail "stores block missing");
    match member "last_write_unixtime" json, member "age_seconds" json with
    | Some (`Float t), Some (`Float age) ->
      check bool "last write stamp is a real unix time" true (t > 0.0);
      check bool "age is non-negative" true (age >= 0.0)
    | _ -> fail "freshness stamp missing after a write")
;;

let store_entry id json =
  match member "stores" json with
  | Some (`List entries) ->
    (match List.find_opt (fun entry -> member "store" entry = Some (`String id)) entries with
     | Some entry -> entry
     | None -> failf "store %s missing from observations" id)
  | _ -> fail "stores block missing"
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
         let json = Endpoint.runtime_observables_http_json () in
         let expect_status name expected =
           let entry = store_entry name json in
           (match member "status" entry with
            | Some (`String observed) -> check string name expected observed
            | _ -> failf "%s has no status" name);
           entry
         in
         let keepers = expect_status "keepers" "complete" in
         check bool "a target directory contributes to logical bytes" true
           (member "bytes" keepers = Some (`Int 65_544) && member "files" keepers = Some (`Int 2));
         let empty = expect_status "tool_calls" "complete" in
         check bool "a measured empty directory yields zero" true
           (member "bytes" empty = Some (`Int 0));
         let missing = expect_status "agent-core-events" "missing" in
         check bool "an absent root yields no total" true (member "bytes" missing = None);
         let unavailable = expect_status "tool_blobs" "unavailable" in
         check bool "a wrong kind yields no total" true
           (member "reason" unavailable = Some (`String "not_a_directory")
            && member "bytes" unavailable = None);
         let partial = expect_status "telemetry" "partial" in
         check bool "a depth-limited directory yields a lower bound" true
           (member "bytes" partial = None && member "observed_bytes" partial = Some (`Int 0)
            && member "reasons" partial = Some (`List [`String "depth_limit"]));
         let path = Filename.concat root "logs" in
         let moved = Filename.concat root "moved-logs" in
         Unix.rename path moved;
         Fun.protect ~finally:(fun () -> Unix.rename moved path) (fun () ->
           ignore (Obs.For_testing.write_samples_to_store
                   ~elapsed:(fun () -> 200.0) ~wall_time:(fun () -> 200.0) ~masc_root:root () : int);
           let log = store_entry "logs" (Endpoint.runtime_observables_http_json ()) in
           check bool "the API retires stale log bytes" true
             (member "status" log = Some (`String "missing") && member "bytes" log = None
              && member "observed_at" log = Some (`Float 200.0)))))
;;

let () =
  run
    "server_dashboard_runtime_observables"
    [ ( "runtime-observables read surface"
      , [ test_case
            "every writer sample name is served"
            `Quick
            test_every_sample_name_is_served
        ; test_case
            "endpoint serves written cells"
            `Quick
            test_endpoint_serves_written_cells
        ; test_case "store coverage and removal are explicit" `Quick test_store_coverage_is_explicit
        ] )
    ]
;;
