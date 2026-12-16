(* The two file writes of the walk store. Both stage the bytes in a temporary
   file, sync it, rename it over the name and then sync the folder.

   A write that failed after the rename counts as done. The new file is
   already the one every later read finds, this process's and the next
   one's; only the folder sync failed, and that sync is about a power loss,
   which these writes do not promise to survive (see
   [Fs_compat.save_file_atomic_strict_staged]). Reporting the step as failed
   would leave a caller acting on the old stage while the new one is on
   disk. A write that failed before the rename left the old file, or no
   file, in place, and is an [Io] error. *)

module E = Patch_walk_store_error

type created =
  | Created
  | Name_taken

let failed ~path failure =
  Error (E.Io { path; detail = Fs_compat.atomic_replace_failure_to_string failure })

(* Publishes [bytes] only where no file is: rename-noreplace is the
   compare-and-set of a new name. *)
let create ~path bytes =
  E.guard_io ~path (fun () ->
      Fs_compat.mkdir_p (Filename.dirname path);
      match Fs_compat.create_file_atomic_staged path bytes with
      | Ok () | Error { Fs_compat.stage = Fs_compat.After_rename; _ } -> Ok Created
      | Error
          { Fs_compat.stage = Fs_compat.Before_rename
          ; exception_ = Unix.Unix_error (code, _, _)
          ; _
          }
        when code = Unix.EEXIST -> Ok Name_taken
      | Error ({ Fs_compat.stage = Fs_compat.Before_rename; _ } as failure) ->
        failed ~path failure)

let replace ~path bytes =
  E.guard_io ~path (fun () ->
      match Fs_compat.save_file_atomic_strict_staged path bytes with
      | Ok () | Error { Fs_compat.stage = Fs_compat.After_rename; _ } -> Ok ()
      | Error ({ Fs_compat.stage = Fs_compat.Before_rename; _ } as failure) ->
        failed ~path failure)
