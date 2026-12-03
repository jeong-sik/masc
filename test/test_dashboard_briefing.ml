module Types = Masc_domain

module Lib = Masc
module Workspace = Lib.Workspace
module Dashboard_projection_read = Lib.Dashboard_projection_read

open Alcotest

let () =
  Dashboard_projection_cache.register_operator_snapshot_json
    { Dashboard_projection_cache.snapshot = Operator_control.snapshot_read };
  Dashboard_projection_cache.register_operator_digest_observer
    { Dashboard_projection_cache.observe_digest = Operator_control.observe }

let () = ignore Operator_tool.force_link

(** Dashboard execution read-model regression tests: Keeper rows,
    continuity briefs, digest severity and the unread-Keeper listing. *)

let test_dir () =
  let tmp = Filename.temp_file "masc_dashboard_briefing" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  tmp

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Sys.readdir path |> Array.iter (fun f -> rm (Filename.concat path f));
        Unix.rmdir path
      end else
        Sys.remove path
  in
  rm dir

let object_has_key label key = function
  | `Assoc fields -> List.mem_assoc key fields
  | json ->
    failf "%s must be an object, got %s" label (Yojson.Safe.to_string json)

let with_test_env f =
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Time_compat.set_clock clock;
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () -> f ~clock ~sw)

(* Workspace health is read off which severities are present, not off whether
   the list is non-empty. The old shape called every non-empty list without a
   [Sev_bad] row "warn", which put a critical row in the amber bucket and let a
   purely informational one -- a Keeper holding messages it has not answered
   yet -- turn the whole workspace amber. On the live runtime that held health
   at "warning" for eleven days over three Discord asides nobody was going to
   answer. *)
let attention_row severity =
  { Operator_digest.kind = "fixture"
  ; severity
  ; summary = "fixture row"
  ; target_type = Lib.Operator_action_constants.workspace_target_type
  ; target_id = None
  ; actor = None
  ; evidence = `Assoc []
  }

let test_workspace_health_reads_the_severities_present () =
  let health items = Operator_digest.health_from_attention_items items in
  Alcotest.(check string) "no rows is ok" "ok" (health []);
  Alcotest.(check string) "an informational row alone stays ok" "ok"
    (health [ attention_row Operator_digest.Sev_info ]);
  Alcotest.(check string) "a warning row is warn" "warn"
    (health
       [ attention_row Operator_digest.Sev_info
       ; attention_row Operator_digest.Sev_warn
       ]);
  Alcotest.(check string) "a critical row is bad, not warn" "bad"
    (health [ attention_row Operator_digest.Sev_critical ]);
  Alcotest.(check string) "a bad row outranks a warning" "bad"
    (health
       [ attention_row Operator_digest.Sev_warn
       ; attention_row Operator_digest.Sev_bad
       ])

let test_informational_severity_ranks_below_warn_and_above_nothing () =
  let rank = Operator_digest.severity_rank in
  Alcotest.(check bool) "info ranks under warn" true
    (rank Operator_digest.Sev_info < rank Operator_digest.Sev_warn);
  (* 0 is reserved for a string that is not a severity at all, so an
     informational row must not share it. *)
  Alcotest.(check bool) "info ranks above an unreadable severity" true
    (rank Operator_digest.Sev_info
     > Operator_digest_types.severity_rank_of_string "not-a-severity")

let test_dashboard_keeper_unknown_context_is_informational () =
  let now_ts = Unix.gettimeofday () in
  let keeper ~updated_at name context_ratio =
    `Assoc
      [
        ("name", `String name);
        ("agent_name", `String name);
        ("status", `String "active");
        ("diagnostic", `Assoc [ ("health_state", `String "healthy") ]);
        ("updated_at", `String updated_at);
        ("context_ratio", context_ratio);
        ( "context_metrics_unavailable",
          match context_ratio with
          | `Null ->
            `Assoc
              [
                ("kind", `String "not_observed");
                ("reason", `String "context_measurement_missing");
              ]
          | _ -> `Null );
        ("turn_count", `Int 1);
      ]
  in
  let unknown =
    keeper
      ~updated_at:(Masc_domain.iso8601_of_unix_seconds (now_ts -. 1.0))
      "unknown-context" `Null
  in
  let open Yojson.Safe.Util in
  let continuity =
    Dashboard_execution_builders.build_continuity_briefs
      ~now_ts [ unknown ]
    |> List.hd
  in
  check string "missing context does not downgrade healthy activity" "healthy"
    (continuity.json |> member "state" |> to_string);
  check string "health note follows remaining predicates" "정상 동작 중"
    (continuity.json |> member "note" |> to_string);
  check string "continuity preserves unavailable context reason"
    "context_measurement_missing"
    (continuity.json
     |> member "context_metrics_unavailable"
     |> member "reason"
     |> to_string)

let make_message ?mention ~seq ~from_agent ~content () : Types.message =
  { request_id = Printf.sprintf "wmsg-test-%d" seq;
    seq;
    from_agent;
    sender_origin = None;
    msg_type = "broadcast";
    content;
    mention;
    mention_delivery =
      (match mention with None -> Types.Mention_passive | Some _ -> Types.Mention_accepted);
    timestamp = "";
    trace_context = None;
    expires_at = None;
    }

(* A Keeper declared in [.masc/config/keepers] that has never booted: the
   operator snapshot lists it as a declaration row (#35084). *)
let declare_unbooted_keeper (config : Workspace_utils.config) name =
  Workspace_utils.mkdir_p (Lib.Workspace.keepers_runtime_dir config);
  let declarations =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  Workspace_utils.mkdir_p declarations;
  Out_channel.with_open_bin
    (Filename.concat declarations (name ^ ".toml"))
    (fun out ->
      output_string out
        "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n\
         instructions = \"Help the operator.\"\n")

let row_named name rows =
  List.find_opt
    (fun row -> Yojson.Safe.Util.(row |> member "name") = `String name)
    rows

(* #38090: a Keeper whose snapshot row raised was dropped from [items] with
   one log line, and the execution screen and the TUI Overview
   counted a fleet that had lost it as a smaller fleet. PR #38072's first CI
   run lost all three fixture Keepers this way: building a row asks for the
   default runtime, and this suite initializes none. That same failure is the
   fixture here. *)
let test_a_keeper_whose_row_raises_is_reported_unread () =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      with_test_env @@ fun ~clock ~sw ->
      (* The row resolves an unassigned keeper through the default route. *)
      (match Runtime.get_default_route () with
       | exception Failure _ -> ()
       | route ->
         failf
           "precondition: this case needs building a row to raise, but a \
            default route %S is initialized"
           route);
      let config = Workspace_utils.default_config dir in
      ignore (Lib.Workspace.init config ~agent_name:(Some "fixture-root"));
      let meta =
        match
          Masc_test_deps.meta_of_json_fixture
            (`Assoc [ "name", `String "k-unread"; "trace_id", `String "unread-trace" ])
        with
        | Ok meta -> meta
        | Error error -> fail ("meta fixture: " ^ error)
      in
      (match Lib.Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> ()
       | Error error -> fail ("write meta: " ^ error));
      Dashboard_cache.invalidate_all ();
      Operator_control.invalidate_snapshot_cache ();
      Dashboard_projection_cache.invalidate_snapshot_json ~config;
      let open Yojson.Safe.Util in
      let unread_named label json =
        match Lib.Keeper_snapshot_unread.list_of_json (json |> member "keepers_unread") with
        | Error error -> failf "%s keepers_unread does not decode: %s" label error
        | Ok unread ->
          (match
             List.find_opt
               (fun (u : Lib.Keeper_snapshot_unread.t) ->
                String.equal u.Lib.Keeper_snapshot_unread.name "k-unread")
               unread
           with
           | Some { Lib.Keeper_snapshot_unread.reason = Row_raised _; _ } -> ()
           | Some { Lib.Keeper_snapshot_unread.reason = Meta_read_failed detail; _ } ->
             failf "%s reports the keeper as a meta read failure: %s" label detail
           | None -> failf "%s does not report k-unread as unread" label)
      in
      let execution =
        Dashboard_execution.observe_current
          ~actor:"test-execution-unread-keeper"
          ~light:true
          ~config
          ~sw
          ~clock
          ~proc_mgr:None
          ()
      in
      unread_named "the execution render" execution.json;
      (* The list itself read, so empty lists beside it are a reading. *)
      (match
         Lib.Keeper_snapshot_unread.listing_of_json
           (execution.json |> member "keepers_listing")
       with
       | Ok Lib.Keeper_snapshot_unread.Listed -> ()
       | Ok (Lib.Keeper_snapshot_unread.Unreadable detail) ->
         failf "the execution render reports a listed directory as unreadable: %s" detail
       | Ok Lib.Keeper_snapshot_unread.Not_listed ->
         fail "the execution render says it did not ask for Keepers"
       | Error error ->
         failf "the execution render keepers_listing does not decode: %s" error))

(* #38120: a Keeper directory that does not list leaves no row and no unread
   name, so the snapshot's [keepers] section is empty either way. The
   section's [listing] is what tells an unlisted fleet from an empty one, and
   a section without it is a producer defect, not "listed". *)
let test_an_unlisted_keeper_directory_is_not_an_empty_fleet () =
  let module U = Lib.Keeper_snapshot_unread in
  let snapshot listing =
    `Assoc
      [ ( "keepers"
        , `Assoc
            ([ "count", `Int 0; "items", `List []; U.section_field, `List [] ]
             @ Option.to_list (Option.map (fun l -> U.listing_field, U.listing_to_json l) listing))
        )
      ]
  in
  (match U.listing_of_snapshot (snapshot (Some (U.Unreadable "EACCES"))) with
   | Ok (U.Unreadable "EACCES") -> ()
   | Ok (U.Unreadable other) -> failf "unreadable detail changed: %s" other
   | Ok (U.Listed | U.Not_listed) -> fail "an unlisted directory read as a listing"
   | Error error -> failf "unreadable listing does not decode: %s" error);
  (match U.listing_of_snapshot (snapshot None) with
   | Error _ -> ()
   | Ok _ -> fail "a keepers section without listing decoded");
  (match U.listing_of_snapshot `Null with
   | Ok U.Not_listed -> ()
   | Ok (U.Listed | U.Unreadable _) | Error _ ->
     fail "a snapshot with no keepers section is not Not_listed");
  match U.listing_of_json (`Assoc [ "state", `String "unknown" ]) with
  | Error _ -> ()
  | Ok _ -> fail "an unknown listing state decoded"

let test_current_partial_rows_recover_after_actual_metadata_repair () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    with_test_env (fun ~clock ~sw ->
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      declare_unbooted_keeper config "readable-declaration";
      declare_unbooted_keeper config "unread-metadata";
      let broken = Lib.Keeper_types_profile.keeper_meta_path config "unread-metadata" in
      (match Fs_compat.save_file_atomic broken "{" with
       | Ok () -> () | Error detail -> fail detail);
      let names, unread =
        Lib.Keeper_meta_store.persistent_agent_names_with_unread
          config
          ~read_meta:(Lib.Keeper_meta_store.read_meta config)
      in
      check (list string) "failed persistent metadata is not an eligible name" [] names;
      (match unread with
       | [row] ->
           check string "persistence scan retains its actual unread Keeper" "unread-metadata" row.name;
           (match row.reason with
            | Meta_read_failed _ -> ()
            | Row_raised detail -> failf "unexpected persistence scan failure: %s" detail)
       | [] | _ :: _ :: _ -> fail "the actual persistence scan lost its unread metadata");
      let now = Time_compat.now () in
      let expires = now +. 60.0 in
      let confirmation : Operator_pending_confirm.pending_confirm = {
        confirm_token = "same-read-confirmation"; trace_id = "same-read-trace";
        actor_source = Workspace_hooks.Other_actor;
        actor = "another-operator"; action_type = "keeper_message"; target_type = "keeper";
        target_id = Some "readable-declaration"; payload = `Assoc [];
        delegated_tool = "masc_keeper_delegate"; created_at = Masc_domain.iso8601_of_unix_seconds now;
        expires_at = Some (Masc_domain.iso8601_of_unix_seconds expires)} in
      (match Operator_pending_confirm.write_pending_confirms config [confirmation] with
       | Ok () -> () | Error detail -> fail detail);
      let expires = match Option.bind confirmation.expires_at Masc_domain.parse_iso8601_opt with
        | Some at -> at | None -> fail "invalid fixture expiry" in
      let execution () = Dashboard_execution.observe_current ~config ~sw ~clock ~proc_mgr:None () in
      let assert_partial label (observation : Dashboard_projection_read.observation) =
        (match observation.completeness with
         | Partial _ -> () | Complete -> failf "%s settled the failed metadata read" label);
        match Lib.Keeper_snapshot_unread.list_of_json
            Yojson.Safe.Util.(observation.json |> member "keepers_unread") with
        | Ok [{name = "unread-metadata"; reason = Meta_read_failed _}] -> ()
        | Ok _ | Error _ -> failf "%s lost the actual unread Keeper" label in
      let partial_execution = execution () in
      assert_partial "Execution" partial_execution;
      check (option (float 0.0)) "Execution retains the same actual pending-confirm deadline"
        (Some expires) partial_execution.next_deadline_unix;
      check bool "Execution retains its independently readable declaration" true
        (Option.is_some (row_named "readable-declaration"
          Yojson.Safe.Util.(partial_execution.json |> member "keepers" |> to_list)));
      (* Raw repair deliberately sends no source notification. This unit
         verifies the next Current read, not the worker's retry scheduling. *)
      Sys.remove broken;
      (match (execution ()).Dashboard_projection_read.completeness with
       | Complete -> ()
       | Partial detail -> failf "Execution stayed partial after repair: %s" detail)))

(* The execution render that answered 500 on 2026-09-19: the snapshot's
   declaration row for [imp] had no health, and the continuity briefs raised
   on it. *)
let test_execution_render_with_a_declared_keeper () =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      with_test_env @@ fun ~clock ~sw ->
      let config = Workspace_utils.default_config dir in
      ignore (Lib.Workspace.init config ~agent_name:(Some "fixture-root"));
      declare_unbooted_keeper config "imp";
      Dashboard_cache.invalidate_all ();
      Operator_control.invalidate_snapshot_cache ();
      Dashboard_projection_cache.invalidate_snapshot_json ~config;
      let observation =
        Dashboard_execution.observe_current
          ~actor:"test-execution-declared-keeper"
          ~light:true
          ~config
          ~sw
          ~clock
          ~proc_mgr:None
          ()
      in
      let json = observation.json in
      let open Yojson.Safe.Util in
      (match row_named "imp" (json |> member "keepers" |> to_list) with
       | Some row ->
         check bool "the declared keeper stays listed as a declaration" true
           (row |> member "declaration_only" |> to_bool)
       | None -> fail "the declared keeper is missing from the keeper list");
      check bool "the declared keeper has no continuity brief" true
        (Option.is_none
           (row_named "imp" (json |> member "continuity_briefs" |> to_list))))

(* The snapshot is cached for ten seconds, so a render can hold a declaration
   row for a Keeper whose metadata exists by now. Enriching that row from the
   metadata would build a row that is declaration-only and has runtime health
   at once. *)
let test_enrich_leaves_a_declaration_row_without_runtime_fields () =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      with_test_env @@ fun ~clock:_ ~sw:_ ->
      let config = Workspace_utils.default_config dir in
      ignore (Lib.Workspace.init config ~agent_name:(Some "fixture-root"));
      let meta =
        match
          Masc_test_deps.meta_of_json_fixture
            (`Assoc [ "name", `String "imp"; "trace_id", `String "declared-trace" ])
        with
        | Ok meta -> meta
        | Error error -> fail ("meta fixture: " ^ error)
      in
      (match Lib.Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> ()
       | Error error -> fail ("write meta: " ^ error));
      let declared =
        Lib.Keeper_declared_roster.to_json
          { Lib.Keeper_declared_roster.name = "imp"
          ; requirements = [ Lib.Keeper_declared_roster.Runtime_check_required ]
          }
      in
      let enriched =
        Dashboard_execution.For_test.enrich_keeper_with_diagnostic ~config declared
      in
      List.iter
        (fun key ->
           check bool (key ^ " is not added to a declaration row") false
             (object_has_key "enriched declaration row" key enriched))
        [ "diagnostic"; "trust"; "runtime_trust" ];
      check bool "the row stays a declaration" true
        Yojson.Safe.Util.(enriched |> member "declaration_only" |> to_bool))

let test_worker_support_tracks_each_exact_assignee_across_renders () =
  let now_ts = 1_000_000_000.0 in
  let stamp = Types.iso8601_of_unix_seconds now_ts in
  let agent ?(status = Types.Inactive) ?current_task ~age name : Types.agent =
    { id = None; name; agent_type = "fixture"; status; capabilities = []
    ; current_task; session_bound_at = stamp
    ; last_seen = Types.iso8601_of_unix_seconds (now_ts -. age); meta = None
    }
  in
  let task id task_status : Types.task =
    { id; title = id; description = ""; task_status; priority = 3; files = []
    ; created_at = stamp; created_by = None; predecessor_task_id = None
    ; contract = None; execution_links = Types.no_execution_links
    ; handoff_context = None; cycle_count = 0
    }
  in
  let claimed assignee = Types.Claimed { assignee; claimed_at = stamp } in
  let started assignee = Types.InProgress { assignee; started_at = stamp } in
  let tasks =
    [ task "a-claim" (claimed "alpha"); task "a-start" (started "alpha")
    ; task "upper-claim" (claimed "Alpha")
    ; task "unlisted" (claimed "alpha ")
    ; task "beta-start" (started "beta"); task "healthy-start" (started "healthy")
    ; task "todo" Types.Todo
    ; task "submitted"
        (Types.AwaitingVerification
           { assignee = "terminal"; started_at = stamp; submitted_at = stamp
           ; verification_id = "v-submitted" })
    ; task "done"
        (Types.Done { assignee = "terminal"; completed_at = stamp; notes = None })
    ; task "cancelled"
        (Types.Cancelled
           { cancelled_by = "terminal"; cancelled_at = stamp; reason = None })
    ]
  in
  let agents =
    [ agent ~age:4. "Alpha"; agent ~age:5. "terminal"; agent ~age:3. "alpha"
    ; agent ~age:2. " alpha "
    ; agent ~status:Types.Active ~age:0. "healthy"
    ; agent ~current_task:"explicit-work" ~age:1. "beta"
    ]
  in
  let message =
    { (make_message ~seq:1 ~from_agent:" ALPHA " ~content:"ready to continue" ())
      with timestamp = stamp }
  in
  let render ~tasks ~agents =
    Dashboard_execution_builders.build_worker_support_briefs
      ~now_ts ~tasks ~agents ~messages:[ message ]
    |> List.map (fun (row : Dashboard_execution_helpers.worker_context) -> row.json)
  in
  let rows = render ~tasks ~agents in
  let open Yojson.Safe.Util in
  check (list string) "attention ordering is stable and healthy work is omitted"
    [ "Alpha"; "alpha"; " alpha "; "beta"; "terminal" ]
    (List.map (fun row -> row |> member "name" |> to_string) rows);
  List.iter2
    (fun row (count, focus) ->
      check int "only this exact owner's claimed/started tasks count" count
        (row |> member "active_task_count" |> to_int);
      check string "ownership count and explicit focus stay aligned" focus
        (row |> member "focus" |> to_string);
      check string "offline workers remain offline" "offline"
        (row |> member "state" |> to_string))
    rows
    [ 1, "1 claimed tasks waiting for explicit current_task"
    ; 2, "2 claimed tasks waiting for explicit current_task"
    ; 0, "ready to continue"
    ; 1, "explicit-work"
    ; 0, "Idle / waiting for assignment"
    ];
  let empty_tasks = render ~tasks:[] ~agents in
  check (list int) "the next render has no retained ownership counts"
    [ 0; 0; 0; 0; 0 ]
    (List.map (fun row -> row |> member "active_task_count" |> to_int) empty_tasks);
  let beta_only = render ~tasks ~agents:[ List.nth agents 5 ] in
  check (list string) "a render only returns its supplied agents" [ "beta" ]
    (List.map (fun row -> row |> member "name" |> to_string) beta_only);
  check bool "an intervening render cannot change an earlier result" true
    (Yojson.Safe.equal (`List rows) (`List (render ~tasks ~agents)));
  check bool "an empty fleet has no worker briefs" true
    (render ~tasks ~agents:[] = [])

let () =
  Alcotest.run "Dashboard Execution"
    [
      ( "read_model",
        [
          Alcotest.test_case "unknown keeper context is informational" `Quick
            test_dashboard_keeper_unknown_context_is_informational;
          Alcotest.test_case "workspace health reads the severities present"
            `Quick test_workspace_health_reads_the_severities_present;
          Alcotest.test_case "informational severity ranks below warn" `Quick
            test_informational_severity_ranks_below_warn_and_above_nothing;
          Alcotest.test_case "a keeper whose row raises is reported unread" `Quick
            test_a_keeper_whose_row_raises_is_reported_unread;
          Alcotest.test_case "an unlisted keeper directory is not an empty fleet" `Quick
            test_an_unlisted_keeper_directory_is_not_an_empty_fleet;
          Alcotest.test_case "Current retains partial rows and observes actual metadata repair" `Quick
            test_current_partial_rows_recover_after_actual_metadata_repair;
        ] );
      ( "execution render",
        [
          Alcotest.test_case "worker support keeps exact ownership across renders"
            `Quick test_worker_support_tracks_each_exact_assignee_across_renders;
          Alcotest.test_case "declared keeper does not take down the render"
            `Quick test_execution_render_with_a_declared_keeper;
          Alcotest.test_case "enrich leaves a declaration row without runtime fields"
            `Quick test_enrich_leaves_a_declaration_row_without_runtime_fields;
        ] );
    ]
