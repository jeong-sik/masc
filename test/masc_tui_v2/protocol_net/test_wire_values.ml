open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_net
open Test_protocol_net_fixture

(* 1. Wire_common: envelopes, Observed.t, RFC3339, public & full /health, api_error *)
let test_wire_common () =
  let env_json =
    parse_json
      {|{
        "schema_version": 1,
        "instance_id": "srv-abc123",
        "generated_at_unix": 1795252092.5,
        "data": { "x": 42 }
      }|}
  in
  let meta, data = expect_ok "envelope" (Wire_common.unwrap_v2_envelope env_json) in
  Alcotest.(check int) "schema_version" 1 meta.schema_version;
  Alcotest.(check string) "instance_id" "srv-abc123" meta.instance_id;
  Alcotest.(check string) "data" {|{"x":42}|} (Yojson.Safe.to_string data);
  (* RFC3339 roundtrip *)
  let ts = expect_ok "rfc3339" (Wire_common.parse_rfc3339_unix "2026-11-21T18:04:28Z") in
  Alcotest.(check string) "rfc3339 format" "2026-11-21T18:04:28Z"
    (Wire_common.format_unix_rfc3339 ts);
  let ts_tz = expect_ok "rfc3339 +09:00" (Wire_common.parse_rfc3339_unix "2026-11-22T03:04:28+09:00") in
  Alcotest.(check (float 0.001)) "tz matches UTC" ts ts_tz;
  (* Public unauthenticated /health — NO paths, NO fabricated workspace identity *)
  let public_health_json =
    parse_json
      {|{
        "server": "masc",
        "version": "0.78.0",
        "account_mode": "Multi_account",
        "live": true,
        "ready": true,
        "phase": "ready"
      }|}
  in
  let ph = expect_ok "public health" (Wire_common.decode_server_health public_health_json) in
  Alcotest.(check string) "public version" "0.78.0" ph.version;
  Alcotest.(check bool) "public ok" true ph.ok;
  (match ph.scope with
  | Wire_common.Public_health -> ()
  | Wire_common.Full_health _ -> Alcotest.fail "expected Public_health");
  (* Authenticated full /health with real paths.effective_base_path & string uptime *)
  let full_health_json =
    parse_json
      {|{
        "server": "masc",
        "version": "0.78.0",
        "account_mode": "Multi_account",
        "release_version": "0.78.0",
        "build": { "release_version": "0.78.0", "git_commit": "b8a5dbeb", "runtime_instance_id": "srv-84bc6b04" },
        "health_detail": "full",
        "paths": {
          "effective_base_path": "/srv/masc",
          "effective_masc_root": "/srv/masc/.masc",
          "workspace_sha256": "deadbeef"
        },
        "uptime": "1h 12m 4s",
        "startup": { "phase": "ready", "live": true, "ready": true },
        "gc": { "live_words": 1000, "heap_words": 4000, "major_collections": 5, "minor_collections": 50 }
      }|}
  in
  let fh = expect_ok "full health" (Wire_common.decode_server_health full_health_json) in
  Alcotest.(check (option string)) "uptime_display" (Some "1h 12m 4s") fh.uptime_display;
  (match fh.scope with
  | Wire_common.Full_health id ->
      Alcotest.(check string) "base_path" "/srv/masc" id.base_path;
      Alcotest.(check string) "masc_root" "/srv/masc/.masc" id.masc_root;
      Alcotest.(check (option string)) "instance_id" (Some "srv-84bc6b04") id.instance_id
  | Wire_common.Public_health -> Alcotest.fail "expected Full_health");
  (* Reject full /health that omits effective_masc_root rather than fabricating *)
  let missing_root =
    parse_json
      {|{ "version": "0.78.0", "account_mode": "Multi_account",
          "paths": { "effective_base_path": "/srv/masc" } }|}
  in
  ignore (expect_err "reject missing masc_root" (Wire_common.decode_server_health missing_root) : string);
  (* Health declares the identity API. The host public response omits account_mode. *)
  let absent_mode_health =
    parse_json
      {|{
        "version": "0.78.0",
        "live": true,
        "ready": true,
        "auth_methods": { "google": false, "github": true, "local_operator": true }
      }|}
  in
  ignore
    (expect_err "health without account_mode is refused"
       (Wire_common.decode_server_health absent_mode_health) : string);
  let ma_health_json =
    parse_json
      {|{
        "version": "0.78.0",
        "live": true,
        "ready": true,
        "account_mode": "Multi_account",
        "auth_methods": { "google": true, "github": false, "local_operator": true }
      }|}
  in
  let ma_health =
    expect_ok "multi-account health" (Wire_common.decode_server_health ma_health_json)
  in
  Alcotest.(check string) "ma health version" "0.78.0" ma_health.version;
  Alcotest.(check bool) "health auth_methods.google" true ma_health.auth_methods.google;
  Alcotest.(check bool) "health auth_methods.github" false ma_health.auth_methods.github;
  Alcotest.(check bool) "health auth_methods.local_operator" true ma_health.auth_methods.local_operator;
  let bad_methods =
    parse_json
      {|{ "version": "0.78.0", "account_mode": "Multi_account", "auth_methods": "broken" }|}
  in
  ignore (expect_err "reject malformed auth_methods" (Wire_common.decode_server_health bad_methods) : string);
  let health_with account_mode =
    Wire_common.decode_server_health
      (`Assoc ["server", `String "masc"; "version", `String "0.78.0";
               "account_mode", account_mode])
  in
  List.iter
    (fun (label, account_mode) ->
      ignore (expect_ok label (health_with account_mode) : Wire_common.server_health))
    [ "lowercase multi_account", `String "multi_account";
      "mixed-case Multi_account with whitespace", `String "\tMuLtI_AccOunT  " ];
  List.iter
    (fun (label, account_mode) ->
      ignore (expect_err label (health_with account_mode) : string))
    [ "Single_user is refused", `String "Single_user";
      "null is refused", `Null ];
  ignore
    (expect_err "unknown account_mode fails closed"
       (Wire_common.decode_server_health
          (parse_json {|{"server":"masc","version":"0.78.0","account_mode":" Unknown "}|})) : string);
  (* /api/v1/auth/whoami strict decoder *)
  let whoami_pat_json =
    parse_json
      {|{
        "principal": { "kind": "human", "id": "usr-42" },
        "role": "admin",
        "binding": { "kind": "pat", "id": "pat-99" }
      }|}
  in
  let whoami_pat =
    expect_ok "whoami pat" (Wire_common.decode_auth_whoami whoami_pat_json)
  in
  Alcotest.(check bool) "whoami principal kind human" true
    (Rbac.equal_principal_kind whoami_pat.principal.kind Rbac.Human);
  Alcotest.(check string) "whoami principal id" "usr-42" whoami_pat.principal.id;
  Alcotest.(check bool) "whoami role admin" true
    (Rbac.equal_role whoami_pat.role Rbac.Admin);
  Alcotest.(check bool) "whoami binding kind pat" true
    (Rbac.equal_binding_kind whoami_pat.binding.kind Rbac.Pat);
  Alcotest.(check string) "whoami binding id" "pat-99" whoami_pat.binding.id;
  let whoami_svc_json =
    parse_json
      {|{
        "principal": { "kind": "service", "id": "svc-ci" },
        "role": "worker",
        "binding": { "kind": "service_credential", "id": "sc-1" }
      }|}
  in
  let whoami_svc =
    expect_ok "whoami service" (Wire_common.decode_auth_whoami whoami_svc_json)
  in
  Alcotest.(check bool) "whoami service kind" true
    (Rbac.equal_principal_kind whoami_svc.principal.kind Rbac.Service);
  Alcotest.(check bool) "whoami service binding" true
    (Rbac.equal_binding_kind whoami_svc.binding.kind Rbac.Service_credential);
  let whoami_player_json =
    parse_json
      {|{
        "principal": { "kind": "human", "id": "usr-play" },
        "role": "player",
        "binding": { "kind": "session", "id": "ses-play" }
      }|}
  in
  let whoami_player =
    expect_ok "whoami player" (Wire_common.decode_auth_whoami whoami_player_json)
  in
  Alcotest.(check bool) "whoami player role" true
    (Rbac.equal_role whoami_player.role Rbac.Player);
  List.iter
    (fun (label, raw) ->
      ignore (expect_err label (Wire_common.decode_auth_whoami (parse_json raw)) : string))
    [
      ("whoami unknown role", {|{"principal":{"kind":"human","id":"u1"},"role":"root","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami rejected reader role", {|{"principal":{"kind":"human","id":"u1"},"role":"reader","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami unknown principal kind", {|{"principal":{"kind":"bot","id":"u1"},"role":"worker","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami rejects a host agent", {|{"principal":{"kind":"host_agent","id":"u1"},"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami rejects a host bearer", {|{"principal":{"kind":"human","id":"u1"},"role":"admin","binding":{"kind":"host_bearer","id":"s1"}}|});
      ("whoami unknown binding kind", {|{"principal":{"kind":"human","id":"u1"},"role":"worker","binding":{"kind":"cookie","id":"p1"}}|});
      ("whoami missing principal", {|{"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami empty principal id", {|{"principal":{"kind":"human","id":""},"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami non-object", {|["oops"]|});
    ];
  (* api_error with observed_workspace_sha256 *)
  let err_json =
    parse_json
      {|{
        "error": "workspace_mismatch",
        "code": "workspace_mismatch",
        "message": "workspace changed",
        "expected_instance": "srv-a",
        "observed_instance": "srv-b",
        "observed_workspace_sha256": "sha256-xyz"
      }|}
  in
  let api_err = expect_ok "api error" (Wire_common.decode_api_error err_json) in
  Alcotest.(check (option string)) "observed_workspace_sha256"
    (Some "sha256-xyz") api_err.observed_workspace_sha256

let test_unfold_json_strings_bounded () =
  (* 1. Shallow JSON-in-string unfolds cleanly. *)
  let shallow = `Assoc [ ("payload", `String {|{"ok":true}|}) ] in
  (match Wire_keeper_tool_calls.unfold_json_strings shallow with
  | `Assoc [ ("payload", `Assoc [ ("ok", `Bool true) ]) ] -> ()
  | _ -> Alcotest.fail "expected shallow JSON string to unfold");
  (* 2. Oversized JSON-in-string (>128 KB) stays untouched as a String. *)
  let big_inner = {|{"blob":"|} ^ String.make 140_000 'a' ^ {|"}|} in
  (match Wire_keeper_tool_calls.unfold_json_strings (`String big_inner) with
  | `String s -> Alcotest.(check int) "oversized string preserved" (String.length big_inner) (String.length s)
  | _ -> Alcotest.fail "expected oversized JSON string to remain folded");
  (* 3. Deeply nested JSON-in-string stops unfolding past depth cap. *)
  let deep =
    let rec nest n acc =
      if n <= 0 then acc
      else nest (n - 1) (Yojson.Safe.to_string (`Assoc [ ("v", `String acc) ]))
    in
    `String (nest 8 {|{"leaf":1}|})
  in
  let rec max_depth = function
    | `Assoc fields ->
        1 + List.fold_left (fun acc (_, v) -> max acc (max_depth v)) 0 fields
    | `List items ->
        1 + List.fold_left (fun acc v -> max acc (max_depth v)) 0 items
    | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> 0
  in
  Alcotest.(check bool) "deep nested unfold bounded by depth cap" true
    (max_depth (Wire_keeper_tool_calls.unfold_json_strings deep) <= 5);
  (* 4. Wide list of >64 JSON strings stops unfolding once budget is spent. *)
  let many =
    `List (List.init 80 (fun i -> `String (Printf.sprintf {|{"i":%d}|} i)))
  in
  match Wire_keeper_tool_calls.unfold_json_strings many with
  | `List items ->
      let unfolded_count =
        List.fold_left
          (fun acc -> function `Assoc _ -> acc + 1 | _ -> acc)
          0 items
      in
      Alcotest.(check bool) "wide unfold bounded to <= 64 calls" true
        (unfolded_count > 0 && unfolded_count <= 64)
  | _ -> Alcotest.fail "expected list result from unfold_json_strings"

let test_r2_pr7_closed_sum_decoders () =
  (* 1. Turn start_reason / operator_disposition / next_action *)
  Alcotest.(check bool) "start_reason known roundtrip" true
    (Wire_keeper_turns.equal_start_reason
       (Wire_keeper_turns.start_reason_of_string " scheduled_automation_due ")
       Wire_keeper_turns.Start_scheduled_automation_due);
  Alcotest.(check string) "start_reason unknown preserved" "future_reason"
    (Wire_keeper_turns.start_reason_to_string
       (Wire_keeper_turns.start_reason_of_string "future_reason"));
  (match Wire_keeper_diagnostics.operator_disposition_of_string "PASS" with
  | Wire_keeper_diagnostics.Disp_pass -> ()
  | Wire_keeper_diagnostics.Disp_skipped
  | Wire_keeper_diagnostics.Disp_user_cancelled
  | Wire_keeper_diagnostics.Disp_actionable _ ->
      Alcotest.fail "expected Disp_pass");
  (match Wire_keeper_diagnostics.operator_disposition_of_string "operator_action_required" with
  | Wire_keeper_diagnostics.Disp_actionable "operator_action_required" -> ()
  | Wire_keeper_diagnostics.Disp_pass
  | Wire_keeper_diagnostics.Disp_skipped
  | Wire_keeper_diagnostics.Disp_user_cancelled
  | Wire_keeper_diagnostics.Disp_actionable _ ->
      Alcotest.fail "expected Disp_actionable");
  (match Wire_keeper_diagnostics.next_action_of_string " direct_message " with
  | Wire_keeper_diagnostics.Action_direct_message -> ()
  | Wire_keeper_diagnostics.Action_none | Wire_keeper_diagnostics.Action_other _ ->
      Alcotest.fail "expected Action_direct_message");

  (* 2. Turn flow status *)
  (match Wire_turn_records.turn_flow_status_of_string "Succeeded" with
  | Wire_turn_records.Flow_ok "Succeeded" -> ()
  | Wire_turn_records.Flow_ok _
  | Wire_turn_records.Flow_failed _
  | Wire_turn_records.Flow_active _ ->
      Alcotest.fail "expected Flow_ok");
  (match Wire_turn_records.turn_flow_status_of_string "error" with
  | Wire_turn_records.Flow_failed "error" -> ()
  | Wire_turn_records.Flow_ok _
  | Wire_turn_records.Flow_failed _
  | Wire_turn_records.Flow_active _ ->
      Alcotest.fail "expected Flow_failed");
  Alcotest.(check string) "turn_flow_status preserves original raw text"
    "running"
    (Wire_turn_records.turn_flow_status_to_string
       (Wire_turn_records.turn_flow_status_of_string "running"));

  (* 3. Wire_config entity: the server's object, decoded to a closed sum *)
  Alcotest.(check bool) "an SSH pool decodes with its name" true
    (Wire_config.decode_entity
       (`Assoc [ ("kind", `String "ssh_pool"); ("id", `String "build") ])
     = Ok (Wire_config.Entity_ssh_pool "build"));
  Alcotest.(check bool) "an unknown entity kind fails" true
    (Result.is_error
       (Wire_config.decode_entity
          (`Assoc [ ("kind", `String "custom_bucket"); ("id", `String "x") ])));
  Alcotest.(check bool) "an entity without its id fails" true
    (Result.is_error
       (Wire_config.decode_entity (`Assoc [ ("kind", `String "ssh_pool") ])));
  (* The same field decodes without a title and fails with a lone one. *)
  let schema_with extra =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "keepers_autonomy"); ("title", `String "Keepers");
                  ( "fields",
                    `List
                      [ `Assoc
                          ([ ("table", `String "turn"); ("key", `String "batch_limit");
                             ("full_key", `String "turn.batch_limit");
                             ("type", `String "integer"); ("current_value", `Int 1);
                             ("default_value", `Null); ("provenance", `String "project");
                             ("value_state", `String "written_unshipped");
                             ("reload_scope", `String "next_turn"); ("secret", `Bool false);
                             ("writable", `Bool true) ]
                           @ extra) ] ) ] ] ) ]
  in
  Alcotest.(check bool) "a field without entity or title decodes" true
    (Result.is_ok (Wire_config.decode_config_schema_with_meta (schema_with [])));
  Alcotest.(check bool) "an entity title without an entity fails" true
    (Result.is_error
       (Wire_config.decode_config_schema_with_meta
          (schema_with [ ("entity_title", `String "Keeper Turns") ])));
  (* Strict value_state parsing and shipped_value decoding *)
  List.iter
    (fun (raw, expected) ->
      Alcotest.(check bool) ("value_state_of_string " ^ raw) true
        (Option.equal Wire_config.equal_value_state
           (Wire_config.value_state_of_string raw)
           (Some expected));
      Alcotest.(check string) ("value_state_to_string " ^ raw) raw
        (Wire_config.value_state_to_string expected))
    [
      ("optional_unset", Wire_config.Optional_unset);
      ("inherited", Wire_config.Inherited);
      ("written_as_shipped", Wire_config.Written_as_shipped);
      ("written_unlike_shipped", Wire_config.Written_unlike_shipped);
      ("written_unshipped", Wire_config.Written_unshipped);
    ];
  List.iter
    (fun bad ->
      Alcotest.(check bool) ("value_state_of_string rejects " ^ bad) true
        (Option.is_none (Wire_config.value_state_of_string bad)))
    [ ""; "unknown"; "WRITTEN_UNSHIPPED"; "modified"; "default" ];
  let schema_with_vs vs_json shipped_extra =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "keepers_autonomy"); ("title", `String "Keepers");
                  ( "fields",
                    `List
                      [ `Assoc
                          ([ ("table", `String "turn"); ("key", `String "batch_limit");
                             ("full_key", `String "turn.batch_limit");
                             ("type", `String "integer"); ("current_value", `Int 2);
                             ("default_value", `Null); ("provenance", `String "project");
                             ("reload_scope", `String "next_turn"); ("secret", `Bool false);
                             ("writable", `Bool true) ]
                           @ vs_json @ shipped_extra) ] ) ] ] ) ]
  in
  Alcotest.(check bool) "missing value_state fails decode" true
    (Result.is_error (Wire_config.decode_config_schema (schema_with_vs [] [])));
  Alcotest.(check bool) "unknown value_state fails decode" true
    (Result.is_error
       (Wire_config.decode_config_schema
          (schema_with_vs [ ("value_state", `String "bogus") ] [])));
  let decoded_vs =
    expect_ok "written_unlike_shipped with shipped_value"
      (Wire_config.decode_config_schema
         (schema_with_vs
            [ ("value_state", `String "written_unlike_shipped") ]
            [ ("shipped_value", `Int 1) ]))
  in
  let decoded_f = List.hd (List.hd decoded_vs.sections).fields in
  Alcotest.(check bool) "decoded value_state matches written_unlike_shipped" true
    (Wire_config.equal_value_state decoded_f.value_state
       Wire_config.Written_unlike_shipped);
  Alcotest.(check bool) "decoded shipped_value matches Val_int 1" true
    (decoded_f.shipped_value = Some (Wire_config.Val_int 1));
  (* Secret field must reject raw unredacted string in shipped_value *)
  let bad_shipped_secret =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "keepers_autonomy"); ("title", `String "Keepers");
                  ( "fields",
                    `List
                      [ `Assoc
                          [ ("table", `String "turn"); ("key", `String "api_key");
                            ("full_key", `String "turn.api_key");
                            ("type", `String "secret"); ("secret", `Bool true);
                            ("writable", `Bool true);
                            ( "current_value",
                              `Assoc
                                [ ("kind", `String "secret_state");
                                  ("configured", `Bool false);
                                  ("masked", `String "");
                                  ("source", `String "unset") ] );
                            ("default_value", `Null);
                            ("provenance", `String "project");
                            ("value_state", `String "written_unlike_shipped");
                            ("shipped_value", `String "sk-RAW-SHIPPED-LEAK");
                            ("reload_scope", `String "hot_reload") ] ] ) ] ] ) ]
  in
  Alcotest.(check bool) "raw secret in shipped_value fails decode" true
    (Result.is_error (Wire_config.decode_config_schema bad_shipped_secret));

  (* 4. Board sort cycle *)
  let cycled =
    let rec go n cur acc =
      if n <= 0 then List.rev acc
      else
        let nxt = Wire_board.next_board_sort cur in
        go (n - 1) nxt (Wire_board.board_sort_to_string nxt :: acc)
    in
    go 5 Wire_board.Sort_recent []
  in
  Alcotest.(check (list string)) "board_sort cycles all 5 canonical values"
    [ "hot"; "trending"; "updated"; "discussed"; "recent" ] cycled;
  Alcotest.(check bool) "board_sort rejects unknown string" true
    (Option.is_none (Wire_board.board_sort_of_string "bogus"));

  (* 5. Wire_infra closed classifiers *)
  (match Wire_infra.classify_pr_entry_state "read" with
  | Wire_infra.Pr_entry_read -> ()
  | Wire_infra.Pr_entry_failed | Wire_infra.Pr_entry_other _ ->
      Alcotest.fail "expected Pr_entry_read");
  (match Wire_infra.classify_pr_checks_state "failing" with
  | Wire_infra.Checks_failing -> ()
  | Wire_infra.Checks_passing
  | Wire_infra.Checks_running
  | Wire_infra.Checks_other _ ->
      Alcotest.fail "expected Checks_failing");
  (match Wire_infra.classify_pr_mergeable_state "conflicting" with
  | Wire_infra.Mergeable_conflicting -> ()
  | Wire_infra.Mergeable_other _ ->
      Alcotest.fail "expected Mergeable_conflicting");
  (match Wire_infra.classify_pr_review_state "approved" with
  | Wire_infra.Review_approved -> ()
  | Wire_infra.Review_changes_requested | Wire_infra.Review_other _ ->
      Alcotest.fail "expected Review_approved");
  (match Wire_infra.classify_pr_head_review_state "not_reviewed_on_head" with
  | Wire_infra.Head_not_reviewed -> ()
  | Wire_infra.Head_review_other _ ->
      Alcotest.fail "expected Head_not_reviewed");
  match Wire_infra.classify_pulls_reader_state "ready" with
  | Wire_infra.Reader_ready -> ()
  | Wire_infra.Reader_other _ -> Alcotest.fail "expected Reader_ready"

(* The disk's level is the server's judgement. A used share the server calls
   fine is fine, and a judgement this build does not know, or none, is
   unread and alerts. *)
let test_host_storage_follows_the_server_judgement () =
  let disk status =
    `Assoc
      ((match status with Some s -> [ ("status", `String s) ] | None -> [])
      @ [
          ("storage_space_exhaustion_observations_total", `Int 0);
          ("filesystem", `Assoc [ ("capacity_percent", `Float 96.0) ]);
        ])
  in
  let parsed label status =
    match Wire_infra.parse_host_storage (disk status) with
    | Some hs -> hs
    | None -> Alcotest.fail ("expected host storage for " ^ label)
  in
  let fine = parsed "ok" (Some "ok") in
  Alcotest.(check bool) "96% the server calls fine is not alert" false
    (Wire_infra.host_storage_is_alert fine);
  Alcotest.(check bool) "96% the server calls fine is not critical" false
    (Wire_infra.host_storage_is_critical fine);
  let critical = parsed "critical" (Some "critical") in
  Alcotest.(check bool) "critical is critical" true
    (Wire_infra.host_storage_is_critical critical);
  let unread = parsed "unavailable" (Some "unavailable") in
  Alcotest.(check bool) "an unread disk alerts" true
    (Wire_infra.host_storage_is_alert unread);
  Alcotest.(check bool) "an unread disk is not critical" false
    (Wire_infra.host_storage_is_critical unread);
  let silent = parsed "no status" None in
  Alcotest.(check bool) "no judgement alerts" true
    (Wire_infra.host_storage_is_alert silent)

(* Whether an ENOSPC is recent is the server's call ([health_status]); the
   TUI does not time the window by its own clock. *)
let test_host_storage_enospc_recency_and_voice_rms () =
  let recent_json =
    `Assoc
      [
        ("status", `String "ok");
        ("health_status", `String "exhausted_enospc");
        ("storage_space_exhaustion_observations_total", `Int 2);
        ( "filesystem",
          `Assoc
            [
              ("mounted_on", `String "/data");
              ("available_bytes", `Int 50_000_000_000);
              ("total_bytes", `Int 100_000_000_000);
              ("capacity_percent", `Float 50.0);
            ] );
      ]
  in
  let stale_json =
    `Assoc
      [
        ("status", `String "ok");
        ("health_status", `String "healthy");
        ("storage_space_exhaustion_observations_total", `Int 3);
        ( "filesystem",
          `Assoc
            [
              ("mounted_on", `String "/data");
              ("available_bytes", `Int 60_000_000_000);
              ("total_bytes", `Int 100_000_000_000);
              ("capacity_percent", `Float 40.0);
            ] );
      ]
  in
  let high_cap_json =
    `Assoc
      [
        ("status", `String "warning");
        ("storage_space_exhaustion_observations_total", `Int 0);
        ( "filesystem",
          `Assoc
            [
              ("capacity_percent", `Float 88.0);
            ] );
      ]
  in
  (match Wire_infra.parse_host_storage recent_json with
  | None -> Alcotest.fail "expected recent host storage"
  | Some hs ->
      Alcotest.(check bool) "recent ENOSPC triggers critical" true
        (Wire_infra.host_storage_is_critical hs);
      Alcotest.(check bool) "recent ENOSPC triggers alert" true
        (Wire_infra.host_storage_is_alert hs));
  (match Wire_infra.parse_host_storage stale_json with
  | None -> Alcotest.fail "expected stale host storage"
  | Some hs ->
      Alcotest.(check int) "stale count preserved" 3 hs.enospc_observations;
      Alcotest.(check bool) "a count the server calls healthy is not recent" false
        (Wire_infra.host_storage_has_recent_enospc hs);
      Alcotest.(check bool) "stale ENOSPC on healthy disk is not critical" false
        (Wire_infra.host_storage_is_critical hs);
      Alcotest.(check bool) "stale ENOSPC on healthy disk is not alert" false
        (Wire_infra.host_storage_is_alert hs));
  (match Wire_infra.parse_host_storage high_cap_json with
  | None -> Alcotest.fail "expected high capacity host storage"
  | Some hs ->
      Alcotest.(check bool) "88% is alert" true
        (Wire_infra.host_storage_is_alert hs);
      Alcotest.(check bool) "88% is not critical" false
        (Wire_infra.host_storage_is_critical hs));
  (* Voice PCM16 RMS level & platform argv *)
  let silence = Bytes.make 64 '\000' in
  Alcotest.(check (float 1e-6)) "silence RMS is 0.0" 0.0
    (Voice_runner.rms_level_of_pcm16_le silence ~offset:0 ~len:64);
  let loud = Bytes.create 64 in
  for i = 0 to 31 do
    Bytes.set loud (i * 2) '\xff';
    Bytes.set loud ((i * 2) + 1) '\x7f'
  done;
  let loud_rms = Voice_runner.rms_level_of_pcm16_le loud ~offset:0 ~len:64 in
  Alcotest.(check bool) "full-scale PCM16 RMS is high and bounded <= 1.0" true
    (loud_rms > 0.9 && loud_rms <= 1.0);
  let pulse_argv =
    Voice_runner.build_record_argv_for_platform
      ~platform:Voice_runner.Audio_linux_pulse
      ~kind:Voice_runner.Recorder_ffmpeg
      ~bin_path:"/usr/bin/ffmpeg"
      ~device:None
      ~out_path:"/tmp/test.wav"
  in
  Alcotest.(check bool) "Linux pulse ffmpeg argv uses pulse format" true
    (Array.exists (String.equal "pulse") pulse_argv)

let suites =
  [ ( "shared_values"
    , [ Alcotest.test_case "wire_common" `Quick test_wire_common
      ; Alcotest.test_case "unfold_json_strings_bounded" `Quick
            test_unfold_json_strings_bounded
      ; Alcotest.test_case "R2-PR7 closed sum wire decoders & classifiers" `Quick
            test_r2_pr7_closed_sum_decoders
      ; Alcotest.test_case "Host storage ENOSPC recency & Voice RMS/Linux argv" `Quick
            test_host_storage_enospc_recency_and_voice_rms
      ; Alcotest.test_case "Host storage level follows the server's judgement" `Quick
            test_host_storage_follows_the_server_judgement
      ] )
  ]
