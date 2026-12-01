open Alcotest
open Masc
module Execution = Dashboard_execution

let test_workspace_root_matches_item_admission_through_symlink () =
  let root = Filename.temp_dir "execution-root-" "" in
  let alias = root ^ "-alias" in
  Unix.symlink root alias;
  Fun.protect ~finally:(fun () -> Unix.unlink alias; Fs_compat.remove_tree root) (fun () ->
    let config = Masc.Workspace.default_config alias in
    let diagnostics = Masc.Server_base_path_diagnostics.detect
      ~effective_base_path:config.base_path ~effective_masc_root:(Masc.Workspace.masc_dir config) () in
    let status = Execution.For_test.workspace_status_json config in
    let observed = Yojson.Safe.Util.(status |> member "workspace_root" |> to_string) in
    check string "execution and Item admission use one canonical identity"
      diagnostics.effective_base_path observed;
    check string "the alias resolves to the actual workspace" (Unix.realpath root) observed)
;;

module Builders = Dashboard_execution_builders

let source_time = 1_800_000_000.0
let source_iso = Masc_domain.iso8601_of_unix_seconds source_time

let keeper_row ?(paused = false) ?(quiet_reason = `Null) () =
  `Assoc ["name", `String "deadline-keeper"; "status", `String "idle";
    "paused", `Bool paused; "tool_audit_at", `String source_iso;
    "updated_at", `String source_iso; "created_at", `String source_iso;
    "diagnostic", `Assoc [
      "health_state", `String (Keeper_status_runtime.keeper_health_to_string Keeper_types.KH_healthy);
      "quiet_reason", quiet_reason]]
;;

let next_deadline ~now_ts ?(agents = []) ?(keepers = []) () =
  Builders.next_policy_change_unix ~now_ts ~agents ~messages:[] ~keepers
;;

let test_continuity_deadline_matches_the_rendered_policy () =
  let row = keeper_row () in
  let due = source_time +. Env_config.Dashboard.keeper_action_stale_sec in
  let before = Float.next_after due neg_infinity in
  check (option (float 0.0)) "existing inclusive action-age boundary"
    (Some due) (next_deadline ~now_ts:before ~keepers:[row] ());
  let state now_ts = match Builders.continuity_row_of_keeper ~now_ts row with
    | Error error -> fail error
    | Ok row -> Yojson.Safe.Util.(row.json |> member "state" |> to_string) in
  check bool "the deadline changes the actual continuity row" true
    (not (String.equal (state before) (state due)));
  check (option (float 0.0)) "settled stale state has no display-age clock"
    None (next_deadline ~now_ts:due ~keepers:[row] ());
  check (option (float 0.0)) "operator pause has no action-age deadline"
    None (next_deadline ~now_ts:before ~keepers:[keeper_row ~paused:true ()] ())
;;

let test_agent_quiet_deadline_changes_the_visible_brief () =
  let agent : Masc_domain.agent = {
    id = None; name = "deadline-agent"; agent_type = "review";
    status = Masc_domain.Active; capabilities = []; current_task = None;
    session_bound_at = source_iso; last_seen = source_iso; meta = None } in
  let boundary = source_time +. Env_config.Dashboard.signal_quiet_sec in
  let due = match next_deadline ~now_ts:boundary ~agents:[agent] () with
    | Some at -> at | None -> fail "the quiet transition was lost" in
  check bool "strict source-age boundary stays owed" true (due > boundary);
  let briefs now_ts = Builders.build_worker_support_briefs
      ~now_ts ~tasks:[] ~agents:[agent] ~messages:[] in
  check int "the exact boundary is still watching" 0 (List.length (briefs boundary));
  check int "the returned boundary makes the actual quiet brief visible" 1
    (List.length (briefs due));
  check (option (float 0.0)) "fully stale agent has no perpetual freshness scan"
    None (next_deadline
      ~now_ts:(source_time +. Env_config.Dashboard.signal_stale_sec +. 1.0)
      ~agents:[agent] ())
;;

let test_startup_boundary_stays_owed_when_assembly_crossed_it () =
  let reason = Keeper_status_runtime.keeper_quiet_reason_to_string
      Keeper_status_runtime.Starting_up in
  let row = keeper_row ~paused:true ~quiet_reason:(`String reason) () in
  let boundary = source_time +. Keeper_status_runtime.agent_staleness_threshold_s in
  let due = Float.next_after boundary infinity in
  check (option (float 0.0)) "published startup state retains an elapsed policy edge"
    (Some due) (next_deadline ~now_ts:(due +. 5.0) ~keepers:[row] ());
  let settled = keeper_row ~paused:true
      ~quiet_reason:(`String (Keeper_status_runtime.keeper_quiet_reason_to_string Never_started)) () in
  check (option (float 0.0)) "the next current row consumes the edge exactly once"
    None (next_deadline ~now_ts:(due +. 5.0) ~keepers:[settled] ());
  check (option (float 0.0)) "an empty source cannot regenerate an idle deadline"
    None (next_deadline ~now_ts:source_time ())
;;

exception Current_source_read_failed

let test_current_observation_bypasses_actor_ttl_and_keeps_failure () =
  Eio_main.run (fun env ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Dashboard_projection_cache.register_operator_snapshot_json
        {snapshot = Operator_control.snapshot_read};
      Dashboard_projection_cache.invalidate_snapshot_json
        ~config:(Workspace.default_config base_path);
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () -> Eio.Switch.run (fun sw ->
        let config = Workspace.default_config base_path in
        let cached = `Assoc ["old_actor_metadata", `Bool true] in
        ignore (Dashboard_projection_cache.get_or_compute_snapshot_json
          ~config ~actor:None (fun _ -> Pool_work.cpu ~name:__FUNCTION__ (fun () -> cached)));
        let observed = ref None in
        Dashboard_projection_cache.register_operator_snapshot_json {
          snapshot = (fun ?read_policy ?actor:_ ?view:_ ?include_messages:_
              ?include_keepers:_ ?include_summary_fields:_ ?lightweight_summary:_ _ctx ->
            observed := read_policy;
            raise Current_source_read_failed) };
        (match Execution.observe_current ~config ~sw ~clock:(Eio.Stdenv.clock env)
            ~proc_mgr:None () with
         | _ -> fail "current metadata was silently replaced by the old actor snapshot"
         | exception Current_source_read_failed -> ());
        check bool "current reaches the nested metadata reader" true
          (!observed = Some Dashboard_projection_read.Current))))
;;

let () =
  run
    "dashboard_execution_render_window"
    [ ( "workspace identity"
      , [ test_case "workspace symlink uses Item admission identity" `Quick
            test_workspace_root_matches_item_admission_through_symlink ] )
    ; "source deadlines", [
        test_case "continuity deadline changes the actual policy" `Quick
          test_continuity_deadline_matches_the_rendered_policy;
        test_case "quiet signal deadline changes the visible brief" `Quick
          test_agent_quiet_deadline_changes_the_visible_brief;
        test_case "startup edge crossed during assembly stays owed" `Quick
          test_startup_boundary_stays_owed_when_assembly_crossed_it;
        test_case "current metadata bypasses TTL and preserves read failure" `Quick
          test_current_observation_bypasses_actor_ttl_and_keeps_failure ]
    ]
;;
