let ( / ) = Filename.concat

let root ~base_path = Common.masc_dir_from_base_path ~base_path / Common.keeper_process_dirname
let directory ~base_path ~keeper_name = root ~base_path / keeper_name

let lease ~base_path ~keeper_name = directory ~base_path ~keeper_name / "lease"
let socket ~base_path ~keeper_name = directory ~base_path ~keeper_name / "socket"
let output ~base_path ~keeper_name = directory ~base_path ~keeper_name / "output.log"

let previous_output ~base_path ~keeper_name =
  directory ~base_path ~keeper_name / "output.previous.log"
;;

let calls ~base_path ~keeper_name = directory ~base_path ~keeper_name / "calls"
let loans ~base_path ~keeper_name = directory ~base_path ~keeper_name / "loans"

(* A call's record says that it is not to run again, also after a power cut, so
   the directories on the way to it are on the disk before the first one. *)
let prepare ~base_path ~keeper_name =
  Fs_compat.mkdir_p (calls ~base_path ~keeper_name);
  Fs_compat.mkdir_p (loans ~base_path ~keeper_name);
  Eio_unix.run_in_systhread ~label:"keeper-process-directories" (fun () ->
    List.iter Fs_compat.fsync_parent_directory
      [ directory ~base_path ~keeper_name
      ; root ~base_path
      ; Common.masc_dir_from_base_path ~base_path
      ])
;;

let keepers ~base_path =
  match Sys.readdir (root ~base_path) with
  | names -> Array.to_list names
  | exception Sys_error _ when not (Sys.file_exists (root ~base_path)) -> []
;;
