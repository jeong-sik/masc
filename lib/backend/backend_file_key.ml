type role = Payload | Lease | Staging | Sidecar | Fence

let lease_prefix = Storage_lock_path.directory_name ^ ":"
let lease key = lease_prefix ^ key
let config_patch = lease Storage_lock_path.config_patch_name
let fence_suffix = ".fence"
let staging_suffix = ".tmp-atomic"

let classify_name ~lease ~patch name =
  if String.ends_with ~suffix:staging_suffix name then Staging
  else if lease then
    if patch || String.ends_with ~suffix:fence_suffix name then Fence else Lease
  else if String.ends_with ~suffix:Storage_lock_path.suffix name then Sidecar
  else Payload

let classify key =
  classify_name ~lease:(String.starts_with ~prefix:lease_prefix key)
    ~patch:(String.equal key config_patch) key

let relative_path = String.map (function ':' -> '/' | c -> c)

let reserved_prefix = ".."
let reserved_component = String.starts_with ~prefix:reserved_prefix

let component_error seg =
  if seg = "" then
    Some "Consecutive colons not allowed"
  else if seg = "." || reserved_component seg then
    Some "Path traversal detected"
  else
    (* Blocklist: reject only dangerous characters, allow UTF-8 *)
    let has_dangerous = String.exists (fun c ->
      let code = Char.code c in
      code = 0 || code < 32 ||       (* null/control chars *)
      c = '/' || c = '\\' ||         (* path separators *)
      c = ':' ||                     (* key separator *)
      c = '*' || c = '?' ||          (* wildcards *)
      c = '"' || c = '\'' ||         (* quotes *)
      c = '<' || c = '>' || c = '|'  (* shell metacharacters *)
    ) seg in
    if has_dangerous then
      Some (Printf.sprintf "Invalid character in key segment '%s'" seg)
    else None

let staging_leaf leaf ~slot =
  (* A hash collision only shares a slot. Exclusive creation and the
     descriptor lock decide ownership. *)
  Printf.sprintf "%s%x-%x%s" reserved_prefix (Hashtbl.hash leaf) slot staging_suffix

let directory_sensitive key =
  String.ends_with ~suffix:fence_suffix key ||
  String.ends_with ~suffix:Storage_lock_path.suffix key

type directory = Ordinary | Lease_root | Lease_group

let directory ~root parent =
  let leases = Filename.concat root Storage_lock_path.directory_name in
  let dir =
    match Unix.realpath leases with
    | resolved -> resolved
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        Filename.concat (Unix.realpath root) Storage_lock_path.directory_name
  in
  if String.equal dir parent then Lease_root
  else
    let prefix = if String.ends_with ~suffix:"/" dir then dir else dir ^ "/" in
    if String.starts_with ~prefix parent then Lease_group else Ordinary

let lease_entry ~at_root name =
  classify_name ~lease:true
    ~patch:(at_root && String.equal name Storage_lock_path.config_patch_name) name

let entry directory name =
  match directory with
  | Ordinary -> classify_name ~lease:false ~patch:false name
  | Lease_root | Lease_group -> lease_entry ~at_root:(directory = Lease_root) name

let classify_native ~root path =
  entry (directory ~root (Filename.dirname path)) (Filename.basename path)
