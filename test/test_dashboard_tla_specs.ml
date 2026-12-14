(* Tests for Dashboard_tla_specs: specs directory enumeration. *)

open Alcotest

let write_file path contents =
  let oc = open_out path in
  output_string oc contents;
  close_out oc

let make_fixture_dir () =
  let root = Filename.temp_file "masc-specs-" "" in
  Unix.unlink root;
  Unix.mkdir root 0o755;
  let boundary = Filename.concat root "boundary" in
  let bugs = Filename.concat root "bug-models" in
  Unix.mkdir boundary 0o755;
  Unix.mkdir bugs 0o755;
  write_file (Filename.concat boundary "RuntimeStrategy.tla") "MODULE RuntimeStrategy\n";
  write_file (Filename.concat boundary "RuntimeStrategy.cfg") "SPECIFICATION Spec\n";
  write_file (Filename.concat boundary "RuntimeStrategy-buggy.cfg") "SPECIFICATION SpecBuggy\n";
  write_file (Filename.concat boundary ".tla") "MODULE Missing\n";
  write_file (Filename.concat boundary "  .tla") "MODULE Blank\n";
  write_file (Filename.concat boundary "ZOnlyTla.tla") "MODULE ZOnlyTla\n";
  write_file (Filename.concat bugs "Overflow.tla") "MODULE Overflow\n";
  write_file (Filename.concat bugs "Overflow.cfg") "SPECIFICATION Spec\n";
  root

let cleanup root =
  let rec rm_r p =
    if Sys.is_directory p then begin
      Sys.readdir p |> Array.iter (fun c -> rm_r (Filename.concat p c));
      Unix.rmdir p
    end else Unix.unlink p
  in
  try rm_r root with _ -> ()

let with_specs_dir root f =
  let saved = Sys.getenv_opt "MASC_SPECS_DIR" in
  Unix.putenv "MASC_SPECS_DIR" root;
  Fun.protect
    ~finally:(fun () ->
      match saved with
      | Some v -> Unix.putenv "MASC_SPECS_DIR" v
      | None -> Unix.putenv "MASC_SPECS_DIR" "")
    f

let with_tlc_results_dir root f =
  let saved = Sys.getenv_opt "MASC_TLC_RESULTS_DIR" in
  Unix.putenv "MASC_TLC_RESULTS_DIR" root;
  Fun.protect
    ~finally:(fun () ->
      match saved with
      | Some v -> Unix.putenv "MASC_TLC_RESULTS_DIR" v
      | None -> Unix.putenv "MASC_TLC_RESULTS_DIR" "")
    f

let test_list_specs_basic () =
  let root = make_fixture_dir () in
  Fun.protect ~finally:(fun () -> cleanup root) (fun () ->
    with_specs_dir root (fun () ->
      let entries = Dashboard_tla_specs.list_specs () in
      check int "three specs" 3 (List.length entries);
      let names = List.map (fun (e : Dashboard_tla_specs.spec_entry) -> e.name) entries in
      check (list string) "sorted by (category, name)"
        [ "RuntimeStrategy"; "ZOnlyTla"; "Overflow" ]
        names))

let test_cfg_presence_flags () =
  let root = make_fixture_dir () in
  Fun.protect ~finally:(fun () -> cleanup root) (fun () ->
    with_specs_dir root (fun () ->
      let entries = Dashboard_tla_specs.list_specs () in
      let runtime =
        List.find (fun (e : Dashboard_tla_specs.spec_entry) -> e.name = "RuntimeStrategy") entries
      in
      check bool "clean cfg present" true runtime.has_clean_cfg;
      check bool "buggy cfg present" true runtime.has_buggy_cfg;
      let only_tla =
        List.find (fun (e : Dashboard_tla_specs.spec_entry) -> e.name = "ZOnlyTla") entries
      in
      check bool "clean cfg absent" false only_tla.has_clean_cfg;
      check bool "buggy cfg absent" false only_tla.has_buggy_cfg))

let test_category_mapping () =
  let root = make_fixture_dir () in
  Fun.protect ~finally:(fun () -> cleanup root) (fun () ->
    with_specs_dir root (fun () ->
      let entries = Dashboard_tla_specs.list_specs () in
      let overflow =
        List.find (fun (e : Dashboard_tla_specs.spec_entry) -> e.name = "Overflow") entries
      in
      check string "bug-models category" "bug-models" overflow.category;
      let runtime =
        List.find (fun (e : Dashboard_tla_specs.spec_entry) -> e.name = "RuntimeStrategy") entries
      in
      check string "boundary category" "boundary" runtime.category))

let test_missing_dir () =
  with_specs_dir "/does/not/exist/masc-specs-xyz" (fun () ->
    let entries = Dashboard_tla_specs.list_specs () in
    check int "empty list when dir missing" 0 (List.length entries);
    check (option string) "no specs_dir when dir missing" None
      (Dashboard_tla_specs.specs_snapshot ()).specs_dir)

let test_snapshot_shape () =
  let root = make_fixture_dir () in
  Fun.protect ~finally:(fun () -> cleanup root) (fun () ->
    with_specs_dir root (fun () ->
      let snapshot = Dashboard_tla_specs.specs_snapshot () in
      check bool "names the specs directory" true
        (Option.is_some snapshot.specs_dir);
      check int "entries length" 3 (List.length snapshot.entries)))

let test_tlc_results_from_logs () =
  let specs_root = make_fixture_dir () in
  let logs_root = Filename.temp_file "masc-tlc-results-" "" in
  Unix.unlink logs_root;
  Unix.mkdir logs_root 0o755;
  Fun.protect
    ~finally:(fun () -> cleanup specs_root; cleanup logs_root)
    (fun () ->
      write_file
        (Filename.concat logs_root "tlc-RuntimeStrategy.log")
        "Model checking completed. No error has been found.\n334 states generated, 334 distinct states found, 0 states left on queue.\nThe depth of the complete state graph search is 14.\n";
      write_file
        (Filename.concat logs_root "tlc-RuntimeStrategy-buggy.log")
        "Error: Invariant SafetyInvariant is violated.\n99 states generated, 42 distinct states found, 0 states left on queue.\n";
      with_specs_dir specs_root (fun () ->
        with_tlc_results_dir logs_root (fun () ->
          let entries = Dashboard_tla_specs.list_tlc_results () in
          check int "cfg-backed results" 3 (List.length entries);
          let runtime =
            List.find
              (fun (e : Dashboard_tla_specs.tlc_result_entry) ->
                 e.cfg_name = "RuntimeStrategy.cfg")
              entries
          in
          check string "clean spec name" "RuntimeStrategy" runtime.spec_name;
          check bool "clean log path present" true (Option.is_some runtime.log_path);
          check (option int) "states generated" (Some 334) runtime.states_explored;
          check (option int) "distinct states" (Some 334) runtime.distinct_states;
          check (option int) "diameter" (Some 14) runtime.diameter;
          check bool "clean passed" true
            (match runtime.status with
             | Dashboard_tla_specs.Tlc_passed -> true
             | _ -> false);
          let buggy =
            List.find
              (fun (e : Dashboard_tla_specs.tlc_result_entry) ->
                 e.cfg_name = "RuntimeStrategy-buggy.cfg")
              entries
          in
          check bool "buggy violated" true
            (match buggy.status with
             | Dashboard_tla_specs.Tlc_violated -> true
             | _ -> false);
          check (option string) "violation line"
            (Some "Error: Invariant SafetyInvariant is violated.")
            buggy.violation;
          let overflow =
            List.find
              (fun (e : Dashboard_tla_specs.tlc_result_entry) ->
                 e.cfg_name = "Overflow.cfg")
              entries
          in
          check bool "missing log is not_run" true
            (match overflow.status with
             | Dashboard_tla_specs.Tlc_not_run -> true
             | _ -> false))))

let test_tlc_results_snapshot () =
  let root = make_fixture_dir () in
  let logs_root = Filename.temp_file "masc-tlc-snapshot-" "" in
  Unix.unlink logs_root;
  Unix.mkdir logs_root 0o755;
  Fun.protect
    ~finally:(fun () -> cleanup root; cleanup logs_root)
    (fun () ->
      with_specs_dir root (fun () ->
        with_tlc_results_dir logs_root (fun () ->
          let snapshot = Dashboard_tla_specs.tlc_results_snapshot () in
          check (option string) "results_dir is the resolved directory"
            (Some (Unix.realpath logs_root)) snapshot.results_dir;
          check int "one entry per cfg" 3 (List.length snapshot.entries))))

let test_tlc_results_snapshot_without_results_dir () =
  let root = make_fixture_dir () in
  let missing = Filename.concat root "no-such-results-dir" in
  Fun.protect
    ~finally:(fun () -> cleanup root)
    (fun () ->
      with_specs_dir root (fun () ->
        with_tlc_results_dir missing (fun () ->
          let snapshot = Dashboard_tla_specs.tlc_results_snapshot () in
          check (option string) "a missing directory is none" None
            snapshot.results_dir;
          check int "the cfgs are still listed" 3
            (List.length snapshot.entries);
          check bool "every cfg is not_run" true
            (List.for_all
               (fun (e : Dashboard_tla_specs.tlc_result_entry) ->
                 match e.status with
                 | Dashboard_tla_specs.Tlc_not_run -> true
                 | Dashboard_tla_specs.Tlc_passed
                 | Dashboard_tla_specs.Tlc_violated
                 | Dashboard_tla_specs.Tlc_running
                 | Dashboard_tla_specs.Tlc_error -> false)
               snapshot.entries))))

let test_observation_inventory_uses_reader_paths () =
  let root = make_fixture_dir () in
  Fun.protect ~finally:(fun () -> cleanup root) (fun () ->
    let empty = Filename.concat root "empty" in
    Unix.mkdir empty 0o700;
    with_specs_dir root (fun () -> with_tlc_results_dir root (fun () ->
      match Dashboard_tla_specs.observation_source_inventory () with
      | Error { path; error } -> fail (path ^ ": " ^ Unix.error_message error)
      | Ok inventory ->
        check string "specs root retains the configured authority" root inventory.specs_directory;
        check string "results root uses the same resolver as the reader" root inventory.results_directory;
        check (list string) "observed specs are exactly the reader's paths"
          (Dashboard_tla_specs.list_specs ()
           |> List.map (fun (entry : Dashboard_tla_specs.spec_entry) -> Filename.concat root entry.path)
           |> List.sort String.compare)
          (List.sort String.compare inventory.spec_files);
        check bool "empty directory gets a topology watch" true (List.mem empty inventory.spec_directories);
        check bool "missing companion is kept as a creation/symlink candidate" true
          (List.mem (Filename.concat root "boundary/ZOnlyTla.cfg") inventory.cfg_files);
        check (list string) "log names follow the reader's cfg mapping"
          (List.map (Filename.concat root) [ "tlc-Overflow.log"; "tlc-RuntimeStrategy-buggy.log"; "tlc-RuntimeStrategy.log" ])
          inventory.expected_log_files)))

let test_specs_and_tlc_log_settled_cache_and_invalidation () =
  let specs_root = make_fixture_dir () in
  let logs_root = Filename.temp_file "masc-tlc-cache-" "" in
  Unix.unlink logs_root;
  Unix.mkdir logs_root 0o755;
  Fun.protect
    ~finally:(fun () -> cleanup specs_root; cleanup logs_root)
    (fun () ->
      let log_path = Filename.concat logs_root "tlc-RuntimeStrategy.log" in
      write_file log_path
        "Model checking completed. No error has been found.\n334 states generated, 334 distinct states found, 0 states left on queue.\nThe depth of the complete state graph search is 14.\n";
      Unix.sleepf 0.07;
      with_specs_dir specs_root (fun () ->
        with_tlc_results_dir logs_root (fun () ->
          let specs1 = Dashboard_tla_specs.list_specs () in
          let specs2 = Dashboard_tla_specs.list_specs () in
          check bool "settled list_specs reuses cached list" true (specs1 == specs2);
          let find_tlc cfg_name entries =
            List.find
              (fun (e : Dashboard_tla_specs.tlc_result_entry) ->
                 String.equal e.cfg_name cfg_name)
              entries
          in
          let r1 = find_tlc "RuntimeStrategy.cfg" (Dashboard_tla_specs.list_tlc_results ()) in
          let r2 = find_tlc "RuntimeStrategy.cfg" (Dashboard_tla_specs.list_tlc_results ()) in
          check (option int) "cached states explored" (Some 334) r1.states_explored;
          check (option int) "second call preserves states" (Some 334) r2.states_explored;
          let added_cfg = Filename.concat (Filename.concat specs_root "boundary") "ZOnlyTla.cfg" in
          write_file added_cfg "SPECIFICATION Spec\n";
          let specs3 = Dashboard_tla_specs.list_specs () in
          check bool "adding companion cfg invalidates specs cache" false (specs1 == specs3);
          let z_only =
            List.find
              (fun (e : Dashboard_tla_specs.spec_entry) -> String.equal e.name "ZOnlyTla")
              specs3
          in
          check bool "added clean cfg observed immediately" true z_only.has_clean_cfg;
          write_file log_path
            "Error: Invariant SafetyInvariant is violated.\n12 states generated, 10 distinct states found, 0 states left on queue.\n";
          let r3 = find_tlc "RuntimeStrategy.cfg" (Dashboard_tla_specs.list_tlc_results ()) in
          check bool "rewritten TLC log invalidates parsed log cache" true
            (match r3.status with
             | Dashboard_tla_specs.Tlc_violated -> true
             | Dashboard_tla_specs.Tlc_passed
             | Dashboard_tla_specs.Tlc_running
             | Dashboard_tla_specs.Tlc_error
             | Dashboard_tla_specs.Tlc_not_run -> false);
          check (option int) "updated states count observed immediately" (Some 12)
            r3.states_explored)))

let () =
  run "dashboard_tla_specs"
    [
      "scan", [
        test_case "basic list" `Quick test_list_specs_basic;
        test_case "cfg presence flags" `Quick test_cfg_presence_flags;
        test_case "category mapping" `Quick test_category_mapping;
        test_case "missing directory" `Quick test_missing_dir;
        test_case "kernel source inventory uses reader authority" `Quick test_observation_inventory_uses_reader_paths;
      ];
      "json", [
        test_case "shape" `Quick test_snapshot_shape;
      ];
      "tlc_results", [
        test_case "reads latest logs" `Quick test_tlc_results_from_logs;
        test_case "tlc results snapshot" `Quick test_tlc_results_snapshot;
        test_case "tlc results snapshot without a results dir" `Quick
          test_tlc_results_snapshot_without_results_dir;
        test_case "settled specs and TLC log caches invalidate on disk edits" `Quick
          test_specs_and_tlc_log_settled_cache_and_invalidation;
      ];
    ]
