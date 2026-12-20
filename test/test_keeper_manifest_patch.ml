open Alcotest

module Patch = Masc.Keeper_manifest_patch
module Toml = Keeper_toml_loader

let require = function Ok value -> value | Error reason -> fail reason

let edited source patch =
  Toml.edit_keeper_fields_in_content source (Patch.edits patch) |> require
;;

let test_resolve_group () =
  let open Patch in
  List.iter (fun created ->
    List.iter (fun profile_group ->
      List.iter (fun (group, expected) ->
        let patch = for_manifest ~created ~profile_group { empty with group } in
        check (option string) "the lock checks the selected group" expected
          (group_to_check patch);
        let original = if created then "[keeper]\n" else "[keeper]\ngroup = \"previous\"\n" in
        let actual = Toml.parse_toml (edited original patch) |> require in
        let retained = match group with
          | Keep when not created -> Some "previous"
          | Keep | Clear | Store _ -> expected
        in
        check (option string) "what a subsequent scan reads" retained
          (Toml.toml_string_opt actual "keeper.group"))
        [ Keep, (if created then profile_group else None)
        ; Clear, None
        ; Store "requested", Some "requested" ])
      [ None; Some "profile" ])
    [false; true]
;;

let test_keep_clear_and_store () =
  let open Patch in
  let source =
    "[keeper]\nname = \"fixture\" # retain\nmax_context_override = 2048\n"
    ^ "[keeper.tools]\nmasc_enabled = true\nnative = \"none\"\n"
    ^ "[keeper.skills]\nnames = [\"old\"]\n"
  in
  check string "omission preserves bytes" source (edited source empty);
  let changed = { empty with max_context_override = Clear
                           ; masc_tools_enabled = Store false
                           ; skill_names = Store [] } in
  let result = edited source changed in
  let doc = Toml.parse_toml result |> require in
  check (option bool) "false is a stored value" (Some false)
    (Toml.toml_bool_opt doc "keeper.tools.masc_enabled");
  check bool "an empty array is a stored field" true (List.mem_assoc "keeper.skills.names" doc);
  check (list string) "the previous list is gone" [] (Toml.toml_string_list doc "keeper.skills.names");
  check bool "the override is removed" false (List.mem_assoc "keeper.max_context_override" doc);
  check (option string) "a sibling kept its original value" (Some "none")
    (Toml.toml_string_opt doc "keeper.tools.native");
  check string "reapplying a patch is stable" result (edited result changed);
  let clear = { empty with masc_tools_enabled = Clear; skill_names = Clear } in
  let cleared = Toml.parse_toml (edited result clear) |> require in
  List.iter (fun key -> check bool key false (List.mem_assoc key cleared))
    [ "keeper.tools.masc_enabled"; "keeper.skills.names" ]
;;

let test_metadata_and_toml_agree () =
  let open Patch in
  List.iter (fun initial ->
    let source = match initial with
      | None -> "[keeper]\n"
      | Some value -> Printf.sprintf "[keeper]\n[keeper.tools]\nmasc_enabled = %b\n" value
    in
    List.iter (fun change ->
      let patch = { empty with masc_tools_enabled = change } in
      let doc = Toml.parse_toml (edited source patch) |> require in
      check (option bool) "stored value and metadata agree" (apply change initial)
        (Toml.toml_bool_opt doc "keeper.tools.masc_enabled"))
      [ Keep; Clear; Store false; Store true ])
    [ None; Some false; Some true ]
;;

let test_staged_update_matches_repair () =
  let path = Filename.temp_file "keeper-manifest-patch" ".toml" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  let original =
    "[keeper]\nname = \"probe\"\ngroup = \"old\"\n[keeper.tools]\nmasc_enabled = true # retained\n"
  in
  Out_channel.with_open_bin path (fun ch -> output_string ch original);
  let patch =
    Patch.{ empty with group = Clear; masc_tools_enabled = Store false
                     ; skill_names = Store ["code"; "review"] }
  in
  let expected = edited original patch in
  (match Toml.edit_keeper_toml_fields_strict_staged ~path (Patch.edits patch) with
   | Ok () -> ()
   | Error cause -> fail (Fs_compat.atomic_replace_failure_to_string cause));
  let saved = In_channel.with_open_bin path In_channel.input_all in
  check string "preflight bytes match the staged file" expected saved;
  let doc = Toml.parse_toml saved |> require in
  check bool "the old group was removed" false (List.mem_assoc "keeper.group" doc);
  check (list string) "the requested skills were stored" ["code"; "review"]
    (Toml.toml_string_list doc "keeper.skills.names");
  check (option bool) "tools remain explicitly disabled" (Some false)
    (Toml.toml_bool_opt doc "keeper.tools.masc_enabled")
;;

let () =
  run "Keeper manifest patch"
    [ "round trip",
      [ test_case "group admission and persisted value" `Quick test_resolve_group
      ; test_case "keep, clear, false and empty lists" `Quick test_keep_clear_and_store
      ; test_case "staged bytes match repair" `Quick test_staged_update_matches_repair
      ; test_case "metadata agrees with TOML" `Quick test_metadata_and_toml_agree
      ]
    ]
