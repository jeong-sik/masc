open Masc

module Routes = Server_routes_http_routes_artifact_drafts
module Commit = Dashboard_observation_commit

let require = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg

let with_temp_dir f =
  let base = Filename.temp_file "artifact_draft_routes_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f (Unix.realpath base))

let member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some v -> v
     | None -> Alcotest.fail ("missing field: " ^ key))
  | _ -> Alcotest.fail ("expected JSON object for key: " ^ key)

let text = function
  | `String s -> s
  | _ -> Alcotest.fail "expected JSON string"

let int_of = function
  | `Int n -> n
  | _ -> Alcotest.fail "expected JSON int"

let list_of = function
  | `List xs -> xs
  | _ -> Alcotest.fail "expected JSON list"

let publish_markdown ~base_path content =
  let req =
    Published_artifact.request_of_json
      (`Assoc
         [ "title", `String "Collab Doc"
         ; "summary", `String "Shared spec"
         ; "format", `String "markdown"
         ; "content", `String content
         ])
    |> require
  in
  match Published_artifact_store.publish ~base_path ~author:"operator" req with
  | Ok pair -> pair
  | Error err -> Alcotest.fail (Published_artifact_store.error_message err)

let test_delta_sibling_insert_noop_move_and_sse () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, rev =
    publish_markdown ~base_path "First paragraph\n\nSecond paragraph\n"
  in
  let events = ref [] in
  let unsub =
    Commit.subscribe (function
      | Commit.Workspace { payload; _ } -> events := payload :: !events
      | Commit.Process _ -> ())
  in
  Fun.protect ~finally:unsub @@ fun () ->
  let open_resp =
    Routes.open_draft ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int rev.revision
              ]))
      ()
  in
  Alcotest.(check bool) "open returns 200" true (open_resp.status = `OK);
  let target = member "target" open_resp.json in
  let generation = member "generation" target |> text in
  let blocks = member "blocks" open_resp.json |> list_of in
  let b1_id, b2_id =
    match blocks with
    | [ b1; b2 ] -> member "id" b1 |> text, member "id" b2 |> text
    | _ -> Alcotest.fail "expected 2 initial blocks"
  in
  (* Sibling insert between b1 and b2 *)
  let mid_id = Draft_block.Block_id.(fresh () |> to_string) in
  let request_id = Random_id.uuid_v7 () in
  let insert_body ~target ~expected =
    Yojson.Safe.to_string
      (`Assoc
         [ "target", target
         ; "expected", `Int expected
         ; "request", `String request_id
         ; "ops",
           `List
             [ `Assoc
                 [ "op", `String "insert"
                 ; "id", `String mid_id
                 ; "at", `Assoc [ "parent", `Null; "after", `String b1_id ]
                 ; "body",
                   `Assoc [ "kind", `String "paragraph"; "text", `String "Middle" ]
                 ]
             ]
         ])
  in
  let save1_body = insert_body ~target ~expected:0 in
  let save1 =
    Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body:save1_body ()
  in
  let check_first_commit (response : Routes.response) =
    Alcotest.(check bool) "accepted" true (response.status = `OK);
    Alcotest.(check string) "committed" "saved" (member "status" response.json |> text);
    let receipt = member "target" response.json in
    Alcotest.(check string) "artifact" artifact.id (member "artifact_id" receipt |> text);
    Alcotest.(check string) "generation" generation (member "generation" receipt |> text);
    Alcotest.(check string) "acknowledged request" request_id (member "request" response.json |> text);
    Alcotest.(check int) "requested base" 0 (member "expected" response.json |> int_of);
    Alcotest.(check int) "original revision" 1 (member "rev" response.json |> int_of);
    Alcotest.(check (list string)) "inserted block" [ mid_id ]
      (member "blocks" response.json |> list_of |> List.map (fun b -> member "id" b |> text));
    let next = member "next_request_id" response.json |> text in
    Alcotest.(check bool) "fresh next request" true
      (not (String.equal next request_id) && Result.is_ok (Draft_block.Draft_request_id.of_string next))
  in
  check_first_commit save1;
  let delta1 =
    Routes.read ~config ~artifact_id:artifact.id
      ~generation:(Some generation) ~since:(Some 0)
  in
  Alcotest.(check string) "delta1 mode" "delta" (member "mode" delta1.json |> text);
  let order1 = member "block_order" delta1.json |> list_of |> List.map text in
  Alcotest.(check (list string)) "sibling insert block_order"
    [ b1_id; mid_id; b2_id ] order1;
  (* No-op move of mid_id to same position still preserves exact block_order *)
  let save2_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target", target
         ; "expected", `Int 1
         ; "request", `String (Random_id.uuid_v7 ())
         ; "ops",
           `List
             [ `Assoc
                 [ "op", `String "move"
                 ; "id", `String mid_id
                 ; "at", `Assoc [ "parent", `Null; "after", `String b1_id ]
                 ]
             ]
         ])
  in
  let save2 =
    Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body:save2_body ()
  in
  Alcotest.(check bool) "save2 200" true (save2.status = `OK);
  let resubmit body = Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body () in
  check_first_commit (resubmit save1_body);
  let check_refusal status tag (response : Routes.response) =
    Alcotest.(check bool) "refused" true (response.status = status);
    Alcotest.(check string) "reason" tag (member "status" response.json |> text);
    let fields = Yojson.Safe.Util.to_assoc response.json in
    List.iter (fun key ->
      Alcotest.(check bool) ("no acknowledgement field " ^ key) false (List.mem_assoc key fields))
      [ "next_request_id"; "request"; "expected" ]
  in
  check_refusal `Bad_request "invalid" (resubmit (insert_body ~target ~expected:2));
  let other =
    `Assoc [ "artifact_id", `String artifact.id; "generation", `String (Random_id.uuid_v7 ()) ]
  in
  check_refusal `Conflict "generation_changed" (resubmit (insert_body ~target:other ~expected:0));
  let delta2 =
    Routes.read ~config ~artifact_id:artifact.id
      ~generation:(Some generation) ~since:(Some 1)
  in
  Alcotest.(check string) "delta2 mode" "delta" (member "mode" delta2.json |> text);
  Alcotest.(check int) "delta2 rev" 2 (member "rev" delta2.json |> int_of);
  let order2 = member "block_order" delta2.json |> list_of |> List.map text in
  Alcotest.(check (list string)) "no-op move block_order"
    [ b1_id; mid_id; b2_id ] order2;
  (* Mismatched generation falls back cleanly to full read *)
  let fallback =
    Routes.read ~config ~artifact_id:artifact.id
      ~generation:(Some (Random_id.uuid_v7 ())) ~since:(Some 1)
  in
  Alcotest.(check string) "mismatched generation returns full" "full"
    (member "mode" fallback.json |> text);
  let publish draft_revision extra =
    Routes.publish ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string
               (`Assoc (("draft_revision", `Int draft_revision) :: ("target", target) :: extra)))
  in
  let recovery revision = [ "recover_publication", revision ] in
  List.iter (fun invalid ->
    Alcotest.(check bool) "invalid recovery cannot become a publish" true
      ((publish 1 (recovery invalid)).status = `Bad_request))
    [ `Null; `Int 0; `String "1" ];
  let published = publish 1 [] in
  Alcotest.(check bool) "new publication" true (published.status = `Created);
  Alcotest.(check int) "rendered snapshot" 1 (member "draft_revision" published.json |> int_of);
  Alcotest.(check int) "draft already advanced" 2 (member "rev" published.json |> int_of);
  Alcotest.(check int) "first change published once" 2
    (member "base_publication" published.json |> int_of);
  Alcotest.(check bool) "different body cannot be republished in recovery" true
    ((publish 0 (recovery (`Int 2))).status = `Bad_request);
  let confirmed = publish 1 (recovery (`Int 2)) in
  Alcotest.(check bool) "existing publication confirmed" true (confirmed.status = `OK);
  Alcotest.(check int) "no revision created" 2
    (member "base_publication" confirmed.json |> int_of);
  (* SSE invalidation emitted for Artifact_draft scoped to Artifact id *)
  let matching_sse =
    List.filter
      (fun (p : Sse_event.Types.dashboard_observation_changed_payload) ->
         p.topic = `Artifact_draft && p.scope = `Artifact artifact.id)
      !events
  in
  Alcotest.(check bool) "at least 3 Artifact_draft SSE notifications" true
    (List.length matching_sse >= 3)

let test_typed_keeper_mentions_and_status_projection () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, rev =
    publish_markdown ~base_path "Alpha draft paragraph for review\n"
  in
  let is_keeper name =
    let s = Keeper_id.Keeper_name.to_string name in
    String.equal s "keeper-a" || String.equal s "keeper-b"
  in
  let delivered : Workspace_broadcast.broadcast_delivery list ref = ref [] in
  let prev =
    Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun d ->
      delivered := d :: !delivered;
      Workspace_broadcast.Accepted)
  in
  Fun.protect
    ~finally:(fun () ->
      Workspace_broadcast.set_on_broadcast_mention prev)
  @@ fun () ->
  let open_resp =
    Routes.open_draft ~is_keeper ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int rev.revision
              ]))
      ()
  in
  let target = member "target" open_resp.json in
  let block_id =
    match member "blocks" open_resp.json |> list_of with
    | [ b ] -> member "id" b |> text
    | _ -> Alcotest.fail "expected 1 block"
  in
  (* Comment mentioning non-keeper @alice, keeper @keeper-b, and @@all *)
  let thread_id = Random_id.uuid_v7 () in
  let disc_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target", target
         ; "request",
           `Assoc
             [ "id", `String thread_id
             ; "command",
               `Assoc
                 [ "kind", `String "comment"
                 ; "anchor",
                   `Assoc
                     [ "block", `String block_id
                     ; "quote", `String "Alpha"
                     ; "prefix", `String ""
                     ; "suffix", `String " draft"
                     ]
                 ; "body", `String "Review @alice @keeper-b and @@all please"
                 ]
             ]
         ])
  in
  let disc_resp =
    Routes.discuss ~is_keeper ~config ~actor:"operator"
      ~artifact_id:artifact.id ~body:disc_body ()
  in
  Alcotest.(check bool) "discuss returns 200" true (disc_resp.status = `OK);
  Alcotest.(check int) "only keeper-b delivered (not alice or @@all)" 1
    (List.length !delivered);
  let sent =
    match !delivered with
    | [ d ] -> d
    | _ -> Alcotest.fail "expected 1 delivery"
  in
  Alcotest.(check (option string)) "mention target is keeper-b"
    (Some "keeper-b") sent.mention;
  Alcotest.(check bool) "audience is Fleet_conversation" true
    (sent.audience = Workspace_broadcast.Fleet_conversation);
  Alcotest.(check bool) "body carries artifact/thread/block ids" true
    (String.starts_with
       ~prefix:
         (Printf.sprintf "[artifact:%s thread:%s block:%s]"
            artifact.id thread_id block_id)
       sent.content);
  (* Multi-keeper mention in reply delivers to BOTH keeper-a and keeper-b *)
  delivered := [];
  let reply_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target", target
         ; "request",
           `Assoc
             [ "id", `String (Random_id.uuid_v7 ())
             ; "command",
               `Assoc
                 [ "kind", `String "reply"
                 ; "thread_id", `String thread_id
                 ; "body", `String "Sync @keeper-a and @keeper-b"
                 ]
             ]
         ])
  in
  let reply_resp =
    Routes.discuss ~is_keeper ~config ~actor:"operator"
      ~artifact_id:artifact.id ~body:reply_body ()
  in
  Alcotest.(check bool) "reply returns 200" true (reply_resp.status = `OK);
  let delivered_targets =
    List.filter_map (fun (d : Workspace_broadcast.broadcast_delivery) -> d.mention) !delivered
    |> List.sort String.compare
  in
  Alcotest.(check (list string)) "both keepers delivered"
    [ "keeper-a"; "keeper-b" ] delivered_targets;
  (* GET read projects persisted delivery status via find_broadcast *)
  let read_resp =
    Routes.read ~config ~artifact_id:artifact.id ~generation:None ~since:None
  in
  let threads = member "threads" read_resp.json |> list_of in
  let t0 = match threads with [ t ] -> t | _ -> Alcotest.fail "expected 1 thread" in
  let m0 =
    match member "mentions" t0 |> list_of with
    | [ m ] -> m
    | _ -> Alcotest.fail "expected 1 mention on comment"
  in
  let delivery_kind = member "delivery" m0 |> member "kind" |> text in
  Alcotest.(check string) "persisted delivery projected as already_accepted"
    "already_accepted" delivery_kind;
  (* Un-dispatched mention (bypassing dispatch) projects distinctly as not_recorded *)
  let un_tid = Random_id.uuid_v7 () in
  let un_req =
    { Artifact_discussion.id = un_tid
    ; command =
        Artifact_discussion.Comment
          { anchor =
              { block = Draft_block.Block_id.of_string block_id |> require
              ; quote = "draft"
              ; prefix = "Alpha "
              ; suffix = " paragraph"
              }
          ; body = Draft_block.parse_inline ~is_keeper "Ping @keeper-a"
          ; proposal = None
          }
    }
  in
  let parsed_target = Artifact_draft.target_of_json target |> require in
  (match Artifact_draft_store.discuss ~is_keeper ~base_path ~actor:"operator"
           ~target:parsed_target un_req with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Artifact_draft_store.discuss_error_message err));
  let read2 =
    Routes.read ~config ~artifact_id:artifact.id ~generation:None ~since:None
  in
  let t_un =
    member "threads" read2.json |> list_of
    |> List.find (fun t -> String.equal (member "id" t |> text) un_tid)
  in
  let m_un =
    match member "mentions" t_un |> list_of with
    | [ m ] -> m
    | _ -> Alcotest.fail "expected 1 mention on undispatched thread"
  in
  let un_kind = member "delivery" m_un |> member "kind" |> text in
  Alcotest.(check string) "missing broadcast row projects as not_recorded"
    "not_recorded" un_kind

let minimal_png_bytes =
  "\x89PNG\r\n\x1a\n"
  ^ "\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
  ^ "\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
  ^ "\x00\x00\x00\x00IEND\xaeB`\x82"

let minimal_pdf_bytes = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

let minimal_docx_bytes =
  let add archive (path, data) =
    let file = Zipc.File.stored_of_binary_string data |> require in
    let member = Zipc.Member.make ~path (Zipc.Member.File file) |> require in
    Zipc.add member archive
  in
  let rels =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships \
     xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship \
     Id=\"rId1\" \
     Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" \
     Target=\"word/document.xml\"/></Relationships>"
  in
  let types =
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types \
     xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Override \
     PartName=\"/word/document.xml\" \
     ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"
  in
  List.fold_left add Zipc.empty
    [ "_rels/.rels", rels
    ; "[Content_Types].xml", types
    ; "word/document.xml", "<w:document/>"
    ]
  |> Zipc.to_binary_string
  |> require

let test_export_route_lifecycle_and_errors () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, rev =
    publish_markdown ~base_path "# Board Report\n\nSummary body.\n"
  in
  let missing_resp =
    Routes.export_draft ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "docx" ])) ()
  in
  Alcotest.(check bool) "export before open returns 404" true
    (missing_resp.status = `Not_found);
  Alcotest.(check string) "missing code" "draft_not_found"
    (member "code" missing_resp.json |> text);
  let open_resp =
    Routes.open_draft ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc [ "artifact_id", `String artifact.id; "revision", `Int rev.revision ]))
      ()
  in
  Alcotest.(check int) "initial exports empty" 0
    (member "exports" open_resp.json |> list_of |> List.length);
  let target = member "target" open_resp.json in
  let bad_fmt =
    Routes.export_draft ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "rtf" ])) ()
  in
  Alcotest.(check bool) "invalid format returns 400" true
    (bad_fmt.status = `Bad_request);
  let no_tbl =
    Routes.export_draft ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "xlsx" ])) ()
  in
  Alcotest.(check bool) "xlsx without table returns 422" true
    (no_tbl.status = `Code 422);
  Alcotest.(check string) "xlsx no_table code" "no_table"
    (member "code" no_tbl.json |> text);
  let stale_target =
    `Assoc
      [ "artifact_id", `String artifact.id
      ; "generation", `String (Random_id.uuid_v7 ())
      ]
  in
  let stale_resp =
    Routes.export_draft ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:
        (Yojson.Safe.to_string
           (`Assoc [ "format", `String "docx"; "target", stale_target ]))
      ()
  in
  Alcotest.(check bool) "stale target returns 409" true
    (stale_resp.status = `Conflict);
  Alcotest.(check string) "stale target code" "draft_generation_changed"
    (member "code" stale_resp.json |> text);
  let image_missing_runner : Document_renderer.runner =
    { resolve_renderer = (fun () -> Error Document_renderer.Image_missing)
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op:_ ~stdin:_ ->
          Document_renderer.Reply_unavailable Document_renderer.Image_missing)
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  let unavail_resp =
    Routes.export_draft ~runner:image_missing_runner ~config ~actor:"operator"
      ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "docx" ])) ()
  in
  Alcotest.(check bool) "image_missing returns 503" true
    (unavail_resp.status = `Service_unavailable);
  Alcotest.(check string) "image_missing code" "image_missing"
    (member "code" unavail_resp.json |> text);
  Alcotest.(check string) "setup_command returned" "masc document-renderer-setup"
    (member "setup_command" unavail_resp.json |> text);
  let failed_export detail =
    let runner =
      { image_missing_runner with
        resolve_renderer = (fun () -> Error (Document_renderer.Spawn_failed detail)) }
    in
    Routes.export_draft ~runner ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "docx" ])) ()
  in
  let first = failed_export "diagnostic from host A" in
  let second = failed_export "diagnostic from host B" in
  Alcotest.(check bool) "renderer startup failure is retryable" true
    (first.status = `Service_unavailable);
  Alcotest.(check string) "same public response on different hosts"
    (Yojson.Safe.to_string first.json) (Yojson.Safe.to_string second.json);
  Alcotest.(check string) "retains renderer failure kind" "spawn_failed"
    (member "unavailable" first.json |> member "kind" |> text);
  let renderer : Document_renderer.renderer =
    { runtime = Lane_addon_types.Docker
    ; image_digest = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
    ; revision = "1"
    }
  in
  let renders = ref 0 in
  let ok_runner : Document_renderer.runner =
    { resolve_renderer = (fun () -> Ok renderer)
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
          match op with
          | Document_renderer.Export Export_format.Docx ->
            incr renders;
            let manifest =
              Printf.sprintf
                {|{"format":"docx","filename":"export.docx","bytes":%d}|}
                (String.length minimal_docx_bytes)
            in
            let tar =
              Document_renderer_tar.create_tar
                [ "manifest.json", manifest; "export.docx", minimal_docx_bytes ]
              |> require
            in
            Document_renderer.Reply_tar { stdout = tar; stderr = "" }
          | Document_renderer.Render _
          | Document_renderer.Page _
          | Document_renderer.Pdf _
          | Document_renderer.Export
              ( Export_format.Pptx
              | Export_format.Pdf
              | Export_format.Xlsx
              | Export_format.Hwpx
              | Export_format.Hwp )
          | Document_renderer.Export_page _
          | Document_renderer.Look _
          | Document_renderer.Workbook_losses ->
            Document_renderer.Reply_unavailable
              (Document_renderer.Output_invalid "unexpected op"))
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  let events = ref [] in
  let unsub =
    Commit.subscribe (function
      | Commit.Workspace { payload; _ } -> events := payload :: !events
      | Commit.Process _ -> ())
  in
  Fun.protect ~finally:unsub @@ fun () ->
  let export_id = Random_id.uuid_v7 () in
  let render fields =
    Routes.export_draft ~runner:ok_runner ~config ~actor:"operator"
      ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (`Assoc (("format", `String "docx") :: fields))) ()
  in
  List.iter (fun fields ->
    let refused = render fields in
    Alcotest.(check bool) "malformed export id refused" true (refused.status = `Bad_request))
    [ [ "export_id", `String "old" ]; [ "export_id", `Null ];
      [ "export_id", `String export_id; "export_id", `String export_id ] ];
  Alcotest.(check int) "refused before rendering" 0 !renders;
  let exp_resp =
    render [ "target", target; "export_id", `String export_id; "draft_revision", `Int 0 ]
  in
  Alcotest.(check bool) "export returns 201 Created" true
    (exp_resp.status = `Created);
  Alcotest.(check string) "export status" "exported"
    (member "status" exp_resp.json |> text);
  let check_target json =
    let accepted = member "target" json in
    Alcotest.(check string) "exported artifact" artifact.id (member "artifact_id" accepted |> text);
    Alcotest.(check string) "rendered generation" (member "generation" target |> text)
      (member "generation" accepted |> text)
  in
  check_target exp_resp.json;
  Alcotest.(check string) "attempt id" export_id (member "export_id" exp_resp.json |> text);
  Alcotest.(check int) "rendered revision" 0 (member "draft_revision" exp_resp.json |> int_of);
  let att_id = member "attachment" exp_resp.json |> member "id" |> text in
  Alcotest.(check string) "export record identifies the file" att_id
    (member "export" exp_resp.json |> member "attachment" |> text);
  Alcotest.(check int) "exports array has 1 record" 1
    (member "exports" exp_resp.json |> list_of |> List.length);
  let read_full =
    Routes.read ~config ~artifact_id:artifact.id ~generation:None ~since:None
  in
  let persisted = member "exports" read_full.json |> list_of in
  Alcotest.(check int) "GET full carries 1 export" 1 (List.length persisted);
  Alcotest.(check string) "persisted attachment id" att_id
    (member "attachment" (List.hd persisted) |> text);
  let read_delta =
    Routes.read ~config ~artifact_id:artifact.id
      ~generation:(Some (member "generation" target |> text)) ~since:(Some 0)
  in
  Alcotest.(check int) "GET delta carries 1 export" 1
    (member "exports" read_delta.json |> list_of |> List.length);
  let has_sse =
    List.exists
      (fun (p : Sse_event.Types.dashboard_observation_changed_payload) ->
         p.topic = `Artifact_draft && p.scope = `Artifact artifact.id)
      !events
  in
  Alcotest.(check bool) "export triggers Artifact_draft SSE invalidation" true has_sse;
  let legacy = render [] in
  Alcotest.(check bool) "unconditional export supported" true (legacy.status = `Created);
  check_target legacy.json;
  Alcotest.(check bool) "cannot inherit prior attempt from the same content" false
    (List.mem_assoc "export_id" (Yojson.Safe.Util.to_assoc legacy.json));
  Alcotest.(check int) "both exports recorded" 2 (member "exports" legacy.json |> list_of |> List.length)

let test_import_route_docx_pdf_and_normalization () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let is_keeper _ = false in
  (* Pure normalization clamps ####, escapes raw HTML, and preserves tables. *)
  let messy =
    "#### Deep Section\n\n<div>raw html</div> and text\n\n| ColA | ColB |\n| --- | --- |\n| 1 | 2 |\n"
  in
  let normalized =
    match Routes.normalize_imported_markdown ~is_keeper messy with
    | Ok md -> md
    | Error _ -> Alcotest.fail "expected messy markdown to normalize cleanly"
  in
  (match Draft_block_markdown.parse ~is_keeper normalized with
   | Ok nodes ->
     Alcotest.(check int) "3 normalized blocks (H3, paragraph, table)" 3 (List.length nodes)
   | Error err -> Alcotest.fail (Draft_block_markdown.parse_error_to_string err));
  let att_store = Attachment_store.create ~base_path in
  let put ~declared_mime ~filename ~bytes =
    match
      Attachment_store.put att_store ~declared_mime ~filename
        ~origin:Attachment_store.User_upload ~created_by:"operator"
        ~retention:Attachment_store.Durable ~bytes
    with
    | Ok meta -> meta
    | Error err -> Alcotest.fail (Attachment_store.put_error_to_string err)
  in
  let png_meta =
    put ~declared_mime:"image/png" ~filename:"shot.png" ~bytes:minimal_png_bytes
  in
  let docx_meta =
    put
      ~declared_mime:"application/vnd.openxmlformats-officedocument.wordprocessingml.document"
      ~filename:"quarterly.docx" ~bytes:minimal_docx_bytes
  in
  let pdf_meta =
    put ~declared_mime:"application/pdf" ~filename:"brief.pdf" ~bytes:minimal_pdf_bytes
  in
  (* Invalid id -> 400; missing -> 404; image -> 422 unsupported_import_format *)
  let bad_id =
    Routes.import_draft ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String "not-an-att" ])) ()
  in
  Alcotest.(check bool) "invalid attachment id returns 400" true
    (bad_id.status = `Bad_request);
  let missing_id = "att_" ^ String.make 64 '0' in
  let not_found =
    Routes.import_draft ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String missing_id ])) ()
  in
  Alcotest.(check bool) "missing attachment returns 404" true
    (not_found.status = `Not_found);
  let non_doc =
    Routes.import_draft ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String png_meta.id ])) ()
  in
  Alcotest.(check bool) "image import returns 422" true
    (non_doc.status = `Code 422);
  Alcotest.(check string) "non-doc code" "unsupported_import_format"
    (member "code" non_doc.json |> text);
  (* DOCX import via Document_renderer.get_extracted_text *)
  let renderer : Document_renderer.renderer =
    { runtime = Lane_addon_types.Docker
    ; image_digest = "sha256:4444444444444444444444444444444444444444444444444444444444444444"
    ; revision = "1"
    }
  in
  let docx_runner : Document_renderer.runner =
    { resolve_renderer = (fun () -> Ok renderer)
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op ~stdin:_ ->
          match op with
          | Document_renderer.Render Document_format.Docx ->
            let manifest =
              {|{"format":"docx","pages_kind":"from_pdf","boxes":[{"index":1,"width_pt":595,"height_pt":842}],"first":{"index":1,"width_px":1,"height_px":1}}|}
            in
            let tar =
              Document_renderer_tar.create_tar
                [ "manifest.json", manifest
                ; "document.pdf", minimal_pdf_bytes
                ; "page-1.png", minimal_png_bytes
                ; "text.md", messy
                ]
              |> require
            in
            Document_renderer.Reply_tar { stdout = tar; stderr = "" }
          | Document_renderer.Render
              ( Document_format.Pdf
              | Document_format.Hwp
              | Document_format.Hwpx
              | Document_format.Doc
              | Document_format.Xls
              | Document_format.Xlsx
              | Document_format.Ppt
              | Document_format.Pptx )
          | Document_renderer.Page _
          | Document_renderer.Pdf _
          | Document_renderer.Export _
          | Document_renderer.Export_page _
          | Document_renderer.Look _
          | Document_renderer.Workbook_losses ->
            Document_renderer.Reply_unavailable
              (Document_renderer.Output_invalid "unexpected op"))
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  let docx_import =
    Routes.import_draft ~runner:docx_runner ~is_keeper ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String docx_meta.id ])) ()
  in
  Alcotest.(check bool) "docx import returns 201 Created" true
    (docx_import.status = `Created);
  Alcotest.(check string) "docx import format" "docx"
    (member "source_format" docx_import.json |> text);
  Alcotest.(check string) "default title stems filename" "quarterly"
    (member "artifact" docx_import.json |> member "title" |> text);
  Alcotest.(check int) "imported draft has 3 normalized blocks" 3
    (member "draft" docx_import.json |> member "blocks" |> list_of |> List.length);
  (* Original DOCX attachment remains untouched. *)
  (match Attachment_store.get_bytes_by_sha256 att_store ~sha256:docx_meta.sha256 with
   | Ok (Some bytes) ->
     Alcotest.(check string) "original attachment untouched" minimal_docx_bytes bytes
   | Ok None | Error _ -> Alcotest.fail "original attachment must still exist");
  (* PDF import via builtin pdf_extractor *)
  let failed_pdf detail =
    Routes.import_draft
      ~pdf_extractor:(fun ~base_path:_ ~bytes:_ ->
        Error (Verification_pdf_inspection.Command_failed
                 { program = "pdftotext"; status = Unix.WEXITED 1; detail }))
      ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String pdf_meta.id ])) ()
  in
  let first = failed_pdf "diagnostic from PDF tool A" in
  let second = failed_pdf "diagnostic from PDF tool B" in
  Alcotest.(check bool) "PDF refusal retains its status" true (first.status = `Code 422);
  Alcotest.(check string) "same public refusal for different tool diagnostics"
    (Yojson.Safe.to_string first.json) (Yojson.Safe.to_string second.json);
  let extracted = ref 0 in
  let invalid_import fields =
    Routes.import_draft
      ~pdf_extractor:(fun ~base_path:_ ~bytes:_ -> incr extracted; Ok [ "Rejected" ])
      ~is_keeper ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc (("attachment_id", `String pdf_meta.id) :: fields))) ()
  in
  let import_id = Random_id.uuid_v7 () in
  List.iter (fun fields ->
    Alcotest.(check bool) "invalid attempt rejected before conversion" true
      ((invalid_import fields).status = `Bad_request))
    [ [ "import_id", `Null ]; [ "import_id", `String "unknown" ];
      [ "import_id", `String import_id; "import_id", `String import_id ] ];
  Alcotest.(check int) "no conversion" 0 !extracted;
  let pdf_import =
    Routes.import_draft
      ~pdf_extractor:(fun ~base_path:_ ~bytes:_ -> Ok [ "Page one text"; "Page two text" ])
      ~is_keeper ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "attachment_id", `String pdf_meta.id
              ; "import_id", `String import_id
              ; "title", `String "Imported Brief"
              ]))
      ()
  in
  Alcotest.(check bool) "pdf import returns 201 Created" true
    (pdf_import.status = `Created);
  Alcotest.(check string) "import attempt" import_id (member "import_id" pdf_import.json |> text);
  Alcotest.(check string) "imported source" pdf_meta.id
    (member "source_attachment_id" pdf_import.json |> text);
  Alcotest.(check string) "publication opened as draft"
    (member "artifact" pdf_import.json |> member "id" |> text)
    (member "draft" pdf_import.json |> member "target" |> member "artifact_id" |> text);
  Alcotest.(check string) "pdf source format" "pdf"
    (member "source_format" pdf_import.json |> text);
  Alcotest.(check string) "explicit title used" "Imported Brief"
    (member "artifact" pdf_import.json |> member "title" |> text);
  (* Blank PDF -> 422 empty_document *)
  let empty_pdf =
    Routes.import_draft
      ~pdf_extractor:(fun ~base_path:_ ~bytes:_ -> Ok [ "   "; "" ])
      ~is_keeper ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String pdf_meta.id ])) ()
  in
  Alcotest.(check bool) "empty pdf returns 422" true (empty_pdf.status = `Code 422);
  Alcotest.(check string) "empty pdf code" "empty_document"
    (member "code" empty_pdf.json |> text);
  (* Invalid UTF-8 and empty normalization errors stay distinct from `Unrenderable. *)
  (match Routes.normalize_imported_markdown ~is_keeper "\xff\xfe" with
   | Error `Invalid_utf8 -> ()
   | Error `Empty -> Alcotest.fail "expected `Invalid_utf8, got `Empty"
   | Error (`Unrenderable msg) ->
     Alcotest.fail ("expected `Invalid_utf8, got `Unrenderable: " ^ msg)
   | Ok _ -> Alcotest.fail "expected invalid UTF-8 to fail normalization");
  (match Routes.normalize_imported_markdown ~is_keeper "   \n\t  " with
   | Error `Empty -> ()
   | Error `Invalid_utf8 -> Alcotest.fail "expected `Empty, got `Invalid_utf8"
   | Error (`Unrenderable msg) ->
     Alcotest.fail ("expected `Empty, got `Unrenderable: " ^ msg)
   | Ok _ -> Alcotest.fail "expected whitespace-only text to fail normalization");
  let invalid_utf8_pdf =
    Routes.import_draft
      ~pdf_extractor:(fun ~base_path:_ ~bytes:_ -> Ok [ "\xff\xfe" ])
      ~is_keeper ~config ~actor:"operator"
      ~body:(Yojson.Safe.to_string (`Assoc [ "attachment_id", `String pdf_meta.id ])) ()
  in
  Alcotest.(check bool) "invalid UTF-8 pdf returns 422" true
    (invalid_utf8_pdf.status = `Code 422);
  Alcotest.(check string) "invalid UTF-8 pdf code" "document_refused"
    (member "code" invalid_utf8_pdf.json |> text);
  Alcotest.(check string) "invalid UTF-8 pdf message"
    "extracted document text is not valid UTF-8"
    (member "error" invalid_utf8_pdf.json |> text);
  let check_store_failure dirname ~code ~message ~expect_artifact_metadata =
    let directory = Filename.concat (Workspace.masc_dir config) dirname in
    let saved = directory ^ ".saved" in
    Unix.rename directory saved;
    Fun.protect
      ~finally:(fun () ->
        if Sys.file_exists directory then Sys.remove directory;
        Unix.rename saved directory)
      (fun () ->
        Out_channel.with_open_bin directory (fun _ -> ());
        let attempt = Random_id.uuid_v7 () in
        let response =
          Routes.import_draft
            ~pdf_extractor:(fun ~base_path:_ ~bytes:_ -> Ok [ "Imported text" ])
            ~is_keeper ~config ~actor:"operator"
            ~body:(Yojson.Safe.to_string
                     (`Assoc [ "attachment_id", `String pdf_meta.id; "import_id", `String attempt ])) ()
        in
        Alcotest.(check bool) "import store failure returns 503" true
          (response.status = `Service_unavailable);
        Alcotest.(check string) "import store code" code
          (member "code" response.json |> text);
        Alcotest.(check string) "import store message" message
          (member "error" response.json |> text);
        let has_field key =
          match response.json with
          | `Assoc fields -> List.mem_assoc key fields
          | _ -> false
        in
        if expect_artifact_metadata then begin
          Alcotest.(check string) "published before draft failure" "published"
            (member "import_status" response.json |> text);
          Alcotest.(check string) "this attempt" attempt (member "import_id" response.json |> text);
          Alcotest.(check string) "this source" pdf_meta.id
            (member "source_attachment_id" response.json |> text);
          Alcotest.(check string) "this format" "pdf" (member "source_format" response.json |> text);
          let art_id = member "artifact_id" response.json |> text in
          let rev_num = member "revision" response.json |> int_of in
          let art_json = member "artifact" response.json in
          Alcotest.(check bool) "enriched artifact_id is non-empty" true
            (String.length art_id > 0);
          Alcotest.(check int) "enriched revision is 1" 1 rev_num;
          Alcotest.(check string) "enriched artifact summary id matches" art_id
            (member "id" art_json |> text);
          Alcotest.(check int) "enriched artifact summary revision matches" rev_num
            (member "revision" art_json |> int_of);
          Alcotest.(check string) "enriched artifact summary format is markdown" "markdown"
            (member "format" art_json |> text);
          match Published_artifact_store.read ~base_path ~id:art_id ~revision:(Some rev_num) with
          | Ok (persisted_art, persisted_rev, _) ->
            Alcotest.(check string) "persisted artifact id matches enriched response"
              art_id persisted_art.Published_artifact.id;
            Alcotest.(check int) "persisted revision matches enriched response"
              rev_num persisted_rev.Published_artifact.revision
          | Error err ->
            Alcotest.fail
              ("expected published artifact to persist when open_draft fails: "
               ^ Published_artifact_store.error_message err)
        end else begin
          Alcotest.(check bool) "no success marker when publication fails" false
            (has_field "import_status" || has_field "import_id" || has_field "source_attachment_id");
          Alcotest.(check bool) "no artifact_id when publish fails" false
            (has_field "artifact_id");
          Alcotest.(check bool) "no revision when publish fails" false
            (has_field "revision");
          Alcotest.(check bool) "no artifact summary when publish fails" false
            (has_field "artifact")
        end)
  in
  check_store_failure Published_artifact_store.dirname
    ~code:"artifact_unavailable" ~message:"artifact store unavailable"
    ~expect_artifact_metadata:false;
  check_store_failure Artifact_draft_store.dirname
    ~code:"draft_unavailable" ~message:"Shared draft storage is unavailable."
    ~expect_artifact_metadata:true;
  let id = "artifact-" ^ String.make 32 'a' in
  let revision = 3 in
  let json, status =
    Server_routes_http_routes_published_artifacts.public_error_response
      (Published_artifact_store.Commit_uncertain
         { id; revision; message = "synthetic publication diagnostic" })
  in
  Alcotest.(check bool) "uncertain publication returns 503" true
    (status = `Service_unavailable);
  Alcotest.(check (pair string string)) "uncertain publication code and message"
    ("artifact_commit_uncertain", "artifact store unavailable")
    (member "code" json |> text, member "error" json |> text);
  Alcotest.(check (pair string int)) "uncertain publication identity" (id, revision)
    (member "id" json |> text, member "revision" json |> int_of);
  Alcotest.(check (pair string string)) "uncertain publication recovery"
    (Published_artifact.url ~revision id, "Read this artifact before retrying publication.")
    (member "url" json |> text, member "recovery" json |> text)

let test_stale_open_conflict_and_uninitialized_mention_isolation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  (* Deliberately do NOT call Workspace.init here: verifies that mention
     delivery exception isolation never drops a committed discuss response. *)
  let config = Workspace.default_config base_path in
  let artifact, rev1 = publish_markdown ~base_path "Revision one paragraph\n" in
  let rev2_req =
    Published_artifact.request_of_json
      (`Assoc
         [ "id", `String artifact.id
         ; "expected_revision", `Int rev1.revision
         ; "title", `String "Collab Doc v2"
         ; "summary", `String "Shared spec v2"
         ; "format", `String "markdown"
         ; "content", `String "Revision two paragraph\n"
         ])
    |> require
  in
  let _, rev2 =
    match Published_artifact_store.publish ~base_path ~author:"operator" rev2_req with
    | Ok pair -> pair
    | Error err -> Alcotest.fail (Published_artifact_store.error_message err)
  in
  let stale_open =
    Routes.open_draft ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int rev1.revision
              ]))
      ()
  in
  Alcotest.(check bool) "stale open returns 409 Conflict" true
    (stale_open.status = `Conflict);
  Alcotest.(check string) "stale open code" "publication_moved"
    (member "code" stale_open.json |> text);
  Alcotest.(check int) "stale open reports latest" rev2.revision
    (member "latest" stale_open.json |> int_of);
  let is_keeper name =
    String.equal (Keeper_id.Keeper_name.to_string name) "keeper-b"
  in
  let ok_open =
    Routes.open_draft ~is_keeper ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int rev2.revision
              ]))
      ()
  in
  Alcotest.(check bool) "latest open returns 200" true (ok_open.status = `OK);
  let target = member "target" ok_open.json in
  let block_id =
    match member "blocks" ok_open.json |> list_of with
    | [ b ] -> member "id" b |> text
    | _ -> Alcotest.fail "expected 1 block"
  in
  let tid = Random_id.uuid_v7 () in
  let disc_resp =
    Routes.discuss ~is_keeper ~config ~actor:"operator"
      ~artifact_id:artifact.id
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "target", target
              ; "request",
                `Assoc
                  [ "id", `String tid
                  ; "command",
                    `Assoc
                      [ "kind", `String "comment"
                      ; "anchor",
                        `Assoc
                          [ "block", `String block_id
                          ; "quote", `String "Revision"
                          ; "prefix", `String ""
                          ; "suffix", `String " two"
                          ]
                      ; "body", `String "Check @keeper-b without workspace init"
                      ]
                  ]
              ]))
      ()
  in
  Alcotest.(check bool) "committed discuss still returns 200 when mention broadcast fails"
    true (disc_resp.status = `OK);
  let deliveries = member "mention_deliveries" disc_resp.json |> list_of in
  Alcotest.(check int) "1 mention delivery outcome recorded" 1 (List.length deliveries);
  let d0 = List.hd deliveries in
  let delivery = member "delivery" d0 in
  Alcotest.(check string) "delivery status degrades to lookup_unavailable"
    "lookup_unavailable" (member "kind" delivery |> text);
  Alcotest.(check string) "mention failure has public recovery text"
    "Mention delivery status is unavailable." (member "reason" delivery |> text)

let test_public_storage_failure_responses () =
  let internal = "internal storage diagnostic" in
  let saved =
    Artifact_draft.save_result_to_json
      (Artifact_draft.Unavailable (Artifact_draft.Storage_failure internal))
  in
  Alcotest.(check string) "save outcome" "unavailable" (member "status" saved |> text);
  Alcotest.(check string) "save message" "Shared draft storage is unavailable."
    (member "message" saved |> text);
  let response, status =
    Server_routes_http_routes_published_artifacts.public_error_response
      (Published_artifact_store.Commit_uncertain
         { id = "report"; revision = 7; message = internal })
  in
  Alcotest.(check bool) "uncertain status" true (status = `Service_unavailable);
  Alcotest.(check string) "uncertain message"
    "artifact store unavailable"
    (member "error" response |> text);
  Alcotest.(check string) "uncertain code" "artifact_commit_uncertain"
    (member "code" response |> text);
  Alcotest.(check string) "recovery artifact" "report" (member "id" response |> text);
  Alcotest.(check bool) "recovery revision" true (member "revision" response = `Int 7)

let test_public_save_domain_refusals () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let module Store = Artifact_draft_store in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, rev = publish_markdown ~base_path "Initial paragraph\n" in
  let make_save target =
    `Assoc
      [ "target", Artifact_draft.target_to_json target
      ; "expected", `Int 0
      ; "request", `String (Random_id.uuid_v7 ())
      ; "ops",
        `List
          [ `Assoc
              [ "op", `String "insert"
              ; "id", `String Draft_block.Block_id.(to_string (fresh ()))
              ; "at", `Assoc [ "parent", `Null; "after", `Null ]
              ; "body", `Assoc [ "kind", `String "paragraph"; "text", `String "New text" ]
              ]
          ]
      ]
  in
  let missing_target : Artifact_draft.target =
    { artifact_id = artifact.id; generation = Random_id.uuid_v7 () }
  in
  let missing =
    Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:(Yojson.Safe.to_string (make_save missing_target)) ()
  in
  Alcotest.(check bool) "missing draft still returns 503" true
    (missing.status = `Service_unavailable);
  Alcotest.(check string) "missing draft outcome" "unavailable"
    (member "status" missing.json |> text);
  Alcotest.(check string) "missing draft message" "shared draft not found"
    (member "message" missing.json |> text);
  let opened =
    match Store.open_draft ~base_path ~actor:"operator" ~artifact_id:artifact.id
            ~revision:rev.revision () with
    | Ok view -> view
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let save =
    make_save opened.draft.target
    |> Artifact_draft.save_of_author_json ~is_keeper:(fun _ -> false)
    |> require
  in
  let oversized =
    Store.For_testing.save_with_body_limit
      ~max_bytes:(String.length opened.content) ~base_path ~actor:"operator" save
  in
  (match oversized with
   | Artifact_draft.Unavailable Artifact_draft.Body_too_large -> ()
   | _ -> Alcotest.fail "expected the draft store to reject the rendered size");
  let body = Artifact_draft.save_result_to_json oversized in
  Alcotest.(check string) "oversized draft outcome" "unavailable"
    (member "status" body |> text);
  Alcotest.(check string) "oversized draft message" "draft exceeds artifact body limit"
    (member "message" body |> text)


let test_typed_decode_and_refusal_contract () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let artifact, _rev = publish_markdown ~base_path "Body paragraph\n" in
  (* Malformed JSON syntax -> 400 invalid_json *)
  let bad_json =
    Routes.open_draft ~config ~actor:"operator" ~body:"{not-json" ()
  in
  Alcotest.(check bool) "bad JSON returns 400" true (bad_json.status = `Bad_request);
  Alcotest.(check string) "bad JSON code" "invalid_json"
    (member "code" bad_json.json |> text);
  Alcotest.(check string) "bad JSON keeps the public error sentence"
    "invalid JSON body" (member "error" bad_json.json |> text);
  (* Unknown field on open -> 400 invalid_draft_open naming the field *)
  let unknown_field =
    Routes.open_draft ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int 1
              ; "extra", `Bool true
              ]))
      ()
  in
  Alcotest.(check bool) "unknown field returns 400" true
    (unknown_field.status = `Bad_request);
  Alcotest.(check string) "unknown field code" "invalid_draft_open"
    (member "code" unknown_field.json |> text);
  Alcotest.(check (list string)) "unknown field names reported"
    [ "extra" ]
    (member "unknown" unknown_field.json |> list_of |> List.map text);
  (* Out-of-range revision on open -> 400 invalid_draft_open with field=revision *)
  let bad_rev =
    Routes.open_draft ~config ~actor:"operator"
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "artifact_id", `String artifact.id
              ; "revision", `Int 0
              ]))
      ()
  in
  Alcotest.(check bool) "revision 0 returns 400" true (bad_rev.status = `Bad_request);
  Alcotest.(check string) "revision 0 code" "invalid_draft_open"
    (member "code" bad_rev.json |> text);
  Alcotest.(check string) "revision 0 names field" "revision"
    (member "field" bad_rev.json |> text);
  (* Blank title on publish -> 400 invalid_draft_publish with field=title *)
  let blank_title =
    Routes.publish ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "target",
                `Assoc
                  [ "artifact_id", `String artifact.id
                  ; "generation", `String (Random_id.uuid_v7 ())
                  ]
              ; "draft_revision", `Int 0
              ; "title", `String "   "
              ]))
  in
  Alcotest.(check bool) "blank title returns 400" true
    (blank_title.status = `Bad_request);
  Alcotest.(check string) "blank title code" "invalid_draft_publish"
    (member "code" blank_title.json |> text);
  Alcotest.(check string) "blank title names field" "title"
    (member "field" blank_title.json |> text);
  (* Non-string task_id on publish -> 400 invalid_draft_publish with field=task_id *)
  let bad_task_id =
    Routes.publish ~config ~actor:"operator" ~artifact_id:artifact.id
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "target",
                `Assoc
                  [ "artifact_id", `String artifact.id
                  ; "generation", `String (Random_id.uuid_v7 ())
                  ]
              ; "draft_revision", `Int 0
              ; "task_id", `Int 42
              ]))
  in
  Alcotest.(check bool) "bad task_id returns 400" true
    (bad_task_id.status = `Bad_request);
  Alcotest.(check string) "bad task_id code" "invalid_draft_publish"
    (member "code" bad_task_id.json |> text);
  Alcotest.(check string) "bad task_id names field" "task_id"
    (member "field" bad_task_id.json |> text)

let test_public_journal_admission_error () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let module Store = Artifact_draft_store in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, publication = publish_markdown ~base_path "Draft journal fixture\n" in
  let drafts_dir = Filename.concat (Workspace.masc_dir config) Store.dirname in
  Fs_compat.mkdir_p drafts_dir;
  let journal = Filename.concat drafts_dir (artifact.id ^ ".json") in
  Unix.mkdir journal 0o700;
  let cause =
    match Store.read ~base_path ~artifact_id:artifact.id () with
    | Error (Store.Read_unavailable cause) -> cause
    | Error (Store.Read_invalid _ | Store.Read_missing | Store.Read_generation_changed _)
    | Ok _ -> Alcotest.fail "expected the draft store to be unavailable"
  in
  (match cause with
   | Store.Journal_admission { role; error } ->
     Alcotest.(check bool) "internal cause records the data role" true
       (role = Fs_compat.Owned_data);
     (match error.failure with
      | Fs_compat.Path_is_not_regular_file { path; kind } ->
        Alcotest.(check string) "internal cause records the data path" journal path;
        Alcotest.(check bool) "internal cause records the file kind" true
          (kind = Unix.S_DIR)
      | Fs_compat.Ownership_boundary_rejected _
      | Fs_compat.Filesystem_identity_changed _
      | Fs_compat.Owned_path_owner_mismatch _
      | Fs_compat.Owned_path_writable_by_others _
      | Fs_compat.Owned_file_operation_failed _ ->
        Alcotest.fail "expected the journal path to be rejected as a directory")
   | Store.Fs_read _ | Store.Journal_tx _ | Store.Attachment_read _
   | Store.Journal_undecodable _ | Store.Store_io _ ->
     Alcotest.fail "expected a typed journal admission failure");
  Alcotest.(check string) "store_unavailable_to_string hides the journal path"
    "shared draft path is not an owned regular file"
    (Store.store_unavailable_to_string cause);
  let public_message = Artifact_draft.storage_unavailable_message in
  let check_refusal (response : Routes.response) =
    Alcotest.(check bool) "journal failure returns 503" true
      (response.status = `Service_unavailable);
    Alcotest.(check string) "journal failure code" "draft_unavailable"
      (member "code" response.json |> text);
    Alcotest.(check string) "journal failure public message" public_message
      (member "error" response.json |> text)
  in
  let open_body =
    Yojson.Safe.to_string
      (`Assoc [ "artifact_id", `String artifact.id; "revision", `Int publication.revision ])
  in
  check_refusal (Routes.open_draft ~config ~actor:"operator" ~body:open_body ());
  check_refusal (Routes.read ~config ~artifact_id:artifact.id ~generation:None ~since:None);
  let save_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target",
           `Assoc [ "artifact_id", `String artifact.id; "generation", `String (Random_id.uuid_v7 ()) ]
         ; "expected", `Int 0
         ; "request", `String (Random_id.uuid_v7 ())
         ; "ops", `List []
         ])
  in
  let saved = Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body:save_body () in
  Alcotest.(check bool) "save journal failure returns 503" true
    (saved.status = `Service_unavailable);
  Alcotest.(check string) "save journal failure status" "unavailable"
    (member "status" saved.json |> text);
  Alcotest.(check string) "save journal failure public message" public_message
    (member "message" saved.json |> text)

(* A pre-v3 draft left on disk after the v3 hard cut is stored state this
   build cannot decode. It must not be reported as a storage outage: every
   route answers with its own code and wording, and the decode reason (which
   names the stored schema) stays out of the reply. *)
let mentions ~needle haystack =
  let n = String.length needle and m = String.length haystack in
  let rec at i = i + n <= m && (String.equal (String.sub haystack i n) needle || at (i + 1)) in
  at 0

let test_undecodable_journal_is_not_storage_unavailable () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let module Store = Artifact_draft_store in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator") : string);
  let artifact, publication = publish_markdown ~base_path "Draft journal fixture\n" in
  let drafts_dir = Filename.concat (Workspace.masc_dir config) Store.dirname in
  Fs_compat.mkdir_p drafts_dir;
  let journal = Filename.concat drafts_dir (artifact.id ^ ".json") in
  Fs_compat.save_file journal
    "{\"schema\":\"masc.artifact_draft.v2\",\"state\":\"AAAA\"}\n";
  (match Store.read ~base_path ~artifact_id:artifact.id () with
   | Error (Store.Read_unavailable (Store.Journal_undecodable _)) -> ()
   | Error (Store.Read_unavailable
              (Store.Fs_read _ | Store.Journal_admission _ | Store.Journal_tx _
              | Store.Attachment_read _ | Store.Store_io _) as err)
   | Error (Store.Read_invalid _ | Store.Read_missing
           | Store.Read_generation_changed _ as err) ->
     Alcotest.fail ("expected an undecodable journal, got: " ^ Store.read_error_message err)
   | Ok _ -> Alcotest.fail "expected an undecodable journal, got Ok");
  let public_message = Artifact_draft.journal_undecodable_message in
  let check_refusal label (response : Routes.response) =
    Alcotest.(check bool) (label ^ " returns 503") true
      (response.status = `Service_unavailable);
    Alcotest.(check string) (label ^ " code") "draft_journal_undecodable"
      (member "code" response.json |> text);
    Alcotest.(check string) (label ^ " public message") public_message
      (member "error" response.json |> text);
    Alcotest.(check bool) (label ^ " keeps the stored schema out of the reply") false
      (mentions ~needle:"artifact_draft.v2" (Yojson.Safe.to_string response.json))
  in
  let open_body =
    Yojson.Safe.to_string
      (`Assoc [ "artifact_id", `String artifact.id; "revision", `Int publication.revision ])
  in
  check_refusal "open" (Routes.open_draft ~config ~actor:"operator" ~body:open_body ());
  check_refusal "read"
    (Routes.read ~config ~artifact_id:artifact.id ~generation:None ~since:None);
  check_refusal "export"
    (Routes.export_draft ~config ~actor:"operator" ~artifact_id:artifact.id
       ~body:(Yojson.Safe.to_string (`Assoc [ "format", `String "docx" ])) ());
  let save_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target",
           `Assoc [ "artifact_id", `String artifact.id; "generation", `String (Random_id.uuid_v7 ()) ]
         ; "expected", `Int 0
         ; "request", `String (Random_id.uuid_v7 ())
         ; "ops", `List []
         ])
  in
  let saved = Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body:save_body () in
  Alcotest.(check string) "save status" "unavailable" (member "status" saved.json |> text);
  Alcotest.(check string) "save public message" public_message
    (member "message" saved.json |> text)

let () =
  Alcotest.run "artifact_draft_routes"
    [ "storage",
      [ Alcotest.test_case "public storage failure responses" `Quick
          test_public_storage_failure_responses
      ; Alcotest.test_case "save preserves missing draft and size refusals" `Quick
          test_public_save_domain_refusals
      ]
    ; "delta_and_sse",
      [ Alcotest.test_case "since delta sibling insert, no-op move & SSE" `Quick
          test_delta_sibling_insert_noop_move_and_sse
      ]
    ; "mentions",
      [ Alcotest.test_case "@alice @keeper-b + @@all & multi-keeper delivery" `Quick
          test_typed_keeper_mentions_and_status_projection
      ; Alcotest.test_case "stale open 409 & mention delivery exception isolation" `Quick
          test_stale_open_conflict_and_uninitialized_mention_isolation
      ]
    ; "export_import",
      [ Alcotest.test_case "export route 201, pre-checks, 409, 503 & SSE ledger" `Quick
          test_export_route_lifecycle_and_errors
      ; Alcotest.test_case "import route docx/pdf extraction, normalization & immutability" `Quick
          test_import_route_docx_pdf_and_normalization
      ]
    ; "refusals",
      [ Alcotest.test_case "typed decode & Server_refusal wire contract" `Quick
          test_typed_decode_and_refusal_contract
      ; Alcotest.test_case "journal admission keeps the public refusal" `Quick
          test_public_journal_admission_error
      ; Alcotest.test_case "an undecodable journal is not a storage outage" `Quick
          test_undecodable_journal_is_not_storage_unavailable
      ]
    ]
