(** Tests for Tool_unified — unified tool query interface. *)

module Tool_unified = Masc.Tool_unified
module Tool_catalog = Tool_catalog
module Tool_dispatch = Tool_dispatch
module Tool_registry = Tool_registry

let make_completed ~name ~duration_ms =
  Tool_result.Completed
    { retained_artifacts = []; content_blocks = None; Tool_result.tool_name = name
    ; data = `Null
    ; metadata = None
    ; duration_ms
    }

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let open Alcotest in
  run "Tool_unified"
    [
      ( "retained lookup",
        [ test_case "snapshot and individual counts have one owner" `Quick (fun () ->
            Tool_registry.reset ();
            Tool_metrics.clear ();
            Fun.protect ~finally:(fun () -> Tool_registry.reset (); Tool_metrics.clear ())
              (fun () ->
                let name = "masc_status" in
                let add () = Tool_metrics.record (make_completed ~name ~duration_ms:5.) in
                let read report =
                  match Tool_unified.lookup report name with
                  | Some (Called m) -> m.stats
                  | Some (Never_called _) | None -> fail "missing measured calls"
                in
                add (); add ();
                let before = Tool_unified.read () in
                for _ = 1 to 3 do
                  Tool_registry.record_call ~tool_name:name
                    ~disposition:(Tool_result.Failed ()) ~duration_ms:3000 ()
                done;
                let during = Tool_unified.read () in
                add (); add ();
                let after = Tool_unified.read () in
                List.iter (fun (report, expected) ->
                  let stats = read report in
                  let open Yojson.Safe.Util in
                  check int "measured calls" expected stats.call_count;
                  let latency = match stats.latency with
                    | Some timing -> timing
                    | None -> fail "measured tool has no latency" in
                  check (float 0.) "mean time from those calls" 5. latency.mean_ms;
                  check int "registry-only failures stay separate" 0 stats.failure_count;
                  check int "the retained summary and lookup agree" stats.call_count
                    (Tool_unified.to_json report |> member "total_calls" |> to_int))
                  [before, 2; during, 2; after, 4]));
          test_case "a public alias never becomes a second usage key" `Quick (fun () ->
            Tool_metrics.clear ();
            Fun.protect ~finally:Tool_metrics.clear (fun () ->
              Tool_metrics.record (make_completed ~name:"tool_execute" ~duration_ms:0.);
              let reads = ref 0 in
              let public_names = function
                | "tool_execute" -> incr reads; [ "Execute" ]
                | _ -> []
              in
              let report = Tool_unified.read ~public_names () in
              let json = Tool_unified.to_json report in
              check int "top and full lists share one name resolution" 1 !reads;
              let open Yojson.Safe.Util in
              check bool "the leading entry is the same observation" true
                (json |> member "top_20" = (json |> member "by_tool"));
              check bool "no call reported for an unknown name" true
                (Option.is_none (Tool_unified.lookup report "not_a_catalog_tool"));
              check bool "only the backend owns the measured calls" true
                (match Tool_unified.lookup report "tool_execute",
                       Tool_unified.lookup report "Execute" with
                 | Some (Called {public_names = ["Execute"]; _}), (None | Some (Never_called _)) -> true
                 | _ -> false);
              List.iter (fun (row : Tool_unified.named) ->
                check bool "explicitly never called" true
                  (match Tool_unified.lookup report row.name with
                   | Some (Never_called _) -> true
                   | Some (Called _) | None -> false))
                report.never_called))
        ] );
      ( "publication",
        [ test_case "backend identity and sample population survive publication" `Quick (fun () ->
            Tool_metrics.clear ();
            Fun.protect ~finally:Tool_metrics.clear (fun () ->
              let record name duration_ms =
                Tool_metrics.record (make_completed ~name ~duration_ms)
              in
              record "backend" 0.;
              record "backend" Float.nan;
              record "alias" Float.infinity;
              let public_names _ = ["alias"] in
              let json = Tool_unified.summary_report ~public_names () in
              Tool_metrics.clear ();
              let report = Result.get_ok (Tool_unified.of_json json) in
              let find key =
                Option.get (Tool_unified.lookup report key) |> Tool_unified.measurement
              in
              let measured = (find "backend").stats and missing = (find "alias").stats in
              check int "every invocation" 2 measured.call_count;
              check int "measured samples" 1 (Tool_metrics.duration_observed_count measured);
              check (float 0.) "measured zero" 0. (Option.get measured.latency).p95_ms;
              check int "independent key" 1 missing.call_count;
              check bool "no duration" true (Option.is_none missing.latency);
              let unused = (find (List.hd report.never_called).name).stats in
              check int "visible but uncalled" 0 unused.call_count;
              check bool "only published usage" true (Yojson.Safe.equal json (Tool_unified.to_json report))));
          test_case "invalid usage cannot become an observed zero" `Quick (fun () ->
            Tool_metrics.clear ();
            Fun.protect ~finally:Tool_metrics.clear (fun () ->
              Tool_metrics.record (make_completed ~name:"measured" ~duration_ms:1.);
              let report = Tool_unified.summary_report () in
              let open Yojson.Safe.Util in
              let replace key value json =
                `Assoc ((key, value) :: List.remove_assoc key (to_assoc json))
              in
              let row = member "by_tool" report |> to_list |> List.hd in
              let refused label json =
                check bool label true (Result.is_error (Tool_unified.of_json json))
              in
              let update rows = replace "by_tool" (`List rows) report in
              List.iter (fun (key, value) -> refused key (update [replace key value row]))
                [ "failure_count", `Int 1; "deferred_count", `Int (-1)
                ; "success_count", `Int max_int; "duration_observed_count", `Int 2
                ; "mean_ms", `Float Float.infinity; "p50_ms", `Null; "p99_ms", `Float 0.
                ; "p95_ms", `Float Float.nan; "p99_ms", `Float 2.; "mean_ms", `Float 99. ];
              let duplicate key value json = `Assoc (to_assoc json @ [key, value]) in
              refused "two names" (update [duplicate "name" (`String "other") row]);
              refused "two totals" (duplicate "total_calls" (`Int 0) report);
              check bool "server usage source metadata" true
                (Result.is_ok (Tool_unified.of_json (replace "non_public_call_log" (`Assoc []) report)));
              refused "missing total" (replace "total_calls" `Null report);
              refused "contradictory total" (replace "total_calls" (`Int 2) report);
              refused "duplicate observation" (update [row; row]);
              let unused = member "never_called" report |> to_list in
              let with_first entry = replace "never_called" (`List (entry :: List.tl unused)) report in
              refused "called and never called"
                (with_first (replace "name" (`String "measured") (List.hd unused)));
              refused "call count in never called"
                (with_first (replace "call_count" (`Int 7) (List.hd unused)))));
          test_case "ranks depend on measured population" `Quick (fun () ->
            Tool_metrics.clear ();
            Fun.protect ~finally:Tool_metrics.clear (fun () ->
              let record duration_ms =
                Tool_metrics.record (make_completed ~name:"ranks" ~duration_ms)
              in
              record Float.nan;
              for i = 1 to 100 do
                record (if i = 100 then Float.max_float else float_of_int i);
                let report = Tool_unified.summary_report () in
                check bool "observed ranks" true (Result.is_ok (Tool_unified.of_json report));
                if i = 2 then (
                  let fields = Yojson.Safe.Util.to_assoc report in
                  let row = List.hd (Yojson.Safe.Util.to_list (List.assoc "by_tool" fields)) in
                  let invalid = `Assoc (("mean_ms", `Float 99.) ::
                    List.remove_assoc "mean_ms" (Yojson.Safe.Util.to_assoc row)) in
                  let changed = `Assoc (("by_tool", `List [invalid]) :: List.remove_assoc "by_tool" fields) in
                  check bool "mean exceeds observed maximum" true
                    (Result.is_error (Tool_unified.of_json changed)))
              done))
        ] );
      ( "summary_report",
        [
          test_case "publication shares only the current inventory" `Quick (fun () ->
              let open Yojson.Safe.Util in
              let publish () = Masc.Tool_misc_introspection.dashboard_tools
                  ~public_names:(fun _ -> []) in
              let initial, _ = publish () in
              let name = initial |> member "tools" |> to_list
                  |> List.find (fun row -> member "visibility" row = `String "default")
                  |> member "name" |> to_string in
              let visibility inventory =
                inventory |> member "tools" |> to_list
                |> List.find (fun row -> member "name" row = `String name)
                |> member "visibility" |> to_string in
              let original = Tool_catalog.metadata name in
              let set = Tool_catalog.For_testing.register_metadata name in
              Tool_metrics.clear ();
              Fun.protect ~finally:(fun () -> set original; Tool_metrics.clear ()) (fun () ->
                Tool_metrics.record (make_completed ~name ~duration_ms:2.);
                let same, report = publish () in
                check bool "retain the inventory through new observations" true (same == initial);
                check int "usage refreshed" 1 report.total_calls;
                set { original with visibility = Hidden };
                let fresh, changed = publish () in
                check string "old publication is immutable" "default" (visibility same);
                check string "same-size catalog change is visible" "hidden" (visibility fresh);
                check int "usage sees the same change" (report.distribution.visible - 1)
                  changed.distribution.visible));
          test_case "report uses the selected catalog through a visibility change" `Quick (fun () ->
              let name = List.find (fun name -> Tool_catalog.is_visible name)
                  (Masc.Config.all_tool_names ()) in
              let original = Tool_catalog.metadata name in
              let set = Tool_catalog.For_testing.register_metadata name in
              let visible inventory =
                let open Yojson.Safe.Util in
                Tool_unified.summary_report ~inventory ()
                |> member "catalog_usage" |> member "visible_total" |> to_int in
              let selected = Tool_dispatch.Snapshot.current () in
              let before = visible selected in
              Fun.protect ~finally:(fun () -> set original) (fun () ->
                set { original with visibility = Hidden };
                check int "selected publication" before (visible selected);
                check int "new publication" (before - 1)
                  (visible (Tool_dispatch.Snapshot.current ()))));
          test_case "usage distinguishes current catalog from retained outside names" `Quick (fun () ->
              Tool_metrics.clear ();
              Fun.protect ~finally:Tool_metrics.clear (fun () ->
                let names = Masc.Config.all_tool_names () in
                let visible = List.find (fun name -> Tool_catalog.is_visible name) names in
                let hidden = List.find (fun name -> not (Tool_catalog.is_visible name)) names in
                List.iter (fun name -> Tool_metrics.record
                    (make_completed ~name ~duration_ms:1.0))
                  [visible; hidden; "retained_tool_outside_current_catalog"];
                let open Yojson.Safe.Util in
                let report = Tool_unified.summary_report () in
                let usage = report |> member "catalog_usage" in
                check int "visible observed" 1 (usage |> member "visible_called" |> to_int);
                check int "hidden observed" 1 (usage |> member "hidden_called" |> to_int);
                check int "outside current catalog" 1 (usage |> member "outside_catalog_called" |> to_int);
                check int "visible denominator partitions exactly"
                  (usage |> member "visible_total" |> to_int)
                  ((usage |> member "visible_called" |> to_int)
                   + (usage |> member "visible_without_observed_call" |> to_int));
                check int "all observed names remain counted" 3
                  (report |> member "distinct_tools_called" |> to_int);
                check string "metrics source owns the snapshot" "tool_metrics"
                  (report |> member "metrics_source" |> member "kind" |> to_string);
                check bool "no unrelated log health attached" true
                  ((report |> member "health") = `Null)));
          test_case "report has required keys" `Quick (fun () ->
              let report = Tool_unified.summary_report () in
              let open Yojson.Safe.Util in
              let _ = report |> member "total_calls" |> to_int in
              let _ = report |> member "distinct_tools_called" |> to_int in
              let _ = report |> member "top_20" |> to_list in
              let _ = report |> member "never_called_count" |> to_int in
              let _ = report |> member "tool_distribution" in
              (* dispatch_v2_enabled removed *)
              let _ = report |> member "registered_count" |> to_int in
              ());
          test_case "tool_distribution has visibility buckets" `Quick (fun () ->
              let report = Tool_unified.summary_report () in
              let open Yojson.Safe.Util in
              let dist = report |> member "tool_distribution" in
              let _ = dist |> member "total" |> to_int in
              let _ = dist |> member "public" |> to_int in
              let _ = dist |> member "visible" |> to_int in
              let _ = dist |> member "hidden" |> to_int in
              ());
          test_case "report uses restart-safe metrics snapshot" `Quick (fun () ->
              Tool_registry.reset ();
              Tool_metrics.clear ();
              Fun.protect
                ~finally:(fun () ->
                  Tool_registry.reset ();
                  Tool_metrics.clear ())
                (fun () ->
                  Tool_metrics.record
                    (make_completed ~name:"masc_status" ~duration_ms:12.0);
                  Tool_metrics.record
                    (make_completed ~name:"masc_status" ~duration_ms:18.0);
                  check int
                    "registry intentionally empty"
                    0
                    (Tool_registry.total_calls ());
                  let report = Tool_unified.summary_report () in
                  let open Yojson.Safe.Util in
                  check int "metrics total" 2
                    (report |> member "total_calls" |> to_int);
                  check int "metrics distinct" 1
                    (report |> member "distinct_tools_called" |> to_int);
                  match report |> member "top_20" |> to_list with
                  | first :: _ ->
                    check string "top tool" "masc_status"
                      (first |> member "name" |> to_string);
                    check int "top count" 2
                      (first |> member "call_count" |> to_int);
                    check int "top deferred_count exposed" 0
                      (first |> member "deferred_count" |> to_int)
                  | [] -> fail "expected one top tool"));
          test_case "every row carries the join key" `Quick (fun () ->
              (* The counters are keyed by the internal name, which is the one
                 name a request never contains. Without the public names beside
                 it a count cannot be lined up against the tool schemas a turn
                 carried, which is the join the schema budget is decided on. *)
              let report = Tool_unified.summary_report () in
              let open Yojson.Safe.Util in
              List.iter
                (fun key ->
                  List.iter
                    (fun row ->
                      let _ = row |> member "name" |> to_string in
                      let _ = row |> member "public_names" |> to_list in
                      ())
                    (report |> member key |> to_list))
                [ "top_20"; "by_tool"; "never_called" ]);
          test_case "the report carries the whole distribution" `Quick (fun () ->
              (* Deciding which schemas earn their place in every request needs
                 the whole distribution, not its head. [top_20] stays the head
                 of [by_tool] for readers that only want the busiest tools. *)
              let report = Tool_unified.summary_report () in
              let open Yojson.Safe.Util in
              let by_tool = report |> member "by_tool" |> to_list in
              let top_20 = report |> member "top_20" |> to_list in
              check int "by_tool covers every called tool"
                (report |> member "distinct_tools_called" |> to_int)
                (List.length by_tool);
              check bool "top_20 is no longer than by_tool" true
                (List.length top_20 <= List.length by_tool);
              let name row = row |> member "name" |> to_string in
              let same_name a b = String.equal (name a) (name b) in
              check bool "top_20 is the head of by_tool" true
                (List_util.is_prefix ~equal:same_name top_20 by_tool);
              check int "never_called names match their count"
                (report |> member "never_called_count" |> to_int)
                (report |> member "never_called" |> to_list |> List.length));
          test_case "a counted tool names what the model calls it" `Quick
            (fun () ->
              Tool_registry.reset ();
              Tool_metrics.clear ();
              Fun.protect
                ~finally:(fun () ->
                  Tool_registry.reset ();
                  Tool_metrics.clear ())
                (fun () ->
                  Tool_metrics.record
                    (make_completed ~name:"tool_execute" ~duration_ms:5.0);
                  (* The same resolver the dashboard passes. #32677 stopped
                     Tool_unified from reaching into the Keeper domain for
                     public names, so the default answers [] and a report
                     built without one cannot carry the name a model calls. *)
                  let report =
                    Tool_unified.summary_report
                      ~public_names:
                        Masc.Keeper_tool_descriptor_resolution
                        .public_names_for_internal
                      ()
                  in
                  let open Yojson.Safe.Util in
                  match report |> member "by_tool" |> to_list with
                  | [ row ] ->
                    check string "counted under the internal name" "tool_execute"
                      (row |> member "name" |> to_string);
                    (* The descriptors are a static list in the resolver, so this
                       holds in any process and the assertion cannot pass by
                       finding nothing. A tool the model can call must name
                       itself; an empty list here would mean the join key is
                       absent exactly where it is needed. *)
                    let public =
                      List.map to_string (row |> member "public_names" |> to_list)
                    in
                    check (list string) "the name the model calls it"
                      [ "Execute" ] public
                  | rows ->
                    failf "expected one counted tool, got %d" (List.length rows)));
        ] );
    ]
