open Alcotest
open Test_dos_tools_fixture

let install_program_file ~base_path program name contents =
  let dir = Filename.concat (programs_dir ~base_path) program in
  mkdir_p dir;
  write_file (Filename.concat dir name) contents
;;

(* The inventory directory is there and will not read (permissions, a vanished
   mount). Listing it used to raise Sys_error out of the tool. Root reads any
   directory, so the case does not exist there. *)
let test_an_unreadable_inventory_is_a_failure_not_an_exception () =
  if Unix.getuid () = 0 then skip ();
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let dir = programs_dir ~base_path in
    Unix.chmod dir 0o000;
    Fun.protect
      ~finally:(fun () -> Unix.chmod dir 0o755)
      (fun () ->
        match dispatch ~base_path "masc_dos_load" [] with
        | Tool_result.Failed { Tool_result.class_ = Tool_result.Runtime_failure;
                               effect_disposition = Tool_result.Proven_pre_effect; message; _ } ->
          check bool "and the host path stays out of the message" false
            (contains base_path message)
        | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
          fail "an unreadable inventory should fail with a runtime failure that had no effect"))
;;

let test_inventory_when_unnamed () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let result = dispatch ~base_path "masc_dos_load" [] in
    check bool "listing succeeds" true (is_completed result);
    check bool "unnamed load does not expose a host path" true
      (member "programs_dir" (Tool_result.data result) = None);
    match member "programs_available" (Tool_result.data result) with
    | Some (`List [ `String name ]) -> check string "the inventory" "hello.com" name
    | _ -> fail "no programs_available")
;;

let test_inventory_describes_mountable_assets_without_a_machine () =
  with_workspace (fun base_path ->
    install_program_file ~base_path "sg3" "KOEI.COM" hello_com;
    install_program_file ~base_path "sg3" "END.EXE" "end";
    install_program ~base_path "solo.com" hello_com;
    let result = dispatch ~base_path "masc_dos_inventory" [] in
    check bool "inventory succeeds without a loaded game" true (is_completed result);
    check bool "inventory does not expose a host path" true
      (member "programs_dir" (Tool_result.data result) = None);
    let programs =
      match member "programs" (Tool_result.data result) with
      | Some (`List entries) -> entries
      | _ -> fail "no structured programs inventory"
    in
    let entry name =
      match
        List.find_opt
          (function
            | `Assoc fields ->
              (match List.assoc_opt "name" fields with
               | Some (`String actual) -> String.equal actual name
               | _ -> false)
            | _ -> false)
          programs
      with
      | Some (`Assoc fields) -> fields
      | Some _ -> fail (name ^ " is not an object")
      | None -> fail (name ^ " is absent")
    in
    let sg3 = entry "sg3" in
    check string "directory kind" "directory"
      (match List.assoc_opt "kind" sg3 with Some (`String value) -> value | _ -> "");
    check bool "both executables are advertised" true
      (match List.assoc_opt "executable_candidates" sg3 with
       | Some (`List [ `String "END.EXE"; `String "KOEI.COM" ]) -> true
       | _ -> false);
    check bool "ambiguous boot is explicit" true
      (List.assoc_opt "default_boot" sg3 = Some `Null);
    let files =
      match List.assoc_opt "files" sg3 with
      | Some (`List values) -> values
      | _ -> fail "directory has no files"
    in
    let file_name value =
      match value with
      | `Assoc fields ->
        (match List.assoc_opt "name" fields with Some (`String name) -> name | _ -> "")
      | _ -> ""
    in
    check bool "the executable is listed" true (List.exists (fun value -> file_name value = "sg3/KOEI.COM") files);
    check bool "the companion file is listed" true (List.exists (fun value -> file_name value = "sg3/END.EXE") files);
    let solo = entry "solo.com" in
    check string "standalone file kind" "file"
      (match List.assoc_opt "kind" solo with Some (`String value) -> value | _ -> "");
    check bool "standalone file reports bytes" true
      (match List.assoc_opt "bytes" solo with Some (`Int value) -> value > 0 | _ -> false);
    check bool "standalone file reports sha256" true
      (match List.assoc_opt "sha256" solo with
       | Some (`String value) -> String.length value = 64
       | _ -> false);
    check string "sha256 matches the mounted bytes"
      (Agent_core_sha256.hex hello_com)
      (match List.assoc_opt "sha256" solo with
       | Some (`String value) -> value
       | _ -> ""))
;;

(* FIFO entries must be reported without opening them. In particular, a
   writer-free FIFO must never hold the inventory worker, and no error result
   may disclose the resolved host path. *)
let test_inventory_rejects_special_files_without_host_paths () =
  with_workspace (fun base_path ->
    let root = programs_dir ~base_path in
    mkdir_p root;
    let top_fifo = Filename.concat root "pipe.com" in
    Unix.mkfifo top_fifo 0o600;
    let game = Filename.concat root "pipe-game" in
    mkdir_p game;
    write_file (Filename.concat game "pipe-game.com") hello_com;
    Unix.mkfifo (Filename.concat game "asset.fifo") 0o600;
    let inventory = dispatch ~base_path "masc_dos_inventory" [] in
    check bool "special files do not block inventory" true (is_completed inventory);
    let programs =
      match member "programs" (Tool_result.data inventory) with
      | Some (`List values) -> values
      | _ -> fail "no inventory programs"
    in
    let entry name =
      match
        List.find_opt
          (function
            | `Assoc fields ->
              List.assoc_opt "name" fields = Some (`String name)
            | _ -> false)
          programs
      with
      | Some (`Assoc fields) -> fields
      | _ -> fail (name ^ " is absent")
    in
    let kind fields =
      match List.assoc_opt "kind" fields with Some (`String value) -> value | _ -> ""
    in
    check string "top-level FIFO is unavailable" "unavailable" (kind (entry "pipe.com"));
    let child_files =
      match List.assoc_opt "files" (entry "pipe-game") with
      | Some (`List values) -> values
      | _ -> fail "pipe-game has no files"
    in
    let child_fifo =
      match
        List.find_opt
          (function
            | `Assoc fields ->
              List.assoc_opt "name" fields = Some (`String "pipe-game/asset.fifo")
            | _ -> false)
          child_files
      with
      | Some (`Assoc fields) -> fields
      | _ -> fail "child FIFO is absent"
    in
    check string "child FIFO is unavailable" "unavailable" (kind child_fifo);
    let top_load = load ~base_path "pipe.com" in
    let child_load = load ~base_path "pipe-game" in
    List.iter
      (fun result ->
        check bool "special-file load is refused" false (is_completed result);
        check bool "special-file error has no host path" false
          (contains (Common.masc_dir_from_base_path ~base_path) (Tool_result.message result)))
      [ top_load; child_load ])
;;

(* Inventory names are the caller-visible identity. A symlink alias and its
   target may contain different conventional executables; inventory and load
   must choose from the same identity so the advertised default is the one
   that actually boots. *)
let test_inventory_and_load_share_alias_selection () =
  with_workspace (fun base_path ->
    let root = programs_dir ~base_path in
    mkdir_p root;
    let real = Filename.concat root "real-game" in
    mkdir_p real;
    write_file (Filename.concat real "alias.com") hello_com;
    write_file (Filename.concat real "real-game.com") spinner_com;
    Unix.symlink real (Filename.concat root "alias");
    let inventory = dispatch ~base_path "masc_dos_inventory" [] in
    let programs =
      match member "programs" (Tool_result.data inventory) with
      | Some (`List values) -> values
      | _ -> fail "no inventory programs"
    in
    let alias =
      match
        List.find_opt
          (function
            | `Assoc fields ->
              List.assoc_opt "name" fields = Some (`String "alias")
            | _ -> false)
          programs
      with
      | Some (`Assoc fields) -> fields
      | _ -> fail "alias is absent"
    in
    check bool "alias advertises the alias-named executable" true
      (List.assoc_opt "default_boot" alias = Some (`String "alias.com"));
    let loaded = load ~base_path "alias" in
    check bool "alias load succeeds" true (is_completed loaded);
    check string "load follows the advertised default" "alias.com"
      (string_field "program" loaded))
;;

(* The operator may mount the whole inventory through a symlink. The boundary
   check resolves both the root and the leaf before the descriptor-bound read;
   inventory and load must keep working in that canonical tree. *)
let test_a_linked_inventory_root_is_readable () =
  with_workspace (fun base_path ->
    let lexical_root = programs_dir ~base_path in
    let real_root = lexical_root ^ ".real" in
    mkdir_p real_root;
    write_file (Filename.concat real_root "hello.com") hello_com;
    Unix.symlink real_root lexical_root;
    let inventory = dispatch ~base_path "masc_dos_inventory" [] in
    check bool "linked inventory root lists files" true (is_completed inventory);
    let loaded = load ~base_path "hello.com" in
    check bool "linked inventory root loads files" true (is_completed loaded);
    check string "linked root program" "hello.com" (string_field "program" loaded))
;;

(* Enumerating a directory is part of the boundary too. Replace the validated
   inventory root with a different real directory at the deterministic read
   seam and ensure the descriptor identity check refuses it before publishing
   the outside child name. *)
let test_inventory_directory_replacement_hides_child_names () =
  with_workspace (fun base_path ->
    let root = programs_dir ~base_path in
    let game = Filename.concat root "game" in
    mkdir_p game;
    write_file (Filename.concat game "game.com") hello_com;
    let outside = Filename.temp_dir "masc-dos-outside-dir-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree outside)
      (fun () ->
        write_file (Filename.concat outside "outside-private-name.dat") "private";
        let moved = root ^ ".moved" in
        let replaced = ref false in
        let result =
          Dos_tools.handle_inventory_with_read_hooks
            ~before_program:(fun _ -> ())
            ~after_read:(fun _ -> ())
            ~before_read:(fun real ->
              Unix.rename real moved;
              Unix.rename outside real;
              replaced := true)
            ~tool_name:"masc_dos_inventory" ~start_time:(Tool_timing.start ()) ~base_path
        in
        let response =
          Tool_result.message result ^ Yojson.Safe.to_string (Tool_result.data result)
        in
        check bool "root replacement hook completed" true !replaced;
        check bool "replaced root is refused" false (is_completed result);
        check bool "outside child name is not enumerated" false
          (contains "outside-private-name.dat" response)))
;;

(* Inventory describes base assets. Without a saved overlay, loading mounts
   these direct files; subdirectories never become mounted files. *)
let test_inventory_skips_subdirectories_like_load () =
  with_workspace (fun base_path ->
    install_program_file ~base_path "game" "game.com" hello_com;
    let root = Filename.concat (programs_dir ~base_path) "game" in
    mkdir_p (Filename.concat root "fake.exe");
    mkdir_p (Filename.concat root "assets");
    let result = dispatch ~base_path "masc_dos_inventory" [] in
    let programs = match member "programs" (Tool_result.data result) with
      | Some (`List values) -> values | _ -> fail "no inventory" in
    let game = List.find (fun value ->
      member "name" value = Some (`String "game")) programs in
    check bool "inventory explicitly describes base assets" true
      (member "asset_scope" (Tool_result.data result) = Some (`String "base_inventory"));
    check bool "saved files are explicitly deferred to load" true
      (member "saved_overlay" (Tool_result.data result) = Some (`String "applied_on_load"));
    check bool "only the mounted executable is a candidate" true
      (member "executable_candidates" game = Some (`List [`String "game.com"]));
    let files = match member "files" game with
      | Some (`List values) -> values | _ -> fail "no mounted files" in
    check (list string) "inventory lists only the mounted file" ["game/game.com"]
      (List.map (fun value -> match member "name" value with
        | Some (`String name) -> name | _ -> fail "no filename") files);
    let loaded = load ~base_path "game" in
    check bool "directory with subdirectories still loads" true (is_completed loaded);
    (* The machine reports the names the guest sees, and DOS folds names to
       upper case (Dos_lane.dos_name_collision). *)
    check bool "machine mounts exactly the advertised file" true
      (member "files" (Tool_result.data loaded)
       = Some (`List [`String (String.uppercase_ascii "game.com")])))
;;

(* Swap a directory out during enumeration, then restore it before final
   validation. Pathname before/after checks alone would accept the outside
   names; descriptor enumeration returns only the original inventory names. *)
let test_inventory_temporary_swap_cannot_publish_foreign_names () =
  List.iter (fun nested ->
    with_workspace (fun base_path ->
      let root = programs_dir ~base_path in
      install_program_file ~base_path "game" "game.com" hello_com;
      let target = Unix.realpath (if nested then Filename.concat root "game" else root) in
      let moved = target ^ ".moved" in
      let outside = Filename.temp_dir "masc-dos-outside-swap-" "" in
      Fun.protect ~finally:(fun () -> Fs_compat.remove_tree outside) (fun () ->
        write_file (Filename.concat outside "private-outside.exe") "private";
        let swapped = ref false in
        let result = Dos_tools.handle_inventory_with_read_hooks
            ~before_program:(fun _ -> ())
          ~before_read:(fun directory ->
            if String.equal directory target then begin
              Unix.rename target moved;
              Unix.symlink outside target;
              swapped := true
            end)
          ~after_read:(fun directory ->
            if String.equal directory target then begin
              Unix.unlink target;
              Unix.rename moved target
            end)
          ~tool_name:"masc_dos_inventory" ~start_time:(Tool_timing.start ()) ~base_path in
        check bool "the actual enumeration crossed the swap" true !swapped;
        check bool "bound original inventory remains readable" true (is_completed result);
        let response = Tool_result.message result ^ Yojson.Safe.to_string (Tool_result.data result) in
        check bool "outside names never enter the response" false
          (contains "private-outside.exe" response);
        check bool "host root is never serialized" false (contains base_path response);
        check bool "original executable is still advertised" true (contains "game.com" response))))
    [false; true]
;;

(* The root identity remains owned after enumeration. A replacement between
   that read and per-program inspection cannot become a new authority merely
   because it contains a matching game name. *)
let test_inventory_root_replacement_between_reads_is_refused () =
  with_workspace (fun base_path ->
    install_program_file ~base_path "game" "game.com" hello_com;
    let root = programs_dir ~base_path in
    let moved = root ^ ".moved" in
    let outside = Filename.temp_dir "masc-dos-outside-authority-" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree outside) (fun () ->
      mkdir_p (Filename.concat outside "game");
      write_file (Filename.concat outside "game/private-outside.com") "foreign";
      let replaced = ref false in
      let result = Dos_tools.handle_inventory_with_read_hooks
        ~before_program:(fun canonical ->
          Unix.rename canonical moved;
          Unix.symlink outside canonical;
          replaced := true)
        ~before_read:(fun _ -> ()) ~after_read:(fun _ -> ())
        ~tool_name:"masc_dos_inventory" ~start_time:(Tool_timing.start ()) ~base_path in
      check bool "replacement happened between inventory reads" true !replaced;
      check bool "request refuses replacement authority" false (is_completed result);
      let response = Tool_result.message result ^ Yojson.Safe.to_string (Tool_result.data result) in
      check bool "foreign filename is never published" false (contains "private-outside.com" response);
      check bool "foreign digest is never published" false
        (contains (Agent_core_sha256.hex "foreign") response);
      check bool "host path is never published" false (contains outside response)))
;;

(* The machine reads a program into guest memory and masc_dos_peek reads guest
   memory back out. A caller-supplied path would therefore be an arbitrary
   host-file read, so only inventory names resolve. *)
let test_only_inventory_names_resolve () =
  with_workspace (fun base_path ->
    let outside = Filename.temp_file "masc-dos-outside-" ".com" in
    Out_channel.with_open_bin outside (fun oc -> output_string oc hello_com);
    Fun.protect
      ~finally:(fun () -> Sys.remove outside)
      (fun () ->
        let by_path = load ~base_path outside in
        check bool "a host path is refused" false (is_completed by_path);
        let climbing = load ~base_path "../../etc/passwd" in
        check bool "and so is climbing out" false (is_completed climbing)))
;;

(* The name is checked for separators and dots, but a symbolic link carries a
   path no name spells. Until the boundary moved onto the resolved path, an
   entry linked at a host file was loaded into guest memory, where
   masc_dos_peek hands it back out 256 bytes at a time. *)
let test_a_link_out_of_the_inventory_is_refused () =
  with_workspace (fun base_path ->
    let outside = Filename.temp_file "masc-dos-secret-" ".com" in
    write_file outside hello_com;
    Fun.protect
      ~finally:(fun () -> Sys.remove outside)
      (fun () ->
        let dir = programs_dir ~base_path in
        mkdir_p dir;
        Unix.symlink outside (Filename.concat dir "secret.com");
        check bool "a linked host file is refused" false
          (is_completed (load ~base_path "secret.com"));
        (* The same link one level down, where the mount list reads it. *)
        let game = Filename.concat dir "game" in
        mkdir_p game;
        write_file (Filename.concat game "game.com") hello_com;
        Unix.symlink outside (Filename.concat game "data.dat");
        check bool "and so is a linked file beside the executable" false
          (is_completed (load ~base_path "game"))))
;;

(* The lexical realpath check is not the read boundary: replace the leaf
   between the first parent inspection and the descriptor check and require the
   descriptor-bound reader to reject the changed identity. The hook is the
   deterministic replacement point used by Fs_compat's regression suite, so
   this does not depend on a sleep or a timing race. *)
let test_inventory_read_rejects_a_controlled_replacement () =
  with_workspace (fun base_path ->
    let root = programs_dir ~base_path in
    mkdir_p root;
    Unix.chmod root 0o700;
    let path = Filename.concat root "race.com" in
    let moved = path ^ ".old" in
    write_file path hello_com;
    let inspections = ref 0 in
    let parent_lstat directory =
      let stat = Unix.lstat directory in
      if String.equal directory root then begin
        incr inspections;
        if !inspections = 2 then begin
          Unix.rename path moved;
          write_file path "replacement"
        end
      end;
      stat
    in
    match
      Fs_compat.Owned_read_for_testing.load_with_snapshot
        ~parent_lstat ~owner_uid:(Unix.geteuid ()) ~ownership_root:root path
    with
    | Error { Fs_compat.failure = Fs_compat.Filesystem_identity_changed _; _ } -> ()
    | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
    | Ok _ -> fail "descriptor-bound inventory read accepted a replaced leaf")
;;

(* A game directory often holds several programs: 삼국지3 boots KOEI.COM,
   which runs OPEN.EXE and MAIN.EXE beside it, and the setup and editor sit
   there too. The refusal used to ask the caller to name one with no argument
   to name it by. [boot] is that argument; it names a file inside the
   directory, folded the way DOS folds, and nothing else. *)
let test_boot_names_the_program_inside_a_directory () =
  with_workspace (fun base_path ->
    let game = Filename.concat (programs_dir ~base_path) "arcade" in
    mkdir_p game;
    write_file (Filename.concat game "LOADER.COM") hello_com;
    write_file (Filename.concat game "SETUP.COM") spinner_com;
    let unnamed = load ~base_path "arcade" in
    check bool "two programs and no boot is a question" false (is_completed unnamed);
    check bool "the question names the argument" true
      (contains "boot" (Tool_result.message unnamed));
    let booted =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "arcade"); ("boot", `String "loader.com") ]
    in
    check bool "boot picks the loader, folded like DOS" true (is_completed booted);
    check string "the loader is what runs" "LOADER.COM" (string_field "program" booted);
    check bool "the loader reaches its first key request" true
      (bool_field "waiting_for_key" booted);
    let missing =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "arcade"); ("boot", `String "MAIN.EXE") ]
    in
    check bool "a boot the directory does not hold is refused" false (is_completed missing);
    write_file (Filename.concat game "SAVE.DAT") "not a program";
    let data =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "arcade"); ("boot", `String "SAVE.DAT") ]
    in
    check bool "a boot that is not a program is refused" false (is_completed data);
    let climbing =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "arcade"); ("boot", `String "../LOADER.COM") ]
    in
    check bool "boot is a file name, not a path" false (is_completed climbing);
    install_program ~base_path "hello.com" hello_com;
    let single =
      dispatch ~base_path "masc_dos_load"
        [ ("program", `String "hello.com"); ("boot", `String "hello.com") ]
    in
    check bool "boot on a single file is refused" false (is_completed single))
;;

(* DOS folds filenames, so two entries that differ only in case are one name
   to the guest: one would shadow the other while the observation still listed
   both. Called on the lane rather than through the inventory on purpose --
   this machine's filesystem folds case too, so the two files cannot both
   exist here to be found. *)
let test_two_names_that_differ_only_in_case_are_refused () =
  with_workspace (fun base_path ->
    let announced = ref 0 in
    let result =
      Dos_lane.load ~who:"dos-test"
        ~ledger_dir:(Filename.concat (Common.masc_dir_from_base_path ~base_path) "dos")
        ~saves_dir:(Filename.concat base_path "saves")
        ~checkpoint_dir:(Filename.concat base_path "checkpoints")
        ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com" ~program_bytes:hello_com
        ~files:[ ("GAME.COM", hello_com); ("DATA.DAT", "upper"); ("data.dat", "lower") ]
        ~announce:(fun () -> incr announced)
    in
    check bool "the load is refused" true (Result.is_error result);
    check int "and nothing was announced" 0 !announced)
;;

(* A game that makes a directory first: mkdir "SUB", create "SUB\OUT.DAT" in
   it, write "NEW$", then wait for a key. The core keeps that file under the
   name "SUB\OUT.DAT", a name with a path in it.

   100 mov ah,39h / mov dx,dir / int 21h
   107 mov ah,3Ch / xor cx,cx / mov dx,fname / int 21h / mov bx,ax
   112 mov ah,40h / mov cx,4 / mov dx,msg / int 21h / mov ah,3Eh / int 21h
   120 wait: mov ah,0 / int 16h / or ax,ax / jz wait / int 20h
   12A fname "SUB\OUT.DAT",0   136 msg "NEW$"   13A dir "SUB",0 *)
let directory_saver_com =
  let word n = String.init 2 (fun i -> Char.chr ((n lsr (8 * i)) land 0xff)) in
  "\xb4\x39\xba" ^ word 0x13A ^ "\xcd\x21"
  ^ "\xb4\x3c\x31\xc9\xba" ^ word 0x12A ^ "\xcd\x21\x89\xc3"
  ^ "\xb4\x40\xb9\x04\x00\xba" ^ word 0x136 ^ "\xcd\x21\xb4\x3e\xcd\x21"
  ^ "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20"
  ^ "SUB\\OUT.DAT\000" ^ "NEW$" ^ "SUB\000"
;;

(* A game that asks DOS to create [fname] and does not look at the answer,
   then waits for a key.

   100 mov ah,3Ch / xor cx,cx / mov dx,fname / int 21h
   109 wait: mov ah,0 / int 16h / or ax,ax / jz wait / int 20h
   113 fname,0 *)
let creator_com fname =
  let word n = String.init 2 (fun i -> Char.chr ((n lsr (8 * i)) land 0xff)) in
  "\xb4\x3c\x31\xc9\xba" ^ word 0x113 ^ "\xcd\x21"
  ^ "\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20"
  ^ fname ^ "\000"
;;

(* A file a guest makes in a directory is kept under a name with a path in it.
   That name never reaches the host: it stays in the machine, is reported
   once, and nothing lands in the saves directory or beside it. A name that
   climbs out ("../OUT.DAT", "A:OUT.DAT") is refused by the core before the
   lane sees it, so this is the case that is left. *)
let test_a_file_in_a_directory_stays_in_the_machine () =
  with_workspace (fun base_path ->
    install_game ~base_path "quest" [ ("QUEST.COM", directory_saver_com) ];
    let loaded = load ~base_path "quest" in
    check bool "the call returns" true (is_completed loaded);
    check bool "the path is reported" true
      (List.exists (contains "a path, not a file name") (unsaved loaded));
    let saves = saves_of ~base_path "quest" in
    check bool "nothing beside the saves directory" false
      (Sys.file_exists (Filename.concat (Filename.dirname saves) "OUT.DAT"));
    check bool "nothing in it either" false
      (Sys.file_exists saves && Array.length (Sys.readdir saves) > 0);
    let again = dispatch ~base_path "masc_dos_step" [ ("steps", `Int 1000) ] in
    check (list string) "reported once, not on every call" [] (unsaved again))
;;

(* A name that climbs out of the DOS root or names another drive is the core's
   to refuse. Whatever the core does with it, nothing lands in the saves
   directory or beside it. *)
let test_a_name_that_climbs_out_never_reaches_the_host () =
  List.iter
    (fun fname ->
      with_workspace (fun base_path ->
        install_game ~base_path "quest" [ ("QUEST.COM", creator_com fname) ];
        let loaded = load ~base_path "quest" in
        check bool (fname ^ ": the call returns") true (is_completed loaded);
        let saves = saves_of ~base_path "quest" in
        let beside = Filename.dirname saves in
        check bool (fname ^ ": nothing beside the saves directory") false
          (Sys.file_exists (Filename.concat beside "OUT.DAT")
           || Sys.file_exists (Filename.concat beside ".HIDDEN"));
        check bool (fname ^ ": nothing in it either") false
          (Sys.file_exists saves && Array.length (Sys.readdir saves) > 0)))
    [ "../OUT.DAT"; "..\\OUT.DAT"; "A:OUT.DAT"; ".HIDDEN" ]
;;

let suites =
  [ ( "inventory"
    , [ test_case "unreadable inventory is a failure" `Quick
            test_an_unreadable_inventory_is_a_failure_not_an_exception
      ; test_case "inventory" `Quick test_inventory_when_unnamed
      ; test_case "inventory describes assets" `Quick
            test_inventory_describes_mountable_assets_without_a_machine
      ; test_case "inventory mount parity" `Quick test_inventory_skips_subdirectories_like_load
      ; test_case "inventory temporary directory swap" `Quick
            test_inventory_temporary_swap_cannot_publish_foreign_names
      ; test_case "inventory root authority across reads" `Quick
            test_inventory_root_replacement_between_reads_is_refused
      ; test_case "inventory special files" `Quick
            test_inventory_rejects_special_files_without_host_paths
      ; test_case "inventory alias selection" `Quick
            test_inventory_and_load_share_alias_selection
      ; test_case "linked inventory root" `Quick test_a_linked_inventory_root_is_readable
      ; test_case "inventory directory replacement" `Quick
            test_inventory_directory_replacement_hides_child_names
      ; test_case "inventory only" `Quick test_only_inventory_names_resolve
      ; test_case "linked out" `Quick test_a_link_out_of_the_inventory_is_refused
      ; test_case "inventory replacement identity" `Quick
            test_inventory_read_rejects_a_controlled_replacement
      ; test_case "boot inside a directory" `Quick
            test_boot_names_the_program_inside_a_directory
      ; test_case "case collision" `Quick test_two_names_that_differ_only_in_case_are_refused
      ; test_case "file in a directory" `Quick test_a_file_in_a_directory_stays_in_the_machine
      ; test_case "name that climbs out" `Quick test_a_name_that_climbs_out_never_reaches_the_host
      ] )
  ]
