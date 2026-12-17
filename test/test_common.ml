open Alcotest

let set_env name value = Unix.putenv name value
let unset_env name = Unix.putenv name ""

let with_env name value f =
  let prev = Sys.getenv_opt name in
  (match value with
   | Some v -> set_env name v
   | None -> unset_env name);
  Fun.protect
    ~finally:(fun () ->
      match prev with
      | Some v -> set_env name v
      | None -> unset_env name)
    f

let test_protect_finally_runs () =
  let called = ref false in
  let value =
    Common.protect
      ~module_name:"test_common"
      ~finally_label:"finally"
      ~finally:(fun () -> called := true)
      (fun () -> 42)
  in
  check int "value" 42 value;
  check bool "finally called" true !called

let test_protect_finally_error_no_raise () =
  with_env "MASC_STRICT_FINALIZERS" (Some "0") (fun () ->
    let called = ref false in
    let value =
      Common.protect
        ~module_name:"test_common"
        ~finally_label:"finally"
        ~finally:(fun () -> called := true; failwith "boom")
        (fun () -> 7)
    in
    check int "value" 7 value;
    check bool "finally called" true !called)

let test_protect_finally_error_raise () =
  with_env "MASC_STRICT_FINALIZERS" (Some "1") (fun () ->
    let raised =
      try
        let _ =
          Common.protect
            ~module_name:"test_common"
            ~finally_label:"finally"
            ~finally:(fun () -> failwith "boom")
            (fun () -> 1)
        in
        false
      with Failure _ -> true
    in
    check bool "raises in strict mode" true raised)

let test_protect_preserves_exception () =
  let raised =
    try
      let _ =
        Common.protect
          ~module_name:"test_common"
          ~finally_label:"finally"
          ~finally:(fun () -> failwith "finalizer")
          (fun () -> failwith "main")
      in
      None
    with Failure msg -> Some msg
  in
  check (option string) "main exception preserved" (Some "main") raised

let test_safe_filename_neutralizes_separators () =
  (* A name carrying path syntax must not reach the filesystem as path syntax.
     Auth built credential paths by concatenating the raw agent name, so this
     is the property that layer was missing. *)
  let escaped = Common.safe_filename "../../etc/passwd" in
  (* [.] stays legal — it belongs in file names. What must not survive is the
     separator, because without it the whole thing is one path component and
     [Filename.concat] cannot be walked out of. *)
  check bool "no separator survives" false (String.contains escaped '/');
  check string "escapes to one component" ".._2f.._2fetc_2fpasswd" escaped

let test_safe_filename_is_identity_on_live_names () =
  (* The names actually on disk already satisfy the rule, so routing auth
     through this does not orphan an existing credential file. *)
  List.iter
    (fun name -> check string name name (Common.safe_filename name))
    [ "codex-mcp-client"; "dashboard-admin-deft-cobra"; "keeper-base-agent" ]

let test_safe_filename_folds_case () =
  check string "uppercase folds" "keeper-base" (Common.safe_filename "Keeper-Base")

let test_frontmatter_crlf_delimiter_is_seen () =
  (* Two of the three readers this replaced matched "---" exactly, so a file
     written with CRLF had no frontmatter as far as they were concerned while
     the third read it fine. *)
  let content = "---\r\ntitle: Example\r\n---\r\nbody" in
  let parsed = Frontmatter.parse content in
  check string "title is read" "Example" (Option.value ~default:"" (List.assoc_opt "title" parsed.Frontmatter.fields))

let test_frontmatter_absent_returns_whole_content () =
  let content = "no frontmatter here" in
  let parsed = Frontmatter.parse content in
  check (list (pair string string)) "no fields" [] parsed.Frontmatter.fields;
  check string "body is the input" content parsed.Frontmatter.body

let test_frontmatter_body_keeps_the_trailing_newline () =
  (* The readers this replaced disagreed here: prompt_registry kept the body
     verbatim, mcp_server_eio_resource trimmed it. parse follows the verbatim
     reading, and the resource surface trims at its own call site. Pinned so
     a later "tidy up" in the parser does not silently change both. *)
  let parsed = Frontmatter.parse "---\ntitle: T\n---\nAlpha body\n" in
  check string "body" "Alpha body\n" parsed.Frontmatter.body

let test_frontmatter_body_excludes_the_block () =
  let parsed = Frontmatter.parse "---\ntitle: T\n---\nline one\nline two" in
  check string "body" "line one\nline two" parsed.Frontmatter.body

let test_frontmatter_tags_accept_both_shapes () =
  let tags content =
    let parsed = Frontmatter.parse content in
    match List.assoc_opt "tags" parsed.Frontmatter.fields with
    | Some value -> Frontmatter.list_value value
    | None -> fail "tags field is present in every fixture here"
  in
  check (list string) "bracketed" [ "a"; "b" ] (tags "---\ntags: [a, b]\n---\n");
  check (list string) "bare" [ "a"; "b" ] (tags "---\ntags: a, b\n---\n");
  (* [tags: []] and [tags:] are both a document with no tags; whether a
     document with no [tags] line at all is an error is the caller's call,
     which is why [list_value] takes the value and not the field name. *)
  check (list string) "empty brackets" [] (tags "---\ntags: []\n---\n");
  check (list string) "empty value" [] (tags "---\ntags:\n---\n")

(* A block that never closes used to consume the document: every line became
   a field candidate and the body came back empty, so a prompt whose closing
   delimiter carried a typo loaded as blank (#26599). It is not frontmatter,
   so the content comes back unread. *)
let test_frontmatter_unterminated_block_keeps_the_document () =
  let content = "---\ndescription: test\nbody without closing delimiter" in
  let parsed = Frontmatter.parse content in
  check string "body is the whole input" content parsed.Frontmatter.body;
  check
    (list (pair string string))
    "and nothing was read as a field"
    []
    parsed.Frontmatter.fields

(* [parse] answers the same empty fields for no block and for a block that
   never closes; a reader that reports why a document does not read needs the
   two apart, and [read] names them. *)
let test_frontmatter_read_tells_absent_unclosed_and_closed_apart () =
  let block content =
    match Frontmatter.read content with
    | Frontmatter.Absent -> "absent"
    | Frontmatter.Unclosed -> "unclosed"
    | Frontmatter.Closed parsed -> "closed:" ^ Option.value ~default:"" (List.assoc_opt "title" parsed.Frontmatter.fields)
  in
  check string "no opening delimiter" "absent" (block "title: T\nbody");
  check string "no closing delimiter" "unclosed" (block "---\ntitle: T\nbody");
  check string "closed block" "closed:T" (block "---\ntitle: T\n---\nbody")

let test_frontmatter_line_without_colon_is_skipped () =
  let parsed = Frontmatter.parse "---\njust text\ntitle: T\n---\n" in
  check string "title still read" "T" (Option.value ~default:"" (List.assoc_opt "title" parsed.Frontmatter.fields));
  check int "only one field" 1 (List.length parsed.Frontmatter.fields)

(* The predicate both config-root seeds ask ([masc init] and the server's own
   bootstrap). Its whole job is to keep the excluded categories out, so the
   cases below pin the boundary rather than a sample. *)
let test_seeds_admits_distribution_assets () =
  List.iter
    (fun rel ->
       check bool rel true (Common.seeds_into_fresh_config_root rel))
    [ "runtime.toml"
    ; "prompts/keeper.md"
    ; "tools/masc_status.toml"
    ; "mcp/prompts.toml"
    ]

let test_seeds_rejects_managed_identity_dirs () =
  List.iter
    (fun rel ->
       check bool rel false (Common.seeds_into_fresh_config_root rel))
    [ Common.identity_dirname
    ; Common.identity_dirname ^ "/github.toml"
    ; Common.identity_client_setup_dirname
    ; Common.identity_client_setup_dirname ^ "/google.toml"
    ];
  check bool "whole-segment neighbor admitted" true
    (Common.seeds_into_fresh_config_root "identity-archive/x.toml")

let test_seeds_rejects_templates_read_in_place () =
  List.iter
    (fun rel ->
       check bool rel false (Common.seeds_into_fresh_config_root rel))
    [ Common.patch_templates_dirname ^ "/notes.toml"
    ; Common.slack_templates_dirname
    ; Common.slack_templates_dirname ^ "/data_table.toml"
    ]

let test_seeds_rejects_keeper_manifests () =
  List.iter
    (fun rel ->
       check bool rel false (Common.seeds_into_fresh_config_root rel))
    [ "keepers"; "keepers/reviewer.toml"; "keepers/nested/deep.toml" ]

let test_seeds_rejects_dune_files () =
  check bool "top-level dune" false (Common.seeds_into_fresh_config_root "dune");
  check bool "nested dune" false
    (Common.seeds_into_fresh_config_root "prompts/dune")

(* The retired deploy-time credential file must never seed a fresh root: a
   gitignored copy left in an upgraded checkout is crunched into the binary
   with its API keys, and both seed paths ask this predicate. *)
let test_seeds_rejects_retired_keeper_env () =
  check bool "top-level keeper.env" false
    (Common.seeds_into_fresh_config_root "keeper.env");
  check bool "nested keeper.env" false
    (Common.seeds_into_fresh_config_root "prompts/keeper.env")

(* The shipped connection.toml is read from the binary in place. Seeding it
   would make a workspace that never chose a port look as if it had one. *)
let test_seeds_rejects_shipped_connection () =
  check bool "top-level connection.toml" false
    (Common.seeds_into_fresh_config_root Common.workspace_connection_file);
  check bool "a nested connection.toml is ordinary config" true
    (Common.seeds_into_fresh_config_root "prompts/connection.toml")

(* "keepers" is rejected as a whole segment, not as a prefix: a directory that
   merely starts with those letters is ordinary distribution config. The one
   exception is [keepers-default], which is rejected here because it seeds under
   another name rather than because it does not seed at all. *)
let test_seeds_matches_whole_segment_only () =
  check bool "keepers-archive" true
    (Common.seeds_into_fresh_config_root "keepers-archive/x.toml");
  check bool "dune-project" true
    (Common.seeds_into_fresh_config_root "dune-project")

(* Verbatim copy would land the roster at [keepers-default/], where nothing
   reads it. Both seed paths ask the mapping below instead. *)
let test_seeds_rejects_default_roster_verbatim () =
  List.iter
    (fun rel ->
       check bool rel false (Common.seeds_into_fresh_config_root rel))
    [ Common.default_keepers_dirname
    ; Common.default_keepers_dirname ^ "/solo.toml"
    ]

let test_default_roster_seeds_into_keepers_dir () =
  check
    (option string)
    "keepers-default/solo.toml"
    (Some (Common.keepers_runtime_dirname ^ "/solo.toml"))
    (Common.fresh_config_root_keeper_seed_target
       (Common.default_keepers_dirname ^ "/solo.toml"))

(* A README or a stray file in that directory is not a manifest, and the
   bare directory name is not a file. Answering [Some] for either would write
   a Keeper the roster never declared. *)
let test_default_roster_target_rejects_non_manifests () =
  List.iter
    (fun rel ->
       check (option string) rel None
         (Common.fresh_config_root_keeper_seed_target rel))
    [ Common.default_keepers_dirname
    ; Common.default_keepers_dirname ^ "/README.md"
    ; Common.keepers_runtime_dirname ^ "/executor.toml"
    ; "runtime.toml"
    ]

(* Operators move connector state into these directories by hand, so the
   location is a contract: a different path starts every connector with no
   bindings. *)
let test_connector_state_dirs () =
  List.iter
    (fun (connector, kind) ->
      check string kind ("/base/.masc/connectors/" ^ kind)
        (Common.connector_state_dir_of_base ~base_path:"/base" connector))
    [ Common.Connector_discord, "discord"
    ; Common.Connector_imessage, "imessage"
    ; Common.Connector_slack, "slack"
    ; Common.Connector_telegram, "telegram"
    ]

let () =
  run "Common" [
    "config_root_seed", [
      test_case "admits distribution assets" `Quick
        test_seeds_admits_distribution_assets;
      test_case "rejects managed identity dirs" `Quick
        test_seeds_rejects_managed_identity_dirs;
      test_case "rejects templates read in place" `Quick
        test_seeds_rejects_templates_read_in_place;
      test_case "rejects keeper manifests" `Quick
        test_seeds_rejects_keeper_manifests;
      test_case "rejects dune files" `Quick test_seeds_rejects_dune_files;
      test_case "rejects the retired keeper.env" `Quick
        test_seeds_rejects_retired_keeper_env;
      test_case "rejects the shipped connection.toml" `Quick
        test_seeds_rejects_shipped_connection;
      test_case "rejects the default roster verbatim" `Quick
        test_seeds_rejects_default_roster_verbatim;
      test_case "default roster seeds into the keepers dir" `Quick
        test_default_roster_seeds_into_keepers_dir;
      test_case "default roster target rejects non-manifests" `Quick
        test_default_roster_target_rejects_non_manifests;
      test_case "matches whole segment only" `Quick
        test_seeds_matches_whole_segment_only;
    ];
    "connector_state", [
      test_case "directory per connector" `Quick test_connector_state_dirs;
    ];
    "finalizer_guard", [
      test_case "runs finally" `Quick test_protect_finally_runs;
      test_case "finalizer error no raise" `Quick test_protect_finally_error_no_raise;
      test_case "finalizer error raise" `Quick test_protect_finally_error_raise;
      test_case "preserve main exception" `Quick test_protect_preserves_exception;
    ];
    "safe_filename", [
      test_case "neutralizes separators" `Quick test_safe_filename_neutralizes_separators;
      test_case "identity on live names" `Quick test_safe_filename_is_identity_on_live_names;
      test_case "folds case" `Quick test_safe_filename_folds_case;
    ];
    "frontmatter", [
    test_case "body keeps the trailing newline" `Quick test_frontmatter_body_keeps_the_trailing_newline;
      test_case "CRLF delimiter is seen" `Quick test_frontmatter_crlf_delimiter_is_seen;
      test_case "absent returns whole content" `Quick
        test_frontmatter_absent_returns_whole_content;
      test_case "body excludes the block" `Quick test_frontmatter_body_excludes_the_block;
      test_case "tags accept both shapes" `Quick test_frontmatter_tags_accept_both_shapes;
      test_case "line without colon is skipped" `Quick
        test_frontmatter_line_without_colon_is_skipped;
      test_case "unterminated block keeps the document" `Quick
        test_frontmatter_unterminated_block_keeps_the_document;
      test_case "read tells absent, unclosed and closed apart" `Quick
        test_frontmatter_read_tells_absent_unclosed_and_closed_apart;
    ];
  ]
