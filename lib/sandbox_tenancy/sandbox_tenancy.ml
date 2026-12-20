type scope =
  | Host_global
  | Tenant_user_space of {
      tenant_id : string;
      remote_home : string;
    }

type install_layout = {
  scope : scope;
  endpoint : string;
  commit : string;
  versioned_dir : string;
  versioned_shim_path : string;
  active_shim_link : string;
  shim_conf_dir : string;
  shim_conf_path : string;
  staging_root : string;
  shim_conf_mode : int;
  requires_root_or_sudo : bool;
}

type microvm_volume_plan = {
  volume_name : string;
  vsock_cid : int;
  socket_path : string;
  workspace_digest_12 : string;
}

type tier =
  | Tier_remote_ssh
  | Tier_microvm_firecracker
  | Tier_docker_legacy

type isolation_floor =
  | Floor_remote_ssh_only
  | Floor_vm_or_remote
  | Floor_allow_legacy_container

type tier_availability = {
  ssh_endpoints_ready : int;
  kvm_or_hvf_available : bool;
  docker_daemon_ready : bool;
  allow_docker_fallback : bool;
}

type tier_selection =
  | Selected_tier of {
      tier : tier;
      degraded_from : tier list;
      isolation_floor : isolation_floor;
      rationale : string;
    }
  | Isolation_floor_unsatisfied of {
      floor : isolation_floor;
      rejected_reasons : string list;
    }
  | No_sandbox_available of {
      rejected_reasons : string list;
    }

let is_slug_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
  | _ -> false

let validate_slug ~label raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  if len = 0 then Error (Printf.sprintf "%s must not be empty" label)
  else if len > 64 then
    Error (Printf.sprintf "%s exceeds 64 characters (%d)" label len)
  else if String.equal trimmed "." || String.equal trimmed ".." then
    Error (Printf.sprintf "%s must not be %S" label trimmed)
  else if trimmed.[0] = '.' || trimmed.[0] = '-' then
    Error (Printf.sprintf "%s must start with an alphanumeric character: %S" label trimmed)
  else
    let rec loop idx =
      if idx >= len then Ok trimmed
      else if is_slug_char trimmed.[idx] then loop (idx + 1)
      else
        Error
          (Printf.sprintf
             "%s contains unsafe character %C at index %d"
             label
             trimmed.[idx]
             idx)
    in
    loop 0

let strip_trailing_slashes path =
  let len = String.length path in
  let rec loop i =
    if i <= 1 then i
    else if path.[i - 1] = '/' then loop (i - 1)
    else i
  in
  String.sub path 0 (loop len)

let has_dotdot_segment path =
  let segments = String.split_on_char '/' path in
  List.exists (fun seg -> String.equal seg "..") segments

let validate_remote_abs_dir ~label raw =
  let trimmed = String.trim raw in
  if String.length trimmed = 0 then
    Error (Printf.sprintf "%s must not be empty" label)
  else if trimmed.[0] <> '/' then
    Error (Printf.sprintf "%s must be an absolute POSIX path: %S" label trimmed)
  else if String.contains trimmed '\x00' || String.contains trimmed '\n' then
    Error (Printf.sprintf "%s contains control characters" label)
  else if has_dotdot_segment trimmed then
    Error (Printf.sprintf "%s must not contain '..' traversal segments: %S" label trimmed)
  else Ok (strip_trailing_slashes trimmed)

let plan_ssh_layout ~scope ~endpoint ~commit =
  match validate_slug ~label:"endpoint" endpoint with
  | Error _ as err -> err
  | Ok endpoint ->
      (match validate_slug ~label:"commit" commit with
       | Error _ as err -> err
       | Ok commit ->
           (match scope with
            | Host_global ->
                let versioned_dir = "/usr/local/share/masc/" ^ commit ^ "/bin" in
                Ok
                  {
                    scope;
                    endpoint;
                    commit;
                    versioned_dir;
                    versioned_shim_path = versioned_dir ^ "/masc-exec-shim";
                    active_shim_link = "/usr/local/bin/masc-exec-shim";
                    shim_conf_dir = "/etc";
                    shim_conf_path = "/etc/masc-exec-shim.conf";
                    staging_root = "/tmp";
                    shim_conf_mode = 0o644;
                    requires_root_or_sudo = true;
                  }
            | Tenant_user_space { tenant_id; remote_home } ->
                (match validate_slug ~label:"tenant_id" tenant_id with
                 | Error _ as err -> err
                 | Ok tenant_id ->
                     (match validate_remote_abs_dir ~label:"remote_home" remote_home with
                      | Error _ as err -> err
                      | Ok home ->
                          let scope =
                            Tenant_user_space { tenant_id; remote_home = home }
                          in
                          let tenant_share =
                            Printf.sprintf
                              "%s/.local/share/masc/tenants/%s/%s/bin"
                              home
                              tenant_id
                              commit
                          in
                          let shim_conf_dir =
                            Printf.sprintf
                              "%s/.config/masc/tenants/%s/endpoints/%s"
                              home
                              tenant_id
                              endpoint
                          in
                          let staging_root =
                            Printf.sprintf
                              "%s/.local/state/masc/tenants/%s/staging"
                              home
                              tenant_id
                          in
                          Ok
                            {
                              scope;
                              endpoint;
                              commit;
                              versioned_dir = tenant_share;
                              versioned_shim_path =
                                tenant_share ^ "/masc-exec-shim";
                              active_shim_link =
                                Printf.sprintf
                                  "%s/.local/bin/masc-exec-shim-%s"
                                  home
                                  tenant_id;
                              shim_conf_dir;
                              shim_conf_path = shim_conf_dir ^ "/shim.conf";
                              staging_root;
                              shim_conf_mode = 0o600;
                              requires_root_or_sudo = false;
                            }))))

let host_global_keeper_root ~remote_base_root ~keeper_id =
  match String.lowercase_ascii keeper_id with
  | "tenants" | "corps" ->
      Error (Printf.sprintf "reserved host-global Keeper name: %S" keeper_id)
  | _ -> Ok (Filename.concat remote_base_root keeper_id)

let keeper_tenant_root ~remote_base_root ~tenant_id ~corporation_id ~keeper_id =
  match validate_remote_abs_dir ~label:"remote_base_root" remote_base_root with
  | Error _ as err -> err
  | Ok base ->
      (match validate_slug ~label:"keeper_id" keeper_id with
       | Error _ as err -> err
       | Ok keeper ->
           let tenant_res =
             match tenant_id with
             | None -> Ok None
             | Some raw ->
                 Result.map (fun v -> Some v) (validate_slug ~label:"tenant_id" raw)
           in
           let corp_res =
             match corporation_id with
             | None -> Ok None
             | Some raw ->
                 Result.map
                   (fun v -> Some v)
                   (validate_slug ~label:"corporation_id" raw)
           in
           (match (tenant_res, corp_res) with
            | Error _ as err, _ -> err
            | _, (Error _ as err) -> err
            | Ok None, Ok None -> host_global_keeper_root ~remote_base_root:base ~keeper_id:keeper
            | Ok (Some tenant), Ok None ->
                Ok (Printf.sprintf "%s/tenants/%s/keepers/%s" base tenant keeper)
            | Ok None, Ok (Some corp) ->
                Ok (Printf.sprintf "%s/corps/%s/keepers/%s" base corp keeper)
            | Ok (Some tenant), Ok (Some corp) ->
                Ok
                  (Printf.sprintf
                     "%s/tenants/%s/corps/%s/keepers/%s"
                     base
                     tenant
                     corp
                     keeper)))

let digest_hex_12 text =
  let hex = Digest.to_hex (Digest.string text) in
  String.sub hex 0 12

let cid_of_digest_hex hex12 ~base_cid_offset =
  let prefix = "0x" ^ String.sub hex12 0 6 in
  let raw =
    match int_of_string_opt prefix with
    | Some n -> n
    | None -> 0
  in
  let offset = if base_cid_offset < 0 then 0 else base_cid_offset in
  3 + ((raw + offset) mod 60000)

let plan_microvm_volume ~workspace_path ~corporation_id ~keeper_id ~socket_dir
    ~base_cid_offset =
  match validate_remote_abs_dir ~label:"workspace_path" workspace_path with
  | Error _ as err -> err
  | Ok ws ->
      (match validate_remote_abs_dir ~label:"socket_dir" socket_dir with
       | Error _ as err -> err
       | Ok sock_root ->
           (match validate_slug ~label:"keeper_id" keeper_id with
            | Error _ as err -> err
            | Ok keeper ->
                let corp_res =
                  match corporation_id with
                  | None -> Ok None
                  | Some c ->
                      Result.map
                        (fun v -> Some v)
                        (validate_slug ~label:"corporation_id" c)
                in
                (match corp_res with
                 | Error _ as err -> err
                 | Ok corp_opt ->
                     let identity_seed =
                       match corp_opt with
                       | None -> ws ^ "::" ^ keeper
                       | Some corp -> ws ^ "::" ^ corp ^ "::" ^ keeper
                     in
                     let ws_digest = digest_hex_12 ws in
                     let cid_seed = digest_hex_12 identity_seed in
                     let vsock_cid =
                       cid_of_digest_hex cid_seed ~base_cid_offset
                     in
                     let volume_name =
                       match corp_opt with
                       | None ->
                           Printf.sprintf "masc-vol-%s-%s" ws_digest keeper
                       | Some corp ->
                           Printf.sprintf
                             "masc-vol-%s-%s-%s"
                             ws_digest
                             corp
                             keeper
                     in
                     let socket_path =
                       Printf.sprintf
                         "%s/%s.vsock"
                         sock_root
                         volume_name
                     in
                     Ok
                       {
                         volume_name;
                         vsock_cid;
                         socket_path;
                         workspace_digest_12 = ws_digest;
                       })))

let default_priority_order =
  [ Tier_remote_ssh; Tier_microvm_firecracker; Tier_docker_legacy ]

let tier_to_string = function
  | Tier_remote_ssh -> "remote_ssh"
  | Tier_microvm_firecracker -> "microvm_firecracker"
  | Tier_docker_legacy -> "docker_legacy"

let isolation_floor_to_string = function
  | Floor_remote_ssh_only -> "remote_ssh_only"
  | Floor_vm_or_remote -> "vm_or_remote"
  | Floor_allow_legacy_container -> "allow_legacy_container"

let tier_satisfies_floor (floor : isolation_floor) (t : tier) =
  match (floor, t) with
  | Floor_remote_ssh_only, Tier_remote_ssh -> true
  | Floor_remote_ssh_only, (Tier_microvm_firecracker | Tier_docker_legacy) ->
      false
  | Floor_vm_or_remote, (Tier_remote_ssh | Tier_microvm_firecracker) -> true
  | Floor_vm_or_remote, Tier_docker_legacy -> false
  | Floor_allow_legacy_container,
    (Tier_remote_ssh | Tier_microvm_firecracker | Tier_docker_legacy) ->
      true

let evaluate_tier (availability : tier_availability) = function
  | Tier_remote_ssh ->
      if availability.ssh_endpoints_ready > 0 then
        Ok
          (Printf.sprintf
             "selected primary multi-tenant RemoteSSH pool (%d ready endpoint(s))"
             availability.ssh_endpoints_ready)
      else Error "remote_ssh: 0 ready SSH endpoints"
  | Tier_microvm_firecracker ->
      if availability.kvm_or_hvf_available then
        Ok "selected Firecracker/HVF MicroVM hardware-isolated sandbox"
      else Error "microvm_firecracker: KVM/HVF hypervisor device unavailable"
  | Tier_docker_legacy ->
      if not availability.allow_docker_fallback then
        Error "docker_legacy: disabled by charter policy (last-resort tier off)"
      else if availability.docker_daemon_ready then
        Ok "selected legacy Docker fallback (RemoteSSH and MicroVM unavailable)"
      else Error "docker_legacy: daemon unreachable"

let select_sandbox_tier ?(preferred_order = default_priority_order)
    ?(isolation_floor = Floor_vm_or_remote) ~availability () =
  let floor_blocked = ref false in
  let rec loop acc_degraded acc_errors = function
    | [] ->
        let reasons = List.rev acc_errors in
        if !floor_blocked then
          Isolation_floor_unsatisfied
            { floor = isolation_floor; rejected_reasons = reasons }
        else No_sandbox_available { rejected_reasons = reasons }
    | tier :: rest ->
        if not (tier_satisfies_floor isolation_floor tier) then (
          floor_blocked := true;
          let msg =
            Printf.sprintf
              "%s: blocked by isolation_floor=%s"
              (tier_to_string tier)
              (isolation_floor_to_string isolation_floor)
          in
          loop acc_degraded (msg :: acc_errors) rest)
        else
          (match evaluate_tier availability tier with
           | Ok rationale ->
               Selected_tier
                 {
                   tier;
                   degraded_from = List.rev acc_degraded;
                   isolation_floor;
                   rationale;
                 }
           | Error reason ->
               loop (tier :: acc_degraded) (reason :: acc_errors) rest)
  in
  loop [] [] preferred_order

let scope_to_yojson = function
  | Host_global -> `Assoc [ ("kind", `String "host_global") ]
  | Tenant_user_space { tenant_id; remote_home } ->
      `Assoc
        [
          ("kind", `String "tenant_user_space");
          ("tenant_id", `String tenant_id);
          ("remote_home", `String remote_home);
        ]

let install_layout_to_yojson (layout : install_layout) : Yojson.Safe.t =
  `Assoc
    [
      ("scope", scope_to_yojson layout.scope);
      ("endpoint", `String layout.endpoint);
      ("commit", `String layout.commit);
      ("versioned_dir", `String layout.versioned_dir);
      ("versioned_shim_path", `String layout.versioned_shim_path);
      ("active_shim_link", `String layout.active_shim_link);
      ("shim_conf_dir", `String layout.shim_conf_dir);
      ("shim_conf_path", `String layout.shim_conf_path);
      ("staging_root", `String layout.staging_root);
      ("shim_conf_mode_octal", `String (Printf.sprintf "0%o" layout.shim_conf_mode));
      ("requires_root_or_sudo", `Bool layout.requires_root_or_sudo);
    ]

let microvm_volume_plan_to_yojson (plan : microvm_volume_plan) : Yojson.Safe.t =
  `Assoc
    [
      ("volume_name", `String plan.volume_name);
      ("vsock_cid", `Int plan.vsock_cid);
      ("socket_path", `String plan.socket_path);
      ("workspace_digest_12", `String plan.workspace_digest_12);
    ]

let tier_availability_to_yojson (avail : tier_availability) : Yojson.Safe.t =
  `Assoc
    [
      ("ssh_endpoints_ready", `Int avail.ssh_endpoints_ready);
      ("kvm_or_hvf_available", `Bool avail.kvm_or_hvf_available);
      ("docker_daemon_ready", `Bool avail.docker_daemon_ready);
      ("allow_docker_fallback", `Bool avail.allow_docker_fallback);
    ]

let tier_selection_to_yojson = function
  | Selected_tier { tier; degraded_from; isolation_floor; rationale } ->
      `Assoc
        [
          ("status", `String "selected");
          ("tier", `String (tier_to_string tier));
          ( "degraded_from",
            `List (List.map (fun t -> `String (tier_to_string t)) degraded_from) );
          ("isolation_floor", `String (isolation_floor_to_string isolation_floor));
          ("rationale", `String rationale);
        ]
  | Isolation_floor_unsatisfied { floor; rejected_reasons } ->
      `Assoc
        [
          ("status", `String "isolation_floor_unsatisfied");
          ("floor", `String (isolation_floor_to_string floor));
          ( "rejected_reasons",
            `List (List.map (fun s -> `String s) rejected_reasons) );
        ]
  | No_sandbox_available { rejected_reasons } ->
      `Assoc
        [
          ("status", `String "unavailable");
          ( "rejected_reasons",
            `List (List.map (fun s -> `String s) rejected_reasons) );
        ]
