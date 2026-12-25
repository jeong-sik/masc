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

let tenants_dirname = "tenants"
let corporations_dirname = "corps"
let host_global_dirnames = [ tenants_dirname; corporations_dirname ]

let host_global_keeper_root ~remote_base_root ~keeper_id =
  if List.mem (String.lowercase_ascii keeper_id) host_global_dirnames then
    Error (Printf.sprintf "reserved host-global Keeper name: %S" keeper_id)
  else Ok (Filename.concat remote_base_root keeper_id)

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
                Ok
                  (Printf.sprintf "%s/%s/%s/keepers/%s" base tenants_dirname tenant
                     keeper)
            | Ok None, Ok (Some corp) ->
                Ok
                  (Printf.sprintf "%s/%s/%s/keepers/%s" base corporations_dirname
                     corp keeper)
            | Ok (Some tenant), Ok (Some corp) ->
                Ok
                  (Printf.sprintf
                     "%s/%s/%s/%s/%s/keepers/%s"
                     base
                     tenants_dirname
                     tenant
                     corporations_dirname
                     corp
                     keeper)))
