let worker_dir =
  Filename.concat Common.masc_dirname (Filename.concat "ssh" "firecracker")

let worker_record = Filename.concat worker_dir "worker.json"
let identity_file = Filename.concat worker_dir "id_ed25519"
let known_hosts_file = Filename.concat worker_dir "known_hosts"

let preference_filename = Masc_entry.(name Workspace_pool_disabled)

let preference ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) preference_filename
