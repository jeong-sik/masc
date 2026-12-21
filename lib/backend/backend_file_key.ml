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

let reserved_prefix = ".."
let reserved_component = String.starts_with ~prefix:reserved_prefix

let staging_leaf leaf ~slot =
  (* A hash collision only shares a slot. Exclusive creation and the
     descriptor lock decide ownership. *)
  Printf.sprintf "%s%x-%x%s" reserved_prefix (Hashtbl.hash leaf) slot staging_suffix

let directory_sensitive key =
  String.ends_with ~suffix:fence_suffix key ||
  String.ends_with ~suffix:Storage_lock_path.suffix key

let classify_native ~root path =
  let ordinary () = classify (Filename.basename path) in
  match Unix.realpath (Filename.concat root Storage_lock_path.directory_name) with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ordinary ()
  | dir ->
      let prefix = if String.ends_with ~suffix:"/" dir then dir else dir ^ "/" in
      if String.starts_with ~prefix path then
        let start = String.length prefix in
        classify (lease (String.sub path start (String.length path - start)))
      else ordinary ()
