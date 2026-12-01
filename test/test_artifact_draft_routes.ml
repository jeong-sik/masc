open Masc

module Routes = Server_routes_http_routes_artifact_drafts
module Commit = Dashboard_observation_commit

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
  let base = Filename.temp_file "artifact_draft_routes_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f (Unix.realpath base))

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
  let save1_body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target", target
         ; "expected", `Int 0
         ; "request", `String (Random_id.uuid_v7 ())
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
  let save1 =
    Routes.save ~config ~actor:"operator" ~artifact_id:artifact.id ~body:save1_body ()
  in
  Alcotest.(check bool) "save1 200" true (save1.status = `OK);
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
  Alcotest.(check string) "delivery status degrades to lookup_unavailable"
    "lookup_unavailable" (member "delivery" d0 |> member "kind" |> text)

let () =
  Alcotest.run "artifact_draft_routes"
    [ "delta_and_sse",
      [ Alcotest.test_case "since delta sibling insert, no-op move & SSE" `Quick
          test_delta_sibling_insert_noop_move_and_sse
      ]
    ; "mentions",
      [ Alcotest.test_case "@alice @keeper-b + @@all & multi-keeper delivery" `Quick
          test_typed_keeper_mentions_and_status_projection
      ; Alcotest.test_case "stale open 409 & mention delivery exception isolation" `Quick
          test_stale_open_conflict_and_uninitialized_mention_isolation
      ]
    ]
