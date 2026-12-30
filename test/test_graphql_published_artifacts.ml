(** Tests for standalone [Graphql_published_artifacts]
    ([Query.publishedArtifacts], [Query.publishedArtifact]). *)

open Masc
module A = Published_artifact
module S = Published_artifact_store

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_published_artifacts_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let id_or_fail label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let store_ok label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (S.error_message err)

let with_workspace f =
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_messages json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs -> List.map (fun e -> e |> member "message" |> to_string) (to_list errs)

let publish_fixture ~base_path ?id ?expected_revision ?(format = "markdown")
    ?(task_id = Some "task-42") ?(goal_id = Some "goal-7") ~title ~summary
    content =
  let update =
    match (id, expected_revision) with
    | None, None -> []
    | Some id, Some rev ->
        [ ("id", `String id); ("expected_revision", `Int rev) ]
    | Some _, None | None, Some _ ->
        Alcotest.fail "publish_fixture requires id and expected_revision together"
  in
  let opt_json = function None -> `Null | Some s -> `String s in
  let json =
    `Assoc
      (update
       @ [ ("title", `String title)
         ; ("summary", `String summary)
         ; ("format", `String format)
         ; ("content", `String content)
         ; ("task_id", opt_json task_id)
         ; ("goal_id", opt_json goal_id)
         ])
  in
  let req =
    match A.request_of_json json with
    | Ok req -> req
    | Error msg -> Alcotest.failf "request_of_json failed: %s" msg
  in
  store_ok ("publish " ^ title) (S.publish ~base_path ~author:"keeper-doc" req)

let service_caller () : Auth_gate.authenticated =
  { Auth_gate.principal =
      Authz_types.Principal.Service
        (id_or_fail "svc_id"
           (Authz_types.Service_id.of_string "svc-artifact-reader"))
  ; binding =
      Auth_gate.Service_credential
        (id_or_fail "svc_cred"
           (Authz_types.Service_credential_id.of_string "svc-cred-1"))
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let test_field_permissions_narrowing_player_and_service_denial () =
  let service = service_caller () in
  with_workspace @@ fun ~base_path:_ ~config ->
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name)
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query" && field = field_name
             && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
           Graphql_field_permissions.field_permissions))
    [ "publishedArtifacts"; "publishedArtifact" ];
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-artifacts-no-read")
  in
  let narrowed =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing =
        Auth.Narrowed_by
          { permission_set_id = ps_id
          ; name = "broadcast-only"
          ; permissions =
              Authz_permission_set_event.Permissions.of_list
                [ Masc_domain.CanBroadcast ]
          }
    }
  in
  let player =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Player
    ; narrowing = Auth.Unnarrowed
    }
  in
  let list_q = "{ publishedArtifacts { __typename } }" in
  let doc_q =
    {|{ publishedArtifact(artifactId: "artifact-00000000000000000000000000000000") { __typename } }|}
  in
  List.iter
    (fun (label, caller) ->
      Alcotest.(check bool) (label ^ " denied publishedArtifacts") true
        (List.length (error_messages (exec_ok ~config ~caller list_q)) >= 1);
      Alcotest.(check bool) (label ^ " denied publishedArtifact") true
        (List.length (error_messages (exec_ok ~config ~caller doc_q)) >= 1))
    [ ("narrowed worker", narrowed); ("player", player); ("service", service) ];
  Alcotest.(check (list string))
    "service receives exact human-member refusal on publishedArtifacts"
    [ "service and player credentials do not read member artifacts" ]
    (error_messages (exec_ok ~config ~caller:service list_q));
  Alcotest.(check (list string))
    "service receives exact human-member refusal on publishedArtifact"
    [ "service and player credentials do not read member artifacts" ]
    (error_messages (exec_ok ~config ~caller:service doc_q))

let test_listing_document_revisions_media_refs_and_host_detail_withholding () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path @@ fun fx ->
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snap -> snap
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let admin_pat_caller =
    let req : Auth_gate.request =
      { credentials =
          { authorization =
              [ "Bearer " ^ Authz_credential_token.Pat.to_string fx.admin_pat ]
          ; internal_token = []
          ; session_cookies = []
          ; query_credential = false
          }
      ; method_ = Authz_browser_request.Safe
      ; origin = Authz_browser_request.No_origin
      ; csrf = None
      }
    in
    match
      Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req
    with
    | Ok (Auth_gate.Authenticated caller) -> caller
    | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
        Alcotest.fail "fixture admin PAT refused by Auth_gate"
  in
  let media_sha =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  let md_v1, _ =
    publish_fixture ~base_path ~format:"markdown" ~title:"Release Notes"
      ~summary:"Draft v1" ("# v1\n\n![[media:" ^ media_sha ^ "]]\n")
  in
  let md_id = md_v1.A.id in
  let _, _ =
    publish_fixture ~base_path ~id:md_id ~expected_revision:1 ~format:"markdown"
      ~title:"Release Notes v2" ~summary:"Final v2"
      ("# v2\n\n![[media:" ^ media_sha ^ "|diagram]]\n")
  in
  Alcotest.(check bool) "set_shared true" true
    (store_ok "set_shared" (S.set_shared ~base_path ~id:md_id ~shared:true));
  let html_art, _ =
    publish_fixture ~base_path ~format:"html" ~task_id:None ~goal_id:None
      ~title:"Dashboard Spec" ~summary:"HTML report" "<p>ok</p>"
  in
  let html_id = html_art.A.id in
  (* Seed an invalid filename in the catalog directory so diagnostics are emitted. *)
  let catalog_dir = Filename.concat (Workspace.masc_dir config) S.dirname in
  write_file (Filename.concat catalog_dir "bad.json") "{corrupt";
  let open Yojson.Safe.Util in
  let list_q =
    {|{
        publishedArtifacts {
          __typename
          ... on PublishedArtifactsListing {
            publishedArtifacts {
              artifactId
              url
              latestRevision {
                revision
                title
                summary
                format
                author
                createdAt
                body { sha256 bytes mime preview }
                taskId
                goalId
              }
            }
            diagnostics { file error }
          }
          ... on PublishedArtifactsUnavailable { message }
        }
      }|}
  in
  let admin_list = exec_ok ~config list_q in
  Alcotest.(check (list string)) "admin listing no errors" []
    (error_messages admin_list);
  let listing = admin_list |> member "data" |> member "publishedArtifacts" in
  Alcotest.(check string) "listing typename" "PublishedArtifactsListing"
    (listing |> member "__typename" |> to_string);
  let artifacts = listing |> member "publishedArtifacts" |> to_list in
  Alcotest.(check int) "two valid artifacts listed" 2 (List.length artifacts);
  let find_art target_id =
    match
      List.find_opt
        (fun a -> String.equal (a |> member "artifactId" |> to_string) target_id)
        artifacts
    with
    | Some a -> a
    | None -> Alcotest.failf "missing artifact %s in listing" target_id
  in
  let md_row = find_art md_id |> member "latestRevision" in
  Alcotest.(check int) "md latest revision is 2" 2
    (md_row |> member "revision" |> to_int);
  Alcotest.(check string) "md format is MARKDOWN" "MARKDOWN"
    (md_row |> member "format" |> to_string);
  Alcotest.(check bool) "listing gives the stored body.preview" true
    (md_row |> member "body" |> member "preview" |> to_string <> "");
  Alcotest.(check (option string)) "md taskId preserved" (Some "task-42")
    (md_row |> member "taskId" |> to_string_option);
  let html_row = find_art html_id |> member "latestRevision" in
  Alcotest.(check string) "html format is HTML" "HTML"
    (html_row |> member "format" |> to_string);
  Alcotest.(check bool) "html taskId is null" true
    (html_row |> member "taskId" = `Null);
  let admin_diags = listing |> member "diagnostics" |> to_list in
  (match admin_diags with
   | [ d ] ->
       Alcotest.(check string) "admin sees real diagnostic file" "bad.json"
         (d |> member "file" |> to_string);
       Alcotest.(check bool) "admin sees non-withheld diagnostic error" true
         (not
            (String.equal
               (d |> member "error" |> to_string)
               "artifact store unavailable"))
   | ds ->
       Alcotest.failf "expected 1 diagnostic for admin, got %d" (List.length ds));
  (* Worker session AND Admin PAT receive artifacts, with diagnostics withheld. *)
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    }
  in
  List.iter
    (fun (label, caller) ->
      let resp = exec_ok ~config ~caller list_q in
      Alcotest.(check (list string)) (label ^ " listing no errors") []
        (error_messages resp);
      let l = resp |> member "data" |> member "publishedArtifacts" in
      Alcotest.(check int) (label ^ " sees both artifacts") 2
        (List.length (l |> member "publishedArtifacts" |> to_list));
      match l |> member "diagnostics" |> to_list with
      | [ d ] ->
          Alcotest.(check string) (label ^ " diagnostic file withheld")
            "withheld"
            (d |> member "file" |> to_string);
          Alcotest.(check string) (label ^ " diagnostic error withheld")
            "artifact store unavailable"
            (d |> member "error" |> to_string)
      | ds ->
          Alcotest.failf "%s expected 1 diagnostic, got %d" label
            (List.length ds))
    [ ("worker", worker); ("admin PAT", admin_pat_caller) ];
  (* Single-document read (latest + historical revision + mediaRefs + sharing). *)
  let doc_q =
    {|query ReadDoc($id: String!, $rev: Int, $bp: String, $mr: String) {
        publishedArtifact(artifactId: $id, revision: $rev, expectedBasePath: $bp, expectedMascRoot: $mr) {
          __typename
          ... on PublishedArtifactDocument {
            publishedArtifact { artifactId url }
            selectedRevision { revision title summary format author body { sha256 bytes mime } taskId goalId }
            content
            mediaRefs
            revisions { revision title format author body { sha256 bytes mime } }
            shared
            shareVersion
            shareUrl
            workspaceMatched
          }
          ... on PublishedArtifactNotFound { artifactId }
          ... on PublishedArtifactInvalidRequest { message }
          ... on PublishedArtifactWorkspaceMismatch { message }
          ... on PublishedArtifactUnavailable { message }
        }
      }|}
  in
  let read_document base id =
    Masc_test_deps.with_http_base_url base @@ fun () ->
    exec_ok ~config ~caller:worker ~variables_json:(`Assoc [ ("id", `String id) ]) doc_q
  in
  let origin = "https://reports.example.test:9443" in
  let configured = Some (origin ^ "/") in
  let doc_json = read_document configured md_id in
  Alcotest.(check (list string)) "doc read no errors" [] (error_messages doc_json);
  let doc = doc_json |> member "data" |> member "publishedArtifact" in
  Alcotest.(check string) "doc typename" "PublishedArtifactDocument"
    (doc |> member "__typename" |> to_string);
  Alcotest.(check int) "doc latest revision" 2
    (doc |> member "selectedRevision" |> member "revision" |> to_int);
  Alcotest.(check (list string)) "doc mediaRefs extracted" [ media_sha ]
    (doc |> member "mediaRefs" |> to_list |> List.map to_string);
  Alcotest.(check (list int)) "doc revisions newest first" [ 2; 1 ]
    (doc |> member "revisions" |> to_list
     |> List.map (fun r -> r |> member "revision" |> to_int));
  Alcotest.(check bool) "doc shared true" true (doc |> member "shared" |> to_bool);
  Alcotest.(check int) "doc shareVersion 1" 1
    (doc |> member "shareVersion" |> to_int);
  Alcotest.(check string) "configured origin and the anonymous reader path"
    (origin ^ "/shared/artifacts/" ^ md_id) (doc |> member "shareUrl" |> to_string);
  let has_no_link base id =
    let data = read_document base id |> member "data" |> member "publishedArtifact" in
    Alcotest.(check string) "still a document" "PublishedArtifactDocument"
      (data |> member "__typename" |> to_string);
    Alcotest.(check bool) "no public address" true
      (List.assoc_opt "shareUrl" (to_assoc data) = Some `Null)
  in
  has_no_link configured html_id;
  has_no_link None md_id;
  Alcotest.(check bool) "doc workspaceMatched false when omitted" false
    (doc |> member "workspaceMatched" |> to_bool);
  let rev1 =
    exec_ok ~config ~caller:worker
      ~variables_json:(`Assoc [ ("id", `String md_id); ("rev", `Int 1) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check int) "explicit revision=1 returned" 1
    (rev1 |> member "selectedRevision" |> member "revision" |> to_int);
  Alcotest.(check string) "revision=1 title" "Release Notes"
    (rev1 |> member "selectedRevision" |> member "title" |> to_string)

let test_a_page_that_carries_scripts_is_told_apart () =
  with_workspace @@ fun ~base_path ~config ->
  let media_sha =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  let art, _ =
    publish_fixture ~base_path ~format:"html_with_scripts" ~title:"Moving"
      ~summary:"Runs when started"
      ("<img src=\"/api/v1/media/" ^ media_sha ^ "\"><script>run()</script>")
  in
  let open Yojson.Safe.Util in
  let doc =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String art.A.id) ])
      {|query ReadDoc($id: String!) {
          publishedArtifact(artifactId: $id) {
            ... on PublishedArtifactDocument {
              mediaRefs
              selectedRevision { format body { mime } }
            }
          }
        }|}
    |> member "data" |> member "publishedArtifact"
  in
  let revision = doc |> member "selectedRevision" in
  Alcotest.(check string) "format" "HTML_WITH_SCRIPTS"
    (revision |> member "format" |> to_string);
  Alcotest.(check string) "still a page to every other reader" "text/html"
    (revision |> member "body" |> member "mime" |> to_string);
  Alcotest.(check (list string)) "its pictures are found" [ media_sha ]
    (doc |> member "mediaRefs" |> to_list |> List.map to_string)

let test_workspace_preconditions_error_unions_and_unavailable_withholding () =
  with_workspace @@ fun ~base_path ~config ->
  let art, _ =
    publish_fixture ~base_path ~format:"markdown" ~title:"Pinned Doc"
      ~summary:"Workspace bound" "# Hello"
  in
  let art_id = art.A.id in
  let masc_root = Workspace.masc_dir config in
  let open Yojson.Safe.Util in
  let doc_q =
    {|query ReadDoc($id: String!, $rev: Int, $bp: String, $mr: String) {
        publishedArtifact(artifactId: $id, revision: $rev, expectedBasePath: $bp, expectedMascRoot: $mr) {
          __typename
          ... on PublishedArtifactDocument {
            publishedArtifact { artifactId }
            selectedRevision { revision }
            workspaceMatched
          }
          ... on PublishedArtifactNotFound { artifactId }
          ... on PublishedArtifactInvalidRequest { message }
          ... on PublishedArtifactWorkspaceMismatch { message }
          ... on PublishedArtifactUnavailable { message }
        }
      }|}
  in
  let matched =
    exec_ok ~config
      ~variables_json:
        (`Assoc
           [ ("id", `String art_id)
           ; ("bp", `String base_path)
           ; ("mr", `String masc_root)
           ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "matching workspace returns document"
    "PublishedArtifactDocument"
    (matched |> member "__typename" |> to_string);
  Alcotest.(check bool) "workspaceMatched true when verified" true
    (matched |> member "workspaceMatched" |> to_bool);
  let mismatched =
    exec_ok ~config
      ~variables_json:
        (`Assoc
           [ ("id", `String art_id)
           ; ("bp", `String "/tmp/definitely-other-workspace")
           ; ("mr", `String "/tmp/definitely-other-workspace/.masc")
           ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "mismatched workspace returns WorkspaceMismatch"
    "PublishedArtifactWorkspaceMismatch"
    (mismatched |> member "__typename" |> to_string);
  let half_precondition =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String art_id); ("bp", `String base_path) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "half workspace precondition returns InvalidRequest"
    "PublishedArtifactInvalidRequest"
    (half_precondition |> member "__typename" |> to_string);
  let bad_rev =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String art_id); ("rev", `Int 0) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "non-positive revision returns InvalidRequest"
    "PublishedArtifactInvalidRequest"
    (bad_rev |> member "__typename" |> to_string);
  let bad_id =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String "not-an-artifact-id") ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "malformed artifactId returns InvalidRequest"
    "PublishedArtifactInvalidRequest"
    (bad_id |> member "__typename" |> to_string);
  let missing_id = "artifact-00000000000000000000000000000000" in
  let not_found =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String missing_id) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "missing artifact returns NotFound"
    "PublishedArtifactNotFound"
    (not_found |> member "__typename" |> to_string);
  Alcotest.(check string) "NotFound echoes artifactId" missing_id
    (not_found |> member "artifactId" |> to_string);
  (* Corrupt metadata for an existing valid id: admin sees raw cause, worker sees withheld. *)
  let corrupt_id = "artifact-11111111111111111111111111111111" in
  let corrupt_path =
    Filename.concat (Filename.concat masc_root S.dirname) (corrupt_id ^ ".json")
  in
  write_file corrupt_path "{not valid json";
  let admin_unavail =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String corrupt_id) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "corrupt artifact returns Unavailable for admin"
    "PublishedArtifactUnavailable"
    (admin_unavail |> member "__typename" |> to_string);
  Alcotest.(check bool) "admin sees specific storage cause" true
    (not
       (String.equal
          (admin_unavail |> member "message" |> to_string)
          "artifact store unavailable"));
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    }
  in
  let worker_unavail =
    exec_ok ~config ~caller:worker
      ~variables_json:(`Assoc [ ("id", `String corrupt_id) ])
      doc_q
    |> member "data" |> member "publishedArtifact"
  in
  Alcotest.(check string) "corrupt artifact returns Unavailable for worker"
    "PublishedArtifactUnavailable"
    (worker_unavail |> member "__typename" |> to_string);
  Alcotest.(check string) "worker storage cause is withheld"
    "artifact store unavailable"
    (worker_unavail |> member "message" |> to_string)

let read_node ~config ?caller ~fields artifact_id =
  exec_ok ~config ?caller
    ~variables_json:
      (`Assoc
         [ ( "id"
           , `String Graphql_node_ref.(encode (Published_artifact artifact_id)) )
         ])
    (Printf.sprintf
       {|query Q($id: ID!) { node(id: $id) { ... on PublishedArtifact { %s } } }|}
       fields)

let node_of json =
  Yojson.Safe.Util.(json |> member "data" |> member "node")

(* Reads one artifact through the listing, through [node(id:)] and through
   publishedArtifact with each revision argument in [reads], and checks it is the same
   PublishedArtifact on every path (RFC every-entity-is-a-node §3.2 row 2).
   Its latestRevision and selectedRevision equal the document's revisions
   entry for the same revision, body preview included. *)
let check_published_artifact_paths ~config ~artifact_id ~latest reads =
  let open Yojson.Safe.Util in
  let revision_fields =
    {|revision title summary format author createdAt body { sha256 bytes mime preview } taskId goalId|}
  in
  let artifact_fields =
    Printf.sprintf {|id artifactId url latestRevision { %s }|} revision_fields
  in
  let revision_numbered n document =
    match
      List.find_opt
        (fun r -> r |> member "revision" |> to_int = n)
        (document |> member "revisions" |> to_list)
    with
    | Some r -> Yojson.Safe.to_string r
    | None -> Alcotest.failf "revisions has no revision %d" n
  in
  let listing =
    exec_ok ~config
      (Printf.sprintf
         {|{ publishedArtifacts { ... on PublishedArtifactsListing { publishedArtifacts { %s } } } }|}
         artifact_fields)
  in
  Alcotest.(check (list string)) "listing has no error" []
    (error_messages listing);
  let listed =
    match
      List.find_opt
        (fun a -> String.equal (a |> member "artifactId" |> to_string) artifact_id)
        (listing |> member "data" |> member "publishedArtifacts"
         |> member "publishedArtifacts" |> to_list)
    with
    | Some a -> a
    | None -> Alcotest.failf "artifact %s is not listed" artifact_id
  in
  let node = read_node ~config ~fields:artifact_fields artifact_id in
  Alcotest.(check (list string)) "node: no error" [] (error_messages node);
  Alcotest.(check string) "node: the listing's PublishedArtifact"
    (Yojson.Safe.to_string listed)
    (Yojson.Safe.to_string (node_of node));
  let listed_latest = listed |> member "latestRevision" in
  Alcotest.(check int) "the listed latest revision" latest
    (listed_latest |> member "revision" |> to_int);
  Alcotest.(check bool) "the listed latest revision has its preview" true
    (listed_latest |> member "body" |> member "preview" |> to_string <> "");
  List.iter
    (fun (label, revision_arg, selected) ->
      let response =
        exec_ok ~config
          (Printf.sprintf
             {|{ publishedArtifact(artifactId: %S%s) { __typename ... on PublishedArtifactDocument { publishedArtifact { %s } selectedRevision { %s } revisions { %s } } } }|}
             artifact_id revision_arg artifact_fields revision_fields
             revision_fields)
      in
      Alcotest.(check (list string)) (label ^ ": no error") []
        (error_messages response);
      let document = response |> member "data" |> member "publishedArtifact" in
      Alcotest.(check string) (label ^ ": a document")
        "PublishedArtifactDocument"
        (document |> member "__typename" |> to_string);
      Alcotest.(check string)
        (label ^ ": the listing's PublishedArtifact")
        (Yojson.Safe.to_string listed)
        (Yojson.Safe.to_string (document |> member "publishedArtifact"));
      Alcotest.(check string)
        (label ^ ": latestRevision is the revisions entry")
        (revision_numbered latest document)
        (Yojson.Safe.to_string listed_latest);
      Alcotest.(check int) (label ^ ": selectedRevision") selected
        (document |> member "selectedRevision" |> member "revision" |> to_int);
      Alcotest.(check string)
        (label ^ ": selectedRevision is the revisions entry")
        (revision_numbered selected document)
        (Yojson.Safe.to_string (document |> member "selectedRevision")))
    reads

let publish_two_revisions ~base_path =
  let v1, _ =
    publish_fixture ~base_path ~format:"markdown" ~title:"Plan" ~summary:"v1"
      "# Plan v1\n"
  in
  let _, latest =
    publish_fixture ~base_path ~id:v1.A.id ~expected_revision:1
      ~format:"markdown" ~title:"Plan v2" ~summary:"v2" "# Plan v2\n"
  in
  (v1.A.id, latest)

(* The revision argument moves selectedRevision only. *)
let test_published_artifact_is_the_same_on_every_path () =
  with_workspace @@ fun ~base_path ~config ->
  let artifact_id, _ = publish_two_revisions ~base_path in
  check_published_artifact_paths ~config ~artifact_id ~latest:2
    [ ("no revision argument", "", 2); ("revision 1", ", revision: 1", 1) ]

(* The listing reads no revision body, so a missing latest body leaves the
   listing whole, and its latestRevision is still the document's revisions
   entry. *)
let test_published_artifact_without_its_latest_body () =
  with_workspace @@ fun ~base_path ~config ->
  let artifact_id, latest = publish_two_revisions ~base_path in
  let sha256 = Agent_core_sha256.to_hex latest.A.body.sha256 in
  let blob =
    Filename.concat
      (Filename.concat
         (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path))
         (String.sub sha256 0 2))
      sha256
  in
  Alcotest.(check bool) "the latest body is stored" true (Sys.file_exists blob);
  Sys.remove blob;
  check_published_artifact_paths ~config ~artifact_id ~latest:2
    [ ("revision 1", ", revision: 1", 1) ]

(* [node(id:)] refuses whom publishedArtifact refuses, and fails on a record it
   cannot read with the words a member may see. *)
let test_artifact_node_refusal_and_failure () =
  with_workspace @@ fun ~base_path ~config ->
  let artifact_id, _ = publish_two_revisions ~base_path in
  let read caller = read_node ~config ~caller ~fields:"artifactId" artifact_id in
  let check label messages json =
    Alcotest.(check (list string)) label messages (error_messages json);
    Alcotest.(check bool) (label ^ ": null") true (node_of json = `Null)
  in
  check "a service credential is refused"
    [ "service and player credentials do not read member artifacts" ]
    (read (service_caller ()));
  write_file
    (Filename.concat
       (Filename.concat (Workspace.masc_dir config) S.dirname)
       (artifact_id ^ ".json"))
    "{corrupt";
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    }
  in
  check "a damaged record is an error" [ "artifact store unavailable" ]
    (read worker)

let () =
  Alcotest.run "GraphQL published artifacts (B2f)"
    [ ( "published_artifacts"
      , [ Alcotest.test_case
            "field_permissions, narrowing, Player, and Service denial" `Quick
            test_field_permissions_narrowing_player_and_service_denial
        ; Alcotest.test_case
            "listing, document, revisions, mediaRefs, sharing, and host-detail withholding"
            `Quick
            test_listing_document_revisions_media_refs_and_host_detail_withholding
        ; Alcotest.test_case
            "workspace preconditions, error unions, and storage-failure withholding"
            `Quick
            test_workspace_preconditions_error_unions_and_unavailable_withholding
        ; Alcotest.test_case
            "PublishedArtifact is the same on the listing and the document"
            `Quick test_published_artifact_is_the_same_on_every_path
        ; Alcotest.test_case
            "PublishedArtifact without its latest body"
            `Quick test_published_artifact_without_its_latest_body
        ; Alcotest.test_case "a page that carries scripts is told apart" `Quick
            test_a_page_that_carries_scripts_is_told_apart
        ; Alcotest.test_case "a PublishedArtifact Node refuses and fails as its root"
            `Quick test_artifact_node_refusal_and_failure
        ] )
    ]
