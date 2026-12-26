(* The write mode is defined once in [Keeper_tool_write_mode], shared with the
   remote-lane handler; the names below keep this module's surface. *)
type fs_write_mode = Keeper_tool_write_mode.t =
  | Overwrite
  | Append
  | Patch

type prepared_file =
  | Prepared_edit of Keeper_prepared_file.t
  | Prepared_write of Keeper_prepared_file.Write.t

type file_preparation_error =
  | File_path_refused of Keeper_alerting_path.path_refusal
  | File_unavailable of string

let fs_write_mode_to_string = Keeper_tool_write_mode.to_string

let fs_guidance_text = Keeper_tool_filesystem_guidance.text

let docker_path_of_confined ~keeper_name confined =
  List.fold_left Filename.concat (Keeper_sandbox.container_root keeper_name)
    (Keeper_alerting_path.confined_relative_components confined)
;;
