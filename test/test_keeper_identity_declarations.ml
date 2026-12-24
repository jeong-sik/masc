(** Every provider this ships, checked as a set.

    The per-provider tests next door pin one declaration in detail. This one
    exists because the hazards below only appear once there is more than one
    file: two providers that name the same environment entry, or the same
    refresh-token path, would each overwrite the other's tokens on a Keeper
    that attached both, and nothing would say so -- the second login would
    just quietly make the first service stop working.

    It also means a typo in a declaration is a red test rather than a
    provider that is missing from an operator's screen at runtime.

    An earlier version of this file refused a set larger than nine, because
    the Identity tab acted on a single digit and a tenth provider would have
    been drawn with a number no keypress reached. The tab moves a cursor
    now, so the size of this directory is no longer bounded by the keyboard
    and the guard is gone rather than raised. *)

module Declarations = Keeper_oauth_declarations
module Provider = Keeper_oauth_provider
module Projection = Masc.Keeper_secret_projection

let providers () =
  List.map
    (function
      | Declarations.Declared provider -> provider
      | Declarations.Unreadable { id; problem } ->
        Alcotest.failf "config/identity/%s.toml does not read: %s" id problem)
    (Declarations.all ())

let temp_dir () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-identity-decl-%d" (Unix.getpid ()))
  in
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  path

(* [what] names the field, so a failure says which of the three collided. *)
let no_duplicates ~what values =
  let seen = Hashtbl.create 16 in
  List.iter
    (fun (id, value) ->
      match Hashtbl.find_opt seen value with
      | Some other ->
        Alcotest.failf
          "%s and %s both use %s %S; attaching both would have one overwrite \
           the other's tokens"
          other id what value
      | None -> Hashtbl.add seen value id)
    values

let test_every_shipped_declaration_reads () =
  match providers () with
  | [] -> Alcotest.fail "no provider is declared; the screen would be empty"
  | _ :: _ -> ()

let test_no_two_providers_share_an_access_token_entry () =
  no_duplicates ~what:"access_token_env"
    (List.map
       (fun (p : Provider.t) -> (p.Provider.id, p.Provider.access_token_env))
       (providers ()))

let test_no_two_providers_share_an_expiry_entry () =
  no_duplicates ~what:"expires_at_env"
    (List.map
       (fun (p : Provider.t) -> (p.Provider.id, p.Provider.expires_at_env))
       (providers ()))

let test_no_two_providers_share_a_refresh_token_file () =
  no_duplicates ~what:"refresh_token_file"
    (List.map
       (fun (p : Provider.t) -> (p.Provider.id, p.Provider.refresh_token_file))
       (providers ()))

let test_every_declaration_names_places_the_projection_accepts () =
  (* Asked of the projection rather than restated here: it owns what an
     absolute container path and an environment name may look like, and a
     copy of that rule in a test is a copy that goes stale. *)
  let base_path = temp_dir () in
  List.iter
    (fun (p : Provider.t) ->
      let keeper_name = "declaration-fixture" in
      (match
         Projection.set_file_entry ~base_path ~keeper_name
           ~scope:Projection.Keeper_secret
           ~container_path:p.Provider.refresh_token_file
           ~value:"a-refresh-token"
       with
       | Ok () -> ()
       | Error message ->
         Alcotest.failf "%s: refresh_token_file is not storable: %s"
           p.Provider.id message);
      let set name value =
        Projection.set_env_entry ~base_path ~keeper_name
          ~scope:Projection.Keeper_secret ~name ~value
      in
      (match set p.Provider.access_token_env "an-access-token" with
       | Ok () -> ()
       | Error message ->
         Alcotest.failf "%s: access_token_env is not storable: %s"
           p.Provider.id message);
      match set p.Provider.expires_at_env "1780000000" with
      | Ok () -> ()
      | Error message ->
        Alcotest.failf "%s: expires_at_env is not storable: %s" p.Provider.id
          message)
    (providers ())

let test_shipped_endpoints_stay_current () =
  let all = providers () in
  let find id =
    match List.find_opt (fun (p : Provider.t) -> String.equal p.Provider.id id) all with
    | Some provider -> provider.Provider.mcp_url
    | None -> Alcotest.failf "missing shipped declaration %s" id
  in
  List.iter
    (fun (id, expected) ->
      Alcotest.check Alcotest.string (id ^ " mcp_url") expected (find id))
    [ ("asana", "https://mcp.asana.com/v2/mcp")
    ; ("braze", "https://mcp.braze.com/mcp")
    ; ("circleci", "https://mcp.circleci.com/v1/mcp")
    ; ("todoist", "https://ai.todoist.net/mcp")
    ]

let write_file path contents =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc contents)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | exception Unix.Unix_error _ -> ()
  | Unix.S_DIR ->
    Sys.readdir path |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
    Unix.unlink path

let with_runtime_dirs f =
  let root = Filename.temp_dir "masc-identity-runtime-" "" in
  let identity_dir = Filename.concat root "identity" in
  let overrides_dir = Filename.concat root "identity-overrides" in
  let client_setup_dir = Filename.concat root "identity-client-setup" in
  Unix.mkdir identity_dir 0o755;
  Unix.mkdir overrides_dir 0o755;
  Unix.mkdir client_setup_dir 0o755;
  let dirs =
    { Declarations.identity_dir = Some identity_dir
    ; overrides_dir
    ; client_setup_dir = Some client_setup_dir
    }
  in
  Fun.protect
    ~finally:(fun () ->
      Declarations.clear_runtime_dirs ();
      remove_tree root)
    (fun () ->
      Declarations.set_runtime_dirs dirs;
      f ~root ~identity_dir ~overrides_dir ~client_setup_dir)

let sample_provider_toml ~id ~label ?(client_setup = "") () =
  Printf.sprintf
    {|id = %S
label = %S
mcp_url = "https://mcp.example.com/mcp"
access_token_env = "EXAMPLE_ACCESS_TOKEN"
expires_at_env = "EXAMPLE_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.example/refresh_token"
renew_before_sec = 600
%s
|}
    id label client_setup

let test_runtime_precedence_custom_providers_and_safety () =
  with_runtime_dirs @@ fun ~root ~identity_dir ~overrides_dir ~client_setup_dir ->
  Alcotest.(check bool) "runtime_dirs reports configured dirs" true
    (Option.is_some (Declarations.runtime_dirs ()));
  let label_of id =
    match Declarations.find id with
    | Some (Declarations.Declared p) -> p.Provider.label
    | Some (Declarations.Unreadable { problem; _ }) ->
      Alcotest.failf "%s unreadable: %s" id problem
    | None -> Alcotest.failf "%s missing" id
  in
  (* 1. Custom provider in identity_dir + non-TOML/sidecar files ignored. *)
  write_file (Filename.concat identity_dir "custom-corp.toml")
    (sample_provider_toml ~id:"custom-corp" ~label:"Custom Corp" ());
  write_file (Filename.concat identity_dir "managed-assets.json") {|{"paths":[]}|};
  write_file (Filename.concat identity_dir "figma.toml.operator-edit-deadbeef")
    "not valid toml";
  Alcotest.(check string) "custom provider loads from identity_dir" "Custom Corp"
    (label_of "custom-corp");
  Alcotest.(check bool) "custom provider included in all ()" true
    (List.exists (fun d -> String.equal (Declarations.id_of d) "custom-corp") (Declarations.all ()));
  Alcotest.(check bool) "sidecar and manifest files ignored by all ()" false
    (List.exists
       (fun d ->
         let id = Declarations.id_of d in
         String.equal id "managed-assets" || String.starts_with ~prefix:"figma.toml" id)
       (Declarations.all ()));
  (* 2. Precedence: overrides_dir > identity_dir > Embedded_config. *)
  write_file (Filename.concat identity_dir "figma.toml")
    (sample_provider_toml ~id:"figma" ~label:"Identity Dir Figma" ());
  Alcotest.(check string) "identity_dir wins over embedded" "Identity Dir Figma"
    (label_of "figma");
  write_file (Filename.concat overrides_dir "figma.toml")
    (sample_provider_toml ~id:"figma" ~label:"Override Figma" ());
  Alcotest.(check string) "overrides_dir wins over identity_dir" "Override Figma"
    (label_of "figma");
  (* 3. Malformed override surfaces as Unreadable rather than silently falling back. *)
  write_file (Filename.concat overrides_dir "figma.toml") "not = [valid";
  (match Declarations.find "figma" with
   | Some (Declarations.Unreadable { id = "figma"; _ }) -> ()
   | Some (Declarations.Unreadable { id; _ }) -> Alcotest.failf "wrong unreadable id %s" id
   | Some (Declarations.Declared _) ->
     Alcotest.fail "malformed override silently fell back to identity_dir/embedded"
   | None -> Alcotest.fail "figma disappeared");
  (* 3b. Leaf symlink at overrides_dir/figma.toml is refused (not followed outside root). *)
  let outside_file = Filename.concat root "outside.toml" in
  write_file outside_file (sample_provider_toml ~id:"figma" ~label:"Escaped Figma" ());
  Sys.remove (Filename.concat overrides_dir "figma.toml");
  Unix.symlink outside_file (Filename.concat overrides_dir "figma.toml");
  (match Declarations.find "figma" with
   | Some (Declarations.Unreadable { id = "figma"; _ }) -> ()
   | Some (Declarations.Unreadable { id; _ }) -> Alcotest.failf "wrong symlink id %s" id
   | Some (Declarations.Declared _) ->
     Alcotest.fail "symlink at override path was followed"
   | None -> Alcotest.fail "figma disappeared");
  (* Removing symlink override restores identity_dir, removing identity_dir restores embedded. *)
  Sys.remove (Filename.concat overrides_dir "figma.toml");
  Alcotest.(check string) "restored identity_dir" "Identity Dir Figma" (label_of "figma");
  Sys.remove (Filename.concat identity_dir "figma.toml");
  Alcotest.(check string) "restored embedded figma" "Figma" (label_of "figma");
  (* 3c. Directory named <id>.toml surfaces consistently as Unreadable in both all () and find. *)
  let dir_toml = Filename.concat identity_dir "dir-entry.toml" in
  Unix.mkdir dir_toml 0o755;
  (match Declarations.find "dir-entry" with
   | Some (Declarations.Unreadable { id = "dir-entry"; _ }) -> ()
   | Some _ | None -> Alcotest.fail "find did not report directory-named .toml as Unreadable");
  Alcotest.(check bool) "all () agrees with find on directory-named .toml" true
    (List.exists
       (function
         | Declarations.Unreadable { id = "dir-entry"; _ } -> true
         | Declarations.Unreadable _ | Declarations.Declared _ -> false)
       (Declarations.all ()));
  Unix.rmdir dir_toml;
  (* 4. Path traversal / hidden ids are rejected without touching disk. *)
  Alcotest.(check bool) "rejects traversal" true
    (Option.is_none (Declarations.find "../runtime"));
  Alcotest.(check bool) "rejects dotfile" true
    (Option.is_none (Declarations.find ".hidden"));
  (* 5. client_setup = "group" reads from runtime client_setup_dir and rejects symlinked guide. *)
  let group_guide = Filename.concat client_setup_dir "custom-group.toml" in
  write_file group_guide
    {|url = "https://console.example.com/apps"
limits = ["Custom runtime limit"]
[[steps]]
look = "press"
field = "Create"
say = "Create the app"
|};
  write_file (Filename.concat overrides_dir "custom-group.toml")
    (sample_provider_toml ~id:"custom-group" ~label:"Custom Group"
       ~client_setup:{|client_setup = "group"|} ());
  (match Declarations.find "custom-group" with
   | Some (Declarations.Declared p) ->
     (match p.Provider.client_setup with
      | Some setup ->
        Alcotest.(check string) "loaded setup guide from runtime client_setup_dir"
          "https://console.example.com/apps" setup.Provider.url
      | None -> Alcotest.fail "expected client_setup from runtime client_setup_dir")
   | Some (Declarations.Unreadable { problem; _ }) ->
     Alcotest.failf "custom-group failed to load runtime setup guide: %s" problem
   | None -> Alcotest.fail "custom-group missing");
  Sys.remove group_guide;
  Unix.symlink outside_file group_guide;
  match Declarations.find "custom-group" with
  | Some (Declarations.Unreadable { id = "custom-group"; _ }) -> ()
  | Some (Declarations.Unreadable { id; _ }) -> Alcotest.failf "wrong id %s" id
  | Some (Declarations.Declared _) -> Alcotest.fail "symlinked client_setup guide was followed"
  | None -> Alcotest.fail "custom-group missing"

(* A turn asks for the whole list. It is read again only when something it
   was read from changes. *)
let test_the_list_is_kept_until_a_file_changes () =
  with_runtime_dirs @@ fun ~root:_ ~identity_dir ~overrides_dir ~client_setup_dir ->
  let managed = Filename.concat identity_dir "corp.toml" in
  let override = Filename.concat overrides_dir "corp.toml" in
  let write_guide page =
    write_file (Filename.concat client_setup_dir "corp.toml")
      (Printf.sprintf
         {|url = "https://console.example.com/%s"
[[steps]]
look = "press"
field = "Create"
say = "Create the app"
|}
         page)
  in
  let write_corp path label =
    write_file path
      (sample_provider_toml ~id:"corp" ~label ~client_setup:{|client_setup = "group"|} ())
  in
  let check_corp what ~label ~page =
    let all = Declarations.all () in
    (match List.find_opt (fun d -> String.equal (Declarations.id_of d) "corp") all with
     | Some (Declarations.Declared { Provider.label = found; client_setup = Some { Provider.url; _ }; _ }) ->
       Alcotest.(check string) (what ^ ": label") label found;
       Alcotest.(check string) (what ^ ": setup guide") ("https://console.example.com/" ^ page) url
     | Some (Declarations.Declared { Provider.client_setup = None; _ }) ->
       Alcotest.failf "%s: corp has no setup guide" what
     | Some (Declarations.Unreadable { problem; _ }) -> Alcotest.failf "%s: %s" what problem
     | None -> Alcotest.failf "%s: corp is missing" what);
    Alcotest.(check bool) (what ^ ": the list is kept") true (all == Declarations.all ())
  in
  write_guide "apps";
  write_corp managed "Corp";
  check_corp "first read" ~label:"Corp" ~page:"apps";
  write_corp managed "Corp renamed";
  check_corp "changed declaration" ~label:"Corp renamed" ~page:"apps";
  write_guide "new-apps";
  check_corp "changed setup guide" ~label:"Corp renamed" ~page:"new-apps";
  write_corp override "Corp here";
  check_corp "added override" ~label:"Corp here" ~page:"new-apps";
  Sys.remove override;
  check_corp "removed override" ~label:"Corp renamed" ~page:"new-apps"

let test_a_list_with_an_unreadable_file_is_read_again () =
  with_runtime_dirs @@ fun ~root:_ ~identity_dir ~overrides_dir:_ ~client_setup_dir:_ ->
  write_file (Filename.concat identity_dir "corp.toml") "not = [valid";
  let first = Declarations.all () in
  Alcotest.(check bool) "the list is not kept" false (first == Declarations.all ())

let test_promote_file_edit_and_managed_sync_end_to_end () =
  with_runtime_dirs @@ fun ~root ~identity_dir ~overrides_dir ~client_setup_dir ->
  let module Sync = Masc.Managed_asset_sync in
  let promote ~file ~embedded ~edited =
    match
      Declarations.promote_file_edit
        ~overrides_dir
        ~client_setup_dir:(Some client_setup_dir)
        ~file ~embedded ~edited
    with
    | Declarations.Promoted { key } -> Sync.Override_promoted { key }
    | Declarations.Override_exists { key } -> Sync.Override_already_exists { key }
    | Declarations.Not_promotable { reason } -> Sync.Override_not_promotable { reason }
  in
  let run_sync () =
    Sync.sync
      ~domain:Sync.Identity
      ~edit_layer:(Sync.File_overrides promote)
      ~read:Embedded_config.read
      ~files:Embedded_config.file_list
      ~dest_dir:identity_dir
      ()
  in
  (* 1. Pre-manifest stale figma.toml gets hard-cut overwritten by the binary's copy. *)
  let figma_path = Filename.concat identity_dir "figma.toml" in
  let embedded_figma =
    match Embedded_config.read "identity/figma.toml" with
    | Some s -> s
    | None -> Alcotest.fail "missing embedded identity/figma.toml"
  in
  write_file figma_path (sample_provider_toml ~id:"figma" ~label:"Stale Old Figma" ());
  let first = run_sync () in
  Alcotest.(check (list (pair string string))) "first sync failed" [] first.Sync.failed;
  Alcotest.(check string) "hard-cut replaced stale figma.toml" embedded_figma
    (read_file figma_path);
  (* 2. Operator edits identity/figma.toml after manifest -> promoted to identity-overrides/figma.toml. *)
  let edited = sample_provider_toml ~id:"figma" ~label:"Operator Edited Figma" () in
  write_file figma_path edited;
  let second = run_sync () in
  Alcotest.(check (list (pair string string))) "second sync failed" [] second.Sync.failed;
  Alcotest.(check string) "managed copy reset to shipped bytes" embedded_figma
    (read_file figma_path);
  let override_path = Filename.concat overrides_dir "figma.toml" in
  Alcotest.(check string) "override holds operator edit" edited (read_file override_path);
  (match Declarations.find "figma" with
   | Some (Declarations.Declared p) ->
     Alcotest.(check string) "runtime reads promoted override" "Operator Edited Figma"
       p.Provider.label
   | Some (Declarations.Unreadable { problem; _ }) -> Alcotest.fail problem
   | None -> Alcotest.fail "figma missing after promotion");
  (* 3. Idempotent promotion when override already holds identical bytes. *)
  (match
     Declarations.promote_file_edit
       ~overrides_dir
       ~client_setup_dir:(Some client_setup_dir)
       ~file:"figma.toml" ~embedded:embedded_figma ~edited
   with
   | Declarations.Promoted { key = "figma" } -> ()
   | Declarations.Promoted { key } -> Alcotest.failf "wrong key %s" key
   | Declarations.Override_exists _ -> Alcotest.fail "identical override rejected"
   | Declarations.Not_promotable { reason } -> Alcotest.fail reason);
  (* 4. Symlinked overrides_dir is refused by promote_file_edit (no escape write). *)
  let outside_dir = Filename.concat root "outside-dir" in
  Unix.mkdir outside_dir 0o755;
  let symlink_overrides = Filename.concat root "symlink-overrides" in
  Unix.symlink outside_dir symlink_overrides;
  (match
     Declarations.promote_file_edit
       ~overrides_dir:symlink_overrides
       ~client_setup_dir:(Some client_setup_dir)
       ~file:"figma.toml" ~embedded:embedded_figma ~edited
   with
   | Declarations.Not_promotable _ ->
     Alcotest.(check bool) "nothing written outside symlinked overrides dir" false
       (Sys.file_exists (Filename.concat outside_dir "figma.toml"))
   | Declarations.Promoted _ | Declarations.Override_exists _ ->
     Alcotest.fail "promote_file_edit followed symlinked overrides_dir");
  (* 4b. A symlinked parent config root (e.g. a linked .masc/config) still works cleanly. *)
  let parent_link = Filename.concat (Filename.dirname root) (Filename.basename root ^ "-link") in
  Unix.symlink root parent_link;
  Fun.protect
    ~finally:(fun () ->
      Declarations.set_runtime_dirs
        { Declarations.identity_dir = Some identity_dir
        ; overrides_dir
        ; client_setup_dir = Some client_setup_dir
        };
      try Unix.unlink parent_link with Unix.Unix_error _ -> ())
    (fun () ->
      Declarations.set_runtime_dirs
        { Declarations.identity_dir = Some (Filename.concat parent_link "identity")
        ; overrides_dir = Filename.concat parent_link "identity-overrides"
        ; client_setup_dir = Some (Filename.concat parent_link "identity-client-setup")
        };
      match Declarations.find "figma" with
      | Some (Declarations.Declared p) ->
        Alcotest.(check string) "symlinked parent config root still reads override"
          "Operator Edited Figma" p.Provider.label
      | Some (Declarations.Unreadable { problem; _ }) -> Alcotest.fail problem
      | None -> Alcotest.fail "figma missing through symlinked parent config root");
  (* 5. Broken TOML edit is refused (Not_promotable) and preserved beside the file. *)
  write_file figma_path "broken = [toml";
  let third = run_sync () in
  Alcotest.(check (list (pair string string))) "third sync failed" [] third.Sync.failed;
  Alcotest.(check string) "existing override not clobbered by broken edit" edited
    (read_file override_path);
  Alcotest.(check string) "managed copy reset again" embedded_figma (read_file figma_path);
  match third.Sync.operator_edits with
  | [ { Sync.path = "identity/figma.toml"; outcome = Sync.Preserved_not_promotable _ } ] -> ()
  | other -> Alcotest.failf "expected Preserved_not_promotable, got %d edit(s)" (List.length other)

let () =
  Alcotest.run "keeper_identity_declarations"
    [ ( "the set as shipped",
        [ Alcotest.test_case "every declaration reads" `Quick
            test_every_shipped_declaration_reads;
          Alcotest.test_case "no two share an access token entry" `Quick
            test_no_two_providers_share_an_access_token_entry;
          Alcotest.test_case "no two share an expiry entry" `Quick
            test_no_two_providers_share_an_expiry_entry;
          Alcotest.test_case "no two share a refresh token file" `Quick
            test_no_two_providers_share_a_refresh_token_file;
          Alcotest.test_case "every declaration names storable places" `Quick
            test_every_declaration_names_places_the_projection_accepts;
          Alcotest.test_case "shipped endpoints stay current" `Quick
            test_shipped_endpoints_stay_current;
        ] );
      ( "runtime sync and overrides",
        [ Alcotest.test_case "precedence, custom providers, client setup, and path safety" `Quick
            test_runtime_precedence_custom_providers_and_safety;
          Alcotest.test_case "the list is kept until a file changes" `Quick
            test_the_list_is_kept_until_a_file_changes;
          Alcotest.test_case "a list with an unreadable file is read again" `Quick
            test_a_list_with_an_unreadable_file_is_read_again;
          Alcotest.test_case "hard-cut sync and promote_file_edit end to end" `Quick
            test_promote_file_edit_and_managed_sync_end_to_end;
        ] );
    ]
