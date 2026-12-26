(** The names that the read path and the write path of
    [Keeper_tool_filesystem_runtime] share.

    [fs_write_mode] is [Keeper_tool_write_mode.t]. [prepared_file] is a file
    that was opened for one Edit or Write before the call runs, and
    [file_preparation_error] says why it could not be.
    [fs_write_mode_to_string] names a write mode, and [fs_guidance_text]
    renders a guidance value as the text of a tool answer.
    [Keeper_tool_filesystem_runtime] includes this module. *)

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

val fs_write_mode_to_string : fs_write_mode -> string

val fs_guidance_text : Keeper_tool_filesystem_guidance.t -> string

(** Absolute path in the Docker Keeper's mounted playground. Use the admitted
    lexical components so a write reports the directory entry it changed. *)
val docker_path_of_confined :
  keeper_name:string -> Keeper_alerting_path.confined_path -> string
