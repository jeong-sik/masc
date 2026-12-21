let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let unwrap_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s failed: %s" label msg

let unwrap_wire label = function
  | Ok v -> v
  | Error err ->
      Alcotest.failf "%s failed: %s" label (Checkpoint_header.wire_error_to_string err)

let test_sandbox_tenancy_and_tier_priority () =
  let host_layout =
    unwrap_ok
      "host_global layout"
      (Sandbox_tenancy.plan_ssh_layout
         ~scope:Sandbox_tenancy.Host_global
         ~endpoint:"linux-builder"
         ~commit:"abc1234")
  in
  Alcotest.(check bool)
    "host_global requires root or sudo"
    true
    host_layout.requires_root_or_sudo;
  Alcotest.(check int)
    "host_global conf mode is 0644"
    0o644
    host_layout.shim_conf_mode;
  let tenant_layout =
    unwrap_ok
      "tenant user-space layout"
      (Sandbox_tenancy.plan_ssh_layout
         ~scope:
           (Sandbox_tenancy.Tenant_user_space
              { tenant_id = "op-alpha"; remote_home = "/home/ubuntu" })
         ~endpoint:"linux-builder"
         ~commit:"abc1234")
  in
  Alcotest.(check bool)
    "tenant user-space requires zero root/sudo"
    false
    tenant_layout.requires_root_or_sudo;
  Alcotest.(check int)
    "tenant conf mode is 0600"
    0o600
    tenant_layout.shim_conf_mode;
  let root_a =
    unwrap_ok
      "keeper root corp-a"
      (Sandbox_tenancy.keeper_tenant_root
         ~remote_base_root:"/masc-work"
         ~tenant_id:(Some "op-alpha")
         ~corporation_id:(Some "corp-quant")
         ~keeper_id:"keeper-1")
  in
  let root_b =
    unwrap_ok
      "keeper root corp-b"
      (Sandbox_tenancy.keeper_tenant_root
         ~remote_base_root:"/masc-work"
         ~tenant_id:(Some "op-beta")
         ~corporation_id:(Some "corp-quant")
         ~keeper_id:"keeper-1")
  in
  Alcotest.(check bool)
    "multi-operator roots stay isolated on shared SSH host"
    false
    (String.equal root_a root_b);
  let vm_ws1 =
    unwrap_ok
      "microvm ws1"
      (Sandbox_tenancy.plan_microvm_volume
         ~workspace_path:"/srv/workspaces/alpha"
         ~corporation_id:(Some "corp-a")
         ~keeper_id:"builder"
         ~socket_dir:"/tmp/masc-vm"
         ~base_cid_offset:0)
  in
  let vm_ws2 =
    unwrap_ok
      "microvm ws2"
      (Sandbox_tenancy.plan_microvm_volume
         ~workspace_path:"/srv/workspaces/beta"
         ~corporation_id:(Some "corp-a")
         ~keeper_id:"builder"
         ~socket_dir:"/tmp/masc-vm"
         ~base_cid_offset:0)
  in
  Alcotest.(check bool)
    "workspace digest prevents MicroVM volume collision"
    false
    (String.equal vm_ws1.volume_name vm_ws2.volume_name);
  Alcotest.(check bool)
    "Firecracker guest CID >= 3"
    true
    (vm_ws1.vsock_cid >= 3);
  let pick_ssh =
    Sandbox_tenancy.select_sandbox_tier
      ~isolation_floor:Sandbox_tenancy.Floor_vm_or_remote
      ~availability:
        {
          ssh_endpoints_ready = 2;
          kvm_or_hvf_available = true;
          docker_daemon_ready = true;
          allow_docker_fallback = true;
        }
      ()
  in
  (match pick_ssh with
   | Sandbox_tenancy.Selected_tier { tier; degraded_from; _ } ->
       Alcotest.(check string)
         "tier is remote_ssh"
         "remote_ssh"
         (Sandbox_tenancy.tier_to_string tier);
       Alcotest.(check int) "empty degraded_from" 0 (List.length degraded_from)
   | Sandbox_tenancy.Isolation_floor_unsatisfied _
   | Sandbox_tenancy.No_sandbox_available _ ->
       Alcotest.fail "expected Selected_tier for Tier_remote_ssh");
  let pick_vm =
    Sandbox_tenancy.select_sandbox_tier
      ~isolation_floor:Sandbox_tenancy.Floor_vm_or_remote
      ~availability:
        {
          ssh_endpoints_ready = 0;
          kvm_or_hvf_available = true;
          docker_daemon_ready = true;
          allow_docker_fallback = true;
        }
      ()
  in
  (match pick_vm with
   | Sandbox_tenancy.Selected_tier { tier; degraded_from; _ } ->
       Alcotest.(check string)
         "tier is microvm_firecracker"
         "microvm_firecracker"
         (Sandbox_tenancy.tier_to_string tier);
       Alcotest.(check (list string))
         "records degraded_from=[remote_ssh]"
         [ "remote_ssh" ]
         (List.map Sandbox_tenancy.tier_to_string degraded_from)
   | Sandbox_tenancy.Isolation_floor_unsatisfied _
   | Sandbox_tenancy.No_sandbox_available _ ->
       Alcotest.fail "expected Tier_microvm_firecracker with degraded_from");
  (* Strong isolation floor refuses silent downgrade to Docker even when Docker is ready. *)
  let block_docker_by_floor =
    Sandbox_tenancy.select_sandbox_tier
      ~isolation_floor:Sandbox_tenancy.Floor_vm_or_remote
      ~availability:
        {
          ssh_endpoints_ready = 0;
          kvm_or_hvf_available = false;
          docker_daemon_ready = true;
          allow_docker_fallback = true;
        }
      ()
  in
  match block_docker_by_floor with
  | Sandbox_tenancy.Isolation_floor_unsatisfied { floor; _ } ->
      Alcotest.(check string)
        "floor is vm_or_remote"
        "vm_or_remote"
        (Sandbox_tenancy.isolation_floor_to_string floor)
  | Sandbox_tenancy.Selected_tier _
  | Sandbox_tenancy.No_sandbox_available _ ->
      Alcotest.fail "expected Isolation_floor_unsatisfied when VM/SSH unavailable"

let test_checkpoint_header_and_io_gates () =
  Alcotest.(check string)
    "SHA-256 empty string"
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    (Checkpoint_header.sha256_hex "");
  Alcotest.(check string)
    "SHA-256 'abc'"
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    (Checkpoint_header.sha256_hex "abc");
  let body_blob = "83mb-body-simulated" in
  let huge_tail = String.make 8000 'K' in
  let head =
    unwrap_wire
      "build_head_summary"
      (Checkpoint_header.build_head_summary
         ~keeper_id:"sangsu"
         ~corporation_id:(Some "corp-infra")
         ~turn_seq:42
         ~checkpoint_sha256:(Checkpoint_header.sha256_hex body_blob)
         ~checkpoint_bytes:(String.length body_blob)
         ~carried_message_count:310
         ~estimated_prompt_tokens:172_000
         ~context_window_tokens:200_000
         ~tool_schema_bytes:66_271
         ~memory_recall_bytes:40_761
         ~resolved_model_id:"claude-sonnet-4-5"
         ~raw_tail_preview:huge_tail)
  in
  let wire =
    unwrap_wire
      "encode_head_summary_wire"
      (Checkpoint_header.encode_head_summary_wire head)
  in
  Alcotest.(check bool)
    "head wire stays strictly <= 4096 bytes"
    true
    (String.length wire <= Checkpoint_header.max_wire_bytes);
  (* Oversized raw wire payload returns typed Wire_exceeds_max_bytes error. *)
  (match Checkpoint_header.decode_head_summary_wire (String.make 5000 'x') with
   | Error (Checkpoint_header.Wire_exceeds_max_bytes _) -> ()
   | Error
       ( Checkpoint_header.Malformed_wire_json _
       | Checkpoint_header.Unsupported_schema_version _
       | Checkpoint_header.Invalid_summary_field _ )
   | Ok _ ->
       Alcotest.fail "expected typed Wire_exceeds_max_bytes");
  let decoded =
    unwrap_wire
      "decode_head_summary_wire"
      (Checkpoint_header.decode_head_summary_wire wire)
  in
  Alcotest.(check int) "turn_seq roundtrip" 42 decoded.turn_seq;
  (* Crash-recovery body reconciliation check. *)
  (match Checkpoint_header.reconcile_head_with_body decoded ~body_blob with
   | Checkpoint_header.Header_verified_against_body -> ()
   | Checkpoint_header.Header_body_mismatch_rescan_required _ ->
       Alcotest.fail "expected Header_verified_against_body");
  (match Checkpoint_header.reconcile_head_with_body decoded ~body_blob:"torn-body" with
   | Checkpoint_header.Header_body_mismatch_rescan_required _ -> ()
   | Checkpoint_header.Header_verified_against_body ->
       Alcotest.fail "expected Header_body_mismatch_rescan_required on torn write");
  let forecast =
    Checkpoint_header.forecast_next_request
      ~compaction_threshold_bps:8000
      decoded
  in
  Alcotest.(check bool)
    "86% context utilization triggers pre-turn compaction"
    true
    forecast.should_compact_before_turn;
  let f1 =
    Checkpoint_header.make_turn_frame
      ~seq:1
      ~role:"user"
      ~content:(String.make 50_000 'A')
  in
  let f2 =
    Checkpoint_header.make_turn_frame
      ~seq:2
      ~role:"assistant"
      ~content:(String.make 50_000 'B')
  in
  let initial_slice =
    Checkpoint_header.slice_resume_delta
      ~session_id:"sess-1"
      ~cursor:None
      ~history:[ f1; f2 ]
  in
  let cursor_after_2 =
    match initial_slice with
    | Checkpoint_header.Incremental_append { new_cursor; _ } -> new_cursor
    | Checkpoint_header.Cursor_diverged_full_resync _ ->
        Alcotest.fail "expected initial Incremental_append"
  in
  let f3 =
    Checkpoint_header.make_turn_frame ~seq:3 ~role:"user" ~content:"delta-only"
  in
  let next_slice =
    Checkpoint_header.slice_resume_delta
      ~session_id:"sess-1"
      ~cursor:(Some cursor_after_2)
      ~history:[ f1; f2; f3 ]
  in
  (match next_slice with
   | Checkpoint_header.Incremental_append { frames; wire_bytes_saved; _ } ->
       Alcotest.(check int) "sends only 1 new frame" 1 (List.length frames);
       Alcotest.(check int)
         "saves 100,000 historical bytes"
         100_000
         wire_bytes_saved
   | Checkpoint_header.Cursor_diverged_full_resync _ ->
       Alcotest.fail "expected incremental slice for f3");
  (* Two-phase SHA-256 source digest gate + restart persistence roundtrip! *)
  let p1 =
    match
      Checkpoint_header.probe_source_payload
        ~entry:None
        ~source_id:"wkbl-pbp"
        ~observed_seq:1
        ~payload:"score:64-61"
    with
    | Checkpoint_header.Probe_wake_changed { pending; _ } -> pending
    | Checkpoint_header.Probe_wake_retry_failed_delivery _
    | Checkpoint_header.Probe_skip_unchanged_settled _ ->
        Alcotest.fail "first probe must wake"
  in
  let failed_entry =
    Checkpoint_header.record_source_delivery_failure
      p1
      ~failed_reason:"rate_limited"
  in
  (* Simulate daemon restart by serializing & deserializing gate_entry JSON. *)
  let reloaded_failed_entry =
    unwrap_wire
      "gate_entry_of_yojson roundtrip"
      (Checkpoint_header.gate_entry_of_yojson
         (Checkpoint_header.gate_entry_to_yojson failed_entry))
  in
  let p2_retry =
    match
      Checkpoint_header.probe_source_payload
        ~entry:(Some reloaded_failed_entry)
        ~source_id:"wkbl-pbp"
        ~observed_seq:2
        ~payload:"score:64-61"
    with
    | Checkpoint_header.Probe_wake_retry_failed_delivery
        { failed_reason; pending } ->
        Alcotest.(check string)
          "preserves failed_reason across restart"
          "rate_limited"
          failed_reason;
        pending
    | Checkpoint_header.Probe_wake_changed _
    | Checkpoint_header.Probe_skip_unchanged_settled _ ->
        Alcotest.fail "failed delivery must re-wake even when payload SHA-256 is unchanged"
  in
  let settled_entry = Checkpoint_header.commit_source_wake p2_retry in
  let reloaded_settled_entry =
    unwrap_wire
      "settled gate_entry_of_yojson roundtrip"
      (Checkpoint_header.gate_entry_of_yojson
         (Checkpoint_header.gate_entry_to_yojson settled_entry))
  in
  match
    Checkpoint_header.probe_source_payload
      ~entry:(Some reloaded_settled_entry)
      ~source_id:"wkbl-pbp"
      ~observed_seq:3
      ~payload:"score:64-61"
  with
  | Checkpoint_header.Probe_skip_unchanged_settled { updated_entry; _ } ->
      Alcotest.(check int)
        "increments skipped_unchanged_count only after settled commit"
        1
        updated_entry.skipped_unchanged_count
  | Checkpoint_header.Probe_wake_changed _
  | Checkpoint_header.Probe_wake_retry_failed_delivery _ ->
      Alcotest.fail "settled identical payload must skip wake"

let test_core_signal_system12_and_multimodal () =
  (* Boundary decode rejects opaque placeholder "runtime" into typed Opaque_placeholder_tag. *)
  (match
     Core_signal.parse_model_identity
       ~provider_family:Core_signal.Official_cli_seat
       ~wire_model_tag:"runtime"
       ~transport:Core_signal.Acp_stdio
       ~slot_id:"slot-0"
   with
   | Error Core_signal.Opaque_placeholder_tag -> ()
   | Error (Core_signal.Empty_model_wire_tag | Core_signal.Empty_slot_id)
   | Ok _ ->
       Alcotest.fail "expected Opaque_placeholder_tag for 'runtime'");
  let id_primary =
    unwrap_ok
      "primary system1 id"
      (Core_signal.validate_model_identity
         ~provider_family:Core_signal.Local_openai_compat
         ~canonical_model_id:"jev-classifier-v2"
         ~transport:Core_signal.Http_rest_sse
         ~slot_id:"sys1-jev")
  in
  let id_backup =
    unwrap_ok
      "backup system1 id"
      (Core_signal.validate_model_identity
         ~provider_family:Core_signal.Gemini
         ~canonical_model_id:"gemini-2.5-flash"
         ~transport:Core_signal.Http_rest_sse
         ~slot_id:"sys1-flash-backup")
  in
  let s0 =
    {
      Core_signal.slot_id = "sys1-jev";
      identity = id_primary;
      posture = Core_signal.Slot_serving;
    }
  in
  let s1 =
    {
      Core_signal.slot_id = "sys1-flash-backup";
      identity = id_backup;
      posture = Core_signal.Slot_serving;
    }
  in
  let s0_resting =
    Core_signal.transition_slot_posture
      ~posture:
        (Core_signal.Slot_resting_until
           { release_epoch_s = 1796115000; reason = "provider_503" })
      s0
  in
  let route_failover =
    Core_signal.select_cognitive_route
      ~slots:[ s0_resting; s1 ]
      ~stakes:Core_signal.Routine_triage
      ~prior_system1:Core_signal.No_prior_system1
      ~system2_available:true
      ~panel_size:3
  in
  (match route_failover with
   | Core_signal.Route_system1_fast { chosen_slot; fallback_depth } ->
       Alcotest.(check string)
         "fails over to backup System-1 slot"
         "sys1-flash-backup"
         chosen_slot.slot_id;
       Alcotest.(check int) "fallback depth = 1" 1 fallback_depth
   | Core_signal.Escalate_system2_deliberation _
   | Core_signal.Degraded_deterministic_heuristic _ ->
       Alcotest.fail "expected System-1 failover to backup slot");
  let route_sys2 =
    Core_signal.select_cognitive_route
      ~slots:[ s1 ]
      ~stakes:Core_signal.Routine_triage
      ~prior_system1:(Core_signal.System1_needs_deliberation "multi-corp dispute")
      ~system2_available:true
      ~panel_size:5
  in
  (match route_sys2 with
   | Core_signal.Escalate_system2_deliberation { panel_size; _ } ->
       Alcotest.(check int) "System-2 panel size" 5 panel_size
   | Core_signal.Route_system1_fast _
   | Core_signal.Degraded_deterministic_heuristic _ ->
       Alcotest.fail "expected System-2 escalation on typed System1_needs_deliberation");
  let mm =
    Core_signal.route_multimodal_input
      ~native_modalities:[]
      ~ticket_id:"tkt-9"
      ~artifact_sha256:"deadbeef"
      ~modality:Core_signal.Modality_midi_or_alphatex
      ~question:"Extract chord progression and tempo"
  in
  (match mm with
   | `Delegate_external ticket ->
       Alcotest.(check string)
         "routes score to alphatex_score_inspector"
         "alphatex_score_inspector"
         ticket.delegated_tool
   | `Admit_native -> Alcotest.fail "expected external perception delegation");
  let verdict =
    Core_signal.evaluate_judgment_pipeline
      ~hook:Core_signal.Hook_require_exact
      ~exact:
        (Some
           (Core_signal.Exact_ambiguous
              {
                schema_id = "capital.ipo.v1";
                reason = "valuation spread wide";
              }))
      ~fusion:
        (Some
           (Core_signal.Fusion_consensus
              {
                yes_votes = 4;
                total_votes = 5;
                synthesis = "Approved IPO with conservative escrow reserve";
              }))
  in
  match verdict with
  | Core_signal.Verdict_approved { stage_reached; _ } ->
      Alcotest.(check string)
        "approved at stage_c_fusion"
        "stage_c_fusion"
        stage_reached
  | Core_signal.Verdict_rejected _
  | Core_signal.Verdict_escalate_system2 _ ->
      Alcotest.fail "expected Verdict_approved via Stage C Fusion"

let test_bitemporal_graph_and_tool_morphisms () =
  let g = Temporal_graph.empty in
  let g =
    unwrap_ok
      "node corp"
      (Temporal_graph.upsert_node
         g
         {
           node_id = "corp:atlas";
           kind = Temporal_graph.Node_corporation;
           label = "Atlas Quant Corp";
           corporation_id = Some "corp:atlas";
           attrs = [ ("sector", "quant") ];
         })
  in
  let g =
    unwrap_ok
      "node claim v1"
      (Temporal_graph.upsert_node
         g
         {
           node_id = "claim:margin-policy";
           kind = Temporal_graph.Node_wiki_claim;
           label = "Margin Policy Claim";
           corporation_id = Some "corp:atlas";
           attrs = [];
         })
  in
  let e_v1 : Temporal_graph.edge =
    {
      edge_id = "edge-margin-v1";
      src_id = "corp:atlas";
      dst_id = "claim:margin-policy";
      rel = Temporal_graph.Asserts_claim;
      claim_key = "maintenance_margin_bps";
      claim_value = "1500";
      weight_bps = 9500;
      valid_from = 100L;
      valid_to = None;
      recorded_at = 100L;
      superseded_at = None;
      evidence_uri = "wiki://margin-policy#r1";
    }
  in
  let g = unwrap_ok "add e_v1" (Temporal_graph.add_edge g e_v1) in
  let e_v2 : Temporal_graph.edge =
    {
      e_v1 with
      edge_id = "edge-margin-v2";
      claim_value = "2500";
      valid_from = 200L;
      recorded_at = 210L;
      evidence_uri = "wiki://margin-policy#r2";
    }
  in
  let g =
    unwrap_ok
      "supersede v1 -> v2"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-margin-v1"
         ~replacement:e_v2
         ~superseded_at:210L)
  in
  let past_edges =
    Temporal_graph.query_active_as_of g ~valid_at:150L ~observed_at:150L
  in
  Alcotest.(check int) "1 active edge at t=150" 1 (List.length past_edges);
  Alcotest.(check string)
    "historical margin was 1500 bps"
    "1500"
    (List.hd past_edges).claim_value;
  let current_edges =
    Temporal_graph.query_active_as_of g ~valid_at:250L ~observed_at:250L
  in
  Alcotest.(check int) "1 active edge at t=250" 1 (List.length current_edges);
  Alcotest.(check string)
    "current margin is 2500 bps"
    "2500"
    (List.hd current_edges).claim_value;
  let mem_desc =
    unwrap_ok
      "memory_as_tool descriptor"
      (Tool_morphism.synthesize_descriptor
         ~tool_name:"keeper_graph_recall"
         ~summary_one_line:"Query bi-temporal knowledge graph neighborhood on demand"
         ~lazy_schema:true
         (Tool_morphism.Memory_as_tool
            { default_max_hops = 2; include_contradictions = true }))
  in
  Alcotest.(check bool) "lazy schema enabled" true mem_desc.lazy_schema;
  let recall_json =
    Tool_morphism.execute_memory_recall
      ~graph:g
      ~root_id:"corp:atlas"
      ~max_hops:1
      ~valid_at:250L
      ~observed_at:250L
      ~include_contradictions:true
  in
  (match recall_json with
   | `Assoc fields ->
       Alcotest.(check bool)
         "slice present"
         true
         (List.mem_assoc "slice" fields)
   | _ -> Alcotest.fail "expected recall JSON object");
  let batch_plan =
    unwrap_ok
      "batch plan"
      (Tool_morphism.plan_batch ~chunk_size:3 ~max_concurrency:2 [ 1; 2; 3; 4; 5 ])
  in
  Alcotest.(check int) "2 chunks for 5 items" 2 (List.length batch_plan.chunks);
  let batch_digest =
    unwrap_ok
      "execute_batch_pure"
      (Tool_morphism.execute_batch_pure
         ~reducer:Tool_morphism.Summarize_digest
         ~worker:(fun x -> Ok (`Int (x * 10)))
         batch_plan)
  in
  match batch_digest with
  | `Assoc fields ->
      Alcotest.(check (option int))
        "5 succeeded in batch"
        (Some 5)
        (match List.assoc_opt "succeeded" fields with
         | Some (`Int n) -> Some n
         | Some _ | None -> None)
  | _ -> Alcotest.fail "expected batch digest object"

let test_tui_studio_sequencer_midi_and_alphatex () =
  let st = Tui_studio.init_default ~bpm:128 () in
  let st, _ = Tui_studio.step_key st Tui_studio.Key_tab in
  let st, _ = Tui_studio.step_key st (Tui_studio.Key_char 'i') in
  let st, eff1 = Tui_studio.step_key st (Tui_studio.Key_char '5') in
  let st, eff2 = Tui_studio.step_key st (Tui_studio.Key_char '7') in
  Alcotest.(check int) "live MIDI note trigger on fret 5" 1 (List.length eff1);
  Alcotest.(check int) "live MIDI note trigger on fret 7" 1 (List.length eff2);
  let st, _ = Tui_studio.step_key st Tui_studio.Key_esc in
  let st, _ = Tui_studio.step_key st (Tui_studio.Key_char ':') in
  let cmd_chars = [ 'c'; 'o'; 'm'; 'm'; 'i'; 't'; ' '; 't'; 'a'; 'k'; 'e'; '1' ] in
  let st =
    List.fold_left
      (fun acc c ->
        let next, _ = Tui_studio.step_key acc (Tui_studio.Key_char c) in
        next)
      st
      cmd_chars
  in
  let st, commit_effs = Tui_studio.step_key st Tui_studio.Key_enter in
  Alcotest.(check int)
    "committed_takes recorded"
    1
    (List.length st.committed_takes);
  let has_commit_eff =
    List.exists
      (function
        | Tui_studio.Eff_commit_take { take_id; alphatex } ->
            String.equal take_id "take1" && String.length alphatex > 0
        | Tui_studio.Eff_midi_trigger _
        | Tui_studio.Eff_midi_all_notes_off
        | Tui_studio.Eff_audition_alphatex _
        | Tui_studio.Eff_execute_command _
        | Tui_studio.Eff_status_toast _ ->
            false)
      commit_effs
  in
  Alcotest.(check bool) "emitted Eff_commit_take with alphaTex" true has_commit_eff;
  let ascii_lines = Tui_studio.render_ascii_tab st.tab_notes in
  Alcotest.(check int) "6 guitar tab strings rendered" 6 (List.length ascii_lines);
  let st, _ = Tui_studio.step_key st Tui_studio.Key_space in
  let _st, tick_effs = Tui_studio.advance_clock_tick st in
  Alcotest.(check bool)
    "step 0 triggers drum + guitar MIDI events"
    true
    (List.length tick_effs >= 2)

let test_exchange_mcp_rbac_and_world_pack () =
  let ex = Candle_exchange.empty in
  let ex, _ =
    unwrap_ok
      "fund founder"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_fund_wallet"
         ~args:
           (`Assoc
              [
                ("actor_id", `String "keeper:founder");
                ("amount_mc", `String "500000");
              ]))
  in
  let ex, _ =
    unwrap_ok
      "fund investor"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_fund_wallet"
         ~args:
           (`Assoc
              [
                ("actor_id", `String "keeper:investor");
                ("amount_mc", `String "300000");
              ]))
  in
  let ex, _ =
    unwrap_ok
      "incorporate"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_incorporate"
         ~args:
           (`Assoc
              [
                ("symbol", `String "MASCX");
                ("founder_id", `String "keeper:founder");
                ("initial_capital_mc", `String "200000");
                ("authorized_shares", `String "1000");
                ("quorum_bps", `Int 5000);
              ]))
  in
  let ex, _ =
    unwrap_ok
      "founder ask 400 shares @ 500 mc"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_order_place"
         ~args:
           (`Assoc
              [
                ("order_id", `String "ord-ask-1");
                ("actor_id", `String "keeper:founder");
                ("symbol", `String "MASCX");
                ("side", `String "ask");
                ("limit_price_mc", `String "500");
                ("qty", `String "400");
                ("timestamp_seq", `Int 1);
              ]))
  in
  let ex, fill_json =
    unwrap_ok
      "investor bid 200 shares @ 550 mc"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_order_place"
         ~args:
           (`Assoc
              [
                ("order_id", `String "ord-bid-1");
                ("actor_id", `String "keeper:investor");
                ("symbol", `String "MASCX");
                ("side", `String "bid");
                ("limit_price_mc", `String "550");
                ("qty", `String "200");
                ("timestamp_seq", `Int 2);
              ]))
  in
  (match fill_json with
   | `Assoc fields ->
       Alcotest.(check (option int))
         "1 trade fill matched"
         (Some 1)
         (match List.assoc_opt "fills_count" fields with
          | Some (`Int n) -> Some n
          | Some _ | None -> None)
   | _ -> Alcotest.fail "expected order receipt");
  let corp_view : Rbac_projection.corp_runtime_view =
    {
      corporation_id = "corp-mascx";
      display_name = "MASC Autonomous Exchange Corp";
      ticker = "MASCX";
      active_keepers = 8;
      keeper_queue_depths = [ ("keeper:founder", 2); ("keeper:auditor", 0) ];
      ssh_endpoint_uris = [ "ssh://ops@builder.internal:2222" ];
      operator_audit_notes = [ "all systems nominal" ];
    }
  in
  let pub_json =
    Rbac_projection.project_dashboard_view
      ~role:Rbac_projection.Public_spectator
      ~exchange:ex
      ~corporations:[ corp_view ]
  in
  let pub_str = Yojson.Safe.to_string pub_json in
  Alcotest.(check bool)
    "Public_spectator JSON contains zero SSH URIs"
    false
    (String.contains pub_str '@');
  (match Rbac_projection.classify_dashboard_route "/api/v1/raw-checkpoint-dump" with
   | Rbac_projection.Purged_messy_surface _ -> ()
   | Rbac_projection.Canonical_v2_surface _
   | Rbac_projection.Deprecated_redirect _ ->
       Alcotest.fail "expected legacy raw-checkpoint-dump route to be purged");
  let eff_report =
    Candle_exchange_mcp.evaluate_token_efficiency
      {
        corporation_id = "corp-mascx";
        keeper_id = "keeper:founder";
        total_input_tokens = 100_000;
        cached_input_tokens = 25_000;
        total_output_tokens = 4_000;
        tool_schema_bytes = 66_271;
        memory_recall_bytes = 40_761;
        total_prompt_bytes = 152_600;
        verified_goals_completed = 2;
        unchanged_source_refreshes = 28_029;
      }
  in
  Alcotest.(check bool)
    "detects all 4 empirical inefficiency bottlenecks"
    true
    (List.length eff_report.directives >= 4);
  let charter_toml =
    read_file "../docs/examples/corporation-farm/corporation_farm.toml"
  in
  let wit_toml =
    read_file "../docs/examples/corporation-farm/dry_wit_catalog.toml"
  in
  let wit_cat =
    unwrap_ok "parse_wit_catalog_toml" (World_pack.parse_wit_catalog_toml wit_toml)
  in
  let ko_line =
    World_pack.lookup_wit
      wit_cat
      ~locale:World_pack.Locale_ko
      ~key:"coalesced_board_flood"
  in
  Alcotest.(check bool) "loaded Korean dry-wit line from TOML" true (Option.is_some ko_line);
  let bundle =
    unwrap_ok
      "export_world_bundle"
      (World_pack.export_world_bundle
         ~world_id:"mega-farm-v1"
         ~title:"MASC Mega-Corporation Farm Worldview"
         ~raw_assets:
           [
             ("config/corporation_farm.toml", World_pack.Asset_charter_toml, charter_toml);
             ("config/dry_wit_catalog.toml", World_pack.Asset_wit_catalog_toml, wit_toml);
           ])
  in
  let encoded = World_pack.encode_bundle_json bundle in
  let reimported =
    unwrap_ok "import_bundle_json" (World_pack.import_bundle_json encoded)
  in
  Alcotest.(check string)
    "bundle_sha256 verified intact across export/import"
    bundle.bundle_sha256
    reimported.bundle_sha256;
  let sensitive_paths =
    [
      ".masc/secrets/token.json";
      "./.masc/secrets/token.json";
      "sub/.masc/oauth/provider.json";
      ".masc/authz";
      ".masc/credentials/tok";
      ".masc/tls/server.crt";
      "foo/.env";
      "foo/.env.local";
      ".ENV";
      "cert.PEM";
      "bundle.P12";
      "key.PFX";
    ]
  in
  let local_files =
    List.mapi
      (fun idx rel_path ->
        {
          World_pack.rel_path;
          byte_size = 64 + idx;
          sha256 = Printf.sprintf "sec-%d" idx;
        })
      sensitive_paths
    @ [
        {
          World_pack.rel_path = ".masc/candle-ledger.jsonl";
          byte_size = 2048;
          sha256 = "new-hash";
        };
      ]
  in
  let sync_ops =
    World_pack.plan_base_path_sync
      ~local_files
      ~remote_files:
        [
          {
            rel_path = ".masc/candle-ledger.jsonl";
            byte_size = 1024;
            sha256 = "old-hash";
          };
        ]
  in
  let excluded_count =
    List.length
      (List.filter
         (function
           | World_pack.Sync_excluded_sensitive_or_ephemeral _ -> true
           | World_pack.Sync_upload_new _
           | World_pack.Sync_upload_modified _
           | World_pack.Sync_retain_identical _
           | World_pack.Sync_prune_remote_orphan _ ->
               false)
         sync_ops)
  in
  let has_modified_ledger =
    List.exists
      (function
        | World_pack.Sync_upload_modified { local; remote_sha256 } ->
            String.equal local.rel_path ".masc/candle-ledger.jsonl"
            && String.equal remote_sha256 "old-hash"
        | World_pack.Sync_upload_new _
        | World_pack.Sync_retain_identical _
        | World_pack.Sync_prune_remote_orphan _
        | World_pack.Sync_excluded_sensitive_or_ephemeral _ ->
            false)
      sync_ops
  in
  Alcotest.(check int)
    "excludes all sensitive paths while uploading modified ledger"
    (List.length sensitive_paths + 1)
    (List.length sync_ops);
  Alcotest.(check int)
    "every sensitive path classified as excluded"
    (List.length sensitive_paths)
    excluded_count;
  Alcotest.(check bool)
    "modified ledger scheduled as Sync_upload_modified"
    true
    has_modified_ledger

let test_world_pack_import_shape () =
  let open World_pack in
  let bundle =
    unwrap_ok "export valid fixture"
      (export_world_bundle ~world_id:"demo" ~title:"Demo"
         ~raw_assets:[ ("prompt.md", Asset_prompt_markdown, "hello") ])
  in
  let reject expected invalid =
    match import_bundle_json (encode_bundle_json invalid) with
    | Ok _ -> Alcotest.fail ("expected rejection: " ^ expected)
    | Error actual -> Alcotest.(check string) "validation error" expected actual
  in
  reject "world_id must not be empty" { bundle with world_id = " " };
  reject "title must not be empty" { bundle with title = "" };
  reject "world_bundle must contain at least one externalized asset"
    { bundle with assets = [] };
  reject "duplicate logical_path \"prompt.md\" in world_bundle"
    { bundle with assets = bundle.assets @ bundle.assets }

let () =
  Alcotest.run
    "mega_corp_fullstack"
    [
      ( "sandbox_tenancy",
        [
          Alcotest.test_case
            "multi-tenant SSH, MicroVM volume digest, isolation floor & degradation"
            `Quick
            test_sandbox_tenancy_and_tier_priority;
        ] );
      ( "checkpoint_header",
        [
          Alcotest.test_case
            "O(1) <=4KB forecast, torn-body check, delta cursor, 2-phase digest gate"
            `Quick
            test_checkpoint_header_and_io_gates;
        ] );
      ( "core_signal",
        [
          Alcotest.test_case
            "closed model decode, typed slot failover, System 1->2 & 3-stage verdict"
            `Quick
            test_core_signal_system12_and_multimodal;
        ] );
      ( "graph_and_morphisms",
        [
          Alcotest.test_case
            "bi-temporal supersession query & 5 *-as-a-Tool morphisms"
            `Quick
            test_bitemporal_graph_and_tool_morphisms;
        ] );
      ( "tui_studio",
        [
          Alcotest.test_case
            "modal DAW sequencer, live MIDI triggers, guitar alphaTex take commit"
            `Quick
            test_tui_studio_sequencer_midi_and_alphatex;
        ] );
      ( "exchange_rbac_world",
        [
          Alcotest.test_case
            "MCP stock exchange, RBAC projection, efficiency telemetry, worldview bundle"
            `Quick
            test_exchange_mcp_rbac_and_world_pack;
          Alcotest.test_case
            "World Pack rejects invalid import structure" `Quick test_world_pack_import_shape;
        ] );
    ]
