let unwrap_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s failed: %s" label msg

let test_ssh_layout_and_keeper_roots () =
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
         ~tenant_id:"op-alpha"
         ~corporation_id:(Some "corp-quant")
         ~keeper_id:"keeper-1")
  in
  let root_b =
    unwrap_ok
      "keeper root corp-b"
      (Sandbox_tenancy.keeper_tenant_root
         ~remote_base_root:"/masc-work"
         ~tenant_id:"op-beta"
         ~corporation_id:(Some "corp-quant")
         ~keeper_id:"keeper-1")
  in
  Alcotest.(check bool)
    "multi-operator roots stay isolated on shared SSH host"
    false
    (String.equal root_a root_b);
  let in_tenant ~corporation_id keeper_id =
    Sandbox_tenancy.keeper_tenant_root
      ~remote_base_root:"/masc-work" ~tenant_id:"alpha" ~corporation_id ~keeper_id
  in
  List.iter
    (fun keeper_id ->
      Alcotest.(check string) "tenant keeps the scoped Keeper name"
        ("/masc-work/tenants/alpha/keepers/" ^ keeper_id)
        (unwrap_ok "tenant Keeper" (in_tenant ~corporation_id:None keeper_id));
      Alcotest.(check string) "corporation keeps the scoped Keeper name"
        ("/masc-work/tenants/alpha/corps/research/keepers/" ^ keeper_id)
        (unwrap_ok "corporation Keeper"
           (in_tenant ~corporation_id:(Some "research") keeper_id)))
    [ "keeper-1" ]

let () =
  Alcotest.run
    "Sandbox_tenancy"
    [
      ( "sandbox_tenancy",
        [
          Alcotest.test_case
            "multi-tenant SSH layout and Keeper roots"
            `Quick
            test_ssh_layout_and_keeper_roots;
        ] );
    ]
