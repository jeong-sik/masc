open Alcotest
open Authz_types

module Files = Runtime_key_account_files
module Key = Runtime_api_key_file
module Layout = Runtime_account_home_layout

let ok = function
  | Ok value -> value
  | Error _ -> fail "key account operation failed"

let account = ok (Provider_account_id.of_string "account")
let neighbor = ok (Provider_account_id.of_string "neighbor")
let first = Key_generation.first
let next = Key_generation.next first

let key text =
  match Key.key_of_string text with
  | Some key -> key
  | None -> fail "invalid fixture key"

let original = "sk-test-original"
let rotated = "sk-test-rotated"

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Sys.readdir path |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path
  | _ -> Unix.unlink path

let with_root run () =
  Eio_main.run (fun env ->
    let root = Unix.realpath (Filename.temp_dir ~perms:0o700 "key-account-" "") in
    (* Let the permission assertions observe the modes requested by production code. *)
    let previous_umask = Unix.umask 0 in
    Fun.protect
      ~finally:(fun () ->
        ignore (Unix.umask previous_umask : int);
        remove_tree root)
      (fun () -> run env root))

let home root id =
  ok (Layout.home ~runtime_root:root Layout.Claude_home
        ~account_id:(Provider_account_id.to_string id))

let key_dir root id = ok (Layout.key_dir ~runtime_root:root ~account_id:id)
let key_path root id generation = ok (Layout.key_file ~runtime_root:root ~account_id:id ~generation)
let mode path = (Unix.lstat path).Unix.st_perm
let make root id = ok (Files.make ~runtime_root:root ~account_id:id ~generation:first (key original))
let read root id generation = Key.value (ok (Key.read (key_path root id generation)))
let rm root id = ok (Files.remove ~runtime_root:root ~account_id:id)

let test_lifecycle =
  with_root (fun _ root ->
    make root account;
    make root neighbor;
    let account_home = home root account in
    check int "private home" 0o700 (mode account_home);
    check int "private key" 0o600 (mode (key_path root account first));
    (match Files.make ~runtime_root:root ~account_id:account ~generation:first (key rotated) with
     | Error (Files.Key_not_written Key.Generation_taken) -> ()
     | _ -> fail "generation was written twice");
    check string "original key is readable" original (read root account first);
    let history = Filename.concat account_home "history" in
    Out_channel.with_open_text history (fun file -> Out_channel.output_string file "history");
    (match Files.replace ~runtime_root:root ~account_id:account ~generation:next (key rotated) with
     | Ok Files.Other_keys_removed -> ()
     | _ -> fail "rotation did not remove the old generation");
    check string "new key is readable" rotated (read root account next);
    check bool "old key is gone" false (Sys.file_exists (key_path root account first));
    check bool "rotation keeps client state" true (Sys.file_exists history);
    rm root account;
    rm root account;
    check bool "removed key directory" false (Sys.file_exists (key_dir root account));
    check bool "removed home" false (Sys.file_exists account_home);
    check string "neighbor key remains" original (read root neighbor first))

let test_key_status_and_cleanup =
  with_root (fun _ root ->
    make root account;
    let history = Filename.concat (home root account) "history" in
    Out_channel.with_open_text history (fun file -> Out_channel.output_string file "history");
    let status () = Files.key_state ~runtime_root:root ~account_id:account ~generation:first in
    (match status () with
     | Files.Key_readable -> ()
     | _ -> fail "new key should be readable");
    Unix.chmod (key_path root account first) 0o640;
    (match status () with
     | Files.Key_not_read (Key.Key_unreadable _) -> ()
     | _ -> fail "group-readable key should be unreadable");
    ok (Files.remove_keys ~runtime_root:root ~account_id:account);
    (match status () with
     | Files.Key_not_read Key.Key_missing -> ()
     | _ -> fail "removed key should be reported missing");
    check bool "key-only cleanup keeps client state" true (Sys.file_exists history))

let test_refused_replacement_preserves_files =
  with_root (fun _ root ->
    make root account;
    let leftover = Filename.concat (key_dir root account) "previous.tmp" in
    Out_channel.with_open_text leftover (fun file -> Out_channel.output_string file "leftover");
    (match Files.replace ~runtime_root:root ~account_id:account ~generation:first (key rotated) with
     | Error (Files.Key_not_written Key.Generation_taken) -> ()
     | _ -> fail "replacement should refuse an existing generation");
    check string "the original key survives" original (read root account first);
    check string "the leftover file survives" "leftover"
      (In_channel.with_open_text leftover In_channel.input_all))

let test_http_key =
  with_root (fun _ root ->
    let home_kind = Files.No_home in
    let present () = ok (Files.present_for ~home:home_kind ~runtime_root:root ~account_id:account) in
    check bool "no account initially" false (present ());
    ok (Files.make_for ~home:home_kind ~runtime_root:root ~account_id:account
          ~generation:first (key original));
    (match Files.replace_for ~home:home_kind ~runtime_root:root ~account_id:account
             ~generation:next (key rotated) with
     | Ok Files.Other_keys_removed -> ()
     | _ -> fail "HTTP key rotation failed");
    check bool "HTTP account has key files" true (present ());
    check bool "HTTP account has no client home" false (Sys.file_exists (home root account));
    check string "rotated HTTP key" rotated (read root account next);
    ok (Files.remove_for ~home:home_kind ~runtime_root:root ~account_id:account);
    check bool "HTTP account removed" false (present ()))

let test_private_home =
  with_root (fun _ root ->
    Unix.mkdir (Filename.concat root Layout.clients_dir) 0o700;
    Unix.chmod (Filename.concat root Layout.clients_dir) 0o750;
    (match Files.make ~runtime_root:root ~account_id:account ~generation:first (key original) with
     | Error (Files.Home_not_made _) -> ()
     | _ -> fail "accepted a client directory readable by its group");
    check bool "rejected home has no key" false (Sys.file_exists (key_dir root account)))

let test_symlink =
  with_root (fun _ root ->
    make root neighbor;
    let link = key_dir root account in
    Unix.symlink (key_dir root neighbor) link;
    check bool "sweep refuses linked key directory" true
      (Result.is_error (Files.remove_other_keys ~runtime_root:root ~account_id:account ~generation:first));
    (match Files.replace ~runtime_root:root ~account_id:account ~generation:next (key rotated) with
     | Error (Files.Key_not_written (Key.Folder_not_private _)) -> ()
     | _ -> fail "replacement accepted a symlink as the key directory");
    rm root account;
    check bool "account link is gone" false (Sys.file_exists link);
    check string "target remains readable" original (read root neighbor first))

let test_fifo =
  with_root (fun env root ->
    let fifo = Filename.dirname (key_dir root account) in
    Unix.mkfifo fifo 0o600;
    let opened = ref false and ended = ref false in
    let rec watch () =
      if not !ended then (
        (match Unix.openfile fifo [Unix.O_WRONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 with
         | fd -> opened := true; Unix.close fd
         | exception Unix.Unix_error (Unix.ENXIO, _, _) -> ());
        Eio_unix.sleep 0.001;
        watch ())
    in
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 1.0 (fun () ->
      Eio.Fiber.both
        (fun () -> Fun.protect ~finally:(fun () -> ended := true) (fun () -> rm root account))
        watch);
    check bool "removal never opens the FIFO" false !opened)

let test_partial_rotation =
  with_root (fun _ root ->
    if Unix.geteuid () = 0 then skip () else (
      make root account;
      let stuck = Filename.concat (key_dir root account) "0-stuck" in
      Unix.mkdir stuck 0o700;
      Out_channel.with_open_text (Filename.concat stuck "old") (fun f -> Out_channel.output_string f "old");
      Unix.chmod stuck 0o500;
      (match Files.replace ~runtime_root:root ~account_id:account ~generation:next (key rotated) with
       | Ok (Files.Other_keys_left _) -> ()
       | _ -> fail "rotation did not report the old file it could not remove");
      check string "new key survives partial cleanup" rotated (read root account next);
      check bool "sweep continues to the first generation" false
        (Sys.file_exists (key_path root account first))))

let test_removal_stages =
  with_root (fun _ root ->
    if Unix.geteuid () = 0 then skip () else (
      make root account;
      let folder = key_dir root account in
      let account_home = home root account in
      Unix.chmod folder 0o500;
      (match Files.remove ~runtime_root:root ~account_id:account with
       | Error (Files.Key_not_removed _) -> ()
       | _ -> fail "key removal failure was not reported");
      check bool "key failure preserves home" true (Sys.file_exists account_home);
      Unix.chmod folder 0o700;
      Unix.chmod (Filename.dirname account_home) 0o500;
      (match Files.remove ~runtime_root:root ~account_id:account with
       | Error (Files.Home_not_removed _) -> ()
       | _ -> fail "home removal failure was not reported");
      check bool "home failure follows key removal" false (Sys.file_exists folder);
      Unix.chmod (Filename.dirname account_home) 0o700;
      rm root account))

let () =
  run "runtime key account files"
    [ "account files",
      [ test_case "create, rotate and remove" `Quick test_lifecycle
      ; test_case "report key status and preserve client state on key-only cleanup" `Quick
          test_key_status_and_cleanup
      ; test_case "refused replacement preserves both files" `Quick
          test_refused_replacement_preserves_files
      ; test_case "HTTP key without a client home" `Quick test_http_key
      ; test_case "refuse a client directory readable by its group" `Quick test_private_home
      ; test_case "keep symlink targets intact" `Quick test_symlink
      ; test_case "skip FIFO in place of key directory" `Quick test_fifo
      ; test_case "continue rotation after an old file fails to unlink" `Quick test_partial_rotation
      ; test_case "report the stage that failed" `Quick test_removal_stages
      ] ]
