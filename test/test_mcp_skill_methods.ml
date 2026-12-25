(* MCP skill surface (skills/list·skills/get) over the published snapshot.

   Each case boots its own temp workspace, writes a real SKILL.md package on
   disk, publishes it through the real Skill_catalog_snapshot_service, and
   drives Masc.Mcp_skill_methods.handle directly — the same handler the MCP
   server routes skills/* requests to. The lazy-loading contract is pinned
   structurally: the list response must not contain any body text, and get
   must refuse to serve bytes whose digest disagrees with the published pin
   or the caller's own pin. *)

let source_text ~name ~description ~body =
  Printf.sprintf
    {|---
name: %s
description: %s
---

%s|}
    name description body

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () ->
      output_string oc content)

let mkdir_p path =
  let rec create path =
    if Sys.file_exists path then ()
    else
      (try Unix.mkdir path 0o755 with
       | Unix.Unix_error (Unix.EEXIST, _, _) -> ()
       | Unix.Unix_error (Unix.ENOENT, _, _) ->
         create (Filename.dirname path);
         Unix.mkdir path 0o755)
  in
  create path

let install_skill ~base_path ~source_dir ~package ~name ~description ~body =
  let source_root = Filename.concat base_path source_dir in
  let package_dir = Filename.concat source_root package in
  mkdir_p source_root;
  mkdir_p package_dir;
  let text = source_text ~name ~description ~body in
  write_file (Filename.concat package_dir "SKILL.md") text;
  text

let config_text source_dir =
  Printf.sprintf
    {|[skills]
resource-read-max-bytes = 16384
[[skills.sources]]
id = "fixture"
anchor = "base-path"
path = "%s"
access = "read-only"
|}
    source_dir

let publish ~base_path source_dir =
  match Skill_catalog_snapshot_service.workspace_of_base_path ~base_path with
  | Error _ -> Alcotest.fail "fixture base path was not a canonical workspace"
  | Ok workspace -> (
      let observation =
        { Skill_catalog_snapshot_service.path =
            Filename.concat base_path "runtime.toml"
        ; source_text = config_text source_dir }
      in
      match
        Skill_catalog_snapshot_service.refresh ~workspace ~user_home:None
          ~read_config:(fun () -> observation)
      with
      | Published _ | Unchanged _ -> ()
      | Workspace_retired -> Alcotest.fail "fixture workspace retired during setup")

let setup_one_skill ~body =
  let base_path = Filename.temp_dir "masc-mcp-skills-" "" in
  let source_dir = "fixtures/skills" in
  let text =
    install_skill ~base_path ~source_dir ~package:"demo-skill"
      ~name:"demo-skill"
      ~description:"A fixture skill for the lazy-loading surface."
      ~body
  in
  publish ~base_path source_dir;
  (base_path, text, source_dir)

let call ~base_path meth params =
  match Masc.Mcp_skill_methods.method_of_string meth with
  | None -> Alcotest.failf "not a skill method name: %s" meth
  | Some method_ ->
    Masc.Mcp_skill_methods.handle ~base_path ~id:(`Int 1) method_ params

let result_fields what json =
  match (json : Yojson.Safe.t) with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> result_fields
      | Some _ | None -> Alcotest.failf "%s: no result object in response" what)
  | _ -> Alcotest.failf "%s: response is not an object" what

let error_fields what json =
  match (json : Yojson.Safe.t) with
  | `Assoc fields -> (
      match List.assoc_opt "error" fields with
      | Some (`Assoc error_fields) -> error_fields
      | Some _ | None -> Alcotest.failf "%s: no error object in response" what)
  | _ -> Alcotest.failf "%s: response is not an object" what

let error_code what json =
  match List.assoc_opt "code" (error_fields what json) with
  | Some (`Int code) -> code
  | Some _ | None -> Alcotest.failf "%s: error without integer code" what

let error_reason what json =
  match List.assoc_opt "data" (error_fields what json) with
  | Some (`Assoc data) -> (
      match List.assoc_opt "reason" data with
      | Some (`String reason) -> reason
      | Some _ | None -> Alcotest.failf "%s: error data without reason" what)
  | Some _ | None -> Alcotest.failf "%s: error without data" what

let string_field what fields key =
  match List.assoc_opt key fields with
  | Some (`String value) -> value
  | Some _ | None -> Alcotest.failf "%s: %s is not a string" what key

let int_field what fields key =
  match List.assoc_opt key fields with
  | Some (`Int value) -> value
  | Some _ | None -> Alcotest.failf "%s: %s is not an integer" what key

let is_lowercase_hex_64 s =
  String.length s = 64
  && String.for_all
       (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
       s

let listed_skill_fields ~base_path =
  let result =
    result_fields "skills/list"
      (call ~base_path "skills/list" (Some (`Assoc [])))
  in
  match List.assoc_opt "skills" result with
  | Some (`List [ first ]) -> Yojson.Safe.Util.to_assoc first
  | Some (`List _) | Some _ | None ->
    Alcotest.fail "expected exactly one listed skill"

let test_list_serves_metadata_without_bodies () =
  let body = "# Demo\n\nSECRETBODY-4213-42\n" in
  let base_path, text, source_dir = setup_one_skill ~body in
  let listed = call ~base_path "skills/list" (Some (`Assoc [])) in
  let fields = listed_skill_fields ~base_path in
  Alcotest.(check string) "metadata name" "demo-skill"
    (string_field "skills/list" fields "name");
  Alcotest.(check string) "metadata description"
    "A fixture skill for the lazy-loading surface."
    (string_field "skills/list" fields "description");
  Alcotest.(check int) "metadata size is the exact byte size"
    (String.length text)
    (int_field "skills/list" fields "size");
  Alcotest.(check string) "metadata path is workspace-relative"
    (source_dir ^ "/demo-skill/SKILL.md")
    (string_field "skills/list" fields "path");
  Alcotest.(check bool) "metadata sha256 is 64 lowercase hex" true
    (is_lowercase_hex_64 (string_field "skills/list" fields "sha256"));
  let result = result_fields "skills/list" listed in
  Alcotest.(check bool) "snapshot and catalog revisions are named" true
    (List.assoc_opt "snapshotRevision" result <> None
    && List.assoc_opt "catalogRevision" result <> None);
  Alcotest.(check bool) "list response carries no body text" false
    (String_util.contains_substring (Yojson.Safe.to_string listed) "SECRETBODY-4213-42")

let test_get_loads_body_on_demand () =
  let body = "# Demo\n\nBODY-ON-DEMAND-4213\n" in
  let base_path, _text, _source_dir = setup_one_skill ~body in
  let listed_fields = listed_skill_fields ~base_path in
  let listed_sha = string_field "skills/list" listed_fields "sha256" in
  let listed_size = int_field "skills/list" listed_fields "size" in
  let got =
    result_fields "skills/get"
      (call ~base_path "skills/get"
         (Some (`Assoc [ ("name", `String "demo-skill") ])))
  in
  (* Skill_document keeps the newline that follows the closing front-matter
     fence, so the served body starts with one extra leading '\n'. *)
  Alcotest.(check string) "get serves the exact body"
    ("\n" ^ body)
    (string_field "skills/get" got "body");
  Alcotest.(check string) "get sha equals the listed pin" listed_sha
    (string_field "skills/get" got "sha256");
  Alcotest.(check int) "get size equals the listed pin" listed_size
    (int_field "skills/get" got "size")

let test_wrong_client_pin_refuses () =
  let body = "# Demo\n\nPINNED-BODY-4213\n" in
  let base_path, _text, _source_dir = setup_one_skill ~body in
  let wrong_sha = String.make 64 '0' in
  let refused =
    call ~base_path "skills/get"
      (Some
         (`Assoc
           [ ("name", `String "demo-skill");
             ("expectedSha256", `String wrong_sha) ]))
  in
  Alcotest.(check int) "wrong sha pin refuses with invalid params" (-32602)
    (error_code "skills/get" refused);
  Alcotest.(check string) "wrong sha pin names the refusal kind"
    "approval_invalidated" (error_reason "skills/get" refused);
  let short =
    call ~base_path "skills/get"
      (Some
         (`Assoc
           [ ("name", `String "demo-skill");
             ("expectedSha256", `String (String.sub wrong_sha 0 63)) ]))
  in
  Alcotest.(check int) "a pin that is no digest is invalid params" (-32602)
    (error_code "skills/get" short);
  Alcotest.(check bool) "and does not say that the Skill changed" false
    (List.mem_assoc "data" (error_fields "skills/get" short));
  let refused_size =
    call ~base_path "skills/get"
      (Some
         (`Assoc
           [ ("name", `String "demo-skill"); ("expectedSize", `Int 1) ]))
  in
  Alcotest.(check int) "wrong size pin refuses with invalid params" (-32602)
    (error_code "skills/get" refused_size);
  Alcotest.(check string) "wrong size pin names the refusal kind"
    "approval_invalidated" (error_reason "skills/get" refused_size);
  Alcotest.(check bool) "pin refusal carries no body" false
    (String_util.contains_substring (Yojson.Safe.to_string refused) "PINNED-BODY-4213")

let test_changed_file_refuses_to_serve () =
  let body = "# Demo\n\nOLD-BODY-MARKER-4213\n" in
  let base_path, _text, source_dir = setup_one_skill ~body in
  let listed_fields = listed_skill_fields ~base_path in
  let pinned_sha = string_field "skills/list" listed_fields "sha256" in
  let new_text =
    source_text ~name:"demo-skill"
      ~description:"A fixture skill for the lazy-loading surface."
      ~body:"# Demo\n\nNEW-BODY-MARKER-4213\n"
  in
  write_file
    (Filename.concat
       (Filename.concat (Filename.concat base_path source_dir) "demo-skill")
       "SKILL.md")
    new_text;
  let refused =
    call ~base_path "skills/get"
      (Some (`Assoc [ ("name", `String "demo-skill") ]))
  in
  Alcotest.(check int) "changed file refuses" (-32602)
    (error_code "skills/get" refused);
  Alcotest.(check string) "changed file names the refusal kind" "snapshot_stale"
    (error_reason "skills/get" refused);
  let data =
    match List.assoc_opt "data" (error_fields "skills/get" refused) with
    | Some (`Assoc data) -> data
    | Some _ | None -> Alcotest.fail "stale refusal without data object"
  in
  Alcotest.(check string) "the stale pin is named in data" pinned_sha
    (match List.assoc_opt "expectedSha256" data with
     | Some (`String sha) -> sha
     | Some _ | None -> Alcotest.fail "no expectedSha256 in data");
  Alcotest.(check string) "the stale refusal reports the changed revision"
    (Skill_reference.content_revision_of_source_text new_text
     |> Skill_reference.content_revision_to_string)
    (string_field "stale revision" data "observedSha256");
  Alcotest.(check bool) "the new bytes are not served" false
    (String_util.contains_substring (Yojson.Safe.to_string refused) "NEW-BODY-MARKER-4213");
  Alcotest.(check bool) "the stale body is not served either" false
    (String_util.contains_substring (Yojson.Safe.to_string refused) "OLD-BODY-MARKER-4213")

let test_get_requires_owned_regular_file () =
  let base_path, text, source_dir = setup_one_skill ~body:"# Demo\n" in
  let directory = Filename.concat base_path (source_dir ^ "/demo-skill") in
  let source = Filename.concat directory "SKILL.md" in
  let copy = Filename.concat directory "same-document.md" in
  write_file copy text;
  Sys.remove source;
  Unix.symlink "same-document.md" source;
  let refused =
    call ~base_path "skills/get" (Some (`Assoc [ "name", `String "demo-skill" ]))
  in
  Alcotest.(check string) "the published file must be regular at read time"
    "file_unreadable" (error_reason "skills/get" refused)

let test_larger_file_reports_stale_size () =
  let base_path, text, source_dir = setup_one_skill ~body:"# Demo\n" in
  let file = Filename.concat base_path (source_dir ^ "/demo-skill/SKILL.md") in
  let changed = text ^ "\nMore content after publication.\n" in
  write_file file changed;
  let refused =
    call ~base_path "skills/get" (Some (`Assoc [ "name", `String "demo-skill" ]))
  in
  Alcotest.(check string) "changed size is stale" "snapshot_stale"
    (error_reason "skills/get" refused);
  match List.assoc_opt "data" (error_fields "skills/get" refused) with
  | Some (`Assoc fields) ->
    Alcotest.(check int) "reports the published size" (String.length text)
      (int_field "stale size" fields "expectedSize");
    Alcotest.(check int) "reports the observed size" (String.length changed)
      (int_field "stale size" fields "observedSize")
  | Some _ | None -> Alcotest.fail "stale size refusal without data object"

let test_unreadable_file_refuses_without_body () =
  let body = "# Demo\n\nUNREADABLE-MARKER-4213\n" in
  let base_path, _text, source_dir = setup_one_skill ~body in
  let listed_fields = listed_skill_fields ~base_path in
  let listed_path = string_field "skills/list" listed_fields "path" in
  Sys.remove
    (Filename.concat
       (Filename.concat (Filename.concat base_path source_dir) "demo-skill")
       "SKILL.md");
  let refused =
    call ~base_path "skills/get"
      (Some (`Assoc [ ("name", `String "demo-skill") ]))
  in
  Alcotest.(check int) "unreadable file refuses with not ready" (-32002)
    (error_code "skills/get" refused);
  Alcotest.(check string) "unreadable file names the refusal kind"
    "file_unreadable" (error_reason "skills/get" refused);
  let data =
    match List.assoc_opt "data" (error_fields "skills/get" refused) with
    | Some (`Assoc data) -> data
    | Some _ | None -> Alcotest.fail "unreadable refusal without data object"
  in
  Alcotest.(check string)
    "unreadable refusal addresses the file workspace-relative" listed_path
    (match List.assoc_opt "path" data with
     | Some (`String path) -> path
     | Some _ | None -> Alcotest.fail "no path in unreadable refusal data");
  Alcotest.(check bool) "unreadable refusal serves no body" false
    (String_util.contains_substring (Yojson.Safe.to_string refused)
       "UNREADABLE-MARKER-4213");
  Alcotest.(check bool) "unreadable refusal data carries no host path" false
    (String_util.contains_substring (Yojson.Safe.to_string (`Assoc data))
       base_path);
  (* pangyo CR 6119044116: the host path may not appear anywhere in the
     refusal, not just in data. source_dir ("fixtures/skills") is
     workspace-relative and legitimately names the file in data.path, so
     only the host temp path is asserted absent from the whole response. *)
  Alcotest.(check bool) "unreadable refusal carries no host path anywhere" false
    (String_util.contains_substring (Yojson.Safe.to_string refused) base_path)

let test_directory_skill_md_refuses () =
  let base_path, _text, source_dir =
    setup_one_skill ~body:"# Demo\n\nEISDIR-MARKER-4213\n"
  in
  let skill_md =
    Filename.concat
      (Filename.concat (Filename.concat base_path source_dir) "demo-skill")
      "SKILL.md"
  in
  Sys.remove skill_md;
  Unix.mkdir skill_md 0o755;
  let refused =
    call ~base_path "skills/get"
      (Some (`Assoc [ ("name", `String "demo-skill") ]))
  in
  Alcotest.(check int) "directory SKILL.md refuses with not ready" (-32002)
    (error_code "skills/get" refused);
  Alcotest.(check string) "directory SKILL.md names the refusal kind"
    "file_unreadable" (error_reason "skills/get" refused);
  Alcotest.(check bool) "directory refusal serves no body" false
    (String_util.contains_substring (Yojson.Safe.to_string refused)
       "EISDIR-MARKER-4213");
  Alcotest.(check bool) "directory refusal carries no host path anywhere" false
    (String_util.contains_substring (Yojson.Safe.to_string refused) base_path)

let test_unknown_skill_refuses () =
  let base_path, _text, _source_dir =
    setup_one_skill ~body:"# Demo\n\nUNKNOWN-4213\n"
  in
  let refused =
    call ~base_path "skills/get"
      (Some (`Assoc [ ("name", `String "absent-skill") ]))
  in
  Alcotest.(check int) "unknown skill refuses with invalid params" (-32602)
    (error_code "skills/get" refused);
  Alcotest.(check string) "unknown skill names the refusal kind" "unknown_skill"
    (error_reason "skills/get" refused)

let test_unpublished_workspace_refuses () =
  let base_path = Filename.temp_dir "masc-mcp-skills-empty-" "" in
  let listed = call ~base_path "skills/list" (Some (`Assoc [])) in
  Alcotest.(check int) "no publication refuses with not ready" (-32002)
    (error_code "skills/list" listed);
  Alcotest.(check string) "no publication names the refusal kind"
    "snapshot_unavailable" (error_reason "skills/list" listed);
  let got =
    call ~base_path "skills/get"
      (Some (`Assoc [ ("name", `String "demo-skill") ]))
  in
  Alcotest.(check int) "get without publication refuses too" (-32002)
    (error_code "skills/get" got)

let test_malformed_params_refuse () =
  let base_path, _text, _source_dir =
    setup_one_skill ~body:"# Demo\n\nPARAMS-4213\n"
  in
  let missing = call ~base_path "skills/get" None in
  Alcotest.(check int) "missing params refuse" (-32602)
    (error_code "skills/get" missing);
  let wrong_name_type =
    call ~base_path "skills/get" (Some (`Assoc [ ("name", `Int 5) ]))
  in
  Alcotest.(check int) "wrong-typed name refuses" (-32602)
    (error_code "skills/get" wrong_name_type);
  let wrong_size_type =
    call ~base_path "skills/get"
      (Some
         (`Assoc
           [ ("name", `String "demo-skill"); ("expectedSize", `String "5") ]))
  in
  Alcotest.(check int) "wrong-typed size pin refuses" (-32602)
    (error_code "skills/get" wrong_size_type);
  let not_an_object = call ~base_path "skills/get" (Some (`String "x")) in
  Alcotest.(check int) "non-object params refuse" (-32602)
    (error_code "skills/get" not_an_object)

let () =
  Alcotest.run "mcp_skill_methods"
    [
      ( "lazy loading"
      , [
          Alcotest.test_case "list serves metadata without bodies" `Quick
            test_list_serves_metadata_without_bodies;
          Alcotest.test_case "get loads the body only when asked" `Quick
            test_get_loads_body_on_demand;
          Alcotest.test_case "a wrong client pin refuses" `Quick
            test_wrong_client_pin_refuses;
          Alcotest.test_case "changed file bytes refuse to serve" `Quick
            test_changed_file_refuses_to_serve;
          Alcotest.test_case "skills/get requires an owned regular file" `Quick
            test_get_requires_owned_regular_file;
          Alcotest.test_case "larger file reports stale size" `Quick
            test_larger_file_reports_stale_size;
          Alcotest.test_case "unreadable file bytes refuse to serve" `Quick
            test_unreadable_file_refuses_without_body;
          Alcotest.test_case "directory SKILL.md refuses to serve" `Quick
            test_directory_skill_md_refuses;
          Alcotest.test_case "unknown skill refuses" `Quick
            test_unknown_skill_refuses;
          Alcotest.test_case "unpublished workspace refuses" `Quick
            test_unpublished_workspace_refuses;
          Alcotest.test_case "malformed params refuse" `Quick
            test_malformed_params_refuse;
        ] )
    ]
