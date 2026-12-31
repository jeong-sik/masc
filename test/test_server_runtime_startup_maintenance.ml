(** Unit tests for [Server_runtime_startup_maintenance] prune folds. *)

module SM = Server_runtime_startup_maintenance

let fresh_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Unix.realpath dir

let test_prune_refuses_linked_runtime_root () =
  let base = fresh_dir "masc_prune_root" in
  let outside = fresh_dir "masc_prune_outside" in
  Unix.symlink outside (Filename.concat base Common.masc_dirname);
  match SM.prune_shared_jsonl_stores ~days:30
      ~masc_root:(Filename.concat base Common.masc_dirname) with
  | _ -> Alcotest.fail "runtime root was resolved through its link"
  | exception Unix.Unix_error ((Unix.ENOTDIR | Unix.ELOOP), _, _) -> ()

let test_shared_prune_skips_ancestor_links () =
  List.iter (fun (before, after) ->
    let base = fresh_dir "masc_prune_containment" in
    let root = Common.masc_dir_from_base_path ~base_path:base in
    let outside = fresh_dir "masc_prune_foreign" in
    let path root segments = List.fold_left Filename.concat root segments in
    Fs_compat.mkdir_p (Filename.dirname (path root before));
    let target = path outside after in
    Fs_compat.mkdir_p (Filename.dirname target);
    Out_channel.with_open_text target (fun oc -> output_string oc "foreign sentinel");
    Unix.utimes target 1. 1.;
    Unix.symlink outside (path root before);
    Alcotest.(check int) "no foreign file counted" 0
      (SM.prune_shared_jsonl_stores ~days:30 ~masc_root:root);
    Alcotest.(check string) "foreign contents preserved" "foreign sentinel"
      (In_channel.with_open_text target In_channel.input_all))
    [ ["logs"], ["old.jsonl"];
      ["trajectories";"keeper-a"], ["old.jsonl"];
      ["keepers";"keeper-a"], ["turn-records";"2020-01";"01.jsonl"];
      ["keepers";"keeper-a";"raw-traces"], ["old.jsonl"];
      ["keepers";"keeper-a";"reaction-ledger";"v7"], ["2020-01";"01.jsonl"];
      ["agent-core-events";"2020-01"], ["01.jsonl"] ]

let test_shared_prune_accepts_base_alias () =
  let base = fresh_dir "masc_prune_alias_base" in
  let holder = fresh_dir "masc_prune_alias_holder" in
  let alias = Filename.concat holder "workspace" in
  Unix.symlink base alias;
  let old = Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "logs/old.jsonl" in
  Fs_compat.mkdir_p (Filename.dirname old);
  Out_channel.with_open_text old (fun oc -> output_string oc "{}\n");
  Unix.utimes old 1. 1.;
  Alcotest.(check int) "configured BasePath alias still prunes its physical root" 1
    (SM.prune_shared_jsonl_stores ~days:30
      ~masc_root:(Common.masc_dir_from_base_path ~base_path:alias));
  Alcotest.(check bool) "owned old file removed" false (Sys.file_exists old)

(* The flat pass reads and unlinks on a system thread, so another fiber runs
   while it is in flight (#42935). *)
let test_flat_prune_leaves_the_fiber_free () =
  Eio_main.run @@ fun _env ->
  let dir = fresh_dir "masc_prune_flat_off_fiber" in
  let old_file = Filename.concat dir "trace-old.jsonl" in
  Out_channel.with_open_text old_file (fun oc -> output_string oc "{}\n");
  let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
  Unix.utimes old_file old_ts old_ts;
  let finished = ref false in
  let ran_during_prune = ref false in
  Eio.Fiber.both
    (fun () ->
       ignore (SM.prune_flat_jsonl_older_than ~days:30 dir : int);
       finished := true)
    (fun () -> ran_during_prune := not !finished);
  Alcotest.(check bool) "another fiber ran during the prune" true !ran_during_prune;
  Alcotest.(check bool) "old file removed" false (Sys.file_exists old_file)

let test_prune_flat_jsonl_removes_old_files () =
  (* Regression guard for the trajectories no-op: populated
     trajectories/<keeper>/ layout must yield pruned > 0. *)
  let root = fresh_dir "masc_prune_flat" in
  let keeper = Filename.concat root "keeper-a" in
  Fs_compat.mkdir_p keeper;
  let write path =
    let oc = open_out path in
    output_string oc "{}\n";
    close_out oc
  in
  let old_file = Filename.concat keeper "trace-old.jsonl" in
  let recent_file = Filename.concat keeper "trace-recent.jsonl" in
  let stray = Filename.concat keeper "notes.txt" in
  write old_file;
  write recent_file;
  write stray;
  let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
  Unix.utimes old_file old_ts old_ts;
  let n =
    SM.prune_flat_jsonl_older_than ~days:30 keeper
  in
  Alcotest.(check int) "old trajectory pruned" 1 n;
  Alcotest.(check bool) "old file removed" false (Sys.file_exists old_file);
  Alcotest.(check bool) "recent file kept" true (Sys.file_exists recent_file);
  Alcotest.(check bool) "non-jsonl file kept" true (Sys.file_exists stray)

let test_prune_flat_jsonl_rotation_siblings () =
  (* runtime-manifests rotate whole files to <trace>.jsonl.1 — a plain
     .jsonl suffix check would keep rotation siblings forever. Non-numeric
     trailing extensions must never be removed. *)
  let root = fresh_dir "masc_prune_flat_rot" in
  let write path =
    let oc = open_out path in
    output_string oc "{}\n";
    close_out oc
  in
  let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
  let old_rotated = Filename.concat root "trace-x.jsonl.1" in
  let old_plain = Filename.concat root "trace-y.jsonl" in
  let old_non_numeric = Filename.concat root "trace-z.jsonl.bak" in
  let fresh_rotated = Filename.concat root "trace-w.jsonl.2" in
  write old_rotated;
  write old_plain;
  write old_non_numeric;
  write fresh_rotated;
  Unix.utimes old_rotated old_ts old_ts;
  Unix.utimes old_plain old_ts old_ts;
  Unix.utimes old_non_numeric old_ts old_ts;
  let n = SM.prune_flat_jsonl_older_than ~days:30 root in
  Alcotest.(check int) "old .jsonl and .jsonl.1 pruned" 2 n;
  Alcotest.(check bool) "old rotation sibling removed" false (Sys.file_exists old_rotated);
  Alcotest.(check bool) "old plain jsonl removed" false (Sys.file_exists old_plain);
  Alcotest.(check bool)
    "non-numeric extension kept" true (Sys.file_exists old_non_numeric);
  Alcotest.(check bool) "fresh rotation sibling kept" true (Sys.file_exists fresh_rotated)

let test_prune_shared_jsonl_stores_production_geometry () =
  (* Round-trip on the production masc-root geometry (guard against
     dual-path derivation no-ops): every covered store gets one stale file
     and, where meaningful, one fresh sibling. prune_dir is the same
     Dated_jsonl-based closure both production passes build. *)
  let base_path = fresh_dir "masc_shared_prune" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let write path =
    Fs_compat.mkdir_p (Filename.dirname path);
    let oc = open_out path in
    output_string oc "{}\n";
    close_out oc
  in
  let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
  let p segs = List.fold_left Filename.concat masc_root segs in
  (* top-level dated store: stale by filename month, fresh by future month *)
  let agent_core_old = p [ "agent-core-events"; "2020-01"; "01.jsonl" ] in
  let agent_core_fresh = p [ "agent-core-events"; "2999-01"; "01.jsonl" ] in
  (* logs: flat day files, stale by mtime *)
  let logs_old = p [ "logs"; "system_log_2020-01-01.jsonl" ] in
  let logs_fresh = p [ "logs"; "system_log_2999-01-01.jsonl" ] in
  (* keeper-scoped dated store *)
  let turn_old = p [ "keepers"; "keeper-a"; "turn-records"; "2020-01"; "01.jsonl" ] in
  let provider_input_old =
    p [ "keepers"; "keeper-a"; "provider-inputs"; "2020-01"; "01.jsonl" ]
  in
  (* keeper-scoped flat stores *)
  let raw_old = p [ "keepers"; "keeper-a"; "raw-traces"; "turn-old.jsonl" ] in
  let manifest_old = p [ "keepers"; "keeper-a"; "runtime-manifests"; "trace-x.jsonl.1" ] in
  let manifest_fresh = p [ "keepers"; "keeper-a"; "runtime-manifests"; "trace-x.jsonl" ] in
  (* costs and audit-approvals are dated stores at the root. *)
  let costs_old = p [ "costs"; "2020-01"; "01.jsonl" ] in
  let costs_fresh = p [ "costs"; "2999-01"; "01.jsonl" ] in
  let approvals_old = p [ "audit-approvals"; "2020-01"; "01.jsonl" ] in
  (* messages/: flat .json files, stale by mtime — the dated pruner was a
     no-op on this layout the whole time it sat on the dated list. *)
  let message_old = p [ "messages"; "000000001_bravo_wmsg-old_broadcast.json" ] in
  let message_fresh = p [ "messages"; "000000002_bravo_wmsg-new_broadcast.json" ] in
  (* Pruned on append by their own handle until the pass took them over:
     provider usage history at 16 days, wire capture at its own setting
     (3 days by default). *)
  let provider_usage_old = p [ "provider_usage_history"; "2020-01"; "01.jsonl" ] in
  let wire_capture_old = p [ "wire-capture"; "2020-01"; "01.jsonl" ] in
  (* Verdicts are kept. *)
  let verdicts_old = p [ "verdicts"; "2020-01"; "01.jsonl" ] in
  (* reaction-ledger: versioned generation dir between store and months. *)
  let reaction_old = p [ "keepers"; "keeper-a"; "reaction-ledger"; "v7"; "2020-01"; "01.jsonl" ] in
  let reaction_fresh = p [ "keepers"; "keeper-a"; "reaction-ledger"; "v7"; "2999-01"; "01.jsonl" ] in
  List.iter
    write
    [ agent_core_old
    ; agent_core_fresh
    ; logs_old
    ; logs_fresh
    ; turn_old
    ; provider_input_old
    ; raw_old
    ; manifest_old
    ; manifest_fresh
    ; costs_old
    ; costs_fresh
    ; approvals_old
    ; message_old
    ; message_fresh
    ; reaction_old
    ; reaction_fresh
    ; provider_usage_old
    ; wire_capture_old
    ; verdicts_old
    ];
  List.iter
    (fun f -> Unix.utimes f old_ts old_ts)
    [ logs_old; raw_old; manifest_old; message_old ];
  let n = SM.prune_shared_jsonl_stores ~days:30 ~masc_root in
  Alcotest.(check int) "twelve stale files pruned" 12 n;
  Alcotest.(check bool)
    "stale provider usage day removed" false (Sys.file_exists provider_usage_old);
  Alcotest.(check bool)
    "stale wire capture day removed" false (Sys.file_exists wire_capture_old);
  Alcotest.(check bool) "kept verdicts day stays" true (Sys.file_exists verdicts_old);
  Alcotest.(check bool) "stale message removed" false (Sys.file_exists message_old);
  Alcotest.(check bool) "fresh message kept" true (Sys.file_exists message_fresh);
  Alcotest.(check bool)
    "stale reaction-ledger day removed" false (Sys.file_exists reaction_old);
  Alcotest.(check bool)
    "fresh reaction-ledger day kept" true (Sys.file_exists reaction_fresh);
  Alcotest.(check bool) "stale costs day removed" false (Sys.file_exists costs_old);
  Alcotest.(check bool) "future costs day kept" true (Sys.file_exists costs_fresh);
  Alcotest.(check bool)
    "stale audit-approvals day removed" false (Sys.file_exists approvals_old);
  Alcotest.(check bool) "stale agent-core-events day removed" false (Sys.file_exists agent_core_old);
  Alcotest.(check bool) "future agent-core-events day kept" true (Sys.file_exists agent_core_fresh);
  Alcotest.(check bool) "stale log day removed" false (Sys.file_exists logs_old);
  Alcotest.(check bool) "fresh log day kept" true (Sys.file_exists logs_fresh);
  Alcotest.(check bool) "stale turn-records day removed" false (Sys.file_exists turn_old);
  Alcotest.(check bool)
    "stale provider-inputs day removed"
    false
    (Sys.file_exists provider_input_old);
  Alcotest.(check bool) "stale raw-trace removed" false (Sys.file_exists raw_old);
  Alcotest.(check bool)
    "stale manifest rotation removed" false (Sys.file_exists manifest_old);
  Alcotest.(check bool) "fresh manifest kept" true (Sys.file_exists manifest_fresh)

let test_prune_logs_extensions_nested_and_empty_dirs () =
  let base_path = fresh_dir "masc_logs_prune" in
  let outside = fresh_dir "masc_logs_outside" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let p segs = List.fold_left Filename.concat masc_root segs in
  let write path =
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_text path (fun oc -> output_string oc "log line\n")
  in
  let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
  let old_files =
    [ p [ "logs"; "masc-start-old.log" ]
    ; p [ "logs"; "masc-start-old.log.1" ]
    ; p [ "logs"; "system_log_old.jsonl" ]
    ; p [ "logs"; "system_log_old.jsonl.2" ]
    ; p [ "logs"; "masc-start-old.log.bak" ]
    ; p [ "logs"; "nested"; "deep"; "tui.log" ]
    ; p [ "logs"; "d1"; "d2"; "d3"; "d4"; "depth4.log.1" ]
    ; p [ "logs"; "keep1"; "keep2"; "keep3"; "keep4"; "keep5"; "depth5.log" ]
    ; p [ "logs"; "mixed"; "old.log" ]
    ]
  in
  let fresh_files =
    [ p [ "logs"; "masc-start-fresh.log" ]
    ; p [ "logs"; "masc-start-fresh.log.3" ]
    ; p [ "logs"; "mixed"; "fresh.log" ]
    ]
  in
  let outside_old = Filename.concat outside "old.log" in
  let empty_preexisting = p [ "logs"; "empty-preexisting" ] in
  List.iter write (outside_old :: old_files @ fresh_files);
  Fs_compat.mkdir_p empty_preexisting;
  List.iter (fun f -> Unix.utimes f old_ts old_ts) (outside_old :: old_files);
  Unix.symlink outside (p [ "logs"; "symlink-sub" ]);
  Alcotest.(check int) "days=0 removes nothing" 0
    (SM.prune_shared_jsonl_stores ~days:0 ~masc_root);
  Alcotest.(check bool) "days=0 keeps empty subdir" true (Sys.file_exists empty_preexisting);
  Alcotest.(check int) "seven stale log/jsonl files pruned up to depth 4" 7
    (SM.prune_shared_jsonl_stores ~days:30 ~masc_root);
  Alcotest.(check bool) "logs root itself preserved" true (Sys.file_exists (p [ "logs" ]));
  List.iter
    (fun path ->
       Alcotest.(check bool) ("pruned: " ^ path) false (Sys.file_exists path))
    [ p [ "logs"; "masc-start-old.log" ]
    ; p [ "logs"; "masc-start-old.log.1" ]
    ; p [ "logs"; "system_log_old.jsonl" ]
    ; p [ "logs"; "system_log_old.jsonl.2" ]
    ; p [ "logs"; "nested"; "deep"; "tui.log" ]
    ; p [ "logs"; "d1"; "d2"; "d3"; "d4"; "depth4.log.1" ]
    ; p [ "logs"; "mixed"; "old.log" ]
    ; empty_preexisting
    ; p [ "logs"; "nested"; "deep" ]
    ; p [ "logs"; "nested" ]
    ; p [ "logs"; "d1"; "d2"; "d3"; "d4" ]
    ; p [ "logs"; "d1" ]
    ];
  List.iter
    (fun path ->
       Alcotest.(check bool) ("kept: " ^ path) true (Sys.file_exists path))
    [ p [ "logs"; "masc-start-old.log.bak" ]
    ; p [ "logs"; "masc-start-fresh.log" ]
    ; p [ "logs"; "masc-start-fresh.log.3" ]
    ; p [ "logs"; "mixed"; "fresh.log" ]
    ; p [ "logs"; "mixed" ]
    ; p [ "logs"; "keep1"; "keep2"; "keep3"; "keep4"; "keep5"; "depth5.log" ]
    ; p [ "logs"; "symlink-sub" ]
    ; outside_old
    ]

(* The patchbay rack counts the passage lines and shows the time of the
   oldest one. A pass that removes passage day files announces [patchbay] once,
   however many it removed; a pass that removes only other stores' files, or
   nothing, does not. *)
let test_passage_prune_announces_the_patchbay () =
  let module Store = Dated_jsonl.Store in
  let base_path = fresh_dir "masc_passage_prune" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let root = Store.root_of_masc_dir masc_root in
  let old_day_file location ~days_ago =
    let dated = Store.dated_path location ~ts:(Unix.gettimeofday () -. (days_ago *. 86_400.)) in
    Fs_compat.mkdir_p (Filename.dirname dated.path);
    Out_channel.with_open_text dated.path (fun oc -> output_string oc "{}\n");
    dated.path
  in
  let prune () = ignore (SM.prune_shared_jsonl_stores ~days:30 ~masc_root : int) in
  let heard = ref 0 in
  let id = Printf.sprintf "passage-prune-patchbay-%d" (Unix.getpid ()) in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Masc.Workspace_dataset_event.event_type)
             && Masc.Workspace_dataset_event.of_fields fields
                = Ok Masc.Workspace_dataset_event.Patchbay ->
          incr heard
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external id)
    (fun () ->
      let costs = old_day_file (Store.at root Store.Root.Costs) ~days_ago:400. in
      prune ();
      Alcotest.(check bool) "the old costs day file is gone" false (Sys.file_exists costs);
      Alcotest.(check int) "another store's removed day does not announce the patchbay" 0 !heard;
      let passages = Store.at root Store.Root.Patchbay_passages in
      let files =
        [ old_day_file passages ~days_ago:400.; old_day_file passages ~days_ago:401. ]
      in
      prune ();
      Alcotest.(check (list bool)) "both old passage day files are gone" [ false; false ]
        (List.map Sys.file_exists files);
      Alcotest.(check int) "removing passage day files announces the patchbay once" 1 !heard;
      prune ();
      Alcotest.(check int) "a pass that removed nothing does not announce" 1 !heard)

(* An excluded keeper is named; the names a base path declares are the file
   names of the .toml files of its keepers directory. Every other file there
   (memory stores share the directory) declares nobody, and so does a .toml
   whose name is not a Keeper name. *)
let test_unknown_system_one_exclusions_come_from_declarations () =
  let root = fresh_dir "masc_system_one_exclusions" in
  List.iter
    (fun name ->
       Out_channel.with_open_text (Filename.concat root name) (fun oc -> output_string oc ""))
    [ "alpha.toml"; "beta.toml"; "Foo.toml"; "alpha.memory-current.json" ];
  Masc_test_deps.with_system_one_policy
    { (Masc_test_deps.shipped_system_one ()) with excluded_keepers = [ "alpha"; "gamma"; "Foo" ] }
    (fun () ->
       Alcotest.(check (list string)) "declared names are the Keeper-named tomls"
         [ "alpha"; "beta" ]
         (SM.declared_keeper_names ~keepers_dir:root
          |> Result.get_ok
          |> List.sort compare);
       Alcotest.(check (list string)) "gamma and Foo are no keepers" [ "gamma"; "Foo" ]
         (SM.unknown_system_one_exclusions ~keepers_dir:root |> Result.get_ok));
  let missing = Filename.concat root "missing" in
  Alcotest.(check bool) "a missing directory is a read failure" true
    (Result.is_error (SM.declared_keeper_names ~keepers_dir:missing));
  Alcotest.(check bool)
    "an unreadable directory cannot accuse every excluded keeper"
    true
    (Result.is_error (SM.unknown_system_one_exclusions ~keepers_dir:missing))

(* alpha.toml names beta inside. The declaration index refuses that file under
   both names, so excluding beta excludes nobody and has to be reported. *)
let test_a_name_inside_a_file_declares_nobody () =
  let root = fresh_dir "masc_system_one_exclusion_mismatch" in
  let path = Filename.concat root "alpha.toml" in
  Out_channel.with_open_text path (fun oc ->
    output_string oc "[keeper]\nname = \"beta\"\ninstructions = \"Collect.\"\n");
  (match Masc.Keeper_types_profile_toml.discover_keeper_toml_path path with
   | Loaded { keeper_name; _ } ->
     Alcotest.(check string) "the file loads and names beta" "beta"
       (Keeper_id.Keeper_name.to_string keeper_name)
   | Invalid { error; _ } | Not_a_keeper { error } ->
     Alcotest.fail (Masc.Keeper_types_profile_toml.keeper_toml_load_error_to_string error));
  Masc_test_deps.with_system_one_policy
    { (Masc_test_deps.shipped_system_one ()) with excluded_keepers = [ "alpha"; "beta" ] }
    (fun () ->
       Alcotest.(check (list string)) "beta is no keeper" [ "beta" ]
         (SM.unknown_system_one_exclusions ~keepers_dir:root |> Result.get_ok))

(* Keep live-referenced and recent settled executions, remove aged settled. *)
let test_prune_settled_verifier_executions () =
  let base_path = fresh_dir "masc_verifier_execution_prune" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  Fs_compat.mkdir_p masc_root;
  let store =
    Masc.Lane_addon_store.create ~root:(Masc.Lane_addon_store.directory ~masc_dir:masc_root)
  in
  let live_req = `Assoc [ "input", `String "active-review" ] in
  (match
     Masc.Lane_addon_tool_request_owner.retain
       ~store
       ~scope:Masc.Verifier_review_owner.scope
       ~request_id:"verif-live:attempt-0"
       ~installation_id:"inst-1"
       ~package_id:"pkg-1"
       ~tool:"verifier_review"
       ~summary:`Null
       ~request:live_req
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Masc.Lane_addon_tool_request_owner.error_to_string err));
  let live_digest =
    match Masc.Lane_addon_tool_request_owner.request_digest live_req with
    | Ok d -> d
    | Error d -> Alcotest.fail d
  in
  let settled_old_digest = String.make 64 'b' in
  let settled_fresh_digest = String.make 64 'c' in
  let exec_root = Filename.concat masc_root "verifier-executions" in
  let now = 1_800_000_000.0 in
  let old_ts = now -. (40.0 *. Masc_time_constants.day) in
  let fresh_ts = now -. 60.0 in
  let mk_exec digest ts =
    let dir = Filename.concat exec_root digest in
    let file = Filename.concat dir "journal.json" in
    Fs_compat.mkdir_p dir;
    Fs_compat.save_file file "{}";
    Unix.utimes file ts ts;
    Unix.utimes dir ts ts;
    dir
  in
  let live_dir = mk_exec live_digest old_ts in
  let old_dir = mk_exec settled_old_digest old_ts in
  let fresh_dir_exec = mk_exec settled_fresh_digest fresh_ts in
  (* A review record that cannot be read may name any execution, so the prune
     removes none while there is one. *)
  let unreadable_record =
    List.fold_left
      Filename.concat
      (Masc.Lane_addon_store.root store)
      [ Masc.Lane_addon_store.tool_request_owners_directory
      ; Agent_core_sha256.hex Masc.Verifier_review_owner.scope
      ; Agent_core_sha256.hex "verif-unreadable:attempt-0" ^ ".json"
      ]
  in
  (match Fs_compat.save_file_atomic_strict unreadable_record "{" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match SM.prune_settled_verifier_executions ~now ~base_path ~days:30 () with
   | Error _ -> ()
   | Ok n -> Alcotest.failf "pruned %d executions past an unreadable review record" n);
  Alcotest.(check bool) "nothing removed past an unreadable record" true (Sys.file_exists old_dir);
  Sys.remove unreadable_record;
  let removed =
    match SM.prune_settled_verifier_executions ~now ~base_path ~days:30 () with
    | Ok n -> n
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check int) "only aged settled verifier execution removed" 1 removed;
  Alcotest.(check bool) "aged settled execution removed" false (Sys.file_exists old_dir);
  Alcotest.(check bool) "live referenced execution kept even if old" true (Sys.file_exists live_dir);
  Alcotest.(check bool) "fresh settled execution kept" true (Sys.file_exists fresh_dir_exec)

(* A folder whose request body is in the store is kept on the body's name. The
   records are read only for a folder without one, and then they decide. *)
let test_prune_verifier_executions_reads_records_only_without_a_body () =
  let base_path = fresh_dir "masc_verifier_execution_bodies" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  Fs_compat.mkdir_p masc_root;
  let store =
    Masc.Lane_addon_store.create ~root:(Masc.Lane_addon_store.directory ~masc_dir:masc_root)
  in
  let scope = Masc.Verifier_review_owner.scope in
  let now = 1_800_000_000.0 in
  let old_ts = now -. (40.0 *. Masc_time_constants.day) in
  let retained_execution name =
    let request = `Assoc [ "input", `String name ] in
    (match
       Masc.Lane_addon_tool_request_owner.retain
         ~store
         ~scope
         ~request_id:(name ^ ":attempt-0")
         ~installation_id:"inst-1"
         ~package_id:"pkg-1"
         ~tool:"verifier_review"
         ~summary:`Null
         ~request
     with
     | Ok () -> ()
     | Error err -> Alcotest.fail (Masc.Lane_addon_tool_request_owner.error_to_string err));
    match Masc.Lane_addon_tool_request_owner.request_digest request with
    | Error detail -> Alcotest.fail detail
    | Ok digest ->
      let dir = Filename.concat (Filename.concat masc_root "verifier-executions") digest in
      let file = Filename.concat dir "journal.json" in
      Fs_compat.mkdir_p dir;
      Fs_compat.save_file file "{}";
      Unix.utimes file old_ts old_ts;
      Unix.utimes dir old_ts old_ts;
      digest, dir
  in
  let prune () = SM.prune_settled_verifier_executions ~now ~base_path ~days:30 () in
  let _, with_body = retained_execution "verif-with-body" in
  let digest, without_body = retained_execution "verif-without-body" in
  let unreadable_record =
    List.fold_left
      Filename.concat
      (Masc.Lane_addon_store.root store)
      [ Masc.Lane_addon_store.tool_request_owners_directory
      ; Agent_core_sha256.hex scope
      ; Agent_core_sha256.hex "verif-unreadable:attempt-0" ^ ".json"
      ]
  in
  (match Fs_compat.save_file_atomic_strict unreadable_record "{" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (result int string)) "every body is there, so no record is read" (Ok 0) (prune ());
  Sys.remove
    (Filename.concat
       (Masc.Lane_addon_store.root store)
       (Masc.Lane_addon_store.tool_request_body_path ~scope ~request_digest:digest));
  (match prune () with
   | Error _ -> ()
   | Ok n -> Alcotest.failf "pruned %d executions without reading the records" n);
  Sys.remove unreadable_record;
  Alcotest.(check (result int string)) "a record still names the folder without a body" (Ok 0) (prune ());
  Alcotest.(check bool) "folder with a body kept" true (Sys.file_exists with_body);
  Alcotest.(check bool) "folder named by a record kept" true (Sys.file_exists without_body)

let test_prune_terminal_shutdown_operations_and_empty_dirs () =
  Eio_main.run @@ fun _env ->
  let base_path = fresh_dir "masc_shutdown_ops_prune" in
  let config = Masc.Workspace.default_config base_path in
  let ops_root =
    Filename.concat
      (Masc.Workspace.keepers_runtime_dir config)
      (Common.keeper_runtime_store_dirname Common.Keeper_shutdown_operations)
  in
  let empty_legacy_dir = Filename.concat ops_root "_legacy-empty" in
  Fs_compat.mkdir_p empty_legacy_dir;
  let now = 1_800_000_000.0 in
  let old_ts = now -. (40.0 *. Masc_time_constants.day) in
  let trace_id =
    match Keeper_id.Trace_id.of_string "trace-shutdown-prune-test" with
    | Ok id -> id
    | Error detail -> Alcotest.fail detail
  in
  let digest =
    match Masc.Keeper_meta_json.Snapshot_digest.of_string (String.make 64 'd') with
    | Ok d -> d
    | Error detail -> Alcotest.fail detail
  in
  let cleanup_evidence =
    { Masc.Keeper_shutdown_types.settled_task_ids = []
    ; pending_confirms_removed = 0
    ; meta_snapshot_digest = digest
    }
  in
  let mk_op ~keeper_name ~reason ~phase =
    let op_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
    let op : Masc.Keeper_shutdown_types.t =
      { schema_version = Masc.Keeper_shutdown_types.schema_version
      ; revision = 1
      ; operation_id = op_id
      ; keeper_name
      ; lane_ownership = Dormant_meta
      ; trace_id
      ; actor = "test"
      ; cleanup_intent = { reason; remove_session = false }
      ; turn_disposition = No_inflight_turn
      ; expected_backlog_version = 1
      ; owned_task_ids = []
      ; join_evidence = None
      ; phase
      ; created_at = "2026-01-01T00:00:00Z"
      ; updated_at = "2026-01-01T00:00:00Z"
      }
    in
    (match Masc.Keeper_shutdown_store.persist_new ~config op with
     | Ok () -> ()
     | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err));
    match Masc.Keeper_shutdown_store.path ~config ~keeper_name op_id with
    | Ok p ->
      Unix.utimes p old_ts old_ts;
      p
    | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)
  in
  let settled_path =
    mk_op
      ~keeper_name:"settled-keeper"
      ~reason:Masc.Keeper_shutdown_types.Operator_stop_retain_meta
      ~phase:
        (Masc.Keeper_shutdown_types.Finalized
           { cleanup = cleanup_evidence
           ; meta_removed = false
           ; session_removed = false
           ; registry_unregistered = true
           ; completion = Masc.Keeper_shutdown_types.Completion_not_requested
           })
  in
  let blocked_path =
    mk_op
      ~keeper_name:"blocked-keeper"
      ~reason:Masc.Keeper_shutdown_types.Operator_stop_retain_meta
      ~phase:(Masc.Keeper_shutdown_types.Blocked { stage = Task_settlement; detail = "pending" })
  in
  let purge_path =
    mk_op
      ~keeper_name:"purged-keeper"
      ~reason:(Masc.Keeper_shutdown_types.Dashboard_keeper_purge { requested_name = "purged-keeper" })
      ~phase:
        (Masc.Keeper_shutdown_types.Finalized
           { cleanup = cleanup_evidence
           ; meta_removed = true
           ; session_removed = false
           ; registry_unregistered = true
           ; completion = Masc.Keeper_shutdown_types.Completion_delivered Dashboard_keeper_purged
           })
  in
  let corrupt_dir = Filename.concat ops_root "_corrupt-keeper" in
  Fs_compat.mkdir_p corrupt_dir;
  let corrupt_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
  let corrupt_path =
    Filename.concat corrupt_dir (Masc.Keeper_shutdown_types.Operation_id.to_string corrupt_id ^ ".json")
  in
  Fs_compat.save_file corrupt_path "{not valid json";
  Unix.utimes corrupt_path old_ts old_ts;
  let report =
    match
      Masc.Keeper_shutdown_store.prune_terminal_and_empty_dirs
        ~now
        ~config
        ~older_than_seconds:(30.0 *. Masc_time_constants.day)
        ()
    with
    | Ok r -> r
    | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)
  in
  Alcotest.(check int) "one aged terminal operation pruned" 1 report.pruned_operations;
  Alcotest.(check int) "two empty owner dirs pruned (settled + legacy empty)" 2 report.pruned_empty_dirs;
  Alcotest.(check bool) "legacy empty dir removed" false (Sys.file_exists empty_legacy_dir);
  Alcotest.(check bool) "settled op removed" false (Sys.file_exists settled_path);
  Alcotest.(check bool) "settled keeper dir removed" false (Sys.file_exists (Filename.dirname settled_path));
  Alcotest.(check bool) "blocked op preserved" true (Sys.file_exists blocked_path);
  Alcotest.(check bool) "dashboard purge receipt preserved" true (Sys.file_exists purge_path);
  Alcotest.(check bool) "corrupt record preserved" true (Sys.file_exists corrupt_path)

let test_sweep_atomic_orphans_removes_dead_stage_and_preserves_flocked () =
  let base_path = fresh_dir "masc_atomic_orphan_sweep" in
  let config_keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  Fs_compat.mkdir_p masc_root;
  Fs_compat.mkdir_p config_keepers;
  let reviews = Filename.concat masc_root Masc.World_memory_review.dirname in
  Fs_compat.mkdir_p reviews;
  let review_stage = Filename.concat reviews ".private_jsonl_dead_0123.stage" in
  let published = Filename.concat reviews (String.make 64 'a' ^ ".json") in
  Fs_compat.save_file review_stage "interrupted decision\n";
  Fs_compat.save_file published "published decision\n";
  let dead_stage = Filename.concat masc_root ".private_jsonl_dead_0001.stage" in
  let live_stage = Filename.concat masc_root ".private_jsonl_live_0002.stage" in
  let nonempty_atomic = Filename.concat masc_root ".atomic_99999_0.tmp" in
  let config_nonempty_atomic = Filename.concat config_keepers ".atomic_ext_88.tmp" in
  Fs_compat.save_file dead_stage "partial dead write\n";
  Fs_compat.save_file live_stage "active writer stage\n";
  Fs_compat.save_file nonempty_atomic "uncommitted payload";
  Fs_compat.save_file config_nonempty_atomic "config uncommitted payload";
  (* Live in-flight open_atomic_temp_file writer must NEVER be deleted or moved. *)
  let live_atomic_path, live_atomic_ch =
    Fs_compat.open_atomic_temp_file ~temp_dir:masc_root ()
  in
  let live_fd = Unix.openfile live_stage [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
  Fun.protect
    ~finally:(fun () ->
      close_out_noerr live_atomic_ch;
      (try Unix.unlink live_atomic_path with Unix.Unix_error _ -> ());
      Unix.close live_fd)
    (fun () ->
       output_string live_atomic_ch "in-flight atomic write";
       flush live_atomic_ch;
       Alcotest.(check bool) "acquire stage flock on live stage" true
         (Fs_compat.try_lock_stage_fd_for_testing live_fd);
       let report = SM.sweep_atomic_orphans ~base_path in
       Alcotest.(check int) "zero failures" 0 (List.length report.failures);
       Alcotest.(check int) "root and personal review stages unlinked" 2 report.deleted;
       Alcotest.(check bool) "dead decision stage gone" false (Sys.file_exists review_stage);
       Alcotest.(check string) "published personal file untouched" "published decision\n"
         (In_channel.with_open_bin published In_channel.input_all);
       Alcotest.(check int) "2 dead nonempty atomics preserved (masc_root + config_keepers)" 2 report.preserved;
       Alcotest.(check bool) "dead stage gone" false (Sys.file_exists dead_stage);
       Alcotest.(check bool) "live flocked stage untouched" true (Sys.file_exists live_stage);
       Alcotest.(check bool) "live in-flight atomic temp file untouched" true (Sys.file_exists live_atomic_path);
       Alcotest.(check bool) "no unclassified .masc/.recovered created" false
         (Sys.file_exists (Filename.concat masc_root ".recovered"));
       Alcotest.(check bool) "no unclassified <config_keepers>/.recovered created" false
         (Sys.file_exists (Filename.concat config_keepers ".recovered"));
       Alcotest.(check bool) "in-workspace orphan preserved inside classified fs-publication-recovery" true
         (Sys.file_exists
            (List.fold_left Filename.concat masc_root
               [ Fs_compat.Publication_recovery.directory_leaf; ".recovered"; "root"; ".atomic_99999_0.tmp" ]));
       Alcotest.(check bool) "config_keepers orphan routed into classified fs-publication-recovery" true
         (Sys.file_exists
            (List.fold_left Filename.concat masc_root
               [ Fs_compat.Publication_recovery.directory_leaf; ".recovered"; "root"; ".atomic_ext_88.tmp" ]));
       match Tool_blob_maintenance.unclassified_entries ~base_path Server_tool_blob_scope.scope with
       | Ok entries ->
         Alcotest.(check (list string)) "blob scope has zero unclassified entries" []
           (List.map Tool_blob_maintenance.unclassified_entry_to_string entries)
       | Error err -> Alcotest.fail (Tool_blob_maintenance.error_to_string err))

let test_sweep_stale_durable_locks_respects_held_and_targets () =
  let base_path = fresh_dir "masc_stale_locks" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let keepers_cfg = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p masc_root;
  Fs_compat.mkdir_p keepers_cfg;
  (* 1. Antigravity prepare locks (File_lock_eio-owned) *)
  let dead_agy_lock =
    Runtime_antigravity_home.keeper_prepare_lock_path ~runtime_root:masc_root ~owner_leaf:"deadleaf"
  in
  let live_agy_lock =
    Runtime_antigravity_home.keeper_prepare_lock_path ~runtime_root:masc_root ~owner_leaf:"liveleaf"
  in
  let live_agy_home =
    Runtime_antigravity_home.keeper_home_dir ~runtime_root:masc_root ~owner_leaf:"liveleaf"
  in
  Fs_compat.save_file dead_agy_lock "";
  Fs_compat.save_file live_agy_lock "";
  Fs_compat.mkdir_p live_agy_home;
  (* 2. Artifact draft locks (Fs_compat private JSONL stable locks) *)
  let drafts_dir = Filename.concat masc_root Masc.Artifact_draft_store.dirname in
  Fs_compat.mkdir_p drafts_dir;
  let dead_draft_lock = Filename.concat drafts_dir "gone.json.lock" in
  let held_draft_data = Filename.concat drafts_dir "held.json" in
  let held_draft_lock = Filename.concat drafts_dir "held.json.lock" in
  Fs_compat.save_file dead_draft_lock "1";
  let missing_draft_snapshot =
    match Fs_compat.read_private_jsonl_durable_locked_result held_draft_data ~after:None with
    | Ok snap -> Fs_compat.snapshot_of_read snap
    | Error err -> Alcotest.fail (Fs_compat.private_jsonl_transaction_error_to_string err)
  in
  (* 3. Trace checkpoint locks (File_lock_eio-owned): one dead, one held *)
  let traces_dir = Filename.concat masc_root Workspace_init.traces_dirname in
  Fs_compat.mkdir_p traces_dir;
  let dead_trace_lock = Filename.concat traces_dir "dead-session.checkpoint.lock" in
  let held_trace_lock = Filename.concat traces_dir "live-session.checkpoint.lock" in
  Fs_compat.save_file dead_trace_lock "";
  Fs_compat.save_file held_trace_lock "";
  (* 4. Board attention candidate locks (Fs_compat private JSONL stable locks):
        declared keeper with TOML filename != internal name & sanitized segment,
        plus one retired keeper. The dot keeps the name valid while its
        segment gains a digest. A capital letter would make the name invalid
        (#55074), and an invalid declaration leaves the roster unknown, so the
        sweep would keep every board attention lock. *)
  let bac_dir = Filename.concat masc_root Masc.Keeper_board_attention_candidate.dirname in
  Fs_compat.mkdir_p bac_dir;
  let declared_name = "team.alpha" in
  Fs_compat.save_file (Filename.concat keepers_cfg "alias.toml")
    (Printf.sprintf "[keeper]\nname=%S\n" declared_name);
  let sanitized_alpha = Workspace_utils_backend_setup.sanitize_namespace_segment declared_name in
  let declared_bac_lock = Filename.concat bac_dir (sanitized_alpha ^ ".jsonl.lock") in
  let retired_bac_lock = Filename.concat bac_dir "retired.jsonl.lock" in
  Fs_compat.save_file declared_bac_lock "1";
  Fs_compat.save_file retired_bac_lock "1";
  (* Hold BOTH a real same-process Fs_compat private JSONL snapshot guard on
     held_draft_data (target still absent!) AND a File_lock_eio durable lock on
     held_trace_lock during the sweep. Verify neither is removed AND the
     same-process POSIX lockf on held_draft_lock is NEVER dropped! *)
  let child_saw_draft_locked = ref false in
  let report =
    match
      Fs_compat.with_private_jsonl_guard_result
        held_draft_data
        ~expected:(Fs_compat.Same_content missing_draft_snapshot)
        ~f:(fun () ->
          let r =
            match
              File_lock_eio.with_durable_lock ~lock_path:held_trace_lock (fun () ->
                SM.sweep_stale_durable_locks ~base_path)
            with
            | Ok r -> r
            | Error err -> Alcotest.fail (File_lock_eio.durable_lock_error_to_string err)
          in
          (* Prove our POSIX lockf on held_draft_lock survived the sweep intact! *)
          let pid =
            Unix.create_process
              "python3"
              [| "python3"
               ; "-c"
               ; "import fcntl, os, sys; fd = os.open(sys.argv[1], os.O_WRONLY); fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)"
               ; held_draft_lock
              |]
              Unix.stdin
              Unix.stdout
              Unix.stderr
          in
          let rec wait () =
            match Unix.waitpid [] pid with
            | _, status -> status
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
          in
          (match wait () with
           | Unix.WEXITED 0 -> child_saw_draft_locked := false
           | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
             child_saw_draft_locked := true);
          r)
    with
    | Fs_compat.Guard_executed { value; cleanup_failures = [] } -> value
    | Fs_compat.Guard_executed { cleanup_failures = _ :: _; _ } ->
      Alcotest.fail "private JSONL guard reported cleanup failures"
    | Fs_compat.Guard_refused _ ->
      Alcotest.fail "private JSONL guard refused entry on fresh missing snapshot"
  in
  Alcotest.(check bool) "same-process private JSONL POSIX lockf remained intact" true !child_saw_draft_locked;
  Alcotest.(check int) "4 unheld target-absent locks removed" 4 report.removed;
  Alcotest.(check int) "2 held locks kept (draft + trace)" 2 report.kept_held;
  Alcotest.(check int) "2 target/declared locks kept" 2 report.kept_target_present;
  Alcotest.(check int) "0 lock cleanup failures" 0 report.failed;
  Alcotest.(check bool) "dead antigravity lock removed" false (Sys.file_exists dead_agy_lock);
  Alcotest.(check bool) "live antigravity lock kept" true (Sys.file_exists live_agy_lock);
  Alcotest.(check bool) "dead draft lock removed" false (Sys.file_exists dead_draft_lock);
  Alcotest.(check bool) "held draft lock kept" true (Sys.file_exists held_draft_lock);
  Alcotest.(check bool) "dead trace lock removed" false (Sys.file_exists dead_trace_lock);
  Alcotest.(check bool) "held trace lock kept" true (Sys.file_exists held_trace_lock);
  Alcotest.(check bool) "sanitized declared keeper attention lock kept" true (Sys.file_exists declared_bac_lock);
  Alcotest.(check bool) "retired keeper attention lock removed" false (Sys.file_exists retired_bac_lock);
  (* Corrupt keeper TOML fails closed: preserves unknown board attention locks
     even while now-released draft/trace locks are cleaned up. *)
  Fs_compat.save_file (Filename.concat keepers_cfg "corrupt.toml") "[[[ invalid";
  let uncertain_bac_lock = Filename.concat bac_dir "uncertain.jsonl.lock" in
  Fs_compat.save_file uncertain_bac_lock "1";
  let corrupt_report = SM.sweep_stale_durable_locks ~base_path in
  Alcotest.(check int) "only the 2 now-released non-board locks removed" 2 corrupt_report.removed;
  Alcotest.(check bool) "board lock preserved fail-closed when roster corrupt" true
    (Sys.file_exists uncertain_bac_lock)

let test_sweep_stale_durable_locks_board_attention_partitions () =
  let base_path = fresh_dir "masc_stale_partition_locks" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let keepers_cfg = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let bap_dir = Filename.concat masc_root Masc.Keeper_board_attention_partition.dirname in
  Fs_compat.mkdir_p keepers_cfg;
  Fs_compat.mkdir_p bap_dir;
  let declared_name = "team.alpha" in
  Fs_compat.save_file (Filename.concat keepers_cfg "alias.toml")
    (Printf.sprintf "[keeper]\nname=%S\n" declared_name);
  let sanitized_alpha = Workspace_utils_backend_setup.sanitize_namespace_segment declared_name in
  let declared_bap_lock = Filename.concat bap_dir (sanitized_alpha ^ ".jsonl.lock") in
  let retired_bap_lock = Filename.concat bap_dir "retired.jsonl.lock" in
  let present_bap_data = Filename.concat bap_dir "present-data.jsonl" in
  let present_bap_lock = Filename.concat bap_dir "present-data.jsonl.lock" in
  let held_bap_data = Filename.concat bap_dir "held.jsonl" in
  let held_bap_lock = Filename.concat bap_dir "held.jsonl.lock" in
  Fs_compat.save_file declared_bap_lock "1";
  Fs_compat.save_file retired_bap_lock "1";
  Fs_compat.save_file present_bap_data "{}\n";
  Fs_compat.save_file present_bap_lock "1";
  let missing_bap_snapshot =
    match Fs_compat.read_private_jsonl_durable_locked_result held_bap_data ~after:None with
    | Ok snap -> Fs_compat.snapshot_of_read snap
    | Error err -> Alcotest.fail (Fs_compat.private_jsonl_transaction_error_to_string err)
  in
  let child_saw_partition_locked = ref false in
  let report =
    match
      Fs_compat.with_private_jsonl_guard_result
        held_bap_data
        ~expected:(Fs_compat.Same_content missing_bap_snapshot)
        ~f:(fun () ->
          let r = SM.sweep_stale_durable_locks ~base_path in
          let pid =
            Unix.create_process
              "python3"
              [| "python3"
               ; "-c"
               ; "import fcntl, os, sys; fd = os.open(sys.argv[1], os.O_WRONLY); fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)"
               ; held_bap_lock
              |]
              Unix.stdin
              Unix.stdout
              Unix.stderr
          in
          let rec wait () =
            match Unix.waitpid [] pid with
            | _, status -> status
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
          in
          (match wait () with
           | Unix.WEXITED 0 -> child_saw_partition_locked := false
           | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
             child_saw_partition_locked := true);
          r)
    with
    | Fs_compat.Guard_executed { value; cleanup_failures = [] } -> value
    | Fs_compat.Guard_executed { cleanup_failures = _ :: _; _ } ->
      Alcotest.fail "private JSONL guard reported cleanup failures"
    | Fs_compat.Guard_refused _ ->
      Alcotest.fail "private JSONL guard refused entry on fresh missing snapshot"
  in
  Alcotest.(check bool) "partition POSIX lockf remained intact" true !child_saw_partition_locked;
  Alcotest.(check int) "1 retired partition lock removed" 1 report.removed;
  Alcotest.(check int) "1 held partition lock kept" 1 report.kept_held;
  Alcotest.(check int) "2 declared/data-present partition locks kept" 2 report.kept_target_present;
  Alcotest.(check int) "0 lock cleanup failures" 0 report.failed;
  Alcotest.(check bool) "declared keeper partition lock kept" true (Sys.file_exists declared_bap_lock);
  Alcotest.(check bool) "retired keeper partition lock removed" false (Sys.file_exists retired_bap_lock);
  Alcotest.(check bool) "data-present partition lock kept" true (Sys.file_exists present_bap_lock);
  Alcotest.(check bool) "held partition lock kept" true (Sys.file_exists held_bap_lock);
  Fs_compat.save_file (Filename.concat keepers_cfg "corrupt.toml") "[[[ invalid";
  let uncertain_bap_lock = Filename.concat bap_dir "uncertain.jsonl.lock" in
  Fs_compat.save_file uncertain_bap_lock "1";
  let corrupt_report = SM.sweep_stale_durable_locks ~base_path in
  Alcotest.(check int) "no partition lock removed when keeper roster corrupt" 0 corrupt_report.removed;
  Alcotest.(check bool) "uncertain partition lock preserved fail-closed" true
    (Sys.file_exists uncertain_bap_lock);
  Alcotest.(check bool) "released held partition lock preserved fail-closed" true
    (Sys.file_exists held_bap_lock)

let test_sweep_stale_durable_locks_agents_and_runs () =
  let base_path = fresh_dir "masc_stale_fences" in
  let outside = fresh_dir "masc_stale_fences_outside" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let locks_dir = Filename.concat masc_root Config_dir_resolver.locks_dirname in
  let agents_dir = Filename.concat masc_root Workspace_utils_paths_backend.agents_dirname in
  let locks_agents_dir =
    Filename.concat locks_dir Workspace_utils_paths_backend.agents_dirname
  in
  let runs_dir = Filename.concat masc_root Masc.Run_eio.runs_dirname in
  let locks_runs_dir = Filename.concat locks_dir Masc.Run_eio.runs_dirname in
  List.iter Fs_compat.mkdir_p [ agents_dir; locks_agents_dir; runs_dir; locks_runs_dir ];
  (* Agent fences *)
  let dead_agent_fence = Filename.concat locks_agents_dir "dead.json.fence" in
  let live_agent_file = Filename.concat agents_dir "live.json" in
  let live_agent_fence = Filename.concat locks_agents_dir "live.json.fence" in
  let leased_agent_lease = Filename.concat locks_agents_dir "leased.json" in
  let leased_agent_fence = Filename.concat locks_agents_dir "leased.json.fence" in
  let held_agent_fence = Filename.concat locks_agents_dir "held.json.fence" in
  Fs_compat.save_file dead_agent_fence "";
  Fs_compat.save_file live_agent_file "{}";
  Fs_compat.save_file live_agent_fence "";
  Fs_compat.save_file leased_agent_lease "{}";
  Fs_compat.save_file leased_agent_fence "";
  Fs_compat.save_file held_agent_fence "";
  (* Run lock directories *)
  let dead_run_lock_dir = Filename.concat locks_runs_dir "dead-run" in
  let dead_run_fence = Filename.concat dead_run_lock_dir "run.json.fence" in
  let empty_run_lock_dir = Filename.concat locks_runs_dir "empty-orphan" in
  let live_run_dir = Filename.concat runs_dir "live-run" in
  let live_run_lock_dir = Filename.concat locks_runs_dir "live-run" in
  let live_run_fence = Filename.concat live_run_lock_dir "run.json.fence" in
  let leased_run_lock_dir = Filename.concat locks_runs_dir "leased-run" in
  let leased_run_lease = Filename.concat leased_run_lock_dir "run.json" in
  let leased_run_fence = Filename.concat leased_run_lock_dir "run.json.fence" in
  let held_run_lock_dir = Filename.concat locks_runs_dir "held-run" in
  let held_run_fence = Filename.concat held_run_lock_dir "run.json.fence" in
  let outside_fence = Filename.concat outside "keep.fence" in
  let symlink_run_lock_dir = Filename.concat locks_runs_dir "link-run" in
  List.iter
    Fs_compat.mkdir_p
    [ dead_run_lock_dir
    ; empty_run_lock_dir
    ; live_run_dir
    ; live_run_lock_dir
    ; leased_run_lock_dir
    ; held_run_lock_dir
    ];
  Fs_compat.save_file dead_run_fence "";
  Fs_compat.save_file live_run_fence "";
  Fs_compat.save_file leased_run_lease "{}";
  Fs_compat.save_file leased_run_fence "";
  Fs_compat.save_file held_run_fence "";
  Fs_compat.save_file outside_fence "";
  Unix.symlink outside symlink_run_lock_dir;
  let report =
    match
      File_lock_eio.with_durable_lock ~lock_path:held_agent_fence (fun () ->
        match
          File_lock_eio.with_durable_lock ~lock_path:held_run_fence (fun () ->
            SM.sweep_stale_durable_locks ~base_path)
        with
        | Ok r -> r
        | Error err -> Alcotest.fail (File_lock_eio.durable_lock_error_to_string err))
    with
    | Ok r -> r
    | Error err -> Alcotest.fail (File_lock_eio.durable_lock_error_to_string err)
  in
  Alcotest.(check int) "3 orphan lock artifacts removed" 3 report.removed;
  Alcotest.(check int) "2 held fences kept" 2 report.kept_held;
  Alcotest.(check int) "4 live/leased targets kept" 4 report.kept_target_present;
  Alcotest.(check int) "0 lock cleanup failures" 0 report.failed;
  Alcotest.(check bool) "dead agent fence removed" false (Sys.file_exists dead_agent_fence);
  Alcotest.(check bool) "live agent fence kept" true (Sys.file_exists live_agent_fence);
  Alcotest.(check bool) "leased agent fence kept" true (Sys.file_exists leased_agent_fence);
  Alcotest.(check bool) "held agent fence kept" true (Sys.file_exists held_agent_fence);
  Alcotest.(check bool) "dead run fence removed" false (Sys.file_exists dead_run_fence);
  Alcotest.(check bool) "dead run lock dir removed" false (Sys.file_exists dead_run_lock_dir);
  Alcotest.(check bool) "empty orphan run lock dir removed" false (Sys.file_exists empty_run_lock_dir);
  Alcotest.(check bool) "live run lock dir kept" true (Sys.file_exists live_run_fence);
  Alcotest.(check bool) "leased run fence kept" true (Sys.file_exists leased_run_fence);
  Alcotest.(check bool) "held run fence kept" true (Sys.file_exists held_run_fence);
  Alcotest.(check bool) "held run lock dir kept" true (Sys.file_exists held_run_lock_dir);
  Alcotest.(check bool) "symlink run lock dir untouched" true (Sys.file_exists outside_fence)

let test_sweep_preserves_run_leases_named_like_sidecars () =
  Eio_main.run @@ fun env ->
  let module Store = Backend.FileSystem in
  let base_path = fresh_dir "masc_run_leases" in
  let root = Common.masc_dir_from_base_path ~base_path in
  let db = Store.create ~fs:env#fs { Backend.base_path = root; node_id = "lease-test" } in
  let get = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Backend.show_error error)
  in
  let keys = [ "runs:direct.lock"; "runs:no-run-yet:run.json.lock" ] in
  let acquire owner key = get (Store.acquire_lock db ~key ~owner ~ttl_seconds:300) in
  List.iter (fun key -> Alcotest.(check bool) key true (acquire "worker" key)) keys;
  ignore (SM.sweep_stale_durable_locks ~base_path);
  Alcotest.(check (list bool)) "no second owner after the startup sweep"
    [ false; false ] (List.map (acquire "other") keys);
  List.iter (fun key ->
    Alcotest.(check bool) "the original lease still permits publication" true
      (Result.is_ok
         (get (Store.commit_under_lease db ~key ~owner:"worker" ~ttl_seconds:300 Fun.id)));
    Alcotest.(check bool) "release" true (get (Store.release_lock db ~key ~owner:"worker"))) keys;
  ignore (SM.sweep_stale_durable_locks ~base_path);
  List.iter (fun key ->
    let fence = get (Store.lease_fence_path db ~key) in
    Alcotest.(check bool) "orphaned fence removed" false (Sys.file_exists fence)) keys

let test_sweep_stale_durable_locks_verifications () =
  let base_path = fresh_dir "masc_stale_verif_locks" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let verif_dir =
    Filename.concat masc_root Workspace_verification_store.verifications_dirname
  in
  Fs_compat.mkdir_p verif_dir;
  let dead_lock = Filename.concat verif_dir "gone.json.lock" in
  let live_target = Filename.concat verif_dir "live.json" in
  let live_lock = Filename.concat verif_dir "live.json.lock" in
  let held_lock = Filename.concat verif_dir "held.json.lock" in
  let empty_stem_lock = Filename.concat verif_dir ".json.lock" in
  Fs_compat.save_file dead_lock "";
  Fs_compat.save_file live_target "{}";
  Fs_compat.save_file live_lock "";
  Fs_compat.save_file held_lock "";
  Fs_compat.save_file empty_stem_lock "";
  let report =
    match
      File_lock_eio.with_durable_lock ~lock_path:held_lock (fun () ->
        SM.sweep_stale_durable_locks ~base_path)
    with
    | Ok r -> r
    | Error err -> Alcotest.fail (File_lock_eio.durable_lock_error_to_string err)
  in
  Alcotest.(check int) "1 unheld target-absent verification lock removed" 1 report.removed;
  Alcotest.(check int) "1 held verification lock kept" 1 report.kept_held;
  Alcotest.(check int) "1 target-present verification lock kept" 1 report.kept_target_present;
  Alcotest.(check int) "0 lock cleanup failures" 0 report.failed;
  Alcotest.(check bool) "dead verification lock removed" false (Sys.file_exists dead_lock);
  Alcotest.(check bool) "live verification lock kept" true (Sys.file_exists live_lock);
  Alcotest.(check bool) "held verification lock kept" true (Sys.file_exists held_lock);
  Alcotest.(check bool) "empty-stem .json.lock ignored" true (Sys.file_exists empty_stem_lock)

let make_task_fixture ~id ~status : Masc_domain.task =
  { id
  ; title = id
  ; description = id
  ; task_status = status
  ; priority = 3
  ; files = []
  ; created_at = "2026-01-01T00:00:00Z"
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; execution_links = Masc_domain.no_execution_links
  ; handoff_context = None
  ; cycle_count = 0
  ; released_rejection_verification_id = None
  ; flaw_rejections = []
  }

let save_backlog_fixture ~masc_root tasks =
  let tasks_dir =
    Filename.concat masc_root Workspace_utils_paths_backend.tasks_dirname
  in
  Fs_compat.mkdir_p tasks_dir;
  let backlog : Masc_domain.backlog =
    { tasks
    ; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs
    ; pending_completion_rejections = []
    ; delivered_completion_rejections = []
    ; pending_completion_approvals = []
    ; task_deletion_receipts = []
    ; task_creation_receipts = []
    ; last_updated = "2026-01-01T00:00:00Z"
    ; version = 1
    }
  in
  Fs_compat.save_file
    (Filename.concat tasks_dir "backlog.json")
    (Yojson.Safe.to_string (Masc_domain.backlog_to_yojson backlog))

let test_sweep_stale_current_tasks_fail_closed_and_terminal_cleanup () =
  let base_path = fresh_dir "masc_current_tasks_sweep" in
  let outside = fresh_dir "masc_current_tasks_outside" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let ct_dir = Filename.concat masc_root Common.current_tasks_dirname in
  let tasks_dir = Filename.concat masc_root Workspace_utils_paths_backend.tasks_dirname in
  Fs_compat.mkdir_p ct_dir;
  Fs_compat.mkdir_p tasks_dir;
  let ptr hex = Filename.concat ct_dir (String.make 64 hex) in
  let p_todo = ptr '1' in
  let p_claimed = ptr '2' in
  let p_in_progress = ptr '3' in
  let p_awaiting = ptr '4' in
  let p_done = ptr '5' in
  let p_cancelled = ptr '6' in
  let p_unknown = ptr '7' in
  let p_blank = ptr '8' in
  let p_symlink = ptr '9' in
  let p_non_hex = Filename.concat ct_dir "notes.txt" in
  let outside_target = Filename.concat outside "sentinel" in
  Fs_compat.save_file outside_target "keep";
  Fs_compat.save_file p_todo "task-todo\n";
  Fs_compat.save_file p_claimed "task-claimed\n";
  Fs_compat.save_file p_in_progress "task-in-progress\n";
  Fs_compat.save_file p_awaiting "task-awaiting\n";
  Fs_compat.save_file p_done "task-done\n";
  Fs_compat.save_file p_cancelled "task-cancelled\n";
  Fs_compat.save_file p_unknown "task-unknown\n";
  Fs_compat.save_file p_blank "   \n";
  Fs_compat.save_file p_non_hex "task-done\n";
  Unix.symlink outside_target p_symlink;
  (* Missing primary backlog fails closed. *)
  let missing_report = SM.sweep_stale_current_tasks ~base_path in
  Alcotest.(check bool) "missing backlog skips pointer sweep" true
    missing_report.skipped_backlog_unavailable;
  Alcotest.(check int) "no pointer removed when backlog missing" 0
    missing_report.removed_stale_pointers;
  Alcotest.(check int) "no failures on missing backlog" 0 missing_report.failed;
  Alcotest.(check bool) "done pointer preserved when backlog missing" true (Sys.file_exists p_done);
  (* Corrupt primary backlog fails closed. *)
  Fs_compat.save_file (Filename.concat tasks_dir "backlog.json") "{invalid";
  let corrupt_report = SM.sweep_stale_current_tasks ~base_path in
  Alcotest.(check bool) "corrupt backlog skips pointer sweep" true
    corrupt_report.skipped_backlog_unavailable;
  Alcotest.(check int) "no pointer removed when backlog corrupt" 0
    corrupt_report.removed_stale_pointers;
  Alcotest.(check bool) "done pointer preserved when backlog corrupt" true (Sys.file_exists p_done);
  (* Valid primary backlog keeps active pointers and removes terminal/unknown/blank ones. *)
  save_backlog_fixture ~masc_root
    [ make_task_fixture ~id:"task-todo" ~status:Masc_domain.Todo
    ; make_task_fixture ~id:"task-claimed"
        ~status:(Masc_domain.Claimed { assignee = "k1"; claimed_at = "2026-01-01T00:00:00Z" })
    ; make_task_fixture ~id:"task-in-progress"
        ~status:(Masc_domain.InProgress { assignee = "k1"; started_at = "2026-01-01T00:00:00Z" })
    ; make_task_fixture ~id:"task-awaiting"
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "k1"
             ; started_at = "2026-01-01T00:00:00Z"
             ; submitted_at = "2026-01-01T00:01:00Z"
             ; verification_id = "verif-1"
             })
    ; make_task_fixture ~id:"task-done"
        ~status:
          (Masc_domain.Done
             { assignee = "k1"; completed_at = "2026-01-01T00:02:00Z"; notes = None })
    ; make_task_fixture ~id:"task-cancelled"
        ~status:
          (Masc_domain.Cancelled
             { cancelled_by = "k1"; cancelled_at = "2026-01-01T00:02:00Z"; reason = None })
    ];
  let report = SM.sweep_stale_current_tasks ~base_path in
  Alcotest.(check bool) "backlog available" false report.skipped_backlog_unavailable;
  Alcotest.(check int) "4 active pointers kept" 4 report.kept_active_pointers;
  Alcotest.(check int) "4 stale pointers removed" 4 report.removed_stale_pointers;
  Alcotest.(check int) "0 failures" 0 report.failed;
  List.iter
    (fun path -> Alcotest.(check bool) ("kept: " ^ path) true (Sys.file_exists path))
    [ p_todo; p_claimed; p_in_progress; p_awaiting; p_non_hex; p_symlink; outside_target ];
  List.iter
    (fun path -> Alcotest.(check bool) ("removed: " ^ path) false (Sys.file_exists path))
    [ p_done; p_cancelled; p_unknown; p_blank ]

let save_backlog_atomic_result ~masc_root tasks =
  let tasks_dir =
    Filename.concat masc_root Workspace_utils_paths_backend.tasks_dirname
  in
  Fs_compat.mkdir_p tasks_dir;
  let backlog : Masc_domain.backlog =
    { tasks
    ; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs
    ; pending_completion_rejections = []
    ; delivered_completion_rejections = []
    ; pending_completion_approvals = []
    ; task_deletion_receipts = []
    ; task_creation_receipts = []
    ; last_updated = "2026-01-01T00:00:00Z"
    ; version = 1
    }
  in
  Fs_compat.save_file_atomic_strict
    (Filename.concat tasks_dir "backlog.json")
    (Yojson.Safe.to_string (Masc_domain.backlog_to_yojson backlog))

let test_sweep_stale_current_tasks_preserves_concurrent_set_current_task () =
  let base_path = fresh_dir "masc_current_tasks_concurrent" in
  let config = Masc.Workspace.default_config base_path in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let ct_dir = Filename.concat masc_root Common.current_tasks_dirname in
  Fs_compat.mkdir_p ct_dir;
  let done_task =
    make_task_fixture ~id:"task-done-0"
      ~status:
        (Masc_domain.Done
           { assignee = "concurrent-claimer"
           ; completed_at = "2026-01-01T00:00:00Z"
           ; notes = None
           })
  in
  let fresh_task =
    make_task_fixture ~id:"task-fresh-1"
      ~status:
        (Masc_domain.Claimed
           { assignee = "concurrent-claimer"; claimed_at = "2026-01-01T00:01:00Z" })
  in
  (match save_backlog_atomic_result ~masc_root [ done_task ] with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("failed to seed backlog.json: " ^ msg));
  (match
     Masc.Task.Planning_eio.set_current_task
       config ~agent_name:"concurrent-claimer" ~task_id:"task-done-0"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("failed to seed initial pointer: " ^ msg));
  let stale_paths =
    List.init 30 (fun i -> Filename.concat ct_dir (Printf.sprintf "dead%060x" i))
  in
  let seed_stale_pointers () =
    List.iter (fun path -> Fs_compat.save_file path "task-done-0\n") stale_paths
  in
  seed_stale_pointers ();
  let stop = Atomic.make false in
  let claim_succeeded = Atomic.make false in
  let writer_error = Atomic.make None in
  let writer =
    Thread.create
      (fun () ->
         try
           let rec loop () =
             match save_backlog_atomic_result ~masc_root [ done_task; fresh_task ] with
             | Error msg -> Atomic.set writer_error (Some msg)
             | Ok () ->
               (match
                  Masc.Task.Planning_eio.set_current_task
                    config ~agent_name:"concurrent-claimer" ~task_id:"task-fresh-1"
                with
                | Error msg -> Atomic.set writer_error (Some msg)
                | Ok () ->
                  Atomic.set claim_succeeded true;
                  if not (Atomic.get stop)
                  then (
                    Unix.sleepf 0.001;
                    loop ()))
           in
           loop ()
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> Atomic.set writer_error (Some (Printexc.to_string exn)))
      ()
  in
  let sweep_failure =
    let rec run_sweeps iter =
      if iter > 15
      then None
      else (
        seed_stale_pointers ();
        let saw_claim_before_sweep = Atomic.get claim_succeeded in
        let report = SM.sweep_stale_current_tasks ~base_path in
        if report.skipped_backlog_unavailable
        then Some "unexpected skipped_backlog_unavailable during concurrent sweep"
        else if report.failed <> 0
        then Some (Printf.sprintf "unexpected sweep failures: %d" report.failed)
        else if saw_claim_before_sweep
        then (
          match
            Masc.Task.Planning_eio.get_current_task
              config ~agent_name:"concurrent-claimer"
          with
          | Some "task-fresh-1" -> run_sweeps (iter + 1)
          | Some other ->
            Some ("concurrent pointer overwritten with unexpected value: " ^ other)
          | None ->
            Some "concurrent sweep wiped fresh current_task pointer to None")
        else run_sweeps (iter + 1))
    in
    try run_sweeps 1 with
    | Eio.Cancel.Cancelled _ as exn ->
      Atomic.set stop true;
      Thread.join writer;
      raise exn
    | exn -> Some (Printexc.to_string exn)
  in
  Atomic.set stop true;
  Thread.join writer;
  (match Atomic.get writer_error with
   | None -> ()
   | Some msg -> Alcotest.fail ("concurrent writer failed: " ^ msg));
  (match sweep_failure with
   | None -> ()
   | Some msg -> Alcotest.fail msg);
  Alcotest.(check bool) "writer completed at least one claim" true (Atomic.get claim_succeeded);
  Alcotest.(check (option string))
    "concurrent claim pointer preserved after sweep"
    (Some "task-fresh-1")
    (Masc.Task.Planning_eio.get_current_task config ~agent_name:"concurrent-claimer")

let test_sweep_stale_current_tasks_handles_concurrent_atomic_backlog_replace () =
  let base_path = fresh_dir "masc_current_tasks_atomic_backlog" in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let ct_dir = Filename.concat masc_root Common.current_tasks_dirname in
  Fs_compat.mkdir_p ct_dir;
  let done_task =
    make_task_fixture ~id:"task-done-0"
      ~status:
        (Masc_domain.Done
           { assignee = "atomic-writer"
           ; completed_at = "2026-01-01T00:00:00Z"
           ; notes = None
           })
  in
  let active_task =
    make_task_fixture ~id:"task-active-1"
      ~status:
        (Masc_domain.Claimed
           { assignee = "atomic-writer"; claimed_at = "2026-01-01T00:01:00Z" })
  in
  let tasks = [ done_task; active_task ] in
  (match save_backlog_atomic_result ~masc_root tasks with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("failed to seed backlog.json: " ^ msg));
  let stale_paths =
    List.init 10 (fun i -> Filename.concat ct_dir (Printf.sprintf "cafe%060x" i))
  in
  let seed_stale_pointers () =
    List.iter (fun path -> Fs_compat.save_file path "task-done-0\n") stale_paths
  in
  seed_stale_pointers ();
  let stop = Atomic.make false in
  let writes_completed = Atomic.make 0 in
  let writer_error = Atomic.make None in
  let writer =
    Thread.create
      (fun () ->
         try
           let rec loop () =
             match save_backlog_atomic_result ~masc_root tasks with
             | Error msg -> Atomic.set writer_error (Some msg)
             | Ok () ->
               ignore (Atomic.fetch_and_add writes_completed 1);
               if not (Atomic.get stop)
               then (
                 Thread.yield ();
                 loop ())
           in
           loop ()
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> Atomic.set writer_error (Some (Printexc.to_string exn)))
      ()
  in
  let sweep_failure =
    Fun.protect
      ~finally:(fun () ->
        Atomic.set stop true;
        Thread.join writer)
      (fun () ->
         let rec run_sweeps iter =
           if iter > 25
           then None
           else (
             seed_stale_pointers ();
             let report = SM.sweep_stale_current_tasks ~base_path in
             if report.skipped_backlog_unavailable
             then
               Some
                 "unexpected skipped_backlog_unavailable during concurrent \
                  atomic backlog replace"
             else if report.failed <> 0
             then Some (Printf.sprintf "unexpected sweep failures: %d" report.failed)
             else run_sweeps (iter + 1))
         in
         try run_sweeps 1 with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> Some (Printexc.to_string exn))
  in
  (match Atomic.get writer_error with
   | None -> ()
   | Some msg -> Alcotest.fail ("concurrent atomic backlog writer failed: " ^ msg));
  (match sweep_failure with
   | None -> ()
   | Some msg -> Alcotest.fail msg);
  Alcotest.(check bool)
    "writer completed at least one atomic backlog rewrite"
    true
    (Atomic.get writes_completed > 0)

let test_sweep_stale_current_tasks_aborts_on_mid_sweep_change () =
  (* Part A: [with_pointer_lock] serializes a concurrent [set_current_task]
     updating a Done pointer after [backlog.json] transitions to Claimed. *)
  let base_a = fresh_dir "masc_current_tasks_lock_serial" in
  let config_a = Masc.Workspace.default_config base_a in
  let masc_a = Common.masc_dir_from_base_path ~base_path:base_a in
  let done_a =
    make_task_fixture ~id:"task-transition"
      ~status:
        (Masc_domain.Done
           { assignee = "transition-agent"
           ; completed_at = "2026-01-01T00:00:00Z"
           ; notes = None
           })
  in
  let claimed_a =
    make_task_fixture ~id:"task-transition"
      ~status:
        (Masc_domain.Claimed
           { assignee = "transition-agent"; claimed_at = "2026-01-01T00:01:00Z" })
  in
  (match save_backlog_atomic_result ~masc_root:masc_a [ done_a ] with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part A backlog seed failed: " ^ msg));
  (match
     Masc.Task.Planning_eio.set_current_task
       config_a ~agent_name:"transition-agent" ~task_id:"task-transition"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part A pointer seed failed: " ^ msg));
  let ptr_a =
    Masc.Task.Planning_eio.current_task_file config_a ~agent_name:"transition-agent"
  in
  let stat_a_before = Unix.lstat ptr_a in
  let mu_a = Stdlib.Mutex.create () in
  let cond_a = Stdlib.Condition.create () in
  let backlog_updated = ref false in
  let worker_a_finished = Atomic.make false in
  let worker_a_error = Atomic.make None in
  let worker_a = ref None in
  let saw_blocked_during_lock = ref false in
  let saw_same_inode_during_lock = ref false in
  Masc.Task.Planning_eio.with_pointer_lock ptr_a (fun () ->
    let th =
      Thread.create
        (fun () ->
           try
             match save_backlog_atomic_result ~masc_root:masc_a [ claimed_a ] with
             | Error msg -> Atomic.set worker_a_error (Some msg)
             | Ok () ->
               Stdlib.Mutex.lock mu_a;
               backlog_updated := true;
               Stdlib.Condition.signal cond_a;
               Stdlib.Mutex.unlock mu_a;
               (match
                  Masc.Task.Planning_eio.set_current_task
                    config_a ~agent_name:"transition-agent" ~task_id:"task-transition"
                with
                | Ok () -> ()
                | Error msg -> Atomic.set worker_a_error (Some msg));
               Atomic.set worker_a_finished true
           with
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn -> Atomic.set worker_a_error (Some (Printexc.to_string exn)))
        ()
    in
    worker_a := Some th;
    Stdlib.Mutex.lock mu_a;
    Fun.protect
      ~finally:(fun () -> Stdlib.Mutex.unlock mu_a)
      (fun () ->
         while not !backlog_updated do
           Stdlib.Condition.wait cond_a mu_a
         done);
    Unix.sleepf 0.02;
    saw_blocked_during_lock := not (Atomic.get worker_a_finished);
    let stat_a_during = Unix.lstat ptr_a in
    saw_same_inode_during_lock :=
      stat_a_during.Unix.st_dev = stat_a_before.Unix.st_dev
      && stat_a_during.Unix.st_ino = stat_a_before.Unix.st_ino);
  (match !worker_a with
   | None -> Alcotest.fail "part A worker thread was not created"
   | Some th -> Thread.join th);
  (match Atomic.get worker_a_error with
   | None -> ()
   | Some msg -> Alcotest.fail ("part A worker failed: " ^ msg));
  Alcotest.(check bool) "set_current_task blocked while pointer lock held" true
    !saw_blocked_during_lock;
  Alcotest.(check bool) "pointer inode unchanged while pointer lock held" true
    !saw_same_inode_during_lock;
  Alcotest.(check bool) "set_current_task completed after lock release" true
    (Atomic.get worker_a_finished);
  let stat_a_after = Unix.lstat ptr_a in
  Alcotest.(check bool) "atomic replacement changed pointer identity" true
    (stat_a_after.Unix.st_dev <> stat_a_before.Unix.st_dev
     || stat_a_after.Unix.st_ino <> stat_a_before.Unix.st_ino);
  let report_a = SM.sweep_stale_current_tasks ~base_path:base_a in
  Alcotest.(check bool) "part A backlog available" false report_a.skipped_backlog_unavailable;
  Alcotest.(check int) "part A active pointer kept" 1 report_a.kept_active_pointers;
  Alcotest.(check int) "part A zero stale removed" 0 report_a.removed_stale_pointers;
  Alcotest.(check int) "part A zero failures" 0 report_a.failed;
  Alcotest.(check (option string))
    "part A pointer preserved"
    (Some "task-transition")
    (Masc.Task.Planning_eio.get_current_task config_a ~agent_name:"transition-agent");
  (* Part B: sweep snapshots a Done pointer, blocks on [with_pointer_lock],
     then observes atomic inode replacement and Claimed transition upon lock
     release and preserves the pointer without unlinking. *)
  let base_b = fresh_dir "masc_current_tasks_mid_sweep_replace" in
  let config_b = Masc.Workspace.default_config base_b in
  let masc_b = Common.masc_dir_from_base_path ~base_path:base_b in
  let done_b =
    make_task_fixture ~id:"task-mid-sweep"
      ~status:
        (Masc_domain.Done
           { assignee = "mid-sweep-agent"
           ; completed_at = "2026-01-01T00:00:00Z"
           ; notes = None
           })
  in
  let claimed_b =
    make_task_fixture ~id:"task-mid-sweep"
      ~status:
        (Masc_domain.Claimed
           { assignee = "mid-sweep-agent"; claimed_at = "2026-01-01T00:01:00Z" })
  in
  (match save_backlog_atomic_result ~masc_root:masc_b [ done_b ] with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part B backlog seed failed: " ^ msg));
  (match
     Masc.Task.Planning_eio.set_current_task
       config_b ~agent_name:"mid-sweep-agent" ~task_id:"task-mid-sweep"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part B pointer seed failed: " ^ msg));
  let ptr_b =
    Masc.Task.Planning_eio.current_task_file config_b ~agent_name:"mid-sweep-agent"
  in
  let stat_b_before = Unix.lstat ptr_b in
  let sweep_b_finished = Atomic.make false in
  let sweep_b_outcome = Atomic.make None in
  let sweep_b = ref None in
  let saw_sweep_b_blocked = ref false in
  let replace_b_error = ref None in
  Masc.Task.Planning_eio.with_pointer_lock ptr_b (fun () ->
    let th =
      Thread.create
        (fun () ->
           let outcome =
             try Ok (SM.sweep_stale_current_tasks ~base_path:base_b) with
             | Eio.Cancel.Cancelled _ as exn -> raise exn
             | exn -> Error (Printexc.to_string exn)
           in
           Atomic.set sweep_b_outcome (Some outcome);
           Atomic.set sweep_b_finished true)
        ()
    in
    sweep_b := Some th;
    Unix.sleepf 0.05;
    saw_sweep_b_blocked := not (Atomic.get sweep_b_finished);
    match save_backlog_atomic_result ~masc_root:masc_b [ claimed_b ] with
    | Error msg -> replace_b_error := Some msg
    | Ok () ->
      (match Fs_compat.save_file_atomic_strict ptr_b "task-mid-sweep" with
       | Ok () -> ()
       | Error msg -> replace_b_error := Some msg));
  (match !sweep_b with
   | None -> Alcotest.fail "part B sweep thread was not created"
   | Some th -> Thread.join th);
  (match !replace_b_error with
   | None -> ()
   | Some msg -> Alcotest.fail ("part B mid-sweep replacement failed: " ^ msg));
  Alcotest.(check bool) "part B sweep waited on pointer lock" true !saw_sweep_b_blocked;
  let stat_b_after = Unix.lstat ptr_b in
  Alcotest.(check bool) "part B pointer inode replaced mid-sweep" true
    (stat_b_after.Unix.st_dev <> stat_b_before.Unix.st_dev
     || stat_b_after.Unix.st_ino <> stat_b_before.Unix.st_ino);
  (match Atomic.get sweep_b_outcome with
   | None -> Alcotest.fail "part B sweep did not record an outcome"
   | Some (Error msg) -> Alcotest.fail ("part B sweep raised: " ^ msg)
   | Some (Ok report_b) ->
     Alcotest.(check bool) "part B backlog available" false report_b.skipped_backlog_unavailable;
     Alcotest.(check int) "part B replaced pointer kept" 1 report_b.kept_active_pointers;
     Alcotest.(check int) "part B zero stale removed" 0 report_b.removed_stale_pointers;
     Alcotest.(check int) "part B zero failures" 0 report_b.failed);
  Alcotest.(check (option string))
    "part B pointer preserved"
    (Some "task-mid-sweep")
    (Masc.Task.Planning_eio.get_current_task config_b ~agent_name:"mid-sweep-agent");
  (* Part C: backlog becomes corrupt while sweep waits on [with_pointer_lock];
     locked backlog re-read fails closed without unlinking the pointer. *)
  let base_c = fresh_dir "masc_current_tasks_mid_sweep_backlog_corrupt" in
  let config_c = Masc.Workspace.default_config base_c in
  let masc_c = Common.masc_dir_from_base_path ~base_path:base_c in
  let done_c =
    make_task_fixture ~id:"task-stale-done"
      ~status:
        (Masc_domain.Done
           { assignee = "stale-agent"
           ; completed_at = "2026-01-01T00:00:00Z"
           ; notes = None
           })
  in
  (match save_backlog_atomic_result ~masc_root:masc_c [ done_c ] with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part C backlog seed failed: " ^ msg));
  (match
     Masc.Task.Planning_eio.set_current_task
       config_c ~agent_name:"stale-agent" ~task_id:"task-stale-done"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail ("part C pointer seed failed: " ^ msg));
  let ptr_c =
    Masc.Task.Planning_eio.current_task_file config_c ~agent_name:"stale-agent"
  in
  let backlog_c =
    Filename.concat
      (Filename.concat masc_c Workspace_utils_paths_backend.tasks_dirname)
      "backlog.json"
  in
  let sweep_c_finished = Atomic.make false in
  let sweep_c_outcome = Atomic.make None in
  let sweep_c = ref None in
  let corrupt_c_error = ref None in
  Masc.Task.Planning_eio.with_pointer_lock ptr_c (fun () ->
    let th =
      Thread.create
        (fun () ->
           let outcome =
             try Ok (SM.sweep_stale_current_tasks ~base_path:base_c) with
             | Eio.Cancel.Cancelled _ as exn -> raise exn
             | exn -> Error (Printexc.to_string exn)
           in
           Atomic.set sweep_c_outcome (Some outcome);
           Atomic.set sweep_c_finished true)
        ()
    in
    sweep_c := Some th;
    Unix.sleepf 0.05;
    match Fs_compat.save_file_atomic_strict backlog_c "{corrupt" with
    | Ok () -> ()
    | Error msg -> corrupt_c_error := Some msg);
  (match !sweep_c with
   | None -> Alcotest.fail "part C sweep thread was not created"
   | Some th -> Thread.join th);
  (match !corrupt_c_error with
   | None -> ()
   | Some msg -> Alcotest.fail ("part C backlog corruption write failed: " ^ msg));
  Alcotest.(check bool) "part C sweep finished after lock release" true
    (Atomic.get sweep_c_finished);
  (match Atomic.get sweep_c_outcome with
   | None -> Alcotest.fail "part C sweep did not record an outcome"
   | Some (Error msg) -> Alcotest.fail ("part C sweep raised: " ^ msg)
   | Some (Ok report_c) ->
     Alcotest.(check bool) "part C failed closed when backlog corrupted" true
       report_c.skipped_backlog_unavailable;
     Alcotest.(check int) "part C zero stale removed" 0 report_c.removed_stale_pointers;
     Alcotest.(check int) "part C zero failures" 0 report_c.failed);
  Alcotest.(check bool) "part C pointer preserved on backlog failure" true
    (Sys.file_exists ptr_c)

(* A server that is killed removes nothing, so the copy of the login its
   Antigravity hosts used stays until the next server starts. *)
let test_sweep_antigravity_folders_keeps_the_conversations () =
  let base_path = fresh_dir "masc_agy_sweep_base" in
  let config_dir = Some (fresh_dir "masc_agy_sweep_config") in
  let folder =
    match Masc.Keeper_native_cwd.antigravity_dir ~config_dir ~base_path ~keeper_name:"keeper" with
    | Ok folder -> folder
    | Error detail -> Alcotest.fail detail
  in
  let file name = Filename.concat folder name in
  let login = file "antigravity-cli/antigravity-oauth-token" in
  let address = file "config/mcp_config.json" in
  let conversation = file "antigravity-cli/conversations/c.db" in
  List.iter
    (fun path ->
       Fs_compat.mkdir_p (Filename.dirname path);
       Fs_compat.save_file path "left")
    [ login; address; conversation ];
  Eio_main.run (fun _env -> SM.sweep_antigravity_folders ~config_dir ~base_path);
  Alcotest.(check (list bool)) "the login copy and the MCP address are gone" [ false; false ]
    (List.map Sys.file_exists [ login; address ]);
  Alcotest.(check bool) "the conversation stays" true (Sys.file_exists conversation)
;;

let test_sweep_stale_temp_orphans_takes_what_dead_processes_left () =
  let temp_dir = fresh_dir "masc_temp_sweep" in
  let outside = fresh_dir "masc_temp_outside" in
  let outside_sentinel = Filename.concat outside "keep.txt" in
  Fs_compat.save_file outside_sentinel "precious";
  let in_private = Filename.concat (Runtime_process_folder.private_dir_in temp_dir) in
  let dead_root = in_private "999991-dead" in
  let live_root = in_private "888888-live" in
  let no_process = in_private "unknown-old" in
  let link = in_private "999991-link" in
  (* A Keeper's command may write here, and give a folder this name. *)
  let in_the_shared_folder = Filename.concat temp_dir "999991-dead" in
  let home_in root = Filename.concat root "account-verify-made" in
  List.iter
    (fun root ->
       Fs_compat.mkdir_p (home_in root);
       Fs_compat.save_file (Filename.concat root "claude-system-made.txt") "prompt";
       (* A home made for one client holds links to the login, which stays. *)
       Unix.symlink outside_sentinel (Filename.concat (home_in root) "auth.json"))
    [ dead_root; live_root; in_the_shared_folder ];
  Fs_compat.mkdir_p no_process;
  Unix.symlink outside link;
  let report =
    SM.sweep_stale_temp_orphans ~temp_dir ~is_pid_alive:(fun pid -> pid = 888888) ()
  in
  Alcotest.(check int) "the dead process's folder removed" 1 report.removed_dirs;
  Alcotest.(check int) "the live process's folder skipped" 1 report.skipped_live;
  Alcotest.(check int) "0 failures" 0 report.failed;
  Alcotest.(check bool) "a dead process's folder is gone" false (Sys.file_exists dead_root);
  Alcotest.(check bool) "a live process's folder kept whole" true
    (Sys.file_exists (home_in live_root));
  Alcotest.(check bool) "a folder that names no process kept" true (Sys.file_exists no_process);
  Alcotest.(check bool) "what a link names is untouched" true (Sys.file_exists outside_sentinel);
  Alcotest.(check bool) "nothing removed where a Keeper's command writes" true
    (Sys.file_exists (home_in in_the_shared_folder))

(* Obtain a guaranteed-dead PID by spawning and reaping a trivial child process. *)
let dead_pid_for_test () =
  let pid =
    Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; "exit 0" |]
      Unix.stdin Unix.stdout Unix.stderr
  in
  let rec wait () =
    match Unix.waitpid [] pid with
    | _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
  in
  wait ();
  pid

let make_shutdown_op_fixture ~config ~old_ts ~keeper_name ~reason ~phase =
  let trace_id =
    match Keeper_id.Trace_id.of_string "trace-orphan-systhread-test" with
    | Ok id -> id
    | Error detail -> Alcotest.fail detail
  in
  let op_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
  let op : Masc.Keeper_shutdown_types.t =
    { schema_version = Masc.Keeper_shutdown_types.schema_version
    ; revision = 1
    ; operation_id = op_id
    ; keeper_name
    ; lane_ownership = Dormant_meta
    ; trace_id
    ; actor = "test"
    ; cleanup_intent = { reason; remove_session = false }
    ; turn_disposition = No_inflight_turn
    ; expected_backlog_version = 1
    ; owned_task_ids = []
    ; join_evidence = None
    ; phase
    ; created_at = "2026-01-01T00:00:00Z"
    ; updated_at = "2026-01-01T00:00:00Z"
    }
  in
  (match Masc.Keeper_shutdown_store.persist_new ~config op with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err));
  match Masc.Keeper_shutdown_store.path ~config ~keeper_name op_id with
  | Ok p ->
    Unix.utimes p old_ts old_ts;
    op_id, p
  | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)

let test_startup_sweep_orphan_hygiene_runs_in_systhread_without_eio_effects () =
  (* Regression for live v0.79.0 production failure:
     [startup_sweep_orphan_hygiene] runs all five sweep phases inside
     [Systhread_host.run] (a non-Eio OS systhread). Previously
     [Keeper_shutdown_store.with_operation_lock] used [Eio.Mutex.use_rw ~protect:true]
     / [use_ro], raising [Stdlib.Effect.Unhandled(Eio__core__Cancel.Get_context)]
     mid-sweep and aborting shutdown-dir, verifier-execution, and temp sweeps. *)
  let base_path = fresh_dir "masc_startup_orphan_hygiene_e2e" in
  let isolated_temp = fresh_dir "masc_startup_orphan_temp" in
  let dead_pid = dead_pid_for_test () in
  let prev_temp_dir = Filename.get_temp_dir_name () in
  let prev_fs = Fs_compat.get_fs_opt () in
  let prev_guard = Eio_guard.is_ready () in
  Filename.set_temp_dir_name isolated_temp;
  Fun.protect
    ~finally:(fun () ->
      Filename.set_temp_dir_name prev_temp_dir;
      (match prev_fs with
       | Some fs -> Fs_compat.set_fs fs
       | None -> Fs_compat.clear_fs ());
      if prev_guard then Eio_guard.enable () else Eio_guard.disable ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio_guard.enable ();
       Eio.Switch.run @@ fun sw ->
       let state =
         Masc.Mcp_server.create_state_eio
           ~sw
           ~proc_mgr:(Eio.Stdenv.process_mgr env)
           ~fs:(Eio.Stdenv.fs env)
           ~clock:(Eio.Stdenv.clock env)
           ~mono_clock:(Eio.Stdenv.mono_clock env)
           ~net:(Eio.Stdenv.net env)
           ~base_path
       in
       let config = Masc.Mcp_server.workspace_config state in
       let masc_root = Common.masc_dir_from_base_path ~base_path in
       let now = Unix.gettimeofday () in
       let old_ts = now -. (40.0 *. Masc_time_constants.day) in
       (* 1. Atomic staging orphan *)
       let dead_stage = Filename.concat masc_root ".private_jsonl_dead_99.stage" in
       Fs_compat.mkdir_p masc_root;
       Fs_compat.save_file dead_stage "aborted stage\n";
       (* 2. Stale durable locks (.prepare.lock + .checkpoint.lock) *)
       let dead_agy_lock =
         Runtime_antigravity_home.keeper_prepare_lock_path
           ~runtime_root:masc_root ~owner_leaf:"deadleaf"
       in
       let live_agy_lock =
         Runtime_antigravity_home.keeper_prepare_lock_path
           ~runtime_root:masc_root ~owner_leaf:"liveleaf"
       in
       let live_agy_home =
         Runtime_antigravity_home.keeper_home_dir
           ~runtime_root:masc_root ~owner_leaf:"liveleaf"
       in
       Fs_compat.save_file dead_agy_lock "";
       Fs_compat.save_file live_agy_lock "";
       Fs_compat.mkdir_p live_agy_home;
       let traces_dir = Filename.concat masc_root Workspace_init.traces_dirname in
       Fs_compat.mkdir_p traces_dir;
       let dead_trace_lock = Filename.concat traces_dir "dead-session.checkpoint.lock" in
       Fs_compat.save_file dead_trace_lock "";
       (* 2b. Stale current-task pointer *)
       let ct_dir = Filename.concat masc_root Common.current_tasks_dirname in
       Fs_compat.mkdir_p ct_dir;
       let active_ptr = Filename.concat ct_dir (String.make 64 '1') in
       let stale_ptr = Filename.concat ct_dir (String.make 64 '2') in
       Fs_compat.save_file active_ptr "task-active\n";
       Fs_compat.save_file stale_ptr "task-done\n";
       save_backlog_fixture ~masc_root
         [ make_task_fixture ~id:"task-active" ~status:Masc_domain.Todo
         ; make_task_fixture ~id:"task-done"
             ~status:
               (Masc_domain.Done
                  { assignee = "k1"; completed_at = "2026-01-01T00:00:00Z"; notes = None })
         ];
       (* 3. Shutdown operations: aged terminal + empty legacy dir + preserved blocked op *)
       let ops_root =
         Filename.concat
           (Masc.Workspace.keepers_runtime_dir config)
           (Common.keeper_runtime_store_dirname Common.Keeper_shutdown_operations)
       in
       let empty_legacy_dir = Filename.concat ops_root "_legacy-empty" in
       Fs_compat.mkdir_p empty_legacy_dir;
       let digest =
         match Masc.Keeper_meta_json.Snapshot_digest.of_string (String.make 64 'e') with
         | Ok d -> d
         | Error detail -> Alcotest.fail detail
       in
       let cleanup_evidence =
         { Masc.Keeper_shutdown_types.settled_task_ids = []
         ; pending_confirms_removed = 0
         ; meta_snapshot_digest = digest
         }
       in
       let settled_op_id, settled_path =
         make_shutdown_op_fixture
           ~config
           ~old_ts
           ~keeper_name:"settled-systhread-keeper"
           ~reason:Masc.Keeper_shutdown_types.Operator_stop_retain_meta
           ~phase:
             (Masc.Keeper_shutdown_types.Finalized
                { cleanup = cleanup_evidence
                ; meta_removed = false
                ; session_removed = false
                ; registry_unregistered = true
                ; completion = Masc.Keeper_shutdown_types.Completion_not_requested
                })
       in
       let _blocked_op_id, blocked_path =
         make_shutdown_op_fixture
           ~config
           ~old_ts
           ~keeper_name:"blocked-systhread-keeper"
           ~reason:Masc.Keeper_shutdown_types.Operator_stop_retain_meta
           ~phase:
             (Masc.Keeper_shutdown_types.Blocked
                { stage = Task_settlement; detail = "pending" })
       in
       (* 4. Aged settled verifier execution dir *)
       let exec_root = Filename.concat masc_root "verifier-executions" in
       let old_exec_dir = Filename.concat exec_root (String.make 64 'a') in
       let old_exec_file = Filename.concat old_exec_dir "journal.json" in
       Fs_compat.mkdir_p old_exec_dir;
       Fs_compat.save_file old_exec_file "{}";
       Unix.utimes old_exec_file old_ts old_ts;
       Unix.utimes old_exec_dir old_ts old_ts;
       (* 5. A dead process's folder in the isolated temp dir *)
       let dead_root =
         Filename.concat
           (Runtime_process_folder.private_dir_in isolated_temp)
           (Printf.sprintf "%d-dead" dead_pid)
       in
       Fs_compat.mkdir_p dead_root;
       Fs_compat.save_file (Filename.concat dead_root "scratch.txt") "x";
       (* Hold the shutdown operation write lock concurrently from an Eio fiber
          while [startup_sweep_orphan_hygiene] runs on a real OS systhread via
          [Systhread_host.run]. This exercises BOTH contended cross-context
          waiting ([Read] and [Write]) and uncontended [Write] in [Non_eio]. *)
       let holder_entered, resolve_holder_entered = Eio.Promise.create () in
       let release_holder, resolve_release_holder = Eio.Promise.create () in
       let sweep_done, resolve_sweep_done = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         (match
            Masc.Keeper_shutdown_store.For_testing.with_operation_write_lock
              ~config
              ~keeper_name:"settled-systhread-keeper"
              settled_op_id
              (fun () ->
                 Eio.Promise.resolve resolve_holder_entered ();
                 Eio.Promise.await release_holder)
          with
          | Ok () -> ()
          | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)));
       Eio.Promise.await holder_entered;
       Eio.Fiber.fork ~sw (fun () ->
         let outcome =
           try
             SM.startup_sweep_orphan_hygiene state;
             Ok ()
           with
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn -> Error (Printexc.to_string exn)
         in
         Eio.Promise.resolve resolve_sweep_done outcome);
       (* Release the fiber's lock only once the systhread has come for it. *)
       let clock = Eio.Stdenv.clock env in
       let rec until_the_sweep_waits () =
         match
           Masc.Keeper_shutdown_store.For_testing.operation_lock_users
             ~config
             ~keeper_name:"settled-systhread-keeper"
             settled_op_id
         with
         | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)
         | Ok users when users > 1 -> ()
         | Ok (_ : int) ->
           Eio.Time.sleep clock 0.001;
           until_the_sweep_waits ()
       in
       (* The holder defers cancellation, so it is let go however this ends. *)
       Fun.protect
         ~finally:(fun () -> Eio.Promise.resolve resolve_release_holder ())
         (fun () -> Eio.Time.with_timeout_exn clock 30.0 until_the_sweep_waits);
       (match Eio.Promise.await sweep_done with
        | Ok () -> ()
        | Error detail ->
          Alcotest.fail ("startup_sweep_orphan_hygiene raised inside systhread: " ^ detail));
       Alcotest.(check bool) "phase 1: dead stage removed" false (Sys.file_exists dead_stage);
       Alcotest.(check bool) "phase 2: dead .prepare.lock removed" false (Sys.file_exists dead_agy_lock);
       Alcotest.(check bool) "phase 2: live .prepare.lock kept" true (Sys.file_exists live_agy_lock);
       Alcotest.(check bool) "phase 2: dead .checkpoint.lock removed" false (Sys.file_exists dead_trace_lock);
       Alcotest.(check bool) "phase 2b: active current_tasks pointer kept" true (Sys.file_exists active_ptr);
       Alcotest.(check bool) "phase 2b: stale current_tasks pointer removed" false (Sys.file_exists stale_ptr);
       Alcotest.(check bool) "phase 3: aged terminal shutdown op removed" false (Sys.file_exists settled_path);
       Alcotest.(check bool) "phase 3: settled shutdown owner dir removed" false
         (Sys.file_exists (Filename.dirname settled_path));
       Alcotest.(check bool) "phase 3: empty legacy shutdown owner dir removed" false
         (Sys.file_exists empty_legacy_dir);
       Alcotest.(check bool) "phase 3: blocked shutdown op preserved" true (Sys.file_exists blocked_path);
       Alcotest.(check bool) "phase 4: aged settled verifier execution removed" false
         (Sys.file_exists old_exec_dir);
       Alcotest.(check bool) "phase 5: dead process's folder removed" false (Sys.file_exists dead_root))

let test_orphan_hygiene_phases_run_in_raw_os_systhread_outside_eio () =
  (* Execute every orphan hygiene sweep phase inside a real OS systhread
     ([Thread.create]) with NO Eio scheduler anywhere on the call stack,
     proving zero [Effect.Unhandled] across all phases. *)
  let base_path = fresh_dir "masc_raw_systhread_orphan" in
  let temp_dir = fresh_dir "masc_raw_systhread_temp" in
  let config = Masc.Workspace.default_config base_path in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let now = 1_800_000_000.0 in
  let old_ts = now -. (40.0 *. Masc_time_constants.day) in
  Fs_compat.mkdir_p masc_root;
  let dead_stage = Filename.concat masc_root ".private_jsonl_raw_01.stage" in
  Fs_compat.save_file dead_stage "orphan stage\n";
  let dead_agy_lock =
    Runtime_antigravity_home.keeper_prepare_lock_path
      ~runtime_root:masc_root ~owner_leaf:"rawdead"
  in
  Fs_compat.save_file dead_agy_lock "";
  let traces_dir = Filename.concat masc_root Workspace_init.traces_dirname in
  Fs_compat.mkdir_p traces_dir;
  let dead_trace_lock = Filename.concat traces_dir "raw-dead.checkpoint.lock" in
  Fs_compat.save_file dead_trace_lock "";
  let ct_dir = Filename.concat masc_root Common.current_tasks_dirname in
  Fs_compat.mkdir_p ct_dir;
  let stale_ptr = Filename.concat ct_dir (String.make 64 '3') in
  Fs_compat.save_file stale_ptr "task-done\n";
  save_backlog_fixture ~masc_root
    [ make_task_fixture ~id:"task-done"
        ~status:
          (Masc_domain.Done
             { assignee = "k1"; completed_at = "2026-01-01T00:00:00Z"; notes = None })
    ];
  let ops_root =
    Filename.concat
      (Masc.Workspace.keepers_runtime_dir config)
      (Common.keeper_runtime_store_dirname Common.Keeper_shutdown_operations)
  in
  let empty_shutdown_dir = Filename.concat ops_root "_raw-empty" in
  Fs_compat.mkdir_p empty_shutdown_dir;
  let digest =
    match Masc.Keeper_meta_json.Snapshot_digest.of_string (String.make 64 'f') with
    | Ok d -> d
    | Error detail -> Alcotest.fail detail
  in
  let _op_id, settled_op_path =
    make_shutdown_op_fixture
      ~config
      ~old_ts
      ~keeper_name:"raw-settled-keeper"
      ~reason:Masc.Keeper_shutdown_types.Operator_stop_retain_meta
      ~phase:
        (Masc.Keeper_shutdown_types.Finalized
           { cleanup =
               { Masc.Keeper_shutdown_types.settled_task_ids = []
               ; pending_confirms_removed = 0
               ; meta_snapshot_digest = digest
               }
           ; meta_removed = false
           ; session_removed = false
           ; registry_unregistered = true
           ; completion = Masc.Keeper_shutdown_types.Completion_not_requested
           })
  in
  let exec_dir =
    Filename.concat (Filename.concat masc_root "verifier-executions") (String.make 64 '9')
  in
  let exec_file = Filename.concat exec_dir "journal.json" in
  Fs_compat.mkdir_p exec_dir;
  Fs_compat.save_file exec_file "{}";
  Unix.utimes exec_file old_ts old_ts;
  Unix.utimes exec_dir old_ts old_ts;
  let dead_root =
    Filename.concat
      (Runtime_process_folder.private_dir_in temp_dir)
      "999991-raw"
  in
  Fs_compat.mkdir_p dead_root;
  Fs_compat.save_file (Filename.concat dead_root "claude-system-raw.txt") "prompt";
  let outcome = Atomic.make None in
  let worker =
    Thread.create
      (fun () ->
         let res =
           try
             let atomic = SM.sweep_atomic_orphans ~base_path in
             let locks = SM.sweep_stale_durable_locks ~base_path in
             let current_tasks = SM.sweep_stale_current_tasks ~base_path in
             let shutdown_res =
               Masc.Keeper_shutdown_store.prune_terminal_and_empty_dirs
                 ~now
                 ~config
                 ~older_than_seconds:(30.0 *. Masc_time_constants.day)
                 ()
             in
             let verifier_res =
               SM.prune_settled_verifier_executions ~now ~base_path ~days:30 ()
             in
             let temp =
               SM.sweep_stale_temp_orphans ~temp_dir ~is_pid_alive:(fun _ -> false) ()
             in
             Ok (atomic, locks, current_tasks, shutdown_res, verifier_res, temp)
           with
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn -> Error (Printexc.to_string exn)
         in
         Atomic.set outcome (Some res))
      ()
  in
  Thread.join worker;
  match Atomic.get outcome with
  | None -> Alcotest.fail "raw OS systhread did not record an outcome"
  | Some (Error detail) ->
    Alcotest.fail ("orphan hygiene raised inside raw OS systhread: " ^ detail)
  | Some (Ok (atomic, locks, current_tasks, shutdown_res, verifier_res, temp)) ->
    Alcotest.(check int) "atomic stage deleted" 1 atomic.deleted;
    Alcotest.(check int) "0 atomic failures" 0 (List.length atomic.failures);
    Alcotest.(check int) "2 stale locks removed (.prepare.lock + .checkpoint.lock)" 2 locks.removed;
    Alcotest.(check int) "0 lock failures" 0 locks.failed;
    Alcotest.(check int) "1 stale current_tasks pointer removed" 1 current_tasks.removed_stale_pointers;
    Alcotest.(check int) "0 current_tasks failures" 0 current_tasks.failed;
    Alcotest.(check bool) "stale current_tasks pointer gone" false (Sys.file_exists stale_ptr);
    (match shutdown_res with
     | Error err -> Alcotest.fail (Masc.Keeper_shutdown_store.error_to_string err)
     | Ok report ->
       Alcotest.(check int) "1 aged shutdown op pruned" 1 report.pruned_operations;
       Alcotest.(check int) "2 empty shutdown dirs pruned" 2 report.pruned_empty_dirs);
    (match verifier_res with
     | Error detail -> Alcotest.fail detail
     | Ok count -> Alcotest.(check int) "1 settled verifier execution pruned" 1 count);
    Alcotest.(check int) "1 dead process's folder removed" 1 temp.removed_dirs;
    Alcotest.(check bool) "dead stage gone" false (Sys.file_exists dead_stage);
    Alcotest.(check bool) "dead .prepare.lock gone" false (Sys.file_exists dead_agy_lock);
    Alcotest.(check bool) "dead .checkpoint.lock gone" false (Sys.file_exists dead_trace_lock);
    Alcotest.(check bool) "settled shutdown op gone" false (Sys.file_exists settled_op_path);
    Alcotest.(check bool) "empty shutdown dir gone" false (Sys.file_exists empty_shutdown_dir);
    Alcotest.(check bool) "settled verifier dir gone" false (Sys.file_exists exec_dir);
    Alcotest.(check bool) "dead process's folder gone" false (Sys.file_exists dead_root)

let () =
  Alcotest.run "server_runtime_startup_maintenance"
    [
      ( "orphan hygiene",
        [
          Alcotest.test_case "settled verifier executions" `Quick
            test_prune_settled_verifier_executions;
          Alcotest.test_case "verifier executions kept on their request bodies" `Quick
            test_prune_verifier_executions_reads_records_only_without_a_body;
          Alcotest.test_case "terminal shutdown operations and empty owner dirs" `Quick
            test_prune_terminal_shutdown_operations_and_empty_dirs;
          Alcotest.test_case "atomic orphan sweep unlinks dead stage and preserves flocked" `Quick
            test_sweep_atomic_orphans_removes_dead_stage_and_preserves_flocked;
          Alcotest.test_case "stale durable locks respect held locks and live targets" `Quick
            test_sweep_stale_durable_locks_respects_held_and_targets;
          Alcotest.test_case "stale durable locks cover board attention partitions fail-closed" `Quick
            test_sweep_stale_durable_locks_board_attention_partitions;
          Alcotest.test_case "stale durable locks prune orphan agent fences and run lock dirs" `Quick
            test_sweep_stale_durable_locks_agents_and_runs;
          Alcotest.test_case "the run sweep never removes a lease ending in .lock" `Quick
            test_sweep_preserves_run_leases_named_like_sidecars;
          Alcotest.test_case "stale durable locks sweep orphan verification locks" `Quick
            test_sweep_stale_durable_locks_verifications;
          Alcotest.test_case "stale current_tasks sweep fails closed and removes terminal pointers" `Quick
            test_sweep_stale_current_tasks_fail_closed_and_terminal_cleanup;
          Alcotest.test_case "stale current_tasks sweep preserves concurrent Planning_eio.set_current_task writes" `Quick
            test_sweep_stale_current_tasks_preserves_concurrent_set_current_task;
          Alcotest.test_case "stale current_tasks sweep handles concurrent atomic backlog.json rewrites" `Quick
            test_sweep_stale_current_tasks_handles_concurrent_atomic_backlog_replace;
          Alcotest.test_case "stale current_tasks sweep aborts unlink when pointer or backlog changes mid-sweep" `Quick
            test_sweep_stale_current_tasks_aborts_on_mid_sweep_change;
          Alcotest.test_case "Antigravity folders keep only the conversations" `Quick
            test_sweep_antigravity_folders_keeps_the_conversations;
          Alcotest.test_case "only what a dead process left in the private temporary folder is swept" `Quick
            test_sweep_stale_temp_orphans_takes_what_dead_processes_left;
          Alcotest.test_case "startup_sweep_orphan_hygiene completes inside Systhread_host.run without Eio effects" `Quick
            test_startup_sweep_orphan_hygiene_runs_in_systhread_without_eio_effects;
          Alcotest.test_case "all orphan hygiene phases complete in raw OS systhread outside Eio" `Quick
            test_orphan_hygiene_phases_run_in_raw_os_systhread_outside_eio;
        ] );
      ( "physical containment",
        [ Alcotest.test_case "runtime root link refused" `Quick test_prune_refuses_linked_runtime_root;
          Alcotest.test_case "all layouts skip ancestor links" `Quick test_shared_prune_skips_ancestor_links;
          Alcotest.test_case "configured BasePath alias accepted" `Quick test_shared_prune_accepts_base_alias;
          Alcotest.test_case "flat prune leaves the fiber free" `Quick test_flat_prune_leaves_the_fiber_free ] );
      ( "prune_flat_jsonl_older_than",
        [
          Alcotest.test_case "populated trajectories dir prunes old files" `Quick
            test_prune_flat_jsonl_removes_old_files;
          Alcotest.test_case "numeric rotation siblings prune, others kept" `Quick
            test_prune_flat_jsonl_rotation_siblings;
        ] );
      ( "system_one exclusions",
        [
          Alcotest.test_case "unknown names come from the declarations" `Quick
            test_unknown_system_one_exclusions_come_from_declarations;
          Alcotest.test_case "a name inside a file declares nobody" `Quick
            test_a_name_inside_a_file_declares_nobody;
        ] );
      ( "prune_shared_jsonl_stores",
        [
          Alcotest.test_case "production geometry round-trip" `Quick
            test_prune_shared_jsonl_stores_production_geometry;
          Alcotest.test_case "logs prunes .log rotations, bounded subdirs, and empty dirs" `Quick
            test_prune_logs_extensions_nested_and_empty_dirs;
          Alcotest.test_case "removing passage day files announces the patchbay" `Quick
            test_passage_prune_announces_the_patchbay;
        ] );
    ]
