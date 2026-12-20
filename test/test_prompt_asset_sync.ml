(** Tests for [Managed_asset_sync] (#20929) — converging the runtime prompt
    markdown and tool definition dirs onto binary-embedded assets. *)

open Alcotest
module Managed_asset_sync = Masc.Managed_asset_sync

(* The runtime manifest a previous sync would have left behind. No embedded
   fixture carries one: the embedded tree is the managed set (#31283). *)
let manifest ?(schema = "masc.prompt-managed-assets.v1") paths =
  Yojson.Safe.to_string
    (`Assoc
       [ "schema", `String schema
       ; "paths", `List (List.map (fun path -> `String path) paths)
       ; "sha256", `Assoc []
       ])
;;

let embedded =
  [
    ( "prompts/keeper.example.md"
    , "---\ndescription: example\n---\nbody v2\n" )
  ; ( "prompts/behavior/contract.md"
    , "---\ndescription: contract\n---\nrules\n" )
  ; "runtime.toml", "[runtime]\n"
  ]

let read_embedded rel = List.assoc_opt rel embedded
let embedded_files = List.map fst embedded

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter
      (fun entry -> remove_tree (Filename.concat path entry))
      (Sys.readdir path);
    Unix.rmdir path
  | _ -> Sys.remove path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let with_temp_prompts_dir f =
  let dir = Filename.temp_dir "prompt-asset-sync" "test" in
  Fun.protect
    ~finally:(fun () ->
      (* best-effort cleanup; leftover temp dirs are harmless *)
      try remove_tree dir with
      | Sys_error _ | Unix.Unix_error _ -> ())
    (fun () -> f dir)

let read_file path = In_channel.with_open_text path In_channel.input_all

let write_runtime_manifest dir paths =
  Out_channel.with_open_text (Filename.concat dir "managed-assets.json") (fun oc ->
      Out_channel.output_string oc (manifest paths))

let sync ~prompts_dir =
  Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer ~read:read_embedded
    ~files:embedded_files ~dest_dir:prompts_dir ()

let test_copies_missing_and_scopes_to_prompts () =
  with_temp_prompts_dir (fun dir ->
      let result = sync ~prompts_dir:dir in
      check (list string) "copied"
        [ "prompts/behavior/contract.md"; "prompts/keeper.example.md" ]
        (List.sort compare result.Managed_asset_sync.copied);
      check (list string) "overwritten" [] result.Managed_asset_sync.overwritten;
      check (list string) "removed" [] result.Managed_asset_sync.removed;
      check int "failed" 0 (List.length result.Managed_asset_sync.failed);
      check string "subdir content" "---\ndescription: contract\n---\nrules\n"
        (read_file (Filename.concat dir "behavior/contract.md"));
      check bool "non-prompts asset not written" false
        (Sys.file_exists (Filename.concat dir "runtime.toml")))

let test_second_run_is_noop () =
  with_temp_prompts_dir (fun dir ->
      let (_ : Managed_asset_sync.sync_result) = sync ~prompts_dir:dir in
      let again = sync ~prompts_dir:dir in
      check (list string) "copied" [] again.Managed_asset_sync.copied;
      check (list string) "overwritten" [] again.Managed_asset_sync.overwritten)

(* The previous binary shipped v1 and this pass wrote it; the file still
   holds exactly those bytes, so it is the distribution's stale copy. *)
let test_overwrites_stale_copy () =
  with_temp_prompts_dir (fun dir ->
      let v1 rel =
        if String.equal rel "prompts/keeper.example.md"
        then Some "---\ndescription: example\n---\nbody v1\n"
        else read_embedded rel
      in
      let (_ : Managed_asset_sync.sync_result) =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts
          ~edit_layer:Managed_asset_sync.No_edit_layer ~read:v1
          ~files:embedded_files ~dest_dir:dir ()
      in
      let stale = Filename.concat dir "keeper.example.md" in
      let result = sync ~prompts_dir:dir in
      check (list string) "overwritten" [ "prompts/keeper.example.md" ]
        result.Managed_asset_sync.overwritten;
      check int "not an operator edit" 0
        (List.length result.Managed_asset_sync.operator_edits);
      check (list string) "copied" [] result.Managed_asset_sync.copied;
      check string "converged content"
        "---\ndescription: example\n---\nbody v2\n" (read_file stale))

let mentions ~line needle =
  let nl = String.length needle and hl = String.length line in
  let rec scan i = i + nl <= hl && (String.sub line i nl = needle || scan (i + 1)) in
  scan 0

(* A prompt file the operator wrote into the runtime directory was in no
   manifest, so it is not the distribution's to remove. It survives the
   first pass (no manifest yet), a pass with a manifest that lists only the
   managed files, and a pass on which a managed asset retires beside it. *)
let test_an_operator_file_survives_every_pass () =
  with_temp_prompts_dir (fun dir ->
      let extra = Filename.concat dir "operator.custom.md" in
      Out_channel.with_open_text extra (fun oc ->
          Out_channel.output_string oc "local-only\n");
      let first = sync ~prompts_dir:dir in
      check (list string) "first pass removes nothing" [] first.Managed_asset_sync.removed;
      check bool "first pass leaves it" true (Sys.file_exists extra);
      let second = sync ~prompts_dir:dir in
      check (list string) "a pass with a manifest removes nothing" []
        second.Managed_asset_sync.removed;
      check bool "no log line for a file that stayed" true
        (Option.is_none (Managed_asset_sync.removed_line ~label:"prompt" second));
      let retired = Filename.concat dir "keeper.retired.md" in
      Out_channel.with_open_text retired (fun oc ->
          Out_channel.output_string oc "distribution copy\n");
      write_runtime_manifest dir
        [ "keeper.example.md"; "behavior/contract.md"; "keeper.retired.md" ];
      let third = sync ~prompts_dir:dir in
      check (list string) "only the retired asset goes" [ "prompts/keeper.retired.md" ]
        third.Managed_asset_sync.removed;
      check bool "the operator's file is still there" true (Sys.file_exists extra);
      check string "with its content" "local-only\n" (read_file extra))

(* The boot log is the only place a retirement is announced. That log
   reads [removed], so the two are checked together: asserting on the
   filesystem alone passes just as well when [removed] comes back empty and
   the operator is told nothing. *)
let test_a_retired_asset_reaches_the_log_line () =
  with_temp_prompts_dir (fun dir ->
      let retired = Filename.concat dir "keeper.retired.md" in
      Out_channel.with_open_text retired (fun oc ->
          Out_channel.output_string oc "distribution copy\n");
      write_runtime_manifest dir
        [ "keeper.example.md"; "behavior/contract.md"; "keeper.retired.md" ];
      let result = sync ~prompts_dir:dir in
      check (list string) "removed names the retired asset"
        [ "prompts/keeper.retired.md" ] result.Managed_asset_sync.removed;
      match Managed_asset_sync.removed_line ~label:"prompt" result with
      | None -> failf "a deleted file produced no log line"
      | Some line ->
          check bool "the line names the file" true (mentions ~line "keeper.retired.md");
          check bool "and says why it went" true (mentions ~line "no longer embedded"))

(* A manifest another domain wrote, or one that does not read, owns
   nothing here: the pass copies and overwrites as usual, deletes nothing,
   and says what was wrong with the manifest. *)
let test_a_foreign_or_broken_manifest_retires_nothing () =
  List.iter
    (fun (name, content, expected_reason) ->
      with_temp_prompts_dir (fun dir ->
          let stray = Filename.concat dir "keeper.stray.md" in
          Out_channel.with_open_text stray (fun oc ->
              Out_channel.output_string oc "whatever was here\n");
          Out_channel.with_open_text (Filename.concat dir "managed-assets.json")
            (fun oc -> Out_channel.output_string oc content);
          let result = sync ~prompts_dir:dir in
          check (list string) (name ^ ": removed") [] result.Managed_asset_sync.removed;
          check bool (name ^ ": the stray file stays") true (Sys.file_exists stray);
          check (list string) (name ^ ": managed assets still copied")
            [ "prompts/behavior/contract.md"; "prompts/keeper.example.md" ]
            (List.sort compare result.Managed_asset_sync.copied);
          (match
             List.filter
               (fun (rel, _) -> String.equal rel "prompts/managed-assets.json")
               result.Managed_asset_sync.failed
           with
           | [ (_, reason) ] ->
             check bool (name ^ ": the report says what was wrong") true
               (mentions ~line:reason expected_reason)
           | reports ->
             failf "%s: expected one manifest report, found %d" name (List.length reports));
          (* The evidence stays: a rewrite would make the next boot read
             clean and the report would have shown once. *)
          check string (name ^ ": the manifest is left as it was") content
            (read_file (Filename.concat dir "managed-assets.json"))))
    [ ( "tool-domain manifest"
      , manifest ~schema:"masc.tool-managed-assets.v1" [ "keeper.stray.md" ]
      , "is not" )
    ; "not JSON", "{ this is not json", "not JSON"
    ; "no paths", {|{"schema":"masc.prompt-managed-assets.v1"}|}, "lacks"
    ; "unsafe path", manifest [ "../keeper.stray.md" ], "unsafe path"
    ]

(* A manifest that exists and cannot be read is the same case with a
   different cause: reported, nothing retired, and the file untouched. This
   used to escape as Sys_error and end the boot. Root reads any file, so
   the case is skipped there rather than reported as passing. *)
let test_an_unreadable_manifest_retires_nothing () =
  if Unix.geteuid () = 0 then ()
  else
    with_temp_prompts_dir (fun dir ->
        let stray = Filename.concat dir "keeper.stray.md" in
        Out_channel.with_open_text stray (fun oc ->
            Out_channel.output_string oc "whatever was here\n");
        let manifest_file = Filename.concat dir "managed-assets.json" in
        write_runtime_manifest dir [ "keeper.stray.md" ];
        Unix.chmod manifest_file 0o000;
        Fun.protect
          ~finally:(fun () -> try Unix.chmod manifest_file 0o600 with Unix.Unix_error _ -> ())
          (fun () ->
            let result = sync ~prompts_dir:dir in
            check (list string) "removed" [] result.Managed_asset_sync.removed;
            check bool "the stray file stays" true (Sys.file_exists stray);
            match result.Managed_asset_sync.failed with
            | [ ("prompts/managed-assets.json", reason) ] ->
              check bool "the report names the read failure" true
                (mentions ~line:reason "unreadable")
            | failed ->
              failf "expected the manifest report alone, found %d" (List.length failed)))

(* An embedded tree with nothing under prompts/ is the crunch-lost-the-tree
   state. Every domain ships assets, so the sync refuses to project the
   emptiness: fail closed, delete nothing. *)
let test_empty_embedded_set_fails_closed () =
  with_temp_prompts_dir (fun dir ->
      let existing = Filename.concat dir "keeper.existing.md" in
      Out_channel.with_open_text existing (fun oc ->
          Out_channel.output_string oc "must survive a lost embedded tree\n");
      let result =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun (_ : string) -> None)
          ~files:[ "runtime.toml"; "tools/masc_board_vote.toml" ]
          ~dest_dir:dir
          ()
      in
      check (list string) "removed" [] result.Managed_asset_sync.removed;
      check bool "runtime tree preserved" true (Sys.file_exists existing);
      check bool "empty set failure visible" true
        (List.exists
           (fun (rel, msg) ->
             String.equal rel "prompts/"
             && String.equal msg
                  "embedded prompt asset set is empty; refusing to project an empty tree")
           result.Managed_asset_sync.failed))

let test_unsafe_embedded_paths_preserve_runtime_tree () =
  List.iter
    (fun unsafe_path ->
      with_temp_prompts_dir (fun dir ->
        let existing = Filename.concat dir "keeper.existing.md" in
        Out_channel.with_open_text existing (fun oc ->
          Out_channel.output_string oc "existing runtime content\n");
        write_runtime_manifest dir [ "keeper.existing.md" ];
        let manifest_path = Filename.concat dir "managed-assets.json" in
        let before_manifest = read_file manifest_path in
        let read_called = ref false in
        let result =
          Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer
            ~read:(fun _ -> read_called := true; Some "new embedded content\n")
            ~files:[ "prompts/new.md"; "prompts/" ^ unsafe_path ]
            ~dest_dir:dir ()
        in
        check (list string) "nothing copied" [] result.Managed_asset_sync.copied;
        check (list string) "nothing overwritten" [] result.Managed_asset_sync.overwritten;
        check (list string) "nothing removed" [] result.Managed_asset_sync.removed;
        check (list (pair string string)) "unsafe path is reported"
          [ "prompts/" ^ unsafe_path, "unsafe embedded prompt asset path" ]
          result.Managed_asset_sync.failed;
        check bool "no embedded reads before complete path validation" false !read_called;
        check bool "existing asset remains" true (Sys.file_exists existing);
        check string "existing content is unchanged" "existing runtime content\n"
          (read_file existing);
        check string "runtime manifest is unchanged" before_manifest
          (read_file manifest_path);
        check bool "valid preceding asset is not written" false
          (Sys.file_exists (Filename.concat dir "new.md"))))
    [ "../outside.md"; "/absolute.md"; "nested/../outside.md"; "."; "nested//file.md"; "" ]

let test_removed_managed_file_is_deleted () =
  with_temp_prompts_dir (fun dir ->
      let removed = Filename.concat dir "keeper.removed.md" in
      Out_channel.with_open_text removed (fun oc ->
          Out_channel.output_string oc "distribution copy\n");
      write_runtime_manifest dir
        [ "keeper.example.md"; "behavior/contract.md"; "keeper.removed.md" ];
      let result = sync ~prompts_dir:dir in
      check (list string) "removed" [ "prompts/keeper.removed.md" ]
        result.Managed_asset_sync.removed;
      check bool "removed asset absent" false (Sys.file_exists removed))

let test_current_managed_leaf_symlink_is_replaced_without_following () =
  with_temp_prompts_dir (fun dir ->
      let outside = Filename.temp_file "prompt-asset-sync-outside" ".md" in
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove outside with
          | Sys_error _ -> ())
        (fun () ->
          Out_channel.with_open_text outside (fun oc ->
              Out_channel.output_string oc "outside must survive\n");
          let current = Filename.concat dir "keeper.example.md" in
          Unix.symlink outside current;
          let result = sync ~prompts_dir:dir in
          check (list string) "symlink replaced"
            [ "prompts/keeper.example.md" ]
            result.Managed_asset_sync.overwritten;
          check bool "replacement is a regular file" true
            ((Unix.lstat current).Unix.st_kind = Unix.S_REG);
          check string "embedded content installed"
            "---\ndescription: example\n---\nbody v2\n"
            (read_file current);
          check string "outside content unchanged" "outside must survive\n"
            (read_file outside)))

let test_removed_managed_leaf_symlink_is_deleted_without_following () =
  with_temp_prompts_dir (fun dir ->
      let outside = Filename.temp_file "prompt-asset-sync-outside" ".md" in
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove outside with
          | Sys_error _ -> ())
        (fun () ->
          Out_channel.with_open_text outside (fun oc ->
              Out_channel.output_string oc "outside must survive\n");
          let removed = Filename.concat dir "keeper.removed.md" in
          Unix.symlink outside removed;
          write_runtime_manifest dir
            [ "keeper.example.md"; "behavior/contract.md"; "keeper.removed.md" ];
          let result = sync ~prompts_dir:dir in
          check (list string) "managed symlink removed"
            [ "prompts/keeper.removed.md" ]
            result.Managed_asset_sync.removed;
          check bool "removed link absent" false (Sys.file_exists removed);
          check string "outside content unchanged" "outside must survive\n"
            (read_file outside)))

let test_symlink_ancestor_cannot_escape_prompt_root () =
  with_temp_prompts_dir (fun dir ->
      let outside = Filename.temp_dir "prompt-asset-sync-outside" "test" in
      Fun.protect
        ~finally:(fun () ->
          try remove_tree outside with
          | Sys_error _ | Unix.Unix_error _ -> ())
        (fun () ->
          let outside_old = Filename.concat outside "old.md" in
          Out_channel.with_open_text outside_old (fun oc ->
              Out_channel.output_string oc "outside must survive\n");
          let link = Filename.concat dir "link" in
          Unix.symlink outside link;
          let assets = [ "prompts/link/current.md", "current embedded body\n" ] in
          write_runtime_manifest dir [ "link/current.md"; "link/old.md" ];
          let result =
            Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer
              ~read:(fun rel -> List.assoc_opt rel assets)
              ~files:(List.map fst assets)
              ~dest_dir:dir
              ()
          in
          (* The link is the operator's: no manifest placed it, so the sync
             neither follows it nor removes it. The managed asset under it
             cannot be written without crossing the link, and that is
             reported rather than done. *)
          check (list string) "nothing removed" [] result.Managed_asset_sync.removed;
          check bool "the link stays" true
            ((Unix.lstat link).Unix.st_kind = Unix.S_LNK);
          check bool "outside managed file survives" true
            (Sys.file_exists outside_old);
          check string "outside content unchanged" "outside must survive\n"
            (read_file outside_old);
          check bool "nothing written through the link" false
            (Sys.file_exists (Filename.concat outside "current.md"));
          check (list string) "the asset behind the link is reported, not written"
            [ "prompts/link/current.md" ]
            (List.map fst result.Managed_asset_sync.failed)))

let test_unreadable_embedded_entry_is_failed () =
  with_temp_prompts_dir (fun dir ->
      let result =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun (_ : string) -> None)
          ~files:[ "prompts/ghost.md" ]
          ~dest_dir:dir ()
      in
      check int "failed count" 1 (List.length result.Managed_asset_sync.failed);
      match result.Managed_asset_sync.failed with
      | [ (rel, _) ] -> check string "failed entry" "prompts/ghost.md" rel
      | _ -> fail "expected exactly one failure")

let test_binary_prompt_assets_sync_without_failure () =
  with_temp_prompts_dir (fun dir ->
      let result =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:Embedded_config.read
          ~files:Embedded_config.file_list
          ~dest_dir:dir
          ()
      in
      check (list (pair string string)) "every embedded prompt asset synced" []
        result.Managed_asset_sync.failed)

(* ── Tools domain ─────────────────────────────────────────────────────── *)

let tools_embedded =
  [ ( "tools/masc_board_vote.toml"
    , "name = \"masc_board_vote\"\ndescription = \"Vote.\"\n" )
  ; ( "prompts/keeper.example.md"
    , "---\ndescription: example\n---\nbody v2\n" )
  ]

let test_tools_domain_scopes_to_tools () =
  with_temp_prompts_dir (fun dir ->
      let result =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Tools ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun rel -> List.assoc_opt rel tools_embedded)
          ~files:(List.map fst tools_embedded)
          ~dest_dir:dir
          ()
      in
      check (list string) "copied" [ "tools/masc_board_vote.toml" ]
        result.Managed_asset_sync.copied;
      check int "failed" 0 (List.length result.Managed_asset_sync.failed);
      check string "tool definition content"
        "name = \"masc_board_vote\"\ndescription = \"Vote.\"\n"
        (read_file (Filename.concat dir "masc_board_vote.toml"));
      check bool "prompt asset not written" false
        (Sys.file_exists (Filename.concat dir "keeper.example.md")))

(* The runtime manifest is a projection of the embedded set. No source file
   declares that set any more (#31283: the hand-written copy drifted from the
   tree five releases running), so the only way the runtime file can be
   wrong is for the sync to have written something other than what it
   embedded. This reads it back and pins it to the fixture, then drops one
   embedded asset and checks that exactly that file and that line go. *)
let runtime_manifest dir =
  match Yojson.Safe.from_file (Filename.concat dir "managed-assets.json") with
  | `Assoc fields ->
    (match
       ( List.assoc_opt "managed_by" fields
       , List.assoc_opt "schema" fields
       , List.assoc_opt "paths" fields )
     with
     | Some (`String managed_by), Some (`String schema), Some (`List paths) ->
       ( managed_by
       , schema
       , List.map
           (function
             | `String path -> path
             | _ -> failwith "runtime manifest path is not a string")
           paths )
     | _ -> failwith "runtime manifest is missing managed_by, schema, or paths")
  | _ -> failwith "runtime manifest is not a JSON object"

let test_runtime_manifest_projects_the_embedded_set () =
  with_temp_prompts_dir (fun dir ->
      let three =
        [ "tools/masc_alpha.toml", "name = \"masc_alpha\"\n"
        ; "tools/masc_beta.toml", "name = \"masc_beta\"\n"
        ; "tools/masc_gamma.toml", "name = \"masc_gamma\"\n"
        ; "prompts/keeper.example.md", "not a tool\n"
        ]
      in
      let run assets =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Tools ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun rel -> List.assoc_opt rel assets)
          ~files:(List.map fst assets)
          ~dest_dir:dir
          ()
      in
      let first = run three in
      check int "failed" 0 (List.length first.Managed_asset_sync.failed);
      let managed_by, schema, paths = runtime_manifest dir in
      check string "managed_by" "MASC" managed_by;
      check string "schema" "masc.tool-managed-assets.v1" schema;
      check (list string) "paths are exactly the embedded tool files"
        [ "masc_alpha.toml"; "masc_beta.toml"; "masc_gamma.toml" ]
        paths;
      let without_beta =
        List.filter (fun (rel, _) -> not (String.equal rel "tools/masc_beta.toml")) three
      in
      let second = run without_beta in
      check (list string) "the dropped asset is removed"
        [ "tools/masc_beta.toml" ] second.Managed_asset_sync.removed;
      check int "nothing else failed" 0 (List.length second.Managed_asset_sync.failed);
      check bool "the others survive" true
        (Sys.file_exists (Filename.concat dir "masc_alpha.toml")
        && Sys.file_exists (Filename.concat dir "masc_gamma.toml"));
      let _, _, paths = runtime_manifest dir in
      check (list string) "the manifest shrank with the set"
        [ "masc_alpha.toml"; "masc_gamma.toml" ]
        paths)

let test_binary_tool_assets_sync_without_failure () =
  with_temp_prompts_dir (fun dir ->
      let result =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Tools ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:Embedded_config.read
          ~files:Embedded_config.file_list
          ~dest_dir:dir
          ()
      in
      check (list (pair string string)) "every embedded tool asset synced" []
        result.Managed_asset_sync.failed)

let outcome_testable =
  testable
    (fun ppf (outcome : Managed_asset_sync.operator_edit_outcome) ->
      Format.pp_print_string ppf
        (match outcome with
         | Managed_asset_sync.Promoted_to_override { key } -> "promoted " ^ key
         | Managed_asset_sync.Promoted_reset_failed { key; reason = _ } ->
           "promoted, reset failed " ^ key
         | Managed_asset_sync.Preserved_override_exists { key; preserved_at } ->
           Printf.sprintf "preserved at %s, override exists %s" preserved_at key
         | Managed_asset_sync.Preserved_not_promotable { reason; preserved_at } ->
           Printf.sprintf "preserved at %s: %s" preserved_at reason
         | Managed_asset_sync.Preserved_retired { preserved_at } ->
           Printf.sprintf "retired, preserved at %s" preserved_at
         | Managed_asset_sync.Discarded -> "discarded"))
    ( = )

let edits result =
  List.map
    (fun { Managed_asset_sync.path; outcome } -> path, outcome)
    result.Managed_asset_sync.operator_edits

let write_file path content =
  Out_channel.with_open_text path (fun oc -> Out_channel.output_string oc content)

let prompt_embedded =
  [ ( "prompts/curator.md"
    , "---\ndescription: curator\ntemplate_variables: [memory]\n---\nKeep what \
       matters in {{memory}}.\n" )
  ]

let grouped_embedded =
  ( "prompts/grouped.md"
  , "---\ndescription: grouped\n---\n### one\nFirst slot.\n\n### two\nSecond slot.\n" )

let with_workspace f =
  with_temp_prompts_dir (fun base ->
      let prompts = Filename.concat base "prompts" in
      Unix.mkdir prompts 0o700;
      f ~base ~prompts)

let prompt_sync_with ~assets ~base ~prompts =
  Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts
    ~edit_layer:
      (Managed_asset_sync.Prompt_overrides
         (Prompt_registry.promote_file_edit ~base_path:base))
    ~read:(fun rel -> List.assoc_opt rel assets)
    ~files:(List.map fst assets)
    ~dest_dir:prompts ()

let prompt_sync ~base ~prompts =
  prompt_sync_with ~assets:(grouped_embedded :: prompt_embedded) ~base ~prompts

let edited_curator = "---\ndescription: curator\ntemplate_variables: [memory]\n---\nKeep \
                      only decisions from {{memory}}.\n"

let overrides_path base = Filename.concat (Filename.concat base ".masc") "prompt_overrides.json"

(* The live case: an operator changed a prompt's behaviour by editing its
   runtime file. The edit becomes the prompt's override, the file goes back
   to the distribution copy, and the registry serves the edited text. *)
let test_edited_prompt_becomes_its_override () =
  with_workspace (fun ~base ~prompts ->
      let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
      let file = Filename.concat prompts "curator.md" in
      write_file file edited_curator;
      let result = prompt_sync ~base ~prompts in
      check (list (pair string outcome_testable)) "the edit is promoted"
        [ "prompts/curator.md", Managed_asset_sync.Promoted_to_override { key = "curator" } ]
        (edits result);
      check (list string) "not counted as a stale overwrite" []
        result.Managed_asset_sync.overwritten;
      check string "the file is the distribution copy again"
        (List.assoc "prompts/curator.md" prompt_embedded) (read_file file);
      (match Prompt_override_persistence.load ~path:(overrides_path base) with
       | Ok [ entry ] ->
         check string "saved key" "curator" entry.Prompt_override_persistence.key;
         check string "saved text" "Keep only decisions from {{memory}}."
           entry.Prompt_override_persistence.value
       | Ok entries -> failf "expected one saved override, found %d" (List.length entries)
       | Error error ->
         failf "override file: %s" (Prompt_override_persistence.error_to_string error));
      Prompt_registry.clear ();
      Fun.protect ~finally:Prompt_registry.clear (fun () ->
          Prompt_registry.set_markdown_dir prompts;
          Prompt_registry.restore_overrides base;
          check string "the registry serves the edited text"
            "Keep only decisions from {{memory}}."
            (Prompt_registry.get_prompt "curator"));
      let again = prompt_sync ~base ~prompts in
      check int "the next pass finds nothing edited" 0
        (List.length again.Managed_asset_sync.operator_edits))

(* The files a pass wrote beside the managed ones to keep an edit. *)
let preserved_files prompts =
  Sys.readdir prompts |> Array.to_list
  |> List.filter (fun name -> mentions ~line:name ".operator-edit-")
  |> List.sort compare

let preserved_name file content =
  Printf.sprintf "%s.operator-edit-%s" file
    (String.sub Agent_core_sha256.(digest_string content |> to_hex) 0 8)

let curator_v3 =
  "---\ndescription: curator\ntemplate_variables: [memory]\n---\nKeep the newest \
   wording for {{memory}}.\n"

let grouped_v3 =
  "---\ndescription: grouped\n---\n### one\nFirst slot, newer.\n\n### two\nSecond slot.\n"

(* A release after the edit ships a new distribution copy: the pass
   installs it, since the file holds what the previous pass wrote, and the
   preserved edit is still there, neither retired nor read as a prompt. *)
let check_next_release_installs ~name ~base ~prompts ~file ~preserved =
  let assets =
    List.map
      (fun (rel, content) ->
        if String.equal rel "prompts/curator.md" then rel, curator_v3
        else if String.equal rel "prompts/grouped.md" then rel, grouped_v3
        else rel, content)
      (grouped_embedded :: prompt_embedded)
  in
  let result = prompt_sync_with ~assets ~base ~prompts in
  check int (name ^ ": next release: no operator edit") 0
    (List.length result.Managed_asset_sync.operator_edits);
  check (list string) (name ^ ": next release: nothing retired") []
    result.Managed_asset_sync.removed;
  check string (name ^ ": next release: the new copy is installed")
    (List.assoc ("prompts/" ^ file) assets)
    (read_file (Filename.concat prompts file));
  check (list string) (name ^ ": next release: the preserved edit stays") [ preserved ]
    (preserved_files prompts);
  Prompt_registry.clear ();
  Fun.protect ~finally:Prompt_registry.clear (fun () ->
      Prompt_registry.set_markdown_dir prompts;
      let keys =
        List.filter_map
          (function
            | `Assoc fields ->
              (match List.assoc_opt "key" fields with
               | Some (`String key) -> Some key
               | Some _ | None -> None)
            | _ -> None)
          (Prompt_registry.list_prompts ())
      in
      check bool (name ^ ": the registry reads the managed prompt") true
        (List.mem "curator" keys);
      check bool (name ^ ": and no preserved edit as a prompt") false
        (List.exists (fun key -> mentions ~line:key "operator-edit") keys))

(* The operator already saved an override for the key, and it stays in
   force. The edit is kept beside the file, the file goes back to the
   distribution copy, and a later release still reaches it. *)
let test_edited_prompt_with_an_override_is_preserved () =
  with_workspace (fun ~base ~prompts ->
      let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
      Unix.mkdir (Filename.concat base ".masc") 0o700;
      let saved =
        Prompt_override_persistence.
          { key = "curator"
          ; value = "Saved earlier from {{memory}}."
          ; authored_against = "0"
          ; template_variables = [ "memory" ]
          }
      in
      (match Prompt_override_persistence.save ~path:(overrides_path base) [ saved ] with
       | Ok () -> ()
       | Error error -> failf "%s" (Prompt_override_persistence.error_to_string error));
      let file = Filename.concat prompts "curator.md" in
      let preserved = preserved_name "curator.md" edited_curator in
      (* The second pass meets the same edit again, and the copy already
         beside the file is left as it is. *)
      List.iter
        (fun pass ->
          write_file file edited_curator;
          let result = prompt_sync ~base ~prompts in
          check (list (pair string outcome_testable)) (pass ^ ": the edit is preserved")
            [ ( "prompts/curator.md"
              , Managed_asset_sync.Preserved_override_exists
                  { key = "curator"; preserved_at = Filename.concat prompts preserved } )
            ]
            (edits result);
          check string (pass ^ ": the file is the distribution copy")
            (List.assoc "prompts/curator.md" prompt_embedded) (read_file file);
          check (list string) (pass ^ ": one preserved file") [ preserved ]
            (preserved_files prompts);
          check string (pass ^ ": holding the edit") edited_curator
            (read_file (Filename.concat prompts preserved)))
        [ "first pass"; "same edit again" ];
      (match Prompt_override_persistence.load ~path:(overrides_path base) with
       | Ok [ entry ] ->
         check string "the saved override is unchanged" "Saved earlier from {{memory}}."
           entry.Prompt_override_persistence.value
       | Ok _ | Error _ -> fail "the saved override changed");
      check_next_release_installs ~name:"override exists" ~base ~prompts
        ~file:"curator.md" ~preserved)

(* Tool definitions have no edit layer. The edit is overwritten, and the
   operator is told which file lost it. *)
let test_edited_tool_is_overwritten_and_reported () =
  with_temp_prompts_dir (fun dir ->
      let run () =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Tools
          ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun rel -> List.assoc_opt rel tools_embedded)
          ~files:(List.map fst tools_embedded)
          ~dest_dir:dir ()
      in
      let (_ : Managed_asset_sync.sync_result) = run () in
      let file = Filename.concat dir "masc_board_vote.toml" in
      write_file file "name = \"masc_board_vote\"\ndescription = \"Mine.\"\n";
      let result = run () in
      check (list (pair string outcome_testable)) "the edit is reported"
        [ "tools/masc_board_vote.toml", Managed_asset_sync.Discarded ]
        (edits result);
      check string "and overwritten" (List.assoc "tools/masc_board_vote.toml" tools_embedded)
        (read_file file);
      match Managed_asset_sync.operator_edit_lines ~label:"tool" result with
      | [ line ] ->
        check bool "the line names the file" true (mentions ~line "tools/masc_board_vote.toml")
      | lines -> failf "expected one line, found %d" (List.length lines))

(* #37503: tool and MCP files are renamed into place with no fsync, so a
   power loss can leave one empty or partial. The next pass has to put the
   embedded bytes back. Both torn shapes, a 0-byte file and a file of
   garbage, and both manifest states: the manifest this pass wrote (the
   torn file then differs from its recorded digest) and no manifest at all
   (the crash came before the manifest was written). *)
let torn_tools_embedded =
  [ ( "tools/masc_board_vote.toml"
    , "name = \"masc_board_vote\"\ndescription = \"Vote.\"\n" )
  ; ( "tools/masc_board_post.toml"
    , "name = \"masc_board_post\"\ndescription = \"Post.\"\n" )
  ]

let torn_tools_are_rebuilt ~drop_manifest () =
  with_temp_prompts_dir (fun dir ->
      let run () =
        Managed_asset_sync.sync ~domain:Managed_asset_sync.Tools
          ~edit_layer:Managed_asset_sync.No_edit_layer
          ~read:(fun rel -> List.assoc_opt rel torn_tools_embedded)
          ~files:(List.map fst torn_tools_embedded)
          ~dest_dir:dir ()
      in
      let (_ : Managed_asset_sync.sync_result) = run () in
      let truncated = Filename.concat dir "masc_board_vote.toml" in
      let garbage = Filename.concat dir "masc_board_post.toml" in
      write_file truncated "";
      write_file garbage "\x00\xff name = \"masc_board_po";
      if drop_manifest then Sys.remove (Filename.concat dir "managed-assets.json");
      let result = run () in
      check int "failed" 0 (List.length result.Managed_asset_sync.failed);
      check string "the 0-byte file holds the embedded copy again"
        (List.assoc "tools/masc_board_vote.toml" torn_tools_embedded)
        (read_file truncated);
      check string "the garbage file holds the embedded copy again"
        (List.assoc "tools/masc_board_post.toml" torn_tools_embedded)
        (read_file garbage))

(* The prompt domain keeps its fsync: a torn prompt can be promoted to a
   permanent override (#38741). This pins the choice per domain. *)
let test_only_tools_and_mcp_skip_the_fsync () =
  let write = testable (fun ppf -> function
      | Managed_asset_sync.Fsync_each_file -> Format.pp_print_string ppf "Fsync_each_file"
      | Managed_asset_sync.Rename_only -> Format.pp_print_string ppf "Rename_only") ( = )
  in
  check write "prompts" Managed_asset_sync.Fsync_each_file
    (Managed_asset_sync.asset_write Managed_asset_sync.Prompts);
  check write "identity" Managed_asset_sync.Fsync_each_file
    (Managed_asset_sync.asset_write Managed_asset_sync.Identity);
  check write "themes" Managed_asset_sync.Fsync_each_file
    (Managed_asset_sync.asset_write Managed_asset_sync.Themes);
  check write "tools" Managed_asset_sync.Rename_only
    (Managed_asset_sync.asset_write Managed_asset_sync.Tools);
  check write "mcp" Managed_asset_sync.Rename_only
    (Managed_asset_sync.asset_write Managed_asset_sync.Mcp);
  check write "identity-client-setup" Managed_asset_sync.Rename_only
    (Managed_asset_sync.asset_write Managed_asset_sync.Identity_client_setup)

(* A text editor saves a second draft while the first draft is being
   promoted. The callback gives us a repeatable cut between read and reset. *)
let test_second_save_during_file_promotion () =
  with_temp_prompts_dir (fun dir ->
      let module S = Managed_asset_sync in
      let path = Filename.concat dir "example.toml" in
      let run edit_layer assets =
        S.sync ~domain:S.Identity ~edit_layer ~read:(fun rel -> List.assoc_opt rel assets)
          ~files:(List.map fst assets) ~dest_dir:dir ()
      in
      let v1 = [ "identity/example.toml", "first"; "identity/old.toml", "retire later" ] in
      let v2 = [ "identity/example.toml", "second" ] in
      ignore (run S.No_edit_layer v1);
      write_file path "first local edit";
      let promote ~file:_ ~embedded:_ ~edited =
        write_file (Filename.concat dir "saved-override") edited;
        write_file path "newer local edit";
        S.Override_promoted { key = "example" }
      in
      let result = run (S.File_overrides promote) v2 in
      check string "first edit saved" "first local edit"
        (read_file (Filename.concat dir "saved-override"));
      check string "second edit remains" "newer local edit" (read_file path);
      check bool "changed file is reported" true
        (List.mem_assoc "identity/example.toml" result.failed);
      check (list string) "retirement waits" [] result.removed;
      let next = run (S.File_overrides (fun ~file:_ ~embedded:_ ~edited:_ ->
        S.Override_already_exists { key = "example" })) v2 in
      check string "second edit preserved on retry" "newer local edit"
        (read_file (Filename.concat dir (preserved_name "example.toml" "newer local edit")));
      check string "new copy installed" "second" (read_file path);
      check (list string) "retired on retry" [ "identity/old.toml" ] next.removed)
;;

let test_identity_domain_hard_cut_upgrade_and_file_overrides () =
  with_temp_prompts_dir (fun dir ->
      let v1 =
        [ "identity/figma.toml", "id = \"figma\"\nlabel = \"Figma v1\"\n"
        ; "identity/legacy.toml", "id = \"legacy\"\nlabel = \"Legacy\"\n"
        ; "identity-client-setup/google.toml", "url = \"https://console.cloud.google.com/\"\n"
        ]
      in
      let v2 =
        [ "identity/figma.toml", "id = \"figma\"\nlabel = \"Figma v2\"\n"
        ; "identity-client-setup/google.toml", "url = \"https://console.cloud.google.com/\"\n"
        ]
      in
      (* Pre-manifest stale file from an old install + operator custom provider. *)
      let figma = Filename.concat dir "figma.toml" in
      let custom = Filename.concat dir "my-corp.toml" in
      write_file figma "id = \"figma\"\nlabel = \"Stale Pre-Manifest\"\n";
      write_file custom "id = \"my-corp\"\nlabel = \"My Corp\"\n";
      let run ~assets ~edit_layer =
        Managed_asset_sync.sync
          ~domain:Managed_asset_sync.Identity
          ~edit_layer
          ~read:(fun rel -> List.assoc_opt rel assets)
          ~files:(List.map fst assets)
          ~dest_dir:dir
          ()
      in
      (* 1. Hard-cut first pass overwrites stale pre-manifest figma.toml and writes manifest. *)
      let first = run ~assets:v1 ~edit_layer:Managed_asset_sync.No_edit_layer in
      check (list (pair string string)) "first pass failed" [] first.Managed_asset_sync.failed;
      check (list string) "stale figma overwritten" [ "identity/figma.toml" ]
        first.Managed_asset_sync.overwritten;
      check (list string) "missing legacy copied" [ "identity/legacy.toml" ]
        first.Managed_asset_sync.copied;
      check string "figma converged to v1"
        (List.assoc "identity/figma.toml" v1) (read_file figma);
      check string "custom operator provider untouched"
        "id = \"my-corp\"\nlabel = \"My Corp\"\n" (read_file custom);
      let _, schema, _ = runtime_manifest dir in
      check string "identity manifest schema" "masc.identity-managed-assets.v1" schema;
      (* 2. Upgrade v1 -> v2 overwrites unmodified figma and retires legacy. *)
      let second = run ~assets:v2 ~edit_layer:Managed_asset_sync.No_edit_layer in
      check (list (pair string string)) "upgrade failed" [] second.Managed_asset_sync.failed;
      check (list string) "unmodified figma auto-updated" [ "identity/figma.toml" ]
        second.Managed_asset_sync.overwritten;
      check (list string) "retired legacy deleted" [ "identity/legacy.toml" ]
        second.Managed_asset_sync.removed;
      check string "figma holds v2" (List.assoc "identity/figma.toml" v2) (read_file figma);
      check bool "legacy removed from disk" false
        (Sys.file_exists (Filename.concat dir "legacy.toml"));
      (* 3. Operator edit after manifest is promoted via File_overrides and resets file. *)
      let promoted = ref None in
      let edit_layer =
        Managed_asset_sync.File_overrides
          (fun ~file ~embedded:_ ~edited ->
            match !promoted with
            | None ->
              promoted := Some (file, edited);
              Managed_asset_sync.Override_promoted { key = "figma" }
            | Some _ -> Managed_asset_sync.Override_already_exists { key = "figma" })
      in
      let edited_v1 = "id = \"figma\"\nlabel = \"Operator Figma\"\n" in
      write_file figma edited_v1;
      let third = run ~assets:v2 ~edit_layer in
      check (list (pair string outcome_testable)) "promoted outcome"
        [ "identity/figma.toml", Managed_asset_sync.Promoted_to_override { key = "figma" } ]
        (edits third);
      check (option (pair string string)) "promoter received edit"
        (Some ("figma.toml", edited_v1)) !promoted;
      check string "managed file reset to v2 after promotion"
        (List.assoc "identity/figma.toml" v2) (read_file figma);
      (match Managed_asset_sync.operator_edit_lines ~label:"identity" third with
       | [ line ] ->
         check bool "line names the promoted identity override" true
           (mentions ~line "saved override for identity figma")
       | lines -> failf "expected one identity edit line, got %d" (List.length lines));
      (* 4. A second edit while override already exists is preserved beside the file. *)
      let edited_v2 = "id = \"figma\"\nlabel = \"Second Edit\"\n" in
      write_file figma edited_v2;
      let fourth = run ~assets:v2 ~edit_layer in
      (match edits fourth with
       | [ "identity/figma.toml", Managed_asset_sync.Preserved_override_exists { key = "figma"; preserved_at } ] ->
         check string "second edit preserved beside file" edited_v2 (read_file preserved_at);
         check string "managed file reset to v2"
           (List.assoc "identity/figma.toml" v2) (read_file figma)
       | other -> failf "unexpected fourth edits count=%d" (List.length other)))

let test_themes_domain_hard_cut_and_preserve_edit () =
  with_temp_prompts_dir (fun dir ->
      let assets =
        [ "themes/midnight.toml", "surface_0 = \"#0B121A\"\n"
        ; "themes/dracula.toml", "surface_0 = \"#282A36\"\n"
        ; "themes/nord.toml", "surface_0 = \"#2E3440\"\n"
        ]
      in
      let dracula = Filename.concat dir "dracula.toml" in
      let nord = Filename.concat dir "nord.toml" in
      let midnight = Filename.concat dir "midnight.toml" in
      let legacy = Filename.concat dir "legacy_base16.toml" in
      let base16 = "name = \"Old\"\nlight = false\n[palette]\nbase00 = \"#000000\"\n" in
      write_file dracula base16;
      write_file nord base16;
      write_file legacy base16;
      let preserve =
        Managed_asset_sync.File_overrides (fun ~file:_ ~embedded:_ ~edited:_ ->
          Managed_asset_sync.Override_not_promotable
            { reason = "themes have no separate override store; pass --themes-dir to customize" })
      in
      let run edit_layer =
        Managed_asset_sync.sync
          ~domain:Managed_asset_sync.Themes
          ~edit_layer
          ~read:(fun rel -> List.assoc_opt rel assets)
          ~files:(List.map fst assets)
          ~dest_dir:dir
          ()
      in
      let first = run preserve in
      check (list (pair string string)) "first pass failed" [] first.Managed_asset_sync.failed;
      check (list string) "missing midnight copied" [ "themes/midnight.toml" ]
        first.Managed_asset_sync.copied;
      check (list string) "obsolete dracula and nord overwritten"
        [ "themes/dracula.toml"; "themes/nord.toml" ]
        (List.sort String.compare first.Managed_asset_sync.overwritten);
      check string "midnight seeded" (List.assoc "themes/midnight.toml" assets) (read_file midnight);
      check string "dracula converged" (List.assoc "themes/dracula.toml" assets) (read_file dracula);
      check string "nord converged" (List.assoc "themes/nord.toml" assets) (read_file nord);
      check string "unshipped legacy file left untouched" base16 (read_file legacy);
      let _, schema, _ = runtime_manifest dir in
      check string "themes manifest schema" "masc.theme-managed-assets.v1" schema;
      let edited = "surface_0 = \"#101010\"\n" in
      write_file midnight edited;
      let second = run preserve in
      (match edits second with
       | [ "themes/midnight.toml", Managed_asset_sync.Preserved_not_promotable { preserved_at; _ } ] ->
         check string "post-sync edit preserved beside file" edited (read_file preserved_at);
         check string "midnight reset to embedded copy"
           (List.assoc "themes/midnight.toml" assets) (read_file midnight)
       | other -> failf "unexpected theme edits count=%d" (List.length other)))

(* A manifest under a schema no domain writes reads as no manifest:
   nothing is retired, every differing file is overwritten, and the
   rewritten manifest is the current one with a digest per path. *)
let test_an_old_schema_manifest_reads_as_none () =
  with_temp_prompts_dir (fun dir ->
      let file = Filename.concat dir "keeper.example.md" in
      write_file file "an edit nobody recorded\n";
      let retired = Filename.concat dir "keeper.retired.md" in
      write_file retired "distribution copy\n";
      write_file (Filename.concat dir "managed-assets.json")
        (manifest ~schema:"masc.prompt-managed-assets.v2"
           [ "keeper.example.md"; "behavior/contract.md"; "keeper.retired.md" ]);
      let result = sync ~prompts_dir:dir in
      check (list string) "overwritten as stale" [ "prompts/keeper.example.md" ]
        result.Managed_asset_sync.overwritten;
      check (list string) "nothing retired" [] result.Managed_asset_sync.removed;
      check bool "the listed file stays" true (Sys.file_exists retired);
      check int "no operator edit" 0 (List.length result.Managed_asset_sync.operator_edits);
      check int "no failure" 0 (List.length result.Managed_asset_sync.failed);
      match Yojson.Safe.from_file (Filename.concat dir "managed-assets.json") with
      | `Assoc fields ->
        check (option string) "schema" (Some "masc.prompt-managed-assets.v1")
          (match List.assoc_opt "schema" fields with
           | Some (`String schema) -> Some schema
           | Some _ | None -> None);
        (match List.assoc_opt "sha256" fields with
         | Some (`Assoc digests) ->
           check (list string) "a digest per path"
             [ "behavior/contract.md"; "keeper.example.md" ]
             (List.sort compare (List.map fst digests));
           check (option string) "the digest is of the bytes written"
             (Some
                (Agent_core_sha256.(
                   digest_string (List.assoc "prompts/keeper.example.md" embedded)
                   |> to_hex)))
             (match List.assoc_opt "keeper.example.md" digests with
              | Some (`String digest) -> Some digest
              | Some _ | None -> None)
         | Some _ | None -> fail "the rewritten manifest has no sha256 object")
      | _ -> fail "the rewritten manifest is not an object")

(* A manifest under this domain's schema without [sha256] is what a binary
   that records no digests writes. It still says what to retire, and it
   records no digest, so a differing file is stale, not an operator edit. *)
let test_a_manifest_without_digests_retires_and_judges_nothing_edited () =
  with_temp_prompts_dir (fun dir ->
      let file = Filename.concat dir "keeper.example.md" in
      write_file file "a copy some binary wrote\n";
      let retired = Filename.concat dir "keeper.retired.md" in
      write_file retired "distribution copy\n";
      write_file (Filename.concat dir "managed-assets.json")
        (Yojson.Safe.to_string
           (`Assoc
              [ "managed_by", `String "MASC"
              ; "schema", `String "masc.prompt-managed-assets.v1"
              ; ( "paths"
                , `List
                    [ `String "behavior/contract.md"
                    ; `String "keeper.example.md"
                    ; `String "keeper.retired.md"
                    ] )
              ]));
      let result = sync ~prompts_dir:dir in
      check (list string) "the listed asset no longer embedded is retired"
        [ "prompts/keeper.retired.md" ] result.Managed_asset_sync.removed;
      check (list string) "the differing file is overwritten as stale"
        [ "prompts/keeper.example.md" ] result.Managed_asset_sync.overwritten;
      check int "no operator edit" 0 (List.length result.Managed_asset_sync.operator_edits);
      check int "no failure" 0 (List.length result.Managed_asset_sync.failed);
      check string "the file is the distribution copy"
        (List.assoc "prompts/keeper.example.md" embedded) (read_file file))

(* What a binary that records no digests does in one pass: it overwrites
   every file with its own copy, and it rewrites the manifest without
   [sha256] only when the manifest's schema is the one it reads. *)
let pass_by_a_binary_that_records_no_digests ~assets ~prompts =
  let schema = "masc.prompt-managed-assets.v1" in
  let manifest_file = Filename.concat prompts "managed-assets.json" in
  List.iter
    (fun (rel, content) ->
      write_file (Filename.concat prompts (Filename.basename rel)) content)
    assets;
  match Yojson.Safe.from_file manifest_file with
  | `Assoc fields when List.assoc_opt "schema" fields = Some (`String schema) ->
    write_file manifest_file
      (Yojson.Safe.pretty_to_string
         (`Assoc
            [ "managed_by", `String "MASC"
            ; "schema", `String schema
            ; ( "paths"
              , `List (List.map (fun (rel, _) -> `String (Filename.basename rel)) assets) )
            ])
      ^ "\n")
  | _ -> ()

(* Roll back to a binary that records no digests, then return. The files
   now hold that binary's copies. They are distribution copies, so the
   returning pass overwrites them and saves none of that text as an
   override. *)
let test_a_rollback_and_return_promotes_nothing () =
  with_workspace (fun ~base ~prompts ->
      let earlier_copy = "---\ndescription: curator\ntemplate_variables: [memory]\n---\n\
                          Earlier wording for {{memory}}.\n" in
      let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
      pass_by_a_binary_that_records_no_digests
        ~assets:[ "prompts/curator.md", earlier_copy; grouped_embedded ]
        ~prompts;
      let result = prompt_sync ~base ~prompts in
      check (list (pair string outcome_testable)) "no operator edit" [] (edits result);
      check (list string) "the earlier copy is overwritten as stale"
        [ "prompts/curator.md" ] result.Managed_asset_sync.overwritten;
      check bool "no override written" false (Sys.file_exists (overrides_path base));
      check (list string) "nothing kept beside the file" [] (preserved_files prompts);
      check string "the file is this release's copy"
        (List.assoc "prompts/curator.md" prompt_embedded)
        (read_file (Filename.concat prompts "curator.md")))

(* The case that must never promote: the file is the copy an earlier binary
   wrote -- it matches the recorded digest -- and this binary embeds a new
   one. That is a stale copy, overwritten, and nothing reaches the override
   file. *)
let test_a_previous_distribution_copy_is_never_promoted () =
  with_workspace (fun ~base ~prompts ->
      let old_copy = "---\ndescription: curator\ntemplate_variables: [memory]\n---\nOld \
                      wording for {{memory}}.\n" in
      let (_ : Managed_asset_sync.sync_result) =
        prompt_sync_with ~assets:[ "prompts/curator.md", old_copy ] ~base ~prompts
      in
      let result = prompt_sync ~base ~prompts in
      check (list string) "overwritten as stale" [ "prompts/curator.md" ]
        result.Managed_asset_sync.overwritten;
      check int "not an operator edit" 0
        (List.length result.Managed_asset_sync.operator_edits);
      check bool "no override written" false (Sys.file_exists (overrides_path base));
      check string "the file is the new distribution copy"
        (List.assoc "prompts/curator.md" prompt_embedded)
        (read_file (Filename.concat prompts "curator.md")))

(* An edit that does not map to one override is kept beside the file, the
   file goes back to the distribution copy, the override file is not
   touched, and the reason is reported. A later release still reaches the
   file. *)
let test_unpromotable_edits_are_preserved () =
  List.iter
    (fun (name, file, edited, reason_part) ->
      with_workspace (fun ~base ~prompts ->
          let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
          let path = Filename.concat prompts file in
          write_file path edited;
          let preserved = preserved_name file edited in
          let result = prompt_sync ~base ~prompts in
          (match edits result with
           | [ (_, Managed_asset_sync.Preserved_not_promotable { reason; preserved_at }) ] ->
             check bool (name ^ ": the reason says why") true
               (mentions ~line:reason reason_part);
             check string (name ^ ": the preserved path") (Filename.concat prompts preserved)
               preserved_at
           | found ->
             failf "%s: expected one preserved edit, found %d" name (List.length found));
          check string (name ^ ": the edit is kept beside the file") edited
            (read_file (Filename.concat prompts preserved));
          check string (name ^ ": the file is the distribution copy")
            (List.assoc ("prompts/" ^ file) (grouped_embedded :: prompt_embedded))
            (read_file path);
          check bool (name ^ ": no override written") false
            (Sys.file_exists (overrides_path base));
          check_next_release_installs ~name ~base ~prompts ~file ~preserved))
    [ ( "slot file"
      , "grouped.md"
      , "---\ndescription: grouped\n---\n### one\nMy slot.\n\n### two\nSecond slot.\n"
      , "### slots" )
    ; ( "frontmatter change"
      , "curator.md"
      , "---\ndescription: mine\ntemplate_variables: [memory]\n---\nKeep {{memory}}.\n"
      , "frontmatter" )
    ; ( "undeclared variable"
      , "curator.md"
      , "---\ndescription: curator\ntemplate_variables: [memory]\n---\nKeep {{mood}}.\n"
      , "mood" )
    ]

let with_read_only dir f =
  Unix.chmod dir 0o500;
  Fun.protect ~finally:(fun () -> Unix.chmod dir 0o700) f

(* The override is saved and the file cannot be reset: the edit is in both
   places and reported as such. The next pass finds the same text saved,
   counts the edit as promoted, and resets the file. Root writes anywhere,
   so the case is skipped there. *)
let test_a_failed_reset_after_promotion_is_reported_then_finished () =
  if Unix.geteuid () = 0 then ()
  else
    with_workspace (fun ~base ~prompts ->
        let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
        let file = Filename.concat prompts "curator.md" in
        write_file file edited_curator;
        let first = with_read_only prompts (fun () -> prompt_sync ~base ~prompts) in
        (match edits first with
         | [ (_, Managed_asset_sync.Promoted_reset_failed { key; reason = _ }) ] ->
           check string "the key" "curator" key
         | found -> failf "expected one reset failure, found %d" (List.length found));
        check string "the file still holds the edit" edited_curator (read_file file);
        let second = prompt_sync ~base ~prompts in
        check (list (pair string outcome_testable)) "the next pass finishes it"
          [ "prompts/curator.md", Managed_asset_sync.Promoted_to_override { key = "curator" } ]
          (edits second);
        check string "and resets the file"
          (List.assoc "prompts/curator.md" prompt_embedded) (read_file file))

(* The override file cannot be written: nothing was saved there, so the
   edit is kept beside the file and the reason is reported. *)
let test_an_unwritable_override_file_keeps_the_edit () =
  if Unix.geteuid () = 0 then ()
  else
    with_workspace (fun ~base ~prompts ->
        let (_ : Managed_asset_sync.sync_result) = prompt_sync ~base ~prompts in
        let masc = Filename.concat base ".masc" in
        Unix.mkdir masc 0o700;
        let file = Filename.concat prompts "curator.md" in
        write_file file edited_curator;
        let result = with_read_only masc (fun () -> prompt_sync ~base ~prompts) in
        (match edits result with
         | [ (_, Managed_asset_sync.Preserved_not_promotable { reason; preserved_at = _ }) ]
           ->
           check bool "the reason names the write" true (mentions ~line:reason "not written")
         | found -> failf "expected one preserved edit, found %d" (List.length found));
        check string "the edit is kept beside the file" edited_curator
          (read_file (Filename.concat prompts (preserved_name "curator.md" edited_curator))))

(* A prompt file a later release no longer ships, the way #41495 and #41509
   fold three files each into keeper.md and librarian.md. *)
let retired_embedded =
  ( "prompts/curator.retired.md"
  , "---\ndescription: retired\n---\nText a later release moves elsewhere.\n" )

let edited_retired = "---\ndescription: retired\n---\nText the operator changed.\n"

let retired_file prompts = Filename.concat prompts "curator.retired.md"

let sync_retiring ~base ~prompts =
  let (_ : Managed_asset_sync.sync_result) =
    prompt_sync_with ~assets:(retired_embedded :: prompt_embedded) ~base ~prompts
  in
  ()

(* A retired file used to be deleted without the digest check a current
   file gets, so an edit made since the last boot went with it. The edit is
   kept beside the file first, and reported like any other kept edit. *)
let test_an_edited_retired_prompt_is_kept_before_it_goes () =
  with_workspace (fun ~base ~prompts ->
      sync_retiring ~base ~prompts;
      write_file (retired_file prompts) edited_retired;
      let result = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
      let preserved = preserved_name "curator.retired.md" edited_retired in
      check (list string) "the retired file goes" [ "prompts/curator.retired.md" ]
        result.Managed_asset_sync.removed;
      check (list (pair string outcome_testable)) "the edit is reported where it is kept"
        [ ( "prompts/curator.retired.md"
          , Managed_asset_sync.Preserved_retired
              { preserved_at = Filename.concat prompts preserved } )
        ]
        (edits result);
      check bool "the file is gone" false (Sys.file_exists (retired_file prompts));
      check string "the edit is kept beside it" edited_retired
        (read_file (Filename.concat prompts preserved));
      check (list (pair string string)) "nothing failed" [] result.Managed_asset_sync.failed;
      match Managed_asset_sync.operator_edit_lines ~label:"prompt" result with
      | [ line ] ->
        check bool "the line names where the edit is" true (mentions ~line preserved)
      | lines -> failf "expected one edit line, found %d" (List.length lines))

let test_an_unedited_retired_prompt_goes_without_a_copy () =
  with_workspace (fun ~base ~prompts ->
      sync_retiring ~base ~prompts;
      let result = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
      check (list string) "the retired file goes" [ "prompts/curator.retired.md" ]
        result.Managed_asset_sync.removed;
      check int "no edit" 0 (List.length result.Managed_asset_sync.operator_edits);
      check (list string) "nothing kept beside" [] (preserved_files prompts))

(* When the release that retires a file fails to write a current one, the
   retired file stays: its text may be what the failed file was to carry.
   It stays listed with its recorded digest, so the next pass retires it
   and still tells an edit from the distribution copy. *)
let test_a_failed_current_write_retires_nothing_until_the_next_pass () =
  with_workspace (fun ~base ~prompts ->
      sync_retiring ~base ~prompts;
      let curator = Filename.concat prompts "curator.md" in
      Sys.remove curator;
      Unix.mkdir curator 0o700;
      let blocked = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
      check (list string) "the failure names the current file" [ "prompts/curator.md" ]
        (List.map fst blocked.Managed_asset_sync.failed);
      check (list string) "nothing retired" [] blocked.Managed_asset_sync.removed;
      check bool "the retired text is still readable" true
        (Sys.file_exists (retired_file prompts));
      let _, _, paths = runtime_manifest prompts in
      check bool "the manifest still owns it" true (List.mem "curator.retired.md" paths);
      Unix.rmdir curator;
      write_file (retired_file prompts) edited_retired;
      let next = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
      check (list string) "the next pass retires it" [ "prompts/curator.retired.md" ]
        next.Managed_asset_sync.removed;
      check (list string) "and judges it against the recorded digest"
        [ "prompts/curator.retired.md" ]
        (List.map fst (edits next));
      check (list (pair string string)) "nothing failed" [] next.Managed_asset_sync.failed)

let retired_nested =
  "prompts/retired/old.md", "---\ndescription: old\n---\nOld text.\n"

(* A retired file the pass could not delete used to drop out of the
   rewritten manifest, so no later pass owned it again. It stays listed and
   the next pass retires it. Root deletes anywhere, so the case is skipped
   there. *)
let test_a_retired_file_that_cannot_go_stays_listed () =
  if Unix.geteuid () = 0 then ()
  else
    with_workspace (fun ~base ~prompts ->
        let (_ : Managed_asset_sync.sync_result) =
          prompt_sync_with ~assets:(retired_nested :: prompt_embedded) ~base ~prompts
        in
        let blocked =
          with_read_only (Filename.concat prompts "retired") (fun () ->
              prompt_sync_with ~assets:prompt_embedded ~base ~prompts)
        in
        check (list string) "the failure names it" [ "prompts/retired/old.md" ]
          (List.map fst blocked.Managed_asset_sync.failed);
        check (list string) "nothing retired" [] blocked.Managed_asset_sync.removed;
        let _, _, paths = runtime_manifest prompts in
        check bool "the manifest still owns it" true (List.mem "retired/old.md" paths);
        let next = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
        check (list string) "the next pass retires it" [ "prompts/retired/old.md" ]
          next.Managed_asset_sync.removed)

(* A promoted edit whose reset fails leaves the current file without the
   embedded copy and adds nothing to [failed]. Retirement still waits:
   whether a file is in place is not read off the report. Root writes
   anywhere, so the case is skipped there. *)
let test_a_failed_reset_after_promotion_retires_nothing () =
  if Unix.geteuid () = 0 then ()
  else
    with_workspace (fun ~base ~prompts ->
        let (_ : Managed_asset_sync.sync_result) =
          prompt_sync_with ~assets:(retired_nested :: prompt_embedded) ~base ~prompts
        in
        write_file (Filename.concat prompts "curator.md") edited_curator;
        let blocked =
          with_read_only prompts (fun () ->
              prompt_sync_with ~assets:prompt_embedded ~base ~prompts)
        in
        (match edits blocked with
         | [ (_, Managed_asset_sync.Promoted_reset_failed { key; reason = _ }) ] ->
           check string "the edit is promoted" "curator" key
         | found -> failf "expected one failed reset, found %d" (List.length found));
        check (list string) "nothing retired" [] blocked.Managed_asset_sync.removed;
        check bool "the retired text is still readable" true
          (Sys.file_exists (Filename.concat prompts "retired/old.md"));
        let next = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
        check (list string) "the next pass retires it" [ "prompts/retired/old.md" ]
          next.Managed_asset_sync.removed)

(* The edit of a retired file is kept beside it and then the file cannot be
   deleted: an earlier pass left the same copy, and the directory is
   read-only now. The failure names where the edit is, and the next pass
   reports the edit once the file goes. *)
let test_a_retired_file_that_cannot_go_names_its_kept_edit () =
  if Unix.geteuid () = 0 then ()
  else
    with_workspace (fun ~base ~prompts ->
        let (_ : Managed_asset_sync.sync_result) =
          prompt_sync_with ~assets:(retired_nested :: prompt_embedded) ~base ~prompts
        in
        let retired_dir = Filename.concat prompts "retired" in
        let edited = "---\ndescription: old\n---\nOld text, edited.\n" in
        let preserved = preserved_name "old.md" edited in
        write_file (Filename.concat retired_dir "old.md") edited;
        write_file (Filename.concat retired_dir preserved) edited;
        let blocked =
          with_read_only retired_dir (fun () ->
              prompt_sync_with ~assets:prompt_embedded ~base ~prompts)
        in
        (match blocked.Managed_asset_sync.failed with
         | [ ("prompts/retired/old.md", msg) ] ->
           check bool "the failure names the kept edit" true (mentions ~line:msg preserved)
         | found -> failf "expected one failure, found %d" (List.length found));
        check int "no edit reported while the file stays" 0
          (List.length blocked.Managed_asset_sync.operator_edits);
        let next = prompt_sync_with ~assets:prompt_embedded ~base ~prompts in
        check (list (pair string outcome_testable)) "the next pass reports it once the file goes"
          [ ( "prompts/retired/old.md"
            , Managed_asset_sync.Preserved_retired
                { preserved_at = Filename.concat retired_dir preserved } )
          ]
          (edits next))

let () =
  run "prompt_asset_sync"
    [
      ( "sync",
        [
          test_case "copies missing, scopes to prompts/" `Quick
            test_copies_missing_and_scopes_to_prompts;
          test_case "second run is a no-op" `Quick test_second_run_is_noop;
          test_case "overwrites stale runtime copy" `Quick
            test_overwrites_stale_copy;
          test_case "an operator's file survives every pass" `Quick
            test_an_operator_file_survives_every_pass;
          test_case "a retired asset reaches the log line" `Quick
            test_a_retired_asset_reaches_the_log_line;
          test_case "a foreign or broken manifest retires nothing" `Quick
            test_a_foreign_or_broken_manifest_retires_nothing;
          test_case "an unreadable manifest retires nothing" `Quick
            test_an_unreadable_manifest_retires_nothing;
          test_case "empty embedded set fails closed" `Quick
            test_empty_embedded_set_fails_closed;
          test_case "unsafe embedded paths preserve runtime assets and manifest" `Quick
            test_unsafe_embedded_paths_preserve_runtime_tree;
          test_case "removed managed file is deleted" `Quick
            test_removed_managed_file_is_deleted;
          test_case "current managed leaf symlink is replaced without following"
            `Quick
            test_current_managed_leaf_symlink_is_replaced_without_following;
          test_case "removed managed leaf symlink is deleted without following"
            `Quick
            test_removed_managed_leaf_symlink_is_deleted_without_following;
          test_case "ancestor symlink cannot escape prompt root" `Quick
            test_symlink_ancestor_cannot_escape_prompt_root;
          test_case "unreadable embedded entry recorded as failure" `Quick
            test_unreadable_embedded_entry_is_failed;
          test_case "binary prompt assets sync without failure" `Quick
            test_binary_prompt_assets_sync_without_failure;
        ] );
      ( "tools",
        [
          test_case "copies missing, scopes to tools/" `Quick
            test_tools_domain_scopes_to_tools;
          test_case "runtime manifest projects the embedded set" `Quick
            test_runtime_manifest_projects_the_embedded_set;
          test_case "binary tool assets sync without failure" `Quick
            test_binary_tool_assets_sync_without_failure;
        ] );
      ( "operator edits",
        [
          test_case "an edited prompt becomes its override" `Quick
            test_edited_prompt_becomes_its_override;
          test_case "an edited prompt with an override is preserved" `Quick
            test_edited_prompt_with_an_override_is_preserved;
          test_case "an edited tool is overwritten and reported" `Quick
            test_edited_tool_is_overwritten_and_reported;
          test_case "a torn tool file is rebuilt (manifest written)" `Quick
            (torn_tools_are_rebuilt ~drop_manifest:false);
          test_case "a torn tool file is rebuilt (no manifest)" `Quick
            (torn_tools_are_rebuilt ~drop_manifest:true);
          test_case "only tools and mcp skip the fsync" `Quick
            test_only_tools_and_mcp_skip_the_fsync;
          test_case "a second edit survives file promotion" `Quick
            test_second_save_during_file_promotion;
          test_case "identity domain hard-cut, upgrade, and File_overrides promotion" `Quick
            test_identity_domain_hard_cut_upgrade_and_file_overrides;
          test_case "themes domain hard-cut replaces obsolete files and preserves edits" `Quick
            test_themes_domain_hard_cut_and_preserve_edit;
          test_case "an old-schema manifest reads as none" `Quick
            test_an_old_schema_manifest_reads_as_none;
          test_case "a manifest without digests retires and judges nothing edited"
            `Quick
            test_a_manifest_without_digests_retires_and_judges_nothing_edited;
          test_case "a rollback and return promotes nothing" `Quick
            test_a_rollback_and_return_promotes_nothing;
          test_case "a previous distribution copy is never promoted" `Quick
            test_a_previous_distribution_copy_is_never_promoted;
          test_case "unpromotable edits are preserved" `Quick
            test_unpromotable_edits_are_preserved;
          test_case "a failed reset after promotion is reported, then finished" `Quick
            test_a_failed_reset_after_promotion_is_reported_then_finished;
          test_case "an unwritable override file keeps the edit" `Quick
            test_an_unwritable_override_file_keeps_the_edit;
        ] );
      ( "retired assets",
        [
          test_case "an edited retired prompt is kept before it goes" `Quick
            test_an_edited_retired_prompt_is_kept_before_it_goes;
          test_case "an unedited retired prompt goes without a copy" `Quick
            test_an_unedited_retired_prompt_goes_without_a_copy;
          test_case "a failed current write retires nothing until the next pass" `Quick
            test_a_failed_current_write_retires_nothing_until_the_next_pass;
          test_case "a retired file that cannot go stays listed" `Quick
            test_a_retired_file_that_cannot_go_stays_listed;
          test_case "a failed reset after promotion retires nothing" `Quick
            test_a_failed_reset_after_promotion_retires_nothing;
          test_case "a retired file that cannot go names its kept edit" `Quick
            test_a_retired_file_that_cannot_go_names_its_kept_edit;
        ] );
    ]
