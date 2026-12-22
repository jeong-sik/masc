type role = Payload | Lease | Staging | Sidecar | Fence

let lease_prefix = "locks:"
let lease key = lease_prefix ^ key
let fence_suffix = ".fence"
let staging_suffix = ".tmp-atomic"

let classify key =
  if String.ends_with ~suffix:staging_suffix key then Staging
  else if String.starts_with ~prefix:lease_prefix key then
    if String.ends_with ~suffix:fence_suffix key then Fence else Lease
  else if String.ends_with ~suffix:File_lock_eio.lock_suffix key then Sidecar
  else Payload

let relative_path = String.map (function ':' -> '/' | c -> c)
