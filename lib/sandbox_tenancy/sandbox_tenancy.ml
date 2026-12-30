open Result.Syntax

type install_layout = {
  tenant_id : string;
  remote_home : string;
  versioned_dir : string;
  versioned_shim_path : string;
  active_shim_link : string;
  shim_conf_dir : string;
  shim_conf_path : string;
  staging_root : string;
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

let plan_ssh_layout ~tenant_id ~remote_home ~endpoint =
  let* endpoint = validate_slug ~label:"endpoint" endpoint in
  let* tenant_id = validate_slug ~label:"tenant_id" tenant_id in
  let* remote_home = validate_remote_abs_dir ~label:"remote_home" remote_home in
  let versioned_dir =
    Printf.sprintf "%s/.local/share/masc/tenants/%s/current/bin" remote_home tenant_id
  in
  let shim_conf_dir =
    Printf.sprintf "%s/.config/masc/tenants/%s/endpoints/%s" remote_home tenant_id endpoint
  in
  Ok
    {
      tenant_id;
      remote_home;
      versioned_dir;
      versioned_shim_path = versioned_dir ^ "/masc-exec-shim";
      active_shim_link =
        Printf.sprintf "%s/.local/bin/masc-exec-shim-%s" remote_home tenant_id;
      shim_conf_dir;
      shim_conf_path = shim_conf_dir ^ "/shim.conf";
      staging_root =
        Printf.sprintf "%s/.local/state/masc/tenants/%s/staging" remote_home tenant_id;
    }

let tenants_dirname = "tenants"

let keeper_tenant_root ~remote_base_root ~tenant_id ~keeper_id =
  let* base = validate_remote_abs_dir ~label:"remote_base_root" remote_base_root in
  let* keeper = validate_slug ~label:"keeper_id" keeper_id in
  let* tenant = validate_slug ~label:"tenant_id" tenant_id in
  Ok (Printf.sprintf "%s/%s/%s/keepers/%s" base tenants_dirname tenant keeper)
