open Masc

let require = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path

let with_temp_dir f =
  let base = Filename.temp_file "keeper_artifact_draft_v3_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f (Unix.realpath base))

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
  (* Matches test_keeper_tool_matrix_cases.ml input *)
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
    (member "base_publication" published |> int_of)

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
  let req =
    Published_artifact.request_of_json
      (`Assoc
         [ "title", `String "Links"
         ; "summary", `String "Where a person opens it"
         ; "format", `String "markdown"
         ; "content", `String "# Links\n"
         ])
    |> require
  in
  let artifact, _ =
    Published_artifact_store.publish ~base_path ~author:"keeper-editor" req
    |> Result.map_error Published_artifact_store.error_message
    |> require
  in
  let id = artifact.Published_artifact.id in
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
    call ~public_base (`Assoc [ "action", `String "published"; "artifact_id", `String id ])
  in
  let dashboard_page = public_base ^ "/dashboard/#/knowledge/artifacts/" ^ id in
  Alcotest.(check string) "find gives the dashboard page on the public address"
    dashboard_page (member "public_url" (found ~public_base:(Some public_base)) |> text);
  let private_read = published ~public_base:(Some public_base) in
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

let () =
  Alcotest.run "keeper_artifact_draft"
    [ "schema", [ Alcotest.test_case "descriptor has zero schema errors" `Quick test_schema_descriptor_clean ]
    ; "refusals", [ Alcotest.test_case "tool matrix & removed legacy actions" `Quick test_tool_matrix_and_legacy_actions ]
    ; "workflow", [ Alcotest.test_case "open, edit, read delta, discuss, publish" `Quick test_full_keeper_draft_workflow ]
    ; "links", [ Alcotest.test_case "links on the public address" `Quick test_links_on_the_public_address ]
    ]
