open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

(* 7. Wire_config: Pref_board_sort "sort", real /config/schema categories, Set_string_array "value", diff_hunks *)
let test_wire_config () =
  let pref_sort = Wire_config.encode_tui_preference_change (Wire_config.Pref_board_sort "hot") in
  Alcotest.(check string) "Pref_board_sort sends key 'sort'" "hot"
    (expect_ok "sort" (Wire_common.required_nonblank_string pref_sort "sort"));
  let schema_json =
    parse_json
      {|{
        "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.5,
        "data": {
          "target": "runtime",
          "file_exists": true,
          "file_sha256": "a19d4e7f",
          "categories": [
            {
              "id": "economy_connectors",
              "title": "Economy & Connectors",
              "field_count": 2,
              "fields": [
                {
                  "table": "voice",
                  "key": "api_key",
                  "full_key": "voice.api_key",
                  "type": "secret",
                  "secret": true,
                  "writable": true,
                  "current_value": { "kind": "secret_state", "configured": true, "masked": "[REDACTED]", "source": "env:VOICE_API_KEY" },
                  "default_value": null,
                  "provenance": "env_override",
                  "value_state": "inherited",
                  "reload_scope": "hot_reload",
                  "description": "Voice API key"
                },
                {
                  "table": "",
                  "key": "port",
                  "full_key": "MASC_PORT",
                  "env": "MASC_PORT",
                  "type": "integer",
                  "range": { "kind": "integer", "min_inclusive": 1024, "max_inclusive": 65535 },
                  "secret": false,
                  "writable": false,
                  "current_value": "8935",
                  "default_value": "8935",
                  "provenance": "project",
                  "value_state": "written_as_shipped",
                  "shipped_value": "8935",
                  "reload_scope": "restart_required",
                  "description": "Listen port"
                }
              ]
            }
          ]
        }
      }|}
  in
  let sc = expect_ok "config schema" (Wire_config.decode_config_schema schema_json) in
  let sec = List.hd sc.sections in
  Alcotest.(check bool) "tab mapping" true
    (Wire_config.settings_tab_of_category sec.category = Nav.Settings_voice_integrations);
  let f1 = List.nth sec.fields 1 in
  Alcotest.(check string) "empty table permitted for env-only key" "" f1.table;
  Alcotest.(check bool) "stringified integer current_value decoded as Val_int" true
    (f1.value = Wire_config.Val_int 8935);
  (* Raw string on a secret field MUST be rejected! *)
  let unredacted =
    parse_json
      {|{
        "target": "runtime", "file_exists": true, "file_sha256": "abc",
        "categories": [{
          "id": "economy_connectors", "title": "Leak", "field_count": 1,
          "fields": [{
            "table": "voice", "key": "api_key", "full_key": "voice.api_key",
            "type": "secret", "secret": true, "writable": true,
            "current_value": "sk-RAW-LEAK", "default_value": null,
            "provenance": "project", "value_state": "written_unshipped", "reload_scope": "hot_reload", "description": "k"
          }]
        }]
      }|}
  in
  ignore (expect_err "reject raw unredacted secret" (Wire_config.decode_config_schema unredacted) : string);
  (* Set_string_array MUST send "value" key *)
  let patch_req =
    Wire_config.encode_patch_request
      {
        target = Wire_config.Target_keeper "wkbl-growth";
        keeper_name = None;
        expected_sha256 = Some "a19d4e7f";
        dry_run = true;
        ops = [ Wire_config.Set_string_array { table = "keeper"; key = "tags"; values = [ "a"; "b" ] } ];
      }
  in
  let ops_list =
    match json_field "ops" patch_req with
    | `List l -> l
    | _ -> Alcotest.fail "expected ops array"
  in
  Alcotest.(check bool) "set_string_array uses key 'value'" true
    (Wire_common.has_field (List.hd ops_list) "value");
  let receipt =
    parse_json
      {|{
        "applied": false, "dry_run": true, "target": "keepers/wkbl-growth.toml",
        "changed": true, "before_sha256": "a19d4e7f", "new_sha256": "bbccdd",
        "snapshot_id": null, "reload_scope": "next_turn",
        "unified_diff": "--- a\n+++ b\n@@ -1,1 +1,1 @@\n-old\n+new",
        "diff_hunks": [{ "old_start": 1, "old_count": 1, "new_start": 1, "new_count": 1, "header": "@@ -1,1 +1,1 @@", "lines": ["-old", "+new"] }],
        "validation_warnings": []
      }|}
  in
  let patch_resp = expect_ok "patch response" (Wire_config.decode_patch_response receipt) in
  let fields = Yojson.Safe.Util.to_assoc receipt in
  let unsupported =
    `Assoc (("reload_scope", `String "live_applied") :: List.remove_assoc "reload_scope" fields)
  in
  ignore (expect_err "receipt cannot promise an unsupported reload scope"
            (Wire_config.decode_patch_response unsupported) : string);
  Alcotest.(check int) "1 diff hunk" 1 (List.length patch_resp.diff_hunks)

let test_round3_wire_config_unset_sentinels () =
  (* R3-P1-1: non-secret Registry.all sentinel display strings on boolean/float/int
     current_value decode cleanly to Val_null (and display strings like "(failsafe 30)"
     decode cleanly without failing the entire schema), while secret fields STILL
     strictly enforce secret_state objects even for sentinel-looking strings. *)
  let non_secret_schema =
    parse_json
      {|{
        "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.5,
        "data": {
          "target": "runtime",
          "file_exists": true,
          "file_sha256": "deadbeef",
          "categories": [
            {
              "id": "keepers_autonomy",
              "title": "Keepers & Autonomy",
              "field_count": 4,
              "fields": [
                {
                  "table": "turn",
                  "key": "enable_thinking",
                  "full_key": "turn.enable_thinking",
                  "env": "MASC_KEEPER_ENABLE_THINKING",
                  "type": "boolean",
                  "secret": false,
                  "writable": true,
                  "current_value": null,
                  "default_value": "unset (provider default)",
                  "provenance": "default",
                  "value_state": "optional_unset",
                  "reload_scope": "restart_required",
                  "description": "Enable thinking"
                },
                {
                  "table": "",
                  "key": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "full_key": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "env": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "type": "float",
                  "range": { "kind": "float", "min_inclusive": 1.0, "min_exclusive": null, "max_inclusive": 600.0 },
                  "secret": false,
                  "writable": false,
                  "current_value": null,
                  "default_value": null,
                  "provenance": "default",
                  "value_state": "optional_unset",
                  "reload_scope": "restart_required",
                  "description": "Body timeout"
                },
                {
                  "table": "turn",
                  "key": "batch_limit",
                  "full_key": "turn.batch_limit",
                  "type": "integer",
                  "secret": false,
                  "writable": true,
                  "current_value": null,
                  "default_value": "5",
                  "provenance": "default",
                  "value_state": "optional_unset",
                  "reload_scope": "restart_required",
                  "description": "Batch limit"
                },
                {
                  "table": "turn",
                  "key": "stream_idle_timeout_sec",
                  "full_key": "turn.stream_idle_timeout_sec",
                  "type": "float",
                  "secret": false,
                  "writable": true,
                  "current_value": null,
                  "default_value": "(failsafe 30)",
                  "provenance": "default",
                  "value_state": "inherited",
                  "reload_scope": "restart_required",
                  "description": "Stream idle"
                }
              ]
            }
          ]
        }
      }|}
  in
  let decoded =
    expect_ok "typed null current_value with display default_value schema"
      (Wire_config.decode_config_schema non_secret_schema)
  in
  let keeper_fields =
    List.concat_map
      (fun (s : Wire_config.schema_section) -> s.fields)
      decoded.sections
  in
  let find_f k =
    List.find (fun (f : Wire_config.schema_field) -> String.equal f.full_key k)
      keeper_fields
  in
  Alcotest.(check bool) "turn.enable_thinking null -> Val_null" true
    ((find_f "turn.enable_thinking").value = Wire_config.Val_null);
  Alcotest.(check bool) "turn.enable_thinking display default preserved" true
    ((find_f "turn.enable_thinking").default_value
     = Some (Wire_config.Val_string "unset (provider default)"));
  Alcotest.(check bool) "MASC_KEEPER_BODY_TIMEOUT_SEC null -> Val_null" true
    ((find_f "MASC_KEEPER_BODY_TIMEOUT_SEC").value = Wire_config.Val_null);
  Alcotest.(check bool) "turn.batch_limit null -> Val_null" true
    ((find_f "turn.batch_limit").value = Wire_config.Val_null);
  Alcotest.(check bool) "turn.stream_idle_timeout_sec display default preserved" true
    ((find_f "turn.stream_idle_timeout_sec").default_value
     = Some (Wire_config.Val_string "(failsafe 30)"));
  (* A written or shipped value its kind cannot read stays in its row as it was
     written, and the row beside it still opens. *)
  let sample_and_beside ~label ~field_type ?options ~cur_json ~shipped_json () =
    let options_field =
      match options with
      | Some opts ->
          Printf.sprintf {|"enum_values": [%s],|}
            (String.concat "," (List.map (Printf.sprintf "%S") opts))
      | None -> ""
    in
    let schema =
      expect_ok label
        (Wire_config.decode_config_schema
           (parse_json
              (Printf.sprintf
                 {|{
                   "target": "runtime", "file_exists": true, "file_sha256": "abc",
                   "categories": [{
                     "id": "keepers_autonomy", "title": "Keepers", "field_count": 2,
                     "fields": [{
                       "table": "turn", "key": "sample", "full_key": "turn.sample",
                       "type": %S, %s "secret": false, "writable": true,
                       "current_value": %s, "default_value": null,
                       "shipped_value": %s,
                       "provenance": "default", "value_state": "optional_unset",
                       "reload_scope": "restart_required", "description": "sample"
                     }, {
                       "table": "turn", "key": "beside", "full_key": "turn.beside",
                       "type": "string", "secret": false, "writable": true,
                       "current_value": "ok", "default_value": null,
                       "provenance": "project", "value_state": "written_unshipped",
                       "reload_scope": "restart_required", "description": "beside"
                     }]
                   }]
                 }|}
                 field_type options_field cur_json shipped_json)))
    in
    match
      List.concat_map
        (fun (section : Wire_config.schema_section) -> section.fields)
        schema.sections
    with
    | [ sample; beside ] ->
        Alcotest.(check bool) (label ^ ": the row beside it opens") true
          (beside.Wire_config.value = Wire_config.Val_string "ok");
        sample
    | rows -> Alcotest.failf "%s: expected two rows, got %d" label (List.length rows)
  in
  let fits (f : Wire_config.schema_field) =
    Wire_config.value_fits_kind ~kind:f.kind f.value
  in
  let listed =
    sample_and_beside ~label:"listed enum values" ~field_type:"enum"
      ~options:[ "low"; "high" ] ~cur_json:{|"low"|} ~shipped_json:{|"high"|} ()
  in
  Alcotest.(check bool) "a listed enum value is read" true (fits listed);
  List.iter
    (fun (label, field_type, options, written, kept) ->
      let current =
        sample_and_beside ~label:("current_value " ^ label) ~field_type ?options
          ~cur_json:written ~shipped_json:"null" ()
      in
      Alcotest.(check bool) ("current_value keeps " ^ label) true
        (current.value = kept);
      Alcotest.(check bool) ("current_value is not read: " ^ label) false
        (fits current);
      let shipped =
        sample_and_beside ~label:("shipped_value " ^ label) ~field_type ?options
          ~cur_json:"null" ~shipped_json:written ()
      in
      Alcotest.(check bool) ("shipped_value keeps " ^ label) true
        (shipped.shipped_value = Some kept);
      Alcotest.(check bool) ("an unwritten value fits: " ^ label) true (fits shipped))
    [
      ( "boolean text",
        "boolean",
        None,
        {|"unset (provider default)"|},
        Wire_config.Val_string "unset (provider default)" );
      ("integer text", "integer", None, {|"(unset)"|}, Wire_config.Val_string "(unset)");
      ( "float text",
        "float",
        None,
        {|"(failsafe 30)"|},
        Wire_config.Val_string "(failsafe 30)" );
      ( "unlisted enum value",
        "enum",
        Some [ "low"; "high" ],
        {|"bogus"|},
        Wire_config.Val_string "bogus" );
      ("list text", "string_list", None, {|"(empty)"|}, Wire_config.Val_string "(empty)");
      ("boolean number", "boolean", None, "3", Wire_config.Val_structured (`Int 3));
      ("string number", "string", None, "3", Wire_config.Val_structured (`Int 3));
    ];
  (* Secret field MUST still reject sentinel-looking raw strings on current_value *)
  List.iter
    (fun raw_cur ->
      let bad_secret =
        parse_json
          (Printf.sprintf
             {|{
               "target": "runtime", "file_exists": true, "file_sha256": "abc",
               "categories": [{
                 "id": "economy_connectors", "title": "Voice", "field_count": 1,
                 "fields": [{
                   "table": "voice", "key": "api_key", "full_key": "voice.api_key",
                   "type": "secret", "secret": true, "writable": true,
                   "current_value": %S, "default_value": null,
                   "provenance": "project", "value_state": "written_unshipped", "reload_scope": "hot_reload", "description": "k"
                 }]
               }]
             }|}
             raw_cur)
      in
      ignore
        (expect_err ("secret rejects raw current_value " ^ raw_cur)
           (Wire_config.decode_config_schema bad_secret)
          : string))
    [ "(none)"; "unset (provider default)"; ""; "sk-RAW-LEAK" ]

(* The Models screen changes accounts, models and orders. Settings reads the
   rest of the server's two sections about them, and nothing else there: a
   model row this build cannot read does not close the window. *)
let test_settings_leave_models_to_the_models_screen () =
  let field ~table ~key extra =
    `Assoc
      ([ ("table", `String table); ("key", `String key);
         ("full_key", `String (table ^ "." ^ key)) ]
       @ extra)
  in
  let readable =
    [ ("type", `String "integer"); ("current_value", `Int 1);
      ("default_value", `Null); ("provenance", `String "project");
      ("value_state", `String "written_unshipped");
      ("reload_scope", `String "next_turn"); ("secret", `Bool false);
      ("writable", `Bool true) ]
  in
  let schema ?(target = "runtime") sections =
    `Assoc
      [ ("target", `String target); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            (List.map
               (fun (id, fields) ->
                 `Assoc
                   [ ("id", `String id); ("title", `String id);
                     ("fields", `List fields) ])
               sections) ) ]
  in
  let decoded =
    expect_ok "sections about models"
      (Wire_config.decode_config_schema
         (schema
            [ ( "runtime_providers",
                [ field ~table:"runtime.services.claude-code.models.sonnet" ~key:"max-context" [];
                  field ~table:"keeper" ~key:"max_context_override" readable ] );
              ( "routing_failover",
                [ field ~table:"runtime.orders.primary" ~key:"max-context" [] ] ) ]))
  in
  Alcotest.(check (list (pair bool (list string))))
    "only the Keeper's own context limit is read"
    [ (true, [ "keeper.max_context_override" ]); (true, []) ]
    (List.map
       (fun (s : Wire_config.schema_section) ->
         ( s.category = Wire_config.Cat_keepers_companies,
           List.map (fun (f : Wire_config.schema_field) -> f.full_key) s.fields ))
       decoded.sections);
  let new_keeper =
    expect_ok "sections about models for a new Keeper"
      (Wire_config.decode_config_schema
         (schema ~target:"keeper_create"
            [ ( "runtime_providers",
                [ field ~table:"runtime.services.claude-code.models.sonnet" ~key:"max-context" [];
                  field ~table:"runtime.assignments" ~key:"runtime" readable ] ) ]))
  in
  Alcotest.(check (list string)) "a new Keeper still picks its order"
    [ "runtime.assignments.runtime" ]
    (List.concat_map
       (fun (s : Wire_config.schema_section) ->
         List.map (fun (f : Wire_config.schema_field) -> f.full_key) s.fields)
       new_keeper.sections);
  ignore
    (expect_err "an unreadable Keeper context limit is an error"
       (Wire_config.decode_config_schema
          (schema
             [ ("runtime_providers", [ field ~table:"keeper" ~key:"max_context_override" [] ]) ]))
      : string);
  ignore
    (expect_err "a section with an unknown id is an error"
       (Wire_config.decode_config_schema (schema [ ("model_catalog", []) ]))
      : string)

let test_tui_memory_os_and_runtime_setup_codecs () =
  (* 2. decode_memory_os_internals *)
  let internals_json =
    parse_json
      {|{
        "keeper": "alpha",
        "compaction": {
          "present": true, "epoch_count": 2, "archived_turns_count": 14,
          "anchor_bytes": 2048, "latest_epoch_id": 2,
          "covers_through_turn": "turn-14", "archived_epochs_through": 1,
          "observations_count": 9
        },
        "canonical_turns": {
          "present": true, "turn_count": 18, "latest_turn_id": "turn-18",
          "latest_runtime_kind": "acp_cli", "latest_runtime_id": "vibe_acp.devstral-2",
          "compaction_watermark_seq": 14, "compaction_watermark_epoch": 2,
          "history_resets_count": 0
        },
        "memory_digest": {
          "present": true, "revision": 7, "digest_sha256": "deadbeef12345678",
          "bytes": 1024, "fact_count": 11, "derived_count": 2
        },
        "librarian_molt": {
          "writer_kind": "writer", "writer_state": "idle",
          "pending_molt": { "kind": "structural", "epoch_id": 2 },
          "pending_molt_categories": ["fact", "lesson"],
          "available_acts": ["resume"]
        }
      }|}
  in
  let mi = expect_ok "memory_os_internals"
      (Wire_keeper_memory_journal.decode_memory_os_internals internals_json) in
  Alcotest.(check string) "internals keeper" "alpha" mi.keeper;
  Alcotest.(check int) "compaction epochs" 2 mi.compaction.epoch_count;
  Alcotest.(check (option int)) "typed observation count" (Some 9) mi.compaction.observations_count;
  Alcotest.(check (option string)) "canonical runtime_kind" (Some "acp_cli")
    mi.canonical_turns.latest_runtime_kind;
  Alcotest.(check (option int)) "digest revision" (Some 7) mi.memory_digest.revision;
  Alcotest.(check (option string)) "pending molt kind" (Some "structural")
    mi.librarian_molt.pending_molt_kind;
  Alcotest.(check (list string)) "pending molt categories" [ "fact"; "lesson" ]
    mi.librarian_molt.pending_molt_categories;
  (* 3. Resolved runtime provider_id + declared_reasoning_effort *)
  let res =
    expect_ok "runtimeResolved"
      (Wire_runtime_resolved.decode_runtime_resolved
         (runtime_resolved_answer
            ~lanes:
              [ resolved_lane_json ~id:"primary" [ "ollama_cloud.qwen3-high" ] ]
            ~runtimes:
              [ resolved_runtime_json ~id:"ollama_cloud.qwen3-high"
                  ~provider_id:"ollama_cloud" ~provider:"Ollama Cloud"
                  ~model:"qwen3-coder" ~effort:"high" ()
              ]
            ()))
  in
  let rt0 = List.hd res.runtimes in
  Alcotest.(check string) "provider_id preserved" "ollama_cloud" rt0.provider_id;
  Alcotest.(check (option string)) "declared_reasoning_effort decoded"
    (Some "high") rt0.declared_reasoning_effort;
  Alcotest.(check (list (pair string (list string))))
    "a lane keeps its runtimes in order"
    [ ("primary", [ "ollama_cloud.qwen3-high" ]) ]
    (List.map
       (fun (l : Wire_runtime_resolved.failover_lane) -> (l.id, l.runtime_ids))
       res.lanes);
  (* 5. Setup inventory & keyring_host receipt *)
  let inv_json =
    parse_json
      {|{"data": {"setupInventory": {
        "integrations": [{
          "id": "vibe_acp",
          "configuredRuntimeIds": ["vibe_acp.devstral-2"]
        }],
        "accountEmails": [
          {"integrationId": "codex_a", "account": {"__typename": "SetupAccountRead", "email": "a@example.com"}},
          {"integrationId": "claude_b", "account": {"__typename": "SetupAccountNotRead", "cause": "ENVIRONMENT_CREDENTIAL"}},
          {"integrationId": "claude_c", "account": {"__typename": "SetupAccountNotRead", "cause": "SOURCE_UNAVAILABLE"}},
          {"integrationId": "claude_d", "account": {"__typename": "SetupAccountNotRead", "cause": "SOURCE_UNRECOGNIZED"}},
          {"integrationId": "claude_e", "account": {"__typename": "SetupAccountNotRead", "cause": "NOT_REPORTED"}},
          {"integrationId": "claude_f", "account": {"__typename": "SetupAccountNotRead", "cause": "INVALID_EMAIL"}}
        ]
      }}}|}
  in
  let inv = expect_ok "setup_inventory" (Wire_setup_inventory.decode_setup_inventory inv_json) in
  Alcotest.(check (list (pair string (list string)))) "which runtimes an integration configures"
    [ ("vibe_acp", [ "vibe_acp.devstral-2" ]) ]
    (List.map
       (fun (row : Wire_setup_inventory.setup_integration) -> (row.id, row.configured_runtime_ids))
       inv.integrations);
  Alcotest.(check (list (pair string (option string)))) "only a login that was read has an email"
    [ ("codex_a", Some "a@example.com"); ("claude_b", None); ("claude_c", None);
      ("claude_d", None); ("claude_e", None); ("claude_f", None) ]
    (List.map
       (fun (row : Wire_setup_inventory.setup_account_email) -> (row.integration_id, row.email))
       inv.account_emails);
  let receipt_json =
    parse_json
      {|{
        "login_id": "login-vibe-1",
        "integration_id": "vibe_acp",
        "account": "keyring_host",
        "status": "complete",
        "invocation_verified": false,
        "authentication": "login_completed"
      }|}
  in
  let recp = expect_ok "setup_login_receipt keyring_host SSE"
      (Wire_setup_login.decode_setup_login_receipt ~scope:Host receipt_json) in
  Alcotest.(check string) "explicit status complete" "complete" recp.status;
  let fields = Yojson.Safe.Util.to_assoc receipt_json in
  let fails value = Result.is_error (Wire_setup_login.decode_setup_login_receipt ~scope:Host value) in
  Alcotest.(check bool) "no inferred success or cross-scope account" true
    (List.for_all fails
       [ `Assoc (List.remove_assoc "status" fields);
         `Assoc (List.remove_assoc "authentication" fields);
         `Assoc (("status", `String "complete") :: fields);
         `Assoc (("account_ref", `String "other") :: fields);
         `Assoc (("error", `String "failed") :: fields) ]
     && Result.is_error (Wire_setup_login.decode_setup_login_receipt ~scope:Personal receipt_json));
  Alcotest.(check (option string)) "account keyring_host" (Some "keyring_host") recp.account;
  Alcotest.(check (option string)) "account_ref None" None recp.account_ref

let test_runtime_editor_source_and_receipt () =
  let module R = Runtime_commit_wire in
  let module W = Wire_runtime_config in
  let path = "/p/runtime.toml" and text = "[runtime]\ndefault = \"primary\"\n" in
  let revision = R.config_source_revision_of_text text in
  let hex = R.config_source_revision_to_string revision in
  let read source_text =
    W.decode_runtime_config_raw_source
      (`Assoc [ "data", `Assoc [ "runtimeConfigRaw", `Assoc
        [ "path", `String path; "sourceRevision", `String hex; "sourceText", `String source_text ] ] ])
  in
  let source = expect_ok "source" (read text) in
  ignore (expect_err "changed bytes in read" (read (String.trim text)));
  let write = W.encode_runtime_edit source ~text:"# revised\n" in
  let sent key = expect_ok key (Wire_common.required_nonblank_string write key) in
  Alcotest.(check string) "editor base revision" hex (sent "expected_source_revision");
  Alcotest.(check string) "editor base path" path (sent "expected_source_path");
  let commit ?(revision = revision) ?(warnings = []) durability =
    R.Commit.make ~source_revision:revision ~order:(R.next_config_commit_order None)
      ~durability ~lock_warnings:warnings |> R.Commit.to_yojson
  in
  let decode ?(expected = text) ?(saved_path = path) ?(source_text = text)
      ?(source_revision = hex) ?(extra = []) commit =
    W.decode_runtime_edit_commit ~path ~text:expected
      (`Assoc
         ([ "ok", `Bool true; "state", `String "committed"; "path", `String saved_path
          ; "source_text", `String source_text; "source_revision", `String source_revision
          ; "commit", commit ] @ extra))
  in
  let durable = commit R.Durable in
  let refuse test result = ignore (expect_err test result) in
  let saved test expected result =
    Alcotest.(check bool) test true (expect_ok test result = expected)
  in
  saved "exact durable save" W.Durable (decode durable);
  saved "lock warning" W.Durable_with_warnings
    (decode (commit ~warnings:[ R.Config_lock_release_unconfirmed "release failed" ] R.Durable));
  saved "uncertain write" W.Durability_unconfirmed
    (decode (commit (R.Durability_unconfirmed { detail = "sync failed" })));
  refuse "older valid save" (decode ~expected:"# revised\n" durable);
  refuse "rewritten text" (decode ~source_text:(String.trim text) durable);
  refuse "changed path" (decode ~saved_path:(path ^ " ") durable);
  refuse "commit from another file revision"
    (decode (commit ~revision:(R.config_source_revision_of_text "other") R.Durable));
  refuse "contradictory error" (decode ~extra:[ "error", `String "denied" ] durable);
  refuse "two matching revisions for different bytes"
    (decode ~source_revision:(R.config_source_revision_to_string (R.config_source_revision_of_text "other"))
       (commit ~revision:(R.config_source_revision_of_text "other") R.Durable));
  let fields = Yojson.Safe.Util.to_assoc durable in
  refuse "missing warnings" (decode (`Assoc (List.remove_assoc "warnings" fields)));
  refuse "malformed order"
    (decode (`Assoc (("order", `String "01") :: List.remove_assoc "order" fields)))

let suites =
  [ ( "settings"
    , [ Alcotest.test_case "runtime editor verifies the submitted bytes and commit" `Quick
            test_runtime_editor_source_and_receipt
      ; Alcotest.test_case "wire_config" `Quick test_wire_config
      ; Alcotest.test_case "round3_wire_config_unset_sentinels" `Quick
            test_round3_wire_config_unset_sentinels
      ; Alcotest.test_case "Settings leaves models to the Models screen" `Quick
            test_settings_leave_models_to_the_models_screen
      ; Alcotest.test_case "Memory OS internals, effort labels, capability keys & setup codecs" `Quick
            test_tui_memory_os_and_runtime_setup_codecs
      ] )
  ]
