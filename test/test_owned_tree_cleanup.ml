open Alcotest
module Cleanup = Fs_compat_internal.Owned_tree_cleanup
module Directory = Fs_compat_internal.Directory_descriptor

let with_root f =
  let root = Filename.temp_dir ~perms:0o700 "retire-owned-" "" |> Unix.realpath in
  let remove path =
    try Unix.rmdir path with Unix.Unix_error (Unix.ENOENT, _, _) -> () in
  Fun.protect ~finally:(fun () ->
    Sys.readdir root |> Array.iter (fun name -> remove (Filename.concat root name));
    remove root)
    (fun () -> f root)

let directory path : Cleanup.directory =
  let stat = Unix.lstat path in
  {path; device=stat.st_dev; inode=stat.st_ino; owner_uid=stat.st_uid; permissions=stat.st_perm}

let distinguish_absence () =
  with_root @@ fun root ->
  let folder = Filename.concat root "release" in
  Unix.mkdir folder 0o700;
  let chain = [directory root; directory folder] in
  check bool "the first call removed a release" true (Cleanup.remove_observed chain = Ok Removed);
  check bool "the next call recovered absence" true (Cleanup.remove_observed chain = Ok Already_absent);
  check bool "ordinary cleanup is still idempotent" true (Cleanup.remove chain = Ok ());
  check bool "the folder is absent" false (Sys.file_exists folder)
;;

let refuse_a_replacement () =
  with_root @@ fun root ->
  let folder = Filename.concat root "release" in
  let saved = Filename.concat root "saved" in
  Unix.mkdir folder 0o700;
  let parent = directory root and target = directory folder in
  let chain = [parent; target] in
  Unix.rename folder saved;
  check bool "the missing name is not a new deletion" true
    (Cleanup.remove_observed chain = Ok Already_absent);
  Unix.mkdir folder 0o700;
  let replacement = directory folder in
  check bool "the replacement is refused" true (Result.is_error (Cleanup.remove_observed chain));
  check bool "a temporary name cannot authorize its replacement" true
    (Result.is_error (Cleanup.remove_temporary ~parent ~target));
  check int "replacement survives" replacement.inode (Unix.stat folder).st_ino;
  check bool "the original survives at its new name" true (Sys.file_exists saved)
;;

let temporary_package () =
  with_root @@ fun root ->
  let home = Filename.concat root "home" in
  let package = Filename.concat home "package" in
  let original = Filename.concat root "original" in
  let linked = Filename.concat package "linked" in
  Unix.mkdir home 0o700;
  Unix.mkdir package 0o700;
  Out_channel.with_open_bin original (fun oc -> output_string oc "outside");
  Fun.protect ~finally:(fun () ->
    if Sys.file_exists package then Unix.chmod package 0o700;
    if Sys.file_exists linked then Sys.remove linked;
    if Sys.file_exists package then Unix.rmdir package;
    Sys.remove original)
  @@ fun () ->
  Unix.chmod original 0o400;
  Unix.link original linked;
  Unix.chmod package 0o500;
  let parent = directory root and target = directory home in
  if Unix.geteuid () <> 0 then (
    check bool "durable cleanup still reports a locked package" true
      (Result.is_error (Cleanup.remove [parent; target]));
    check int "it did not relax permissions" 0o500 (Unix.stat package).st_perm);
  check (result unit string) "retire the temporary home" (Ok ())
    (Cleanup.remove_temporary ~parent ~target);
  check bool "gone" false (Sys.file_exists home);
  check int "the original file mode did not change" 0o400 (Unix.stat original).st_perm;
  check int "only the outside link remains" 1 (Unix.stat original).st_nlink
;;

let exclusive_move () =
  with_root @@ fun root ->
  let source = Filename.concat root "source" and dest = Filename.concat root "dest" in
  Unix.mkdir source 0o700;
  let original = directory source in
  let fd = Directory.open_root root in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    Directory.rename_noreplace fd "source" fd "dest";
    check int "the descriptor move preserved the directory" original.inode (Unix.stat dest).st_ino;
    Unix.mkdir source 0o700;
    let occupied = directory source in
    (match Directory.rename_noreplace fd "dest" fd "source" with
     | exception Unix.Unix_error ((Unix.EEXIST | Unix.ENOTEMPTY), _, _) -> ()
     | () -> fail "the second directory was overwritten");
    check int "the occupied name is intact" occupied.inode (Unix.stat source).st_ino;
    check int "the retained directory is intact" original.inode (Unix.stat dest).st_ino)
;;

let () = run "release cleanup"
  ["held directories", [
    test_case "distinguish absence from removal" `Quick distinguish_absence;
    test_case "refuse replacement" `Quick refuse_a_replacement;
    test_case "sealed package in a temporary home" `Quick temporary_package;
    test_case "do not overwrite a reused name" `Quick exclusive_move]]
