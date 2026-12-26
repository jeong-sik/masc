(* Checks for the install record: which file a base path gets, what a write
   leaves behind, and which files a read refuses. Every case runs on real
   files in a fresh temporary directory, through the production path of
   [Fs_compat]. *)

module I = Authz_install_record

(* ---- fixtures ---- *)

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

type dirs =
  { root : string
  ; config : string  (** The [masc] config directory, not created. *)
  ; base : string  (** A base path that exists. *)
  }

(* Temporary directories are made 0700, which the owner check of the reader
   needs of every directory above the record. *)
let with_dirs f =
  let root = Filename.temp_dir "authz-install-record-" "" in
  Fun.protect
    ~finally:(fun () -> remove_tree root)
    (fun () ->
      let base = Filename.concat root "base" in
      Unix.mkdir base 0o700;
      f { root; config = Filename.concat root "config"; base })
;;

let get_located = function
  | Ok located -> located
  | Error error -> Alcotest.fail (I.locate_error_to_string error)
;;

let locate_in dirs ~base_path = get_located (I.locate ~config_dir:(Some dirs.config) ~base_path)

let record_of = function
  | I.Located t -> t
  | I.No_config_dir -> Alcotest.fail "expected a located record"
;;

let describe_problem = function
  | I.Store_path.Not_absolute -> "not_absolute"
  | I.Store_path.Holds_nul -> "holds_nul"
  | I.Store_path.Not_normal -> "not_normal"
  | I.Store_path.Not_utf_8 -> "not_utf_8"
;;

let store_path text =
  match I.Store_path.of_string text with
  | Ok store -> store
  | Error problem -> Alcotest.failf "%S is not a store path: %s" text (describe_problem problem)
;;

let write_ok located ~external_store =
  match I.write located ~external_store:(store_path external_store) with
  | Ok () -> ()
  | Error error -> Alcotest.fail (I.write_error_to_string error)
;;

let read_ok located =
  match I.read located with
  | Ok value -> Option.map (fun store -> (store : I.Store_path.t :> string)) value
  | Error error -> Alcotest.fail (I.read_error_to_string error)
;;

let describe_corruption = function
  | I.Not_json -> "not_json"
  | I.Wrong_members -> "wrong_members"
  | I.Base_path_differs _ -> "base_path_differs"
  | I.Store_path_invalid { problem; recorded = _ } -> "store_path_invalid:" ^ describe_problem problem
;;

let describe_read_error = function
  | I.Unreadable _ -> "unreadable"
  | I.Corrupt { reason; _ } -> "corrupt:" ^ describe_corruption reason
  | I.Under_longer_name _ -> "under_longer_name"
;;

let describe_write_error = function
  | I.No_config_dir_to_write -> "no_config_dir_to_write"
  | I.Config_dir_unusable _ -> "config_dir_unusable"
  | I.Not_replaced _ -> "not_replaced"
  | I.Replaced_but_not_durable _ -> "replaced_but_not_durable"
;;

let check_read_error label expected located =
  match I.read located with
  | Ok _ -> Alcotest.failf "%s: the read succeeded" label
  | Error error -> Alcotest.(check string) label expected (describe_read_error error)
;;

let check_write_error label expected located ~external_store =
  match I.write located ~external_store:(store_path external_store) with
  | Ok () -> Alcotest.failf "%s: the write succeeded" label
  | Error error -> Alcotest.(check string) label expected (describe_write_error error)
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let write_file path text =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let permissions path = (Unix.stat path).Unix.st_perm land 0o777

(* A file the process cannot touch is not refused for the superuser. *)
let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

let mkdir_config dirs = Unix.mkdir dirs.config 0o700

(* ---- which file a base path gets ---- *)

let no_config_dir_means_no_record () =
  with_dirs (fun dirs ->
    let located = get_located (I.locate ~config_dir:None ~base_path:dirs.base) in
    (match located with
     | I.No_config_dir -> ()
     | I.Located _ -> Alcotest.fail "a record was located without a config directory");
    Alcotest.(check (option string)) "nothing to read" None (read_ok located);
    check_write_error "nothing to write" "no_config_dir_to_write" located ~external_store:"/stores/one")
;;

let unresolvable_base_path () =
  with_dirs (fun dirs ->
    match I.locate ~config_dir:(Some dirs.config) ~base_path:(Filename.concat dirs.root "absent") with
    | Error (I.Base_path_unresolved _) -> ()
    | Error (I.Base_path_not_utf8 _ | I.Config_dir_not_absolute _) -> Alcotest.fail "wrong error"
    | Ok _ -> Alcotest.fail "a base path that is not there was located")
;;

let relative_config_dir_is_refused () =
  with_dirs (fun dirs ->
    List.iter
      (fun (label, config_dir) ->
        match I.locate ~config_dir:(Some config_dir) ~base_path:dirs.base with
        | Error (I.Config_dir_not_absolute _) -> ()
        | Error (I.Base_path_unresolved _ | I.Base_path_not_utf8 _) ->
          Alcotest.failf "%s: wrong error" label
        | Ok _ -> Alcotest.failf "%s: a relative config directory was located" label)
      [ "name", "masc"; "dot", "./masc"; "empty", "" ])
;;

let file_name_follows_the_canonical_base_path () =
  with_dirs (fun dirs ->
    let first = record_of (locate_in dirs ~base_path:dirs.base) in
    let name = Filename.basename (I.file_path first) in
    Alcotest.(check bool) "prefix" true (String.starts_with ~prefix:"authz-install-" name);
    Alcotest.(check bool) "suffix" true (String.ends_with ~suffix:".json" name);
    Alcotest.(check int) "length" (String.length "authz-install-" + 16 + String.length ".json") (String.length name);
    Alcotest.(check string) "inside the config directory" dirs.config (Filename.dirname (I.file_path first));
    let other = Filename.concat dirs.root "other" in
    Unix.mkdir other 0o700;
    let second = record_of (locate_in dirs ~base_path:other) in
    Alcotest.(check bool) "another base path, another file" false
      (String.equal (I.file_path first) (I.file_path second));
    let spelled = Filename.concat dirs.root "link" in
    Unix.symlink dirs.base spelled;
    let through_link = record_of (locate_in dirs ~base_path:spelled) in
    Alcotest.(check string) "a symbolic link to the base path, the same file" (I.file_path first)
      (I.file_path through_link))
;;

let same_directory_name_under_two_parents () =
  with_dirs (fun dirs ->
    let under parent =
      let dir = Filename.concat dirs.root parent in
      Unix.mkdir dir 0o700;
      let base = Filename.concat dir "workspace" in
      Unix.mkdir base 0o700;
      locate_in dirs ~base_path:base
    in
    let first = under "one"
    and second = under "two" in
    Alcotest.(check bool) "different files" false
      (String.equal (I.file_path (record_of first)) (I.file_path (record_of second)));
    write_ok first ~external_store:"/stores/one";
    Alcotest.(check (option string)) "the other has no record" None (read_ok second))
;;

let two_base_paths_have_two_records () =
  with_dirs (fun dirs ->
    let other = Filename.concat dirs.root "other" in
    Unix.mkdir other 0o700;
    let first = locate_in dirs ~base_path:dirs.base
    and second = locate_in dirs ~base_path:other in
    write_ok first ~external_store:"/stores/one";
    write_ok second ~external_store:"/stores/two";
    Alcotest.(check (option string)) "first" (Some "/stores/one") (read_ok first);
    Alcotest.(check (option string)) "second" (Some "/stores/two") (read_ok second))
;;

(* ---- reading and writing ---- *)

let missing_record () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    Alcotest.(check (option string)) "no config directory" None (read_ok located);
    mkdir_config dirs;
    Alcotest.(check (option string)) "no file" None (read_ok located))
;;

let write_then_read () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Alcotest.(check (option string)) "read back" (Some "/stores/one") (read_ok located);
    let path = I.file_path (record_of located) in
    Alcotest.(check string)
      "the bytes of the file"
      (Printf.sprintf
         "{\"base_path\":\"%s\",\"external_store\":\"/stores/one\"}\n"
         (Unix.realpath dirs.base))
      (read_file path);
    Alcotest.(check int) "mode of the file" 0o600 (permissions path);
    Alcotest.(check int) "mode of the directory" 0o700 (permissions dirs.config);
    Alcotest.(check (list string)) "only the record" [ Filename.basename path ]
      (Array.to_list (Sys.readdir dirs.config)))
;;

let rewrite_replaces () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    write_ok located ~external_store:"/stores/two";
    Alcotest.(check (option string)) "the new path" (Some "/stores/two") (read_ok located);
    write_ok located ~external_store:"/stores/two";
    Alcotest.(check (option string)) "the same path again" (Some "/stores/two") (read_ok located);
    Alcotest.(check int) "no temporary file is left" 1 (Array.length (Sys.readdir dirs.config)))
;;

let missing_parents_are_created_private () =
  with_dirs (fun dirs ->
    let nested = Filename.concat (Filename.concat dirs.root "a") "b" in
    let located =
      get_located (I.locate ~config_dir:(Some (Filename.concat nested "masc")) ~base_path:dirs.base)
    in
    write_ok located ~external_store:"/stores/one";
    List.iter
      (fun dir -> Alcotest.(check int) dir 0o700 (permissions dir))
      [ Filename.concat dirs.root "a"; nested; Filename.concat nested "masc" ];
    Alcotest.(check (option string)) "read back" (Some "/stores/one") (read_ok located))
;;

let config_dir_through_a_symbolic_link () =
  with_dirs (fun dirs ->
    let real = Filename.concat dirs.root "dotfiles" in
    Unix.mkdir real 0o700;
    Unix.symlink real dirs.config;
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Alcotest.(check (option string)) "read back" (Some "/stores/one") (read_ok located);
    Alcotest.(check int) "the record is in the directory the link points to" 1
      (Array.length (Sys.readdir real)))
;;

(* ---- files that a read refuses ---- *)

let record_text dirs ~external_store =
  Printf.sprintf
    "{\"base_path\":\"%s\",\"external_store\":\"%s\"}\n"
    (Unix.realpath dirs.base)
    external_store
;;

let symbolic_link_record_is_refused () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    mkdir_config dirs;
    let target = Filename.concat dirs.root "target.json" in
    write_file target (record_text dirs ~external_store:"/stores/one");
    Unix.symlink target (I.file_path (record_of located));
    check_read_error "a symbolic link" "unreadable" located)
;;

let directory_record_is_refused () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    mkdir_config dirs;
    Unix.mkdir (I.file_path (record_of located)) 0o700;
    check_read_error "a directory" "unreadable" located;
    check_write_error "a directory is not replaced" "not_replaced" located ~external_store:"/stores/one")
;;

let record_with_two_names_is_refused () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Unix.link (I.file_path (record_of located)) (Filename.concat dirs.root "alias.json");
    check_read_error "a second link" "unreadable" located)
;;

let directory_others_can_write_is_refused () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Unix.chmod dirs.config 0o777;
    check_read_error "a directory that others can write" "unreadable" located)
;;

(* ---- the config directory ---- *)

let group_or_others_can_write mode = mode land 0o022 <> 0

(* Both calls apply one test to the config directory. Whatever the mode, a
   directory that takes a record is a directory the record is read from, and
   a directory that refuses a record has nothing written into it. *)
let config_dir_modes_decide_write_and_read_alike () =
  List.iter
    (fun mode ->
      with_dirs (fun dirs ->
        let label = Printf.sprintf "mode %04o" mode in
        mkdir_config dirs;
        Unix.chmod dirs.config mode;
        let located = locate_in dirs ~base_path:dirs.base in
        if group_or_others_can_write mode
        then (
          check_write_error label "config_dir_unusable" located ~external_store:"/stores/one";
          check_read_error label "unreadable" located;
          Alcotest.(check (list string))
            (label ^ ": nothing was written")
            []
            (Array.to_list (Sys.readdir dirs.config)))
        else (
          write_ok located ~external_store:"/stores/one";
          Alcotest.(check (option string)) label (Some "/stores/one") (read_ok located))))
    [ 0o700; 0o750; 0o755; 0o705; 0o720; 0o702; 0o770; 0o707; 0o775; 0o757; 0o777 ]
;;

(* [/] belongs to the superuser. The case is skipped when this process owns it,
   so that a refused write is all the case can cause. *)
let config_dir_of_another_user_is_refused () =
  if (Unix.stat "/").Unix.st_uid = Unix.geteuid () then Alcotest.skip ();
  with_dirs (fun dirs ->
    let located = get_located (I.locate ~config_dir:(Some "/") ~base_path:dirs.base) in
    check_read_error "a directory of another user" "unreadable" located;
    check_write_error "nothing is written in it" "config_dir_unusable" located
      ~external_store:"/stores/one")
;;

let absent_config_dir_below_a_resolving_link () =
  with_dirs (fun dirs ->
    let real = Filename.concat dirs.root "dotfiles" in
    Unix.mkdir real 0o700;
    let home = Filename.concat dirs.root "home" in
    Unix.symlink real home;
    let located =
      get_located (I.locate ~config_dir:(Some (Filename.concat home "masc")) ~base_path:dirs.base)
    in
    Alcotest.(check (option string)) "no record yet" None (read_ok located);
    write_ok located ~external_store:"/stores/one";
    Alcotest.(check (option string)) "read back" (Some "/stores/one") (read_ok located))
;;

(* A dangling link is not an absent directory: the record may be behind it.
   The write side is closed too. *)
let dangling_config_dir_link_is_unreadable () =
  with_dirs (fun dirs ->
    let gone = Filename.concat dirs.root "gone" in
    Unix.symlink gone dirs.config;
    let located = locate_in dirs ~base_path:dirs.base in
    check_read_error "a dangling config directory link" "unreadable" located;
    check_write_error "nothing is written behind it" "config_dir_unusable" located
      ~external_store:"/stores/one";
    Alcotest.(check bool) "the target was not created" false (Sys.file_exists gone))
;;

let dangling_ancestor_link_is_unreadable () =
  with_dirs (fun dirs ->
    let gone = Filename.concat dirs.root "gone" in
    let home = Filename.concat dirs.root "home" in
    Unix.symlink gone home;
    let located =
      get_located (I.locate ~config_dir:(Some (Filename.concat home "masc")) ~base_path:dirs.base)
    in
    check_read_error "a dangling link on the way" "unreadable" located;
    check_write_error "nothing is written behind it" "config_dir_unusable" located
      ~external_store:"/stores/one";
    Alcotest.(check bool) "the target was not created" false (Sys.file_exists gone))
;;

let unreadable_file () =
  skip_for_superuser ();
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Unix.chmod (I.file_path (record_of located)) 0o000;
    check_read_error "a file nobody can read" "unreadable" located)
;;

let config_dir_that_is_a_file () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_file dirs.config "not a directory";
    check_read_error "a file in place of the directory" "unreadable" located;
    check_write_error "nothing is written under a file" "config_dir_unusable" located
      ~external_store:"/stores/one")
;;

let corrupt_records () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    let canonical = Unix.realpath dirs.base in
    let member name value = Printf.sprintf "\"%s\":%s" name value in
    let base_path = member "base_path" (Printf.sprintf "%S" canonical) in
    let store = member "external_store" "\"/stores/one\"" in
    let object_of members = "{" ^ String.concat "," members ^ "}\n" in
    mkdir_config dirs;
    let path = I.file_path (record_of located) in
    List.iter
      (fun (label, text, expected) ->
        write_file path text;
        check_read_error label expected located)
      [ "empty file", "", "corrupt:not_json"
      ; "text", "not json\n", "corrupt:not_json"
      ; "text after the object", object_of [ base_path; store ] ^ "x\n", "corrupt:not_json"
      ; "an array", "[]\n", "corrupt:wrong_members"
      ; "null", "null\n", "corrupt:wrong_members"
      ; "one member", object_of [ base_path ], "corrupt:wrong_members"
      ; "three members", object_of [ base_path; store; member "extra" "1" ], "corrupt:wrong_members"
      ; "a member twice", object_of [ base_path; base_path ], "corrupt:wrong_members"
      ; "other names", object_of [ member "base" "\"/b\""; member "store" "\"/s\"" ], "corrupt:wrong_members"
      ; "a number", object_of [ member "base_path" "1"; store ], "corrupt:wrong_members"
      ; "null store", object_of [ base_path; member "external_store" "null" ], "corrupt:wrong_members"
      ; ( "relative store"
        , object_of [ base_path; member "external_store" "\"stores/one\"" ]
        , "corrupt:store_path_invalid:not_absolute" )
      ; ( "empty store"
        , object_of [ base_path; member "external_store" "\"\"" ]
        , "corrupt:store_path_invalid:not_absolute" )
      ; ( "a store that ends in a separator"
        , object_of [ base_path; member "external_store" "\"/stores/one/\"" ]
        , "corrupt:store_path_invalid:not_normal" )
      ; ( "a store with a NUL byte"
        , object_of [ base_path; member "external_store" "\"/stores/o\\u0000ne\"" ]
        , "corrupt:store_path_invalid:holds_nul" )
      ; ( "a store with a .."
        , object_of [ base_path; member "external_store" "\"/stores/../one\"" ]
        , "corrupt:store_path_invalid:not_normal" )
      ; ( "a store with a ."
        , object_of [ base_path; member "external_store" "\"/stores/./one\"" ]
        , "corrupt:store_path_invalid:not_normal" )
      ; ( "a store with an empty segment"
        , object_of [ base_path; member "external_store" "\"/stores//one\"" ]
        , "corrupt:store_path_invalid:not_normal" )
      ; ( "the root as the store"
        , object_of [ base_path; member "external_store" "\"/\"" ]
        , "corrupt:store_path_invalid:not_normal" )
      ; ( "a store that is not UTF-8"
        , object_of [ base_path; member "external_store" "\"/stores/\xff\"" ]
        , "corrupt:store_path_invalid:not_utf_8" )
      ; ( "another base path"
        , object_of [ member "base_path" "\"/somewhere/else\""; store ]
        , "corrupt:base_path_differs" )
      ];
    write_file path (object_of [ store; base_path ]);
    Alcotest.(check (option string)) "the members in the other order" (Some "/stores/one") (read_ok located))
;;

(* macOS shows a folder of its data volume under two names. The record goes by
   the shorter one, and a record that was written for the longer one is neither
   read nor taken for none. The case runs where the volume is. *)
let record_of_the_longer_macos_name_is_not_absent () =
  let volume = "/System/Volumes/Data" in
  if not (Sys.file_exists volume) then Alcotest.skip ();
  with_dirs (fun dirs ->
    let base = Unix.realpath dirs.base in
    let longer = volume ^ base in
    if not (Sys.file_exists longer) then Alcotest.skip ();
    let located = locate_in dirs ~base_path:longer in
    Alcotest.(check string)
      "one record for both names"
      (I.file_path (record_of (locate_in dirs ~base_path:base)))
      (I.file_path (record_of located));
    mkdir_config dirs;
    let old_name = "authz-install-" ^ String.sub (Agent_core_sha256.hex longer) 0 16 ^ ".json" in
    write_file (Filename.concat dirs.config old_name) "";
    (match I.read located with
     | Error (I.Under_longer_name { path; base_path; new_base_path }) ->
       Alcotest.(check (list string))
         "the record that is there, its name for the folder, and the name masc goes by"
         [ old_name; longer; base ]
         [ Filename.basename path; base_path; new_base_path ]
     | Error error -> Alcotest.failf "refused as %s" (describe_read_error error)
     | Ok _ -> Alcotest.fail "the record was taken for none");
    write_ok located ~external_store:"/stores/one";
    Alcotest.(check (option string)) "its own record decides" (Some "/stores/one") (read_ok located);
    (match I.forget (record_of located) with
     | Ok () -> ()
     | Error error -> Alcotest.fail (I.forget_error_to_string error));
    Alcotest.(check (option string)) "neither name keeps the folder set up" None (read_ok located))
;;

let leftover_temporary_file_is_not_a_record () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    mkdir_config dirs;
    write_file (Filename.concat dirs.config ".atomic_leftover.tmp") "{\"base_path\":";
    Alcotest.(check (option string)) "no record" None (read_ok located);
    write_ok located ~external_store:"/stores/one";
    Alcotest.(check (option string)) "the record" (Some "/stores/one") (read_ok located))
;;

(* ---- writes that fail ---- *)

(* The parser is the only way to a store path, so a path that [write] would
   write and [read] would refuse cannot be built. *)
let store_path_names_its_first_problem () =
  List.iter
    (fun (label, text, expected) ->
      let found =
        match I.Store_path.of_string text with
        | Ok store -> "ok " ^ (store : I.Store_path.t :> string)
        | Error problem -> describe_problem problem
      in
      Alcotest.(check string) label expected found)
    [ "absolute", "/stores/one", "ok /stores/one"
    ; "relative", "stores/one", "not_absolute"
    ; "empty", "", "not_absolute"
    ; "relative with a NUL byte", "stores/o\000ne", "not_absolute"
    ; "a NUL byte", "/stores/o\000ne", "holds_nul"
    ; "a NUL byte and a separator at the end", "/stores/o\000ne/", "holds_nul"
    ; "a separator at the end", "/stores/one/", "not_normal"
    ; "the root", "/", "not_normal"
    ; "a ..", "/stores/../one", "not_normal"
    ; "a .", "/stores/./one", "not_normal"
    ; "an empty segment", "/stores//one", "not_normal"
    ; "not UTF-8", "/stores/\xff", "not_utf_8"
    ; "not UTF-8 and a separator at the end", "/stores/\xff/", "not_normal"
    ; "UTF-8 beyond ASCII", "/stores/\xed\x95\x9c", "ok /stores/\xed\x95\x9c"
    ]
;;

let failed_write_leaves_the_old_record () =
  skip_for_superuser ();
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Unix.chmod dirs.config 0o500;
    Fun.protect
      ~finally:(fun () -> Unix.chmod dirs.config 0o700)
      (fun () ->
        check_write_error "a directory that cannot be written" "not_replaced" located
          ~external_store:"/stores/two";
        Alcotest.(check (option string)) "the old record" (Some "/stores/one") (read_ok located)))
;;

(* ---- the stores of a computer ---- *)

let new_store_path record =
  match I.new_external_store_path record with
  | Ok store -> (store : I.Store_path.t :> string)
  | Error problem -> Alcotest.failf "new store path rejected: %s" (describe_problem problem)
;;

(* A store that an earlier installation of the same base path left behind must
   not be in the way of the next one. *)
let new_store_paths_differ () =
  with_dirs (fun dirs ->
    let record = record_of (locate_in dirs ~base_path:dirs.base) in
    let first = new_store_path record in
    Alcotest.(check bool)
      "in the config directory"
      true
      (String.starts_with
         ~prefix:(Fs_compat.realpath_lenient dirs.config ^ Filename.dir_sep)
         first);
    Alcotest.(check bool) "another one each time" false (String.equal first (new_store_path record)))
;;

(* A workspace that was moved has no record at its new path. Its store is found
   through the record of the old path, or in the directory of the stores. *)
let known_stores_are_those_of_every_base_path () =
  with_dirs (fun dirs ->
    let other = Filename.concat dirs.root "other" in
    Unix.mkdir other 0o700;
    let here = locate_in dirs ~base_path:dirs.base
    and there = locate_in dirs ~base_path:other in
    let check label ~stores ~unread =
      match I.known_stores (record_of here) with
      | Error error -> Alcotest.failf "%s: %s" label (I.read_error_to_string error)
      | Ok known ->
        let found = List.map (fun store -> (store : I.Store_path.t :> string)) known.I.stores in
        Alcotest.(check (list string))
          (label ^ ": the stores")
          (List.sort String.compare stores)
          (List.sort String.compare found);
        Alcotest.(check (list string))
          (label ^ ": not read")
          unread
          (List.map describe_read_error known.I.unread)
    in
    check "no config directory" ~stores:[] ~unread:[];
    write_ok here ~external_store:"/stores/one";
    write_ok there ~external_store:"/stores/two";
    let unnamed = new_store_path (record_of here) in
    Unix.mkdir (Filename.dirname unnamed) 0o700;
    write_file unnamed "";
    check
      "two records and a file that none names"
      ~stores:[ "/stores/one"; "/stores/two"; unnamed ]
      ~unread:[];
    write_file (I.file_path (record_of there)) "{";
    check
      "a record that does not read hides no other"
      ~stores:[ "/stores/one"; unnamed ]
      ~unread:[ "corrupt:not_json" ])
;;

let forget_removes_any_record () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    let forget label =
      match I.forget (record_of located) with
      | Ok () -> Alcotest.(check (option string)) label None (read_ok located)
      | Error error -> Alcotest.failf "%s: %s" label (I.forget_error_to_string error)
    in
    forget "nothing to forget";
    write_ok located ~external_store:"/stores/one";
    forget "a record";
    write_file (I.file_path (record_of located)) "not JSON";
    forget "a record that does not read")
;;

(* The next start refuses such a directory with or without the record, so
   [Ok] would send the owner back to the refusal they came from. *)
let forget_refuses_the_directory_a_start_refuses () =
  with_dirs (fun dirs ->
    let located = locate_in dirs ~base_path:dirs.base in
    write_ok located ~external_store:"/stores/one";
    Unix.chmod dirs.config 0o777;
    Alcotest.(check bool) "refused" true (Result.is_error (I.forget (record_of located)));
    Unix.chmod dirs.config 0o700;
    Alcotest.(check (option string)) "the record stays" (Some "/stores/one") (read_ok located))
;;

let () =
  Alcotest.run
    "authz_install_record"
    [ ( "which file"
      , [ Alcotest.test_case "no config directory" `Quick no_config_dir_means_no_record
        ; Alcotest.test_case "base path that is not there" `Quick unresolvable_base_path
        ; Alcotest.test_case "file name" `Quick file_name_follows_the_canonical_base_path
        ; Alcotest.test_case "two base paths" `Quick two_base_paths_have_two_records
        ; Alcotest.test_case "same directory name" `Quick same_directory_name_under_two_parents
        ; Alcotest.test_case "relative config directory" `Quick relative_config_dir_is_refused
        ] )
    ; ( "read and write"
      , [ Alcotest.test_case "missing record" `Quick missing_record
        ; Alcotest.test_case "write then read" `Quick write_then_read
        ; Alcotest.test_case "rewrite" `Quick rewrite_replaces
        ; Alcotest.test_case "missing parents" `Quick missing_parents_are_created_private
        ; Alcotest.test_case "config directory behind a link" `Quick config_dir_through_a_symbolic_link
        ] )
    ; ( "refused on read"
      , [ Alcotest.test_case "symbolic link" `Quick symbolic_link_record_is_refused
        ; Alcotest.test_case "directory" `Quick directory_record_is_refused
        ; Alcotest.test_case "second link" `Quick record_with_two_names_is_refused
        ; Alcotest.test_case "directory others can write" `Quick directory_others_can_write_is_refused
        ; Alcotest.test_case "unreadable file" `Quick unreadable_file
        ; Alcotest.test_case "config directory is a file" `Quick config_dir_that_is_a_file
        ; Alcotest.test_case "corrupt records" `Quick corrupt_records
        ; Alcotest.test_case
            "record of the longer macOS name"
            `Quick
            record_of_the_longer_macos_name_is_not_absent
        ; Alcotest.test_case "leftover temporary file" `Quick leftover_temporary_file_is_not_a_record
        ] )
    ; ( "config directory"
      , [ Alcotest.test_case "modes" `Quick config_dir_modes_decide_write_and_read_alike
        ; Alcotest.test_case "another user" `Quick config_dir_of_another_user_is_refused
        ; Alcotest.test_case
            "below a resolving link"
            `Quick
            absent_config_dir_below_a_resolving_link
        ; Alcotest.test_case "dangling link" `Quick dangling_config_dir_link_is_unreadable
        ; Alcotest.test_case
            "dangling link on the way"
            `Quick
            dangling_ancestor_link_is_unreadable
        ] )
    ; "store path", [ Alcotest.test_case "first problem" `Quick store_path_names_its_first_problem ]
    ; ( "the stores of a computer"
      , [ Alcotest.test_case "a new path each time" `Quick new_store_paths_differ
        ; Alcotest.test_case
            "of every base path"
            `Quick
            known_stores_are_those_of_every_base_path
        ; Alcotest.test_case "forget" `Quick forget_removes_any_record
        ; Alcotest.test_case
            "forget in a directory others can write"
            `Quick
            forget_refuses_the_directory_a_start_refuses
        ] )
    ; ( "writes that fail"
      , [ Alcotest.test_case "old record stays" `Quick failed_write_leaves_the_old_record
        ] )
    ]
;;
