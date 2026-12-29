open Board_types

type refusal =
  | Not_refused
  | Read_again
  | Read_again_once_changed of Source_file.seen

type cause =
  | Lasts_while_unchanged
  | May_end_unchanged

let entry path : Source_file.entry =
  match Unix.lstat path with
  | stat ->
    Present
      { kind = stat.Unix.st_kind
      ; permissions = stat.Unix.st_perm
      ; owner = stat.Unix.st_uid
      ; group = stat.Unix.st_gid
      ; device = stat.Unix.st_dev
      ; inode = stat.Unix.st_ino
      ; size = stat.Unix.st_size
      ; modified = stat.Unix.st_mtime
      ; changed = stat.Unix.st_ctime
      ; links = stat.Unix.st_nlink
      }
  | exception Unix.Unix_error (error, _, _) ->
    if error = Unix.ENOENT then Absent else Uninspected error

(* A file transaction creates a missing directory before anything else
   ([Fs_compat]'s [Create_parent_directory]), and the nearest directory that
   exists decides whether it may. *)
let rec directory path : Source_file.directory =
  match Unix.lstat path with
  | stat ->
    Directory_present
      { kind = stat.Unix.st_kind
      ; permissions = stat.Unix.st_perm
      ; owner = stat.Unix.st_uid
      ; group = stat.Unix.st_gid
      ; device = stat.Unix.st_dev
      ; inode = stat.Unix.st_ino
      }
  | exception Unix.Unix_error (error, _, _) ->
    let parent = Filename.dirname path in
    if error = Unix.ENOENT && not (String.equal parent path)
    then Directory_absent (directory parent)
    else Directory_uninspected error

let inspect ~path : Source_file.entries =
  Fs_compat.Systhread_host.run ~label:"board-source-file" (fun () ->
    { Source_file.data = entry path
    ; lock = entry (Fs_compat.private_jsonl_lock_path path)
    ; directory = directory (Filename.dirname path)
    })

let same_entry (left : Source_file.entry) (right : Source_file.entry) =
  match left, right with
  | Absent, Absent -> true
  | Present left, Present right ->
    left.kind = right.kind
    && Int.equal left.permissions right.permissions
    && Int.equal left.owner right.owner
    && Int.equal left.group right.group
    && Int.equal left.device right.device
    && Int.equal left.inode right.inode
    && Int.equal left.size right.size
    && Float.equal left.modified right.modified
    && Float.equal left.changed right.changed
    && Int.equal left.links right.links
  | Uninspected left, Uninspected right -> left = right
  | Absent, (Present _ | Uninspected _)
  | Present _, (Absent | Uninspected _)
  | Uninspected _, (Absent | Present _) -> false

let rec same_directory (left : Source_file.directory) (right : Source_file.directory) =
  match left, right with
  | Directory_present left, Directory_present right ->
    left.kind = right.kind
    && Int.equal left.permissions right.permissions
    && Int.equal left.owner right.owner
    && Int.equal left.group right.group
    && Int.equal left.device right.device
    && Int.equal left.inode right.inode
  | Directory_absent left, Directory_absent right -> same_directory left right
  | Directory_uninspected left, Directory_uninspected right -> left = right
  | Directory_present _, (Directory_absent _ | Directory_uninspected _)
  | Directory_absent _, (Directory_present _ | Directory_uninspected _)
  | Directory_uninspected _, (Directory_present _ | Directory_absent _) -> false

let same (left : Source_file.entries) (right : Source_file.entries) =
  same_entry left.data right.data
  && same_entry left.lock right.lock
  && same_directory left.directory right.directory

let changed_since (seen : Source_file.seen) ~path =
  match seen with
  | Unread -> true
  | Read_at before -> not (same before (inspect ~path))

let same_seen (left : Source_file.seen) (right : Source_file.seen) =
  match left, right with
  | Unread, Unread -> true
  | Read_at left, Read_at right -> same left right
  | Unread, Read_at _ | Read_at _, Unread -> false

let still_due ~asked now =
  match asked, now with
  | (Read_again | Read_again_once_changed _), Read_again -> true
  | Read_again_once_changed asked, Read_again_once_changed now -> same_seen asked now
  | Read_again, Read_again_once_changed _
  | (Read_again | Read_again_once_changed _), Not_refused
  | Not_refused, (Not_refused | Read_again | Read_again_once_changed _) -> false

(* #55546: what an exception says of the next read. The entries hold who may
   reach and open the two files, so a read that was refused permission is
   refused it again while they stay as they are.

   No other errno is held by them. A descriptor table that is full, a lock
   table that is full, an I/O error and an interrupted call end without any
   entry changing. A missing file or directory is not an error for a read (an
   absent file is an empty source and an absent directory is created), so
   ENOENT reaches here only when an entry went away between two steps of one
   read. [Other_errno] holds every errno the errno sum does not name; what is
   not known to follow the entries is read again.

   An exception that carries no errno says nothing of the entries either. *)
let exception_cause exception_ =
  match System_error_class.errno_of_exn exception_ with
  | Some (System_error_class.Eacces | System_error_class.Eperm) -> Lasts_while_unchanged
  | Some
      ( System_error_class.Enoent | System_error_class.Emfile | System_error_class.Enfile
      | System_error_class.Enospc | System_error_class.Econnrefused
      | System_error_class.Etimedout | System_error_class.Epipe
      | System_error_class.Eaddrinuse | System_error_class.Eaddrnotavail
      | System_error_class.Other_errno _ )
  | None -> May_end_unchanged

(* What the file holds, what kind of entry the file or its lock file is, how
   many names it has and the lock file's mode and marker are all in the
   entries. A failed operation follows its exception.

   A cursor or content mismatch is raised by a write alone and says the file
   is no longer the one observed; a path that changed during the operation
   and a contended lock end when the other writer does (#55449). A failed
   rewrite, a failed append and a settlement that failed after its
   transaction succeeded refuse a write, never a read, and a refusal a write
   made carries [Unread], which is read at the next call whichever is
   answered here. *)
let rec transaction_cause = function
  | Fs_compat.Incomplete_transaction_tail _ | Ambiguous_transaction_file_identity _
  | Unexpected_transaction_file_kind _ | Unexpected_stable_lock_permissions _
  | Invalid_stable_lock_state _ | Invalid_transaction_suffix -> Lasts_while_unchanged
  | Private_jsonl_operation_failed failure
  | Rewrite_stage_failed { failure; _ }
  | Rewrite_published_durability_unknown { failure; _ } -> exception_cause failure.exception_
  | Transaction_settlement_failed { primary = Transaction_failed error; _ } ->
    transaction_cause error
  | Cursor_mismatch _ | Transaction_content_changed _
  | Transaction_path_binding_changed _ | Stable_lock_contended _
  | Transaction_settlement_failed { primary = Transaction_succeeded _; _ }
  | Transaction_append_failed _ -> May_end_unchanged

(* Every refusal the workspace check answers by itself names the base path or
   the workspace directory: a missing or replaced one, or one that is not a
   directory. The three entries are taken through both, and a workspace
   directory that is missing carries its parent, the base path. What they
   miss is said at [Board_store_load.reobserve]: a base path given through a
   symbolic link that is pointed elsewhere and back. *)
let workspace_cause = function
  | Board_workspace_binding.Base_path_missing _ | Base_path_not_directory _
  | Root_binding_changed _ | Workspace_directory_changed _
  | Workspace_boundary_refused _ -> Lasts_while_unchanged
  | Raised { exception_; _ } -> exception_cause exception_

let refusal_for cause ~seen =
  match cause with
  | Lasts_while_unchanged -> Read_again_once_changed seen
  | May_end_unchanged -> Read_again

(* A prewrite nonregular obstruction cannot authorize a write. Retain the old
   expectation so an applied deletion can retry after the original file is
   restored: Fs still compares the file with that expectation. A real read
   failure of the source remains a refusal.

   An append that was rolled back left the same bytes with another modification
   time, so a version taken before it no longer names the file. *)
let rec contradicts_observation = function
  | Fs_compat.Cursor_mismatch _ | Transaction_content_changed _
  | Transaction_path_binding_changed _ | Incomplete_transaction_tail _
  | Ambiguous_transaction_file_identity _
  | Transaction_append_failed { rollback_failures = []; _ } -> true
  | Transaction_settlement_failed { primary = Transaction_failed error; _ } ->
    contradicts_observation error
  | Stable_lock_contended _ | Unexpected_stable_lock_permissions _ | Invalid_stable_lock_state _
  | Unexpected_transaction_file_kind _ | Invalid_transaction_suffix | Private_jsonl_operation_failed _
  | Rewrite_stage_failed _ | Rewrite_published_durability_unknown _
  | Transaction_settlement_failed { primary = Transaction_succeeded _; _ }
  | Transaction_append_failed _ -> false

let rec contradicts_or_obstructs_observation = function
  | Fs_compat.Unexpected_transaction_file_kind _ -> true
  | Transaction_settlement_failed { primary = Transaction_failed error; _ } ->
    contradicts_or_obstructs_observation error
  | ( Cursor_mismatch _ | Transaction_content_changed _ | Transaction_path_binding_changed _
    | Incomplete_transaction_tail _ | Ambiguous_transaction_file_identity _
    | Stable_lock_contended _ | Unexpected_stable_lock_permissions _ | Invalid_stable_lock_state _
    | Invalid_transaction_suffix | Private_jsonl_operation_failed _
    | Rewrite_stage_failed _ | Rewrite_published_durability_unknown _
    | Transaction_settlement_failed { primary = Transaction_succeeded _; _ }
    | Transaction_append_failed _ ) as error -> contradicts_observation error
