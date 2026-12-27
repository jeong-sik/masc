let keepers_runtime_dirname = "keepers"

let keepers_runtime_dir_of_base ~base_path =
  Filename.concat (Filename.concat base_path ".masc") keepers_runtime_dirname
;;
