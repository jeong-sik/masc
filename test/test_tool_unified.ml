(** Tests for Tool_unified, the one reading of the tool registry and the
    retained tool metrics. *)

module Tool_unified = Masc.Tool_unified

let make_completed ~name ~duration_ms =
  Tool_result.Completed
    { retained_artifacts = []; content_blocks = None; Tool_result.tool_name = name
    ; data = `Null
    ; metadata = None
    ; duration_ms
    }

let record name duration_ms = Tool_metrics.record (make_completed ~name ~duration_ms)

let with_empty_metrics f () =
  Tool_registry.reset ();
  Tool_metrics.clear ();
  Fun.protect f ~finally:(fun () -> Tool_registry.reset (); Tool_metrics.clear ())

let measured report name =
  match Tool_unified.lookup report name with
  | Some (Called row) -> row
  | Some (Never_called _) | None -> Alcotest.failf "%s has no measured calls" name

let test_counts_come_from_the_retained_metrics () =
  let open Alcotest in
  let name = "masc_status" in
  record name 5.;
  record name 5.;
  let before = Tool_unified.read () in
  for _ = 1 to 3 do
    Tool_registry.record_call ~tool_name:name ~disposition:(Tool_result.Failed ())
      ~duration_ms:3000 ()
  done;
  let during = Tool_unified.read () in
  record name 5.;
  record name 5.;
  let after = Tool_unified.read () in
  List.iter
    (fun ((report : Tool_unified.t), expected) ->
      let stats = (measured report name).stats in
      check int "measured calls" expected stats.call_count;
      check int "the total and the row agree" stats.call_count report.total_calls;
      check int "registry-only failures stay separate" 0 stats.failure_count;
      match stats.latency with
      | Some latency -> check (float 0.) "mean time of those calls" 5. latency.mean_ms
      | None -> fail "a measured tool has no latency")
    [ before, 2; during, 2; after, 4 ]

let test_a_public_alias_is_not_a_second_key () =
  let open Alcotest in
  record "tool_execute" 0.;
  let reads = ref 0 in
  let public_names = function
    | "tool_execute" -> incr reads; [ "Execute" ]
    | _ -> []
  in
  let report = Tool_unified.read ~public_names () in
  check int "one name resolution" 1 !reads;
  check (list string) "the backend owns the calls and names its alias" [ "Execute" ]
    (measured report "tool_execute").public_names;
  check bool "the alias owns no call" true
    (match Tool_unified.lookup report "Execute" with
     | None | Some (Never_called _) -> true
     | Some (Called _) -> false);
  check bool "an unknown name has no observation" true
    (Option.is_none (Tool_unified.lookup report "not_a_catalog_tool"))

(* The counters are keyed by the internal name, which no model request
   carries. The resolver the dashboard passes supplies the name it does. *)
let test_a_counted_tool_names_what_the_model_calls_it () =
  record "tool_execute" 5.;
  let report =
    Tool_unified.read
      ~public_names:Masc.Keeper_tool_descriptor_resolution.public_names_for_internal ()
  in
  Alcotest.(check (list string)) "the name the model calls it" [ "Execute" ]
    (measured report "tool_execute").public_names

let test_an_uncalled_tool_reports_zero () =
  let open Alcotest in
  let report = Tool_unified.read () in
  let row = List.hd report.never_called in
  match Tool_unified.lookup report row.name with
  | Some (Never_called _ as observation) ->
    let stats = (Tool_unified.measurement observation).stats in
    check int "no calls" 0 stats.call_count;
    check bool "no latency" true (Option.is_none stats.latency)
  | Some (Called _) | None -> fail "a visible tool nobody called has an explicit zero"

let test_an_unmeasured_duration_is_not_a_zero () =
  let open Alcotest in
  record "backend" 0.;
  record "backend" Float.nan;
  record "untimed" Float.infinity;
  let report = Tool_unified.read () in
  let backend = (measured report "backend").stats in
  let untimed = (measured report "untimed").stats in
  check int "every call" 2 backend.call_count;
  check int "timed calls" 1 (Tool_metrics.duration_observed_count backend);
  check (float 0.) "a measured zero" 0. (Option.get backend.latency).p95_ms;
  check int "an untimed call counts" 1 untimed.call_count;
  check bool "and has no latency" true (Option.is_none untimed.latency)

let test_the_catalog_is_partitioned () =
  let open Alcotest in
  let names = Masc.Config.all_tool_names () in
  let visible = List.find (fun name -> Tool_catalog.is_visible name) names in
  let hidden = List.find (fun name -> not (Tool_catalog.is_visible name)) names in
  List.iter (fun name -> record name 1.) [ visible; hidden; "tool_outside_the_catalog" ];
  let report = Tool_unified.read () in
  check int "visible and called" 1 report.coverage.visible_called;
  check int "hidden and called" 1 report.coverage.hidden_called;
  check int "outside the catalog" 1 report.coverage.outside_catalog_called;
  check int "every observed name has a row" 3 (List.length report.by_tool);
  check int "called and uncalled make up the visible tools" report.distribution.visible
    (report.coverage.visible_called + List.length report.never_called)

let test_a_reading_keeps_the_registry_it_was_given () =
  let open Alcotest in
  let name =
    List.find (fun name -> Tool_catalog.is_visible name) (Masc.Config.all_tool_names ())
  in
  let original = Tool_catalog.metadata name in
  let set = Tool_catalog.For_testing.register_metadata name in
  let visible inventory = (Tool_unified.read ~inventory ()).distribution.visible in
  let listed_as_visible inventory =
    Masc.Tool_misc_introspection.inventory inventory
    |> List.exists (fun (entry : Masc.Tool_misc_introspection.entry) ->
      String.equal entry.name name
      && Option.fold entry.metadata ~none:false
           ~some:(fun (meta : Tool_catalog.metadata) -> meta.visibility = Tool_catalog.Default))
  in
  let selected = Tool_dispatch.Snapshot.current () in
  let before = visible selected in
  Fun.protect ~finally:(fun () -> set original) (fun () ->
    set { original with visibility = Hidden };
    let changed = Tool_dispatch.Snapshot.current () in
    check int "usage under the selected registry" before (visible selected);
    check int "usage under the new one" (before - 1) (visible changed);
    check bool "the list under the selected registry" true (listed_as_visible selected);
    check bool "the list under the new one" false (listed_as_visible changed))

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let case name f = Alcotest.test_case name `Quick (with_empty_metrics f) in
  Alcotest.run "Tool_unified"
    [ ( "read"
      , [ case "counts come from the retained metrics" test_counts_come_from_the_retained_metrics
        ; case "a public alias is not a second key" test_a_public_alias_is_not_a_second_key
        ; case "a counted tool names what the model calls it"
            test_a_counted_tool_names_what_the_model_calls_it
        ; case "an uncalled tool reports zero" test_an_uncalled_tool_reports_zero
        ; case "an unmeasured duration is not a zero" test_an_unmeasured_duration_is_not_a_zero
        ; case "the catalog is partitioned" test_the_catalog_is_partitioned
        ; case "a reading keeps the registry it was given"
            test_a_reading_keeps_the_registry_it_was_given
        ] )
    ]
