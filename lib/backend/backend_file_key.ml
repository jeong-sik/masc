type role = Payload | Lease | Staging | Sidecar | Fence

let lease_prefix = Storage_lock_path.directory_name ^ ":"
let lease key = lease_prefix ^ key
let config_patch = lease Storage_lock_path.config_patch_name
let fence_suffix = ".fence"
let staging_suffix = ".tmp-atomic"

let classify key =
  if String.ends_with ~suffix:staging_suffix key then Staging
  else if String.starts_with ~prefix:lease_prefix key then
    if String.equal key config_patch || String.ends_with ~suffix:fence_suffix key
    then Fence
    else Lease
  else if String.ends_with ~suffix:Storage_lock_path.suffix key then Sidecar
  else Payload

let relative_path = String.map (function ':' -> '/' | c -> c)
