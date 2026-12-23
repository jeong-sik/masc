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
  let root ~tenant_id ~corporation_id keeper_id =
    Sandbox_tenancy.keeper_tenant_root
      ~remote_base_root:"/masc-work" ~tenant_id ~corporation_id ~keeper_id
  in
  List.iter
    (fun keeper_id ->
      Alcotest.(check bool) ("reject host-global " ^ keeper_id) true
        (Result.is_error (root ~tenant_id:None ~corporation_id:None keeper_id));
      Alcotest.(check string) "tenant keeps the scoped Keeper name"
        ("/masc-work/tenants/alpha/keepers/" ^ keeper_id)
        (unwrap_ok "tenant Keeper"
           (root ~tenant_id:(Some "alpha") ~corporation_id:None keeper_id));
      Alcotest.(check string) "corporation keeps the scoped Keeper name"
        ("/masc-work/corps/research/keepers/" ^ keeper_id)
        (unwrap_ok "corporation Keeper"
           (root ~tenant_id:None ~corporation_id:(Some "research") keeper_id)))
    [ "tenants"; "corps" ];
  List.iter
    (fun keeper_id ->
      Alcotest.(check bool) ("reject host-global alias " ^ keeper_id) true
        (Result.is_error (root ~tenant_id:None ~corporation_id:None keeper_id)))
    [ "TeNaNtS"; "CORPS" ];
  Alcotest.(check string) "ordinary host-global Keeper"
    "/masc-work/keeper-1"
    (unwrap_ok "host-global Keeper" (root ~tenant_id:None ~corporation_id:None "keeper-1"));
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

let () =
  Alcotest.run
    "Sandbox_tenancy"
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
    ]
