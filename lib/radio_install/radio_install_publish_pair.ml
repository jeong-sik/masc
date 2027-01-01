module Fs = Fs_compat
module Atomic = Fs_compat_internal.Atomic_replace
module Directory = Fs_compat.Retention_directory
module Journal = Radio_install_journal

open Result.Syntax
open Journal

type t = Journal.pair

let absolute path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

(* An absent file alone would not reveal a directory swapped out while
   preparing the first publication. Bind both names to their parents. *)
let directory path =
  let parent = Filename.dirname (absolute path) in
  match Fs.inspect_owned_directory_chain ~ownership_root:parent parent with
  | exception Unix.Unix_error (cause, _, _) -> Error (parent ^ ": " ^ Unix.error_message cause)
  | Error why -> Error (Fs.owned_directory_chain_rejection_to_string why)
  | Ok Fs.Owned_directory_missing -> Ok None
  | Ok (Fs.Owned_directory info) ->
    if info.st_uid = Unix.geteuid () && info.st_perm land 0o022 = 0
    then Ok (Some (info.st_dev, info.st_ino))
    else Error (parent ^ " must be an owner-controlled directory")

let same_directory file =
  let* current = directory file.path in
  if current = file.parent then Ok () else Error (file.path ^ " changed directories. Preview again.")

let read ?(max_bytes = Radio_station.Config.most_bytes) path =
  let path = absolute path in
  let owner_uid = Unix.geteuid () and ownership_root = Filename.dirname path in
  let checked result = Result.map_error Fs.owned_regular_file_read_error_to_string result in
  let* observed = checked (Fs.observe_owned_regular_file ~owner_uid ~ownership_root path) in
  match observed with
  | None -> Ok None
  | Some info when info.permissions land 0o022 <> 0 -> Error (path ^ " can be written by others")
  | Some info when info.file_size > max_bytes -> Error (path ^ " exceeds the configuration size limit")
  | Some info ->
    let* found = checked (Fs.load_owned_regular_file_range ~ownership_root ~offset:0 ~max_bytes path) in
    match found with
    | Some file when Fs.equal_owned_regular_file_snapshot info file.snapshot ->
      if String.is_valid_utf_8 file.content then Ok (Some file) else Error (path ^ " is not UTF-8 text")
    | None | Some _ -> Error (path ^ " changed while being read. Preview again.")

let text = Option.map (fun (file : Fs.owned_regular_file_range) -> file.content)
let installed_text path = Result.map text (read path)

let snapshot ?max_bytes path =
  let* parent = directory path in
  let+ was = read ?max_bytes path in
  { path; parent; was }

let current ~declaration ~patch =
  let* declaration = snapshot declaration in
  let+ patch = snapshot patch in
  { declaration; patch }

let pending ~declaration =
  match Unix.lstat (Journal.path ~declaration) with
  | _ -> Ok true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)

let require_settled ~declaration =
  let* found = pending ~declaration in
  if found then Error "An interrupted radio publication needs recovery. Rerun the installer without --dry-run."
  else Ok ()

let capture ~declaration ~patch ~old_declaration ~old_patch =
  let* pair = current ~declaration ~patch in
  let* () = require_settled ~declaration in
  if text pair.declaration.was = old_declaration && text pair.patch.was = old_patch then Ok pair
  else Error "Station configuration changed while planning. Preview again for the current --publish ID."

let unchanged ?max_bytes file =
  let* () = same_directory file in
  let* now = read ?max_bytes file.path in
  let same (a : Fs.owned_regular_file_range) (b : Fs.owned_regular_file_range) =
    Fs.equal_owned_regular_file_snapshot a.snapshot b.snapshot && String.equal a.content b.content in
  if Option.equal same file.was now then Ok ()
  else Error "Station configuration changed during preparation. Preview again."

let check_pair pair =
  let* () = unchanged pair.declaration in
  unchanged pair.patch

(* The shared writer syncs the temporary file before invoking [publish].
   Check both named inputs at that point, even if staging took a long time. *)
exception Changed of string
type failure = Before of string | After of string

let replace ~path ~create ~check ~remember contents =
  let publish temporary destination =
    let staged = Unix.lstat temporary in
    (match check () with Ok () -> () | Error why -> raise (Changed why));
    remember staged;
    if create then Fs.rename_noreplace temporary destination else Unix.rename temporary destination in
  let write channel =
    Unix.fchmod (Unix.descr_of_out_channel channel) 0o600;
    output_string channel contents in
  match Atomic.write_file_atomic_strict_staged ~publish path ~write with
  | Ok () -> Ok ()
  | Error failure ->
    let detail = match failure.exception_ with
      | Changed why -> why
      | _ -> Atomic.atomic_replace_failure_to_string failure in
    match failure.stage with
    | Atomic.Before_rename -> Error (Before detail)
    | Atomic.After_rename -> Error (After detail)

(* The inode belongs to the staged patch, even when syncing its parent
   failed after the rename. Never undo a replacement made by another writer. *)
let our_patch patch (staged : Unix.stats) contents =
  let* () = same_directory patch in
  let* current = read patch.path in
  match current with
  | Some file when file.snapshot.device = staged.st_dev && file.snapshot.inode = staged.st_ino
                   && String.equal file.content contents -> Ok ()
  | Some _ | None -> Error "The station patch changed after it was written. The later edit was kept."

let withdraw path ~device ~inode contents =
  let parent = Filename.dirname path and name = Filename.basename path in
  let capture = Printf.sprintf ".%s.%d.rollback" name inode in
  let remove dir =
    Directory.remove_if_unchanged dir name ~capture ~owner_uid:(Unix.geteuid ())
      ~device ~inode ~expected:contents in
  try
    match Directory.with_root (Unix.realpath parent) remove with
    | Some true ->
      let fd = Fs_compat_internal.Directory_descriptor.open_root parent in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd);
      Ok ()
    | Some false | None -> Error ("Could not remove " ^ path ^ " without risking another edit.")
  with
  | (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)

let remove file =
  match file.was with
  | None -> Error ("Expected a file at " ^ file.path)
  | Some previous ->
    let info = previous.snapshot in
    withdraw file.path ~device:info.device ~inode:info.inode previous.content

let restore patch ~check previous =
  let* () = check () in
  match previous with
  | None -> remove patch
  | Some old ->
    match replace ~path:patch.path ~create:false ~check ~remember:ignore old with
    | Ok () -> Ok ()
    | Error (Before detail) -> Error detail
    | Error (After detail) -> Error ("Restored the former patch but could not sync its directory. " ^ detail)

let saved_record ~declaration =
  let path = Journal.path ~declaration in
  let* file = snapshot ~max_bytes:Journal.limit path in
  match file.was with
  | Some found when found.snapshot.permissions = 0o600 && (Unix.lstat path).st_nlink = 1 ->
    Ok (file, found.content)
  | None | Some _ -> Error ("Missing or unsafe radio recovery record at " ^ path)

let still_saved = unchanged ~max_bytes:Journal.limit

(* Compare the observed pair with the recorded states and restore only the patch
   whose rename preceded the declaration. A second interruption after the
   restoration leaves an Original pair, so this step is repeatable. *)
let settle ~declaration ~patch (saved, bytes) =
  let* pair = current ~declaration ~patch in
  let* decision = Journal.decide pair bytes in
  let check () =
    let* () = still_saved saved in
    check_pair pair in
  let* () = check () in
  let* () = match decision with
    | Original -> Ok ()
    | Published -> Atomic.sync_file_and_parent_strict declaration
    | Restore previous -> restore pair.patch ~check previous in
  let* () = still_saved saved in
  let+ () = remove saved in
  decision

let recover ~declaration ~patch =
  let* found = pending ~declaration in
  if not found then Ok ()
  else
    let* saved = saved_record ~declaration in
    Result.map_error (fun why -> "Cannot recover " ^ Journal.path ~declaration ^ ". " ^ why)
      (Result.map ignore (settle ~declaration ~patch saved))

(* The patch has been synced at a private temporary name, so its final
   identity is available. Persist the record and sync its parent before
   allowing that patch to become visible. An existing record always wins. *)
let reserve pair ~staged ~next_patch ~next_declaration =
  let declaration = pair.declaration.path in
  let path = Journal.path ~declaration in
  let bytes = Journal.prepare pair ~staged ~next_patch ~next_declaration in
  let check () = check_pair pair in
  match replace ~path ~create:true ~check ~remember:ignore bytes with
  | Error (Before why | After why) -> Error why
  | Ok () ->
    let* (file, contents) = saved_record ~declaration in
    if String.equal contents bytes then Ok (file, contents)
    else Error "The radio publication record changed before the patch was written."

let commit ~observe pair ~next_declaration ~next_patch =
  let* () = check_pair pair in
  let declaration = pair.declaration and patch = pair.patch in
  let switching = text declaration.was <> Some next_declaration in
  let written = ref None and saved = ref None in
  let prepare contents staged =
    if switching then begin
      match reserve pair ~staged ~next_patch:contents ~next_declaration with
      | Error why -> raise (Changed why)
      | Ok record ->
        saved := Some record;
        observe `Prepared;
        let confirm () =
          let* () = still_saved (fst record) in
          check_pair pair in
        (match confirm () with Ok () -> () | Error why -> raise (Changed why))
    end;
    written := Some (staged, contents) in
  let write_patch () = match next_patch with
    | None when Option.is_some patch.was -> Error (Before "Refusing to delete the station patch.")
    | None -> Ok ()
    | Some contents when text patch.was = Some contents -> Ok ()
    | Some contents ->
      replace ~path:patch.path ~create:(Option.is_none patch.was) ~check:(fun () -> check_pair pair)
        ~remember:(prepare contents) contents in
  let check () =
    let* () = match !saved with None -> Ok () | Some (file, _) -> still_saved file in
    let* () = unchanged declaration in
    match !written with
    | None -> unchanged patch
    | Some (staged, contents) -> our_patch patch staged contents in
  let published detail = Error ("Radio published, but its directory could not be synced. " ^ detail) in
  let finish_patch_only () =
    match check (), !written with
    | Ok (), _ -> Ok ()
    | Error reason, None -> Error reason
    | Error reason, Some (staged, contents) ->
      let* current = snapshot patch.path in
      let check () =
        let* () = our_patch patch staged contents in
        unchanged current in
      match restore current ~check (text patch.was) with
      | Ok () -> Error reason
      | Error why -> Error (reason ^ " Patch rollback failed. " ^ why) in
  let activate () =
    match write_patch () with
    | Error (Before detail) -> Error detail
    | Error (After detail) -> if switching then Error detail else published detail
    | Ok () when not switching -> finish_patch_only ()
    | Ok () ->
      if Option.is_some !written then observe `Patch;
      match replace ~path:declaration.path ~create:(Option.is_none declaration.was)
              ~check ~remember:ignore next_declaration with
      | Ok () -> observe `Declaration; Ok ()
      | Error (Before detail) -> Error detail
      | Error (After detail) -> published detail in
  let outcome = activate () in
  match !saved with
  | None -> outcome
  | Some record ->
    match settle ~declaration:declaration.path ~patch:patch.path record, outcome with
    | Ok Published, Ok () -> Ok ()
    | Ok _, Error detail -> Error detail
    | Ok (Original | Restore _), Ok () -> Error "The radio declaration changed during activation."
    | Error why, Error detail -> Error (detail ^ " Radio recovery failed. " ^ why)
    | Error why, Ok () -> Error ("Radio publication needs recovery. " ^ why)
