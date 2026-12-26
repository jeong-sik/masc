open Alcotest
open Masc

let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

let test_store_directory_names_are_not_keeper_names () =
  List.iter
    (fun store ->
       let dirname = Common.keeper_runtime_store_dirname store in
       match Common.keeper_runtime_store_placement store with
       | Common.Keepers_root_scoped ->
         check bool (dirname ^ " refused") false (Keeper_config.validate_name dirname);
         check bool
           (dirname ^ " refusal names the store")
           true
           (contains ~sub:("keepers/" ^ dirname) (Keeper_config.invalid_name_error dirname))
       | Common.Keeper_scoped_dated
       | Common.Keeper_scoped_versioned
       | Common.Keeper_scoped_rotated
       | Common.Workspace_scoped -> ())
    Common.keeper_runtime_stores

(* The typed name and [validate_name] answer the same question; the list is
   not empty, so the checks above are not vacuous. *)
let test_typed_name_agrees () =
  check bool "tool_usage is kept under keepers/" true
    (List.mem "tool_usage" Common.keepers_root_store_dirnames);
  List.iter
    (fun dirname ->
       check bool (dirname ^ " refused as a typed name") true
         (Result.is_error (Keeper_id.Keeper_name.of_string dirname)))
    Common.keepers_root_store_dirnames;
  check bool "ordinary typed name" true
    (Result.is_ok (Keeper_id.Keeper_name.of_string "masc-pro-builder"))

(* Every folder masc keeps where each Keeper has a folder of its own name, as
   the module that makes it names it. *)
let folders_beside_keepers =
  Common.keepers_root_store_dirnames
  @ [ Playground_paths.docker_dirname
    ; Common.shared_secrets_dirname
    ; Common.webhook_grants_dirname
    ; Common.webhook_installation_keys_dirname
    ]
  @ Sandbox_tenancy.host_global_dirnames

let test_a_folder_beside_the_keepers_is_not_a_keeper_name () =
  List.iter
    (fun dirname ->
       check bool (dirname ^ " refused") false (Keeper_config.validate_name dirname);
       let longer = "k-" ^ dirname in
       check bool (longer ^ " accepted") true (Keeper_config.validate_name longer))
    folders_beside_keepers

(* The folder of a Keeper sits beside the files of the others in
   .masc/keepers. *)
let test_a_file_of_another_keeper_is_not_a_keeper_name () =
  let file = Keeper_runtime_root_entry.keeper_basename ~keeper_name:"foo" in
  let metadata = file Keeper_runtime_root_entry.Metadata in
  let decisions = file Keeper_runtime_root_entry.Decision_log in
  List.iter
    (fun name -> check bool (name ^ " refused") false (Keeper_config.validate_name name))
    [ metadata; decisions; decisions ^ ".2"; metadata ^ ".rejected-1"; metadata ^ ".lock" ];
  List.iter
    (fun name -> check bool name true (Keeper_config.validate_name name))
    [ "foo"; "foo.bar"; "foo.json5"; "json" ]

let test_case_is_ignored () =
  List.iter
    (fun dirname ->
       check bool (dirname ^ " is lowercase") true
         (String.equal dirname (String.lowercase_ascii dirname));
       let upper = String.uppercase_ascii dirname in
       check bool (upper ^ " refused: same directory on a case-insensitive disk") false
         (Keeper_config.validate_name upper))
    folders_beside_keepers

let rec mkdir_p path =
  if not (Sys.file_exists path) then (mkdir_p (Filename.dirname path); Unix.mkdir path 0o755)

(* Any workspace where a keeper flushed tool usage has keepers/tool_usage/;
   the retained keeper listing must pass over it. An unknown directory or a
   metadata file whose name is not a keeper name is told once, and the keepers
   are still listed. *)
let test_retained_listing_passes_over_store_directories () =
  let base_path = Filename.temp_dir "keeper-name-reserves" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Workspace.default_config base_path in
    let keepers_dir = Workspace.keepers_runtime_dir config in
    mkdir_p (Filename.concat keepers_dir "alpha");
    List.iter (fun dirname -> mkdir_p (Filename.concat keepers_dir dirname))
      Common.keepers_root_store_dirnames;
    let listed label ~refused =
      match Keeper_meta_store.retained_keepers_read_only_result config with
      | Error detail -> fail detail
      | Ok retained ->
        check (list string) label [ "alpha" ] retained.Keeper_meta_store.names;
        check (list string) (label ^ ": the refused names") refused
          (List.map
             (fun refusal -> refusal.Keeper_meta_store.refused_name)
             retained.Keeper_meta_store.refused)
    in
    listed "only the keeper is listed" ~refused:[];
    let docker = Playground_paths.docker_dirname and base = Common.shared_secrets_dirname in
    List.iter (fun dirname -> mkdir_p (Filename.concat keepers_dir dirname))
      [ docker; "not a keeper!" ];
    List.iter
      (fun keeper_name ->
         let metadata = Keeper_runtime_root_entry.(keeper_basename ~keeper_name Metadata) in
         Out_channel.with_open_bin (Filename.concat keepers_dir metadata) (fun channel ->
           output_string channel "{}"))
      [ docker; base ];
    listed "the keeper is still listed" ~refused:[ base; docker; "not a keeper!" ];
    let collides = Keeper_runtime_root_entry.(keeper_basename ~keeper_name:"other" Metadata) in
    mkdir_p (Filename.concat keepers_dir collides);
    listed "a folder at a metadata path cannot invent another Keeper"
      ~refused:[ base; docker; "not a keeper!"; collides ])

let with_listed_store f =
  let base_path = Filename.temp_dir "keeper-listing" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Workspace.default_config base_path in
    let dir = Workspace.keepers_runtime_dir config in
    mkdir_p (Filename.concat dir "alpha");
    f config dir)

let test_child_renamed_during_listing () =
  with_listed_store (fun config dir ->
    let refused = Playground_paths.docker_dirname in
    mkdir_p (Filename.concat dir refused);
    let pending = Filename.concat dir "pending" in
    let metadata = Keeper_runtime_root_entry.(keeper_basename ~keeper_name:"alpha" Metadata) in
    let target = Filename.concat dir metadata in
    Out_channel.with_open_bin pending (fun channel -> output_string channel "{}");
    let after_listing () = Unix.rename pending target in
    match Keeper_meta_store.For_testing.retained_keepers_after_listing ~after_listing config with
    | Error detail -> fail detail
    | Ok inventory ->
      check bool "writer committed the file" true (Sys.file_exists target);
      check (list string) "the remaining Keeper is listed" [ "alpha" ] inventory.Keeper_meta_store.names;
      check (list string) "a refusal is not lost" [ refused ]
        (List.map (fun row -> row.Keeper_meta_store.refused_name) inventory.Keeper_meta_store.refused))

let test_store_replaced_during_listing () =
  with_listed_store (fun config dir ->
    let after_listing () =
      Unix.rename dir (dir ^ ".previous");
      Unix.mkdir dir 0o700
    in
    let result =
      Keeper_meta_store.For_testing.retained_keepers_after_listing ~after_listing config
    in
    check bool "a new store cannot stand for an empty inventory" true (Result.is_error result))

let test_ordinary_names_still_pass () =
  List.iter
    (fun name -> check bool name true (Keeper_config.validate_name name))
    [ "masc-pro-builder"; "tool-usage"; "tool_usage_2"; "trajectories" ]

let test_non_portable_names_keep_their_message () =
  check bool "slash refused" false (Keeper_config.validate_name "a/b");
  check bool "grammar message kept" false
    (contains ~sub:"runtime store" (Keeper_config.invalid_name_error "a/b"))

let test_max_length_matches_typed_name () =
  let max_name = String.make Keeper_id.Keeper_name.max_length 'k' in
  let overlong_name = String.make (Keeper_id.Keeper_name.max_length + 1) 'k' in
  check bool "the longest name is accepted by validate_name" true
    (Keeper_config.validate_name max_name);
  check bool "the longest name is accepted by Keeper_name.of_string" true
    (Result.is_ok (Keeper_id.Keeper_name.of_string max_name));
  check bool "a longer name is refused by validate_name" false
    (Keeper_config.validate_name overlong_name);
  check bool "a longer name is refused by Keeper_name.of_string" true
    (Result.is_error (Keeper_id.Keeper_name.of_string overlong_name))

let () =
  run "keeper_name_reserves_store_dirs"
    [ ( "name"
      , [ test_case "store directory names are not keeper names" `Quick
            test_store_directory_names_are_not_keeper_names
        ; test_case "the typed name agrees" `Quick test_typed_name_agrees
        ; test_case "a folder beside the Keepers is not a Keeper name" `Quick
            test_a_folder_beside_the_keepers_is_not_a_keeper_name
        ; test_case "a file of another Keeper is not a Keeper name" `Quick
            test_a_file_of_another_keeper_is_not_a_keeper_name
        ; test_case "case is ignored" `Quick test_case_is_ignored
        ; test_case "retained listing passes over store directories" `Quick
            test_retained_listing_passes_over_store_directories
        ; test_case "a writer renames a file after listing" `Quick test_child_renamed_during_listing
        ; test_case "the store is replaced after listing" `Quick test_store_replaced_during_listing
        ; test_case "ordinary names still pass" `Quick test_ordinary_names_still_pass
        ; test_case "non-portable names keep their message" `Quick
            test_non_portable_names_keep_their_message
        ; test_case "max length matches typed name" `Quick
            test_max_length_matches_typed_name
        ] ) ]
