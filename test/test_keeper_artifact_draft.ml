open Masc

let require = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg

let with_temp_dir f =
  let base = Filename.temp_file "keeper_artifact_draft_v3_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f (Unix.realpath base))

let member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some v -> v
     | None -> Alcotest.fail ("missing field: " ^ key))
  | _ -> Alcotest.fail ("expected object for field: " ^ key)

let text = function
  | `String s -> s
  | _ -> Alcotest.fail "expected string"

let int_of = function
  | `Int n -> n
  | _ -> Alcotest.fail "expected int"

let success (exec : Keeper_tool_execution.t) =
  (match exec.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred _ -> Alcotest.fail "expected Completed, got Deferred"
   | Tool_result.Failed _ ->
     Alcotest.fail ("expected Completed, got Failed: " ^ exec.raw_output));
  match exec.data with
  | Some data -> data
  | None -> Alcotest.fail "expected JSON data in succeeded tool result"

let expect_failure ~expected_class (exec : Keeper_tool_execution.t) =
  match exec.disposition with
  | Tool_result.Completed () -> Alcotest.fail "expected failure, got Completed"
  | Tool_result.Deferred _ -> Alcotest.fail "expected failure, got Deferred"
  | Tool_result.Failed actual ->
    Alcotest.(check bool) "expected failure class" true
      (actual = expected_class)

let test_schema_descriptor_clean () =
  let descriptor =
    match Keeper_tool_descriptor.find_id "keeper.artifact.draft" with
    | Some d -> d
    | None -> Alcotest.fail "keeper.artifact.draft descriptor missing"
  in
  Alcotest.(check (list string)) "model_schema_errors empty" []
    (Keeper_tool_descriptor.model_schema_errors descriptor)

let test_tool_matrix_and_legacy_actions () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let call args =
    Keeper_artifact_draft.handle ~base_path ~public_base:None ~keeper:"keeper-editor" ~args ()
  in
  expect_failure ~expected_class:Tool_result.Policy_rejection
    (call
       (`Assoc
          [ "action", `String "open"
          ; "artifact_id", `String "tool-matrix-missing-artifact"
          ]));
  (* Legacy Yjs actions are rejected *)
  List.iter
    (fun legacy_action ->
       expect_failure ~expected_class:Tool_result.Policy_rejection
         (call (`Assoc [ "action", `String legacy_action ])))
    [ "select"; "resolve"; "checkpoint" ]

let test_full_keeper_draft_workflow () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let req =
    Published_artifact.request_of_json
      (`Assoc
         [ "title", `String "Design"
         ; "summary", `String "Initial summary"
         ; "format", `String "markdown"
         ; "content", `String "# Design\n\nAlpha body\n"
         ])
    |> require
  in
  let artifact, rev =
    match Published_artifact_store.publish ~base_path ~author:"keeper-editor" req with
    | Ok pair -> pair
    | Error err -> Alcotest.fail (Published_artifact_store.error_message err)
  in
  let call args =
    Keeper_artifact_draft.handle ~base_path ~public_base:None ~keeper:"keeper-editor" ~args ()
  in
  let opened =
    call
      (`Assoc
         [ "action", `String "open"
         ; "artifact_id", `String artifact.id
         ; "revision", `Int rev.revision
         ])
    |> success
  in
  let target = member "target" opened in
  let blocks =
    match member "blocks" opened with
    | `List xs -> xs
    | _ -> Alcotest.fail "blocks must be list"
  in
  let second_block_id =
    match blocks with
    | [ _; b2 ] -> member "id" b2 |> text
    | _ -> Alcotest.fail "expected 2 blocks"
  in
  let req_id = member "next_request_id" opened |> text in
  (* Edit block 2 *)
  let edited =
    call
      (`Assoc
         [ "action", `String "edit"
         ; "target", target
         ; "expected", `Int 0
         ; "request", `String req_id
         ; "ops",
           `List
             [ `Assoc
                 [ "op", `String "update"
                 ; "id", `String second_block_id
                 ; "body",
                   `Assoc
                     [ "kind", `String "paragraph"
                     ; "text", `String "Alpha revised"
                     ]
                 ]
             ]
         ])
    |> success
  in
  Alcotest.(check int) "edited rev" 1 (member "rev" edited |> int_of);
  Alcotest.(check int) "edited from" 0 (member "expected" edited |> int_of);
  Alcotest.(check string) "accepted edit" req_id (member "request" edited |> text);
  Alcotest.(check string) "same artifact" artifact.id
    (member "target" edited |> member "artifact_id" |> text);
  Alcotest.(check string) "same draft" (member "generation" target |> text)
    (member "target" edited |> member "generation" |> text);
  Alcotest.(check bool) "separate next command" false
    (String.equal req_id (member "next_request_id" edited |> text));
  (* Read delta since rev 0 *)
  let delta_read =
    call
      (`Assoc
         [ "action", `String "read"
         ; "target", target
         ; "since", `Int 0
         ])
    |> success
  in
  Alcotest.(check string) "delta mode" "delta" (member "mode" delta_read |> text);
  (* Discuss: comment with proposal and accept *)
  let thread_id = member "next_request_id" delta_read |> text in
  let discussed =
    call
      (`Assoc
         [ "action", `String "discuss"
         ; "target", target
         ; "discussion_request",
           `Assoc
             [ "id", `String thread_id
             ; "command",
               `Assoc
                 [ "kind", `String "comment"
                 ; "anchor",
                   `Assoc
                     [ "block", `String second_block_id
                     ; "quote", `String "revised"
                     ; "prefix", `String "Alpha "
                     ; "suffix", `String ""
                     ]
                 ; "body", `String "Polish wording"
                 ; "proposal", `String "finalized"
                 ]
             ]
         ])
    |> success
  in
  let accept_id = member "next_request_id" discussed |> text in
  let accepted =
    call
      (`Assoc
         [ "action", `String "discuss"
         ; "target", target
         ; "discussion_request",
           `Assoc
             [ "id", `String accept_id
             ; "command",
               `Assoc
                 [ "kind", `String "accept"
                 ; "thread_id", `String thread_id
                 ]
             ]
         ])
    |> success
  in
  Alcotest.(check int) "accept bumped rev to 2" 2 (member "rev" accepted |> int_of);
  (* Publish rev 2 *)
  let published =
    call
      (`Assoc
         [ "action", `String "publish"
         ; "target", target
         ; "draft_revision", `Int 2
         ; "summary", `String "Updated summary"
         ])
    |> success
  in
  Alcotest.(check string) "published status" "published"
    (member "status" published |> text);
  Alcotest.(check int) "base_publication advanced to 2" 2
    (member "base_publication" published |> int_of);
  Alcotest.(check int) "published snapshot" 2
    (member "draft_revision" published |> int_of);
  let recover revision publication =
    call
      (`Assoc
         [ "action", `String "publish"
         ; "target", target
         ; "draft_revision", `Int revision
         ; "recover_publication", publication
         ])
  in
  expect_failure ~expected_class:Tool_result.Policy_rejection (recover 0 `Null);
  expect_failure ~expected_class:Tool_result.Policy_rejection (recover 0 (`Int 2));
  let recovered = recover 2 (`Int 2) |> success in
  Alcotest.(check int) "recovery preserved publication" 2
    (member "base_publication" recovered |> int_of);
  let latest = call (member "read_latest" published) |> success |> member "artifact" in
  Alcotest.(check string) "draft receipt reads the edited document" artifact.id
    (member "id" latest |> text);
  Alcotest.(check string) "draft receipt reaches the new summary" "Updated summary"
    (member "summary" latest |> text)

let has_field key = function
  | `Assoc fields -> List.mem_assoc key fields
  | _ -> Alcotest.fail ("expected object for field: " ^ key)

(* A Keeper hands these links to a person, who is not on the server's
   computer: they go on the address people open, and only when there is one. *)
let test_links_on_the_public_address () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let public_base = "https://masc.example.test" in
  let publication =
    Keeper_artifact_publish.handle ~public_base:None ~base_path ~author:"keeper-editor"
      ~args:(`Assoc
         [ "title", `String "Links"
         ; "summary", `String "Where a person opens it"
         ; "format", `String "markdown"
         ; "content", `String "# Links\n"
         ])
    |> success
  in
  let id = member "id" (member "artifact" publication) |> text in
  let call ~public_base args =
    Keeper_artifact_draft.handle ~base_path ~public_base ~keeper:"keeper-editor" ~args ()
    |> success
  in
  let found ~public_base =
    match
      member "artifacts"
        (call ~public_base (`Assoc [ "action", `String "find"; "query", `String "" ]))
    with
    | `List [ row ] -> row
    | _ -> Alcotest.fail "expected exactly one candidate"
  in
  let published ~public_base =
    call ~public_base (member "read_latest" publication)
  in
  let dashboard_page = public_base ^ "/dashboard#/knowledge/artifacts/" ^ id in
  Alcotest.(check string) "find gives the dashboard page on the public address"
    dashboard_page (member "public_url" (found ~public_base:(Some public_base)) |> text);
  let private_read = published ~public_base:(Some public_base) in
  Alcotest.(check string) "publication receipt reads its source" "# Links\n"
    (member "content" private_read |> text);
  Alcotest.(check string) "published gives the dashboard page on the public address"
    dashboard_page (member "public_url" private_read |> text);
  Alcotest.(check bool) "a private artifact reads as not shared" true
    (member "shared" private_read = `Bool false);
  Alcotest.(check bool) "a private artifact has no share link" false
    (has_field "share_url" private_read);
  ignore
    (Published_artifact_store.set_shared ~base_path ~id ~shared:true
     |> Result.map_error Published_artifact_store.error_message
     |> require);
  let shared_read = published ~public_base:(Some public_base) in
  Alcotest.(check string) "a shared artifact gives the link that opens without a login"
    (public_base ^ "/shared/artifacts/" ^ id) (member "share_url" shared_read |> text);
  let local_read = published ~public_base:None in
  Alcotest.(check bool) "the share state shows without a public address" true
    (member "shared" local_read = `Bool true);
  Alcotest.(check bool) "no public address, no link on it" false
    (has_field "public_url" local_read || has_field "share_url" local_read);
  Alcotest.(check bool) "find has no link on a public address it does not know" false
    (has_field "public_url" (found ~public_base:None))

let png =
  "\137PNG\r\n\026\n\000\000\000\rIHDR\000\000\000\001\000\000\000\001\008\002\000\000\000\144wS\222"

(* A Keeper sees its page as pictures. The page goes to the renderer with the
   styles its reader gets and with the pictures that this Keeper may open. *)
let test_a_keeper_looks_at_its_page () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let store = Attachment_store.create ~base_path in
  let picture_of keeper =
    Attachment_store.put store ~bytes:(png ^ keeper) ~origin:Attachment_store.User_upload
      ~created_by:keeper ~retention:(Attachment_store.Ephemeral { keeper })
    |> Result.map_error Attachment_store.put_error_to_string
    |> require
  in
  let own = picture_of "keeper-editor" and other = picture_of "keeper-other" in
  let publish format content =
    let request =
      Published_artifact.request_of_json
        (`Assoc
           [ "title", `String "A page"
           ; "summary", `String "Seen before it is told"
           ; "format", `String format
           ; "content", `String content
           ])
      |> require
    in
    let artifact, _ =
      Published_artifact_store.publish ~base_path ~author:"keeper-editor" request
      |> Result.map_error Published_artifact_store.error_message
      |> require
    in
    artifact.Published_artifact.id
  in
  let id =
    publish "html"
      (Printf.sprintf
         {|<!doctype html><h1>A page</h1><img src="/api/v1/attachments/%s"><img src="/api/v1/attachments/%s">|}
         own.Attachment_store.id other.Attachment_store.id)
  in
  let asked = ref [] in
  let screens = 6 in
  let answer ~first =
    let shown = List.filter (fun n -> n <= screens) [ first; first + 1 ] in
    Document_renderer_tar.create_tar
      (("manifest.json",
        Printf.sprintf
          {|{"screens":%d,"wider_by":40,"faint_letters":{"count":3,"listed":[{"colors":["dark"],"letters":"#ebf1f7","behind":"#f5f7fa","contrast":1.06,"needs":4.5,"screen":5,"texts":4,"examples":["Next"]},{"colors":["light","dark"],"letters":"#949494","behind":"#ffffff","contrast":3.03,"needs":4.5,"texts":1,"examples":["a"]}],"stopped":"the browser ended"},"takes_any_answer":{"count":1,"listed":[{"label":"합계 원","pattern":"12"}]},"formulas":{"kept":3,"problem_count":2,"problems":[{"table":"예산","cell":"B2","why":"다름","formula":"=2*3","gives":"6"},{"table":"예산","cell":"B9","why":"그대로"}],"unread":1}}|}
          screens)
       :: List.map (fun n -> Printf.sprintf "screen-%d.png" n, png) shown)
    |> require
  in
  let renderer : Document_renderer.runner =
    { resolve_renderer =
        (fun () ->
          Ok
            { Document_renderer.runtime = Lane_addon_types.Docker
            ; image_digest = "sha256:" ^ String.make 64 '3'
            ; revision = "1"
            })
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op ~stdin ->
          asked := (op, stdin) :: !asked;
          match op with
          | Document_renderer.Look { screen = _; first } ->
            Document_renderer.Reply_tar { stdout = answer ~first; stderr = "" }
          | Document_renderer.Render _
          | Document_renderer.Page _
          | Document_renderer.Pdf _
          | Document_renderer.Export _
          | Document_renderer.Export_page _
          | Document_renderer.Workbook_losses ->
            Document_renderer.Reply_unavailable (Document_renderer.Output_invalid "unexpected op"))
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  let look ?(renderer = renderer) ?(id = id) fields =
    Keeper_artifact_draft.handle ~renderer ~base_path ~public_base:None ~keeper:"keeper-editor"
      ~args:(`Assoc (("action", `String "look") :: ("artifact_id", `String id) :: fields)) ()
  in
  let phone = "screen", `String "phone" in
  let seen = look [ phone; "first_screen", `Int 5 ] in
  let data = success seen in
  Alcotest.(check int) "the revision that was drawn" 1 (member "revision" data |> int_of);
  Alcotest.(check int) "how many screens the page has" screens (member "screens" data |> int_of);
  Alcotest.(check int) "how far it reaches past the edge" 40
    (member "wider_than_screen_px" data |> int_of);
  Alcotest.(check bool) "which letters are hard to read" true
    (Yojson.Safe.equal (member "faint_letters" data)
       (`Assoc
          [ "count", `Int 3
          ; ( "listed"
            , `List
                [ `Assoc
                    [ "colors", `List [ `String "dark" ]
                    ; "letters", `String "#ebf1f7"; "behind", `String "#f5f7fa"
                    ; "contrast", `Float 1.06; "needs", `Float 4.5
                    ; "texts", `Int 4; "examples", `List [ `String "Next" ]; "screen", `Int 5
                    ]
                ; `Assoc
                    [ "colors", `List [ `String "light"; `String "dark" ]
                    ; "letters", `String "#949494"; "behind", `String "#ffffff"
                    ; "contrast", `Float 3.03; "needs", `Float 4.5
                    ; "texts", `Int 1; "examples", `List [ `String "a" ]
                    ]
                ] )
          ; "stopped", `String "the browser ended"
          ]));
  Alcotest.(check bool) "which question takes any answer" true
    (Yojson.Safe.equal (member "takes_any_answer" data)
       (`Assoc
          [ "count", `Int 1
          ; "listed", `List [ `Assoc [ "label", `String "합계 원"; "pattern", `String "12" ] ]
          ]));
  Alcotest.(check bool) "what becomes of its formulas" true
    (Yojson.Safe.equal (member "formulas" data)
       (`Assoc
          [ "kept", `Int 3
          ; "problem_count", `Int 2
          ; ( "problems"
            , `List
                [ `Assoc
                    [ "table", `String "예산"; "cell", `String "B2"; "why", `String "다름"
                    ; "formula", `String "=2*3"; "gives", `String "6" ]
                ; `Assoc [ "table", `String "예산"; "cell", `String "B9"; "why", `String "그대로" ]
                ] )
          ; "unread", `Int 1
          ]));
  Alcotest.(check string) "the numbers of the pictures" "[5,6]"
    (member "shown" data |> Yojson.Safe.to_string);
  let pictures =
    Option.value seen.content_blocks ~default:[]
    |> List.filter_map (function
      | Llm_provider.Types.Image { media_type; source = Llm_provider.Types.Base64 bytes } ->
        Some (media_type, Base64.decode_exn bytes)
      | _ -> None)
  in
  Alcotest.(check (list (pair string string))) "one picture for each number"
    [ "image/png", png; "image/png", png ] pictures;
  (match !asked with
   | [ (op, input) ] ->
     Alcotest.(check (list string)) "what the renderer was asked" [ "look"; "phone"; "5" ]
       (Document_renderer.worker_command op);
     let sent part = String_util.contains_substring input part in
     let entry (meta : Attachment_store.meta) =
       "media/" ^ Agent_core_sha256.to_hex meta.sha256 ^ "."
     in
     Alcotest.(check bool) "with the styles its reader gets" true
       (sent "data-masc-artifact-foundation");
     Alcotest.(check (pair bool bool)) "only the picture this Keeper may open" (true, false)
       (sent (entry own), sent (entry other))
   | _ -> Alcotest.fail "the renderer was not asked exactly once");
  let refused name expected exec =
    expect_failure ~expected_class:Tool_result.Policy_rejection exec;
    Alcotest.(check bool) (name ^ ": " ^ exec.Keeper_tool_execution.raw_output) true
      (String_util.contains_substring exec.raw_output expected)
  in
  ignore (success (look [ "screen", `String "desktop" ]));
  Alcotest.(check (list string)) "on a large screen, from its first one" [ "look"; "desktop"; "1" ]
    (Document_renderer.worker_command (fst (List.hd !asked)));
  refused "past the end" "6 screens" (look [ phone; "first_screen", `Int 7 ]);
  let drawn = List.length !asked in
  refused "no such screen" "phone, laptop or desktop" (look [ "screen", `String "watch" ]);
  refused "a screen before the first" "first_screen" (look [ phone; "first_screen", `Int 0 ]);
  refused "Markdown has no page of its own" "Markdown" (look ~id:(publish "markdown" "# A\n") [ phone ]);
  Alcotest.(check int) "a refused look draws nothing" drawn (List.length !asked);
  let no_image =
    { renderer with
      Document_renderer.resolve_renderer = (fun () -> Error Document_renderer.Image_missing)
    }
  in
  let unavailable = look ~renderer:no_image [ phone ] in
  expect_failure ~expected_class:Tool_result.Runtime_failure unavailable;
  Alcotest.(check bool) "it says how to get the renderer" true
    (String_util.contains_substring unavailable.raw_output "masc document-renderer-setup")

let () =
  Alcotest.run "keeper_artifact_draft"
    [ "schema", [ Alcotest.test_case "descriptor has zero schema errors" `Quick test_schema_descriptor_clean ]
    ; "refusals", [ Alcotest.test_case "tool matrix & removed legacy actions" `Quick test_tool_matrix_and_legacy_actions ]
    ; "workflow", [ Alcotest.test_case "open, edit, read delta, discuss, publish" `Quick test_full_keeper_draft_workflow ]
    ; "look", [ Alcotest.test_case "a Keeper sees its page as pictures" `Quick test_a_keeper_looks_at_its_page ]
    ; "links", [ Alcotest.test_case "links on the public address" `Quick test_links_on_the_public_address ]
    ]
