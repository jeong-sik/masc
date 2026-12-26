let ( / ) = Filename.concat

let directory ~base_path ~keeper_name =
  Common.masc_dir_from_base_path ~base_path / Common.keeper_process_dirname / keeper_name
;;

let lease ~base_path ~keeper_name = directory ~base_path ~keeper_name / "lease"
let output ~base_path ~keeper_name = directory ~base_path ~keeper_name / "output.log"

let previous_output ~base_path ~keeper_name =
  directory ~base_path ~keeper_name / "output.previous.log"
;;

let calls ~base_path ~keeper_name = directory ~base_path ~keeper_name / "calls"
let prepare ~base_path ~keeper_name = Fs_compat.mkdir_p (calls ~base_path ~keeper_name)
