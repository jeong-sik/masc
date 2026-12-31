module Draft = Masc.Artifact_draft
module Store = Masc.Artifact_draft_store
module Discussion = Masc.Artifact_discussion
module Artifacts = Masc.Published_artifact_store
module Artifact = Masc.Published_artifact

let require = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg

let with_temp_dir f =
  let base = Filename.temp_file "artifact_drafts_v3_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f (Unix.realpath base))

let publish_doc ~base_path ~format ~content =
  let req =
    Artifact.request_of_json
      (`Assoc
         [ "title", `String "Spec"
         ; "summary", `String "Summary"
         ; "format", `String format
         ; "content", `String content
         ])
    |> require
  in
  match Artifacts.publish ~base_path ~author:"keeper-a" req with
  | Ok (art, rev) -> art, rev
  | Error err -> Alcotest.fail (Artifacts.error_message err)

let para text =
  Draft_block.paragraph [ Draft_block.Text text ]
  |> Result.map_error Draft_block.body_error_to_string
  |> require

let code_txt text =
  Draft_block.code ~language:"txt" text
  |> Result.map_error Draft_block.body_error_to_string
  |> require

let toggle_body summary =
  Draft_block.toggle ~summary:[ Draft_block.Text summary ]
  |> Result.map_error Draft_block.body_error_to_string
  |> require

(* Minimal valid 1x1 PNG bytes for Attachment_store tests. *)
let minimal_png_bytes =
  "\x89PNG\r\n\x1a\n"
  ^ "\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
  ^ "\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
  ^ "\x00\x00\x00\x00IEND\xaeB`\x82"

let minimal_png_bytes_2 =
  "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a"
  ^ "\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90\x77\x53\xde"
  ^ "\x00\x00\x00\x0c\x49\x44\x41\x54\x78\x9c\x63\x60\xf8\xcf\x00\x00\x02\x02\x01\x00\x7b\x09\x81\x78"
  ^ "\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82"

let test_open_restrictions () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let html_art, html_rev =
    publish_doc ~base_path ~format:"html" ~content:"<h1>Hello</h1>"
  in
  (match Store.open_draft ~base_path ~actor:"op" ~artifact_id:html_art.id ~revision:html_rev.revision () with
   | Error Store.Html_publication -> ()
   | Ok _ -> Alcotest.fail "HTML artifact must not open as block draft"
   | Error err -> Alcotest.fail ("unexpected error: " ^ Store.open_error_message err));
  let bad_md_art, bad_md_rev =
    publish_doc ~base_path ~format:"markdown"
      ~content:"# Title\n\n<div>raw html</div>\n"
  in
  (match Store.open_draft ~base_path ~actor:"op" ~artifact_id:bad_md_art.id ~revision:bad_md_rev.revision () with
   | Error (Store.Unsupported_markdown { line; structure = Draft_block_markdown.Html_block }) ->
     Alcotest.(check bool) "line positive" true (line >= 1)
   | Ok _ -> Alcotest.fail "HTML block in markdown must be rejected"
   | Error err -> Alcotest.fail ("unexpected error: " ^ Store.open_error_message err));
  (* Opening a brand-new draft at a non-latest revision must refuse without creating a draft file *)
  let multi_art, multi_rev1 =
    publish_doc ~base_path ~format:"markdown" ~content:"# Revision 1\n"
  in
  let rev2_req =
    Artifact.request_of_json
      (`Assoc
         [ "id", `String multi_art.id
         ; "expected_revision", `Int multi_rev1.revision
         ; "title", `String "Spec v2"
         ; "summary", `String "Summary v2"
         ; "format", `String "markdown"
         ; "content", `String "# Revision 2\n"
         ])
    |> require
  in
  let _, multi_rev2 =
    match Artifacts.publish ~base_path ~author:"keeper-a" rev2_req with
    | Ok pair -> pair
    | Error err -> Alcotest.fail (Artifacts.error_message err)
  in
  (match Store.open_draft ~base_path ~actor:"op" ~artifact_id:multi_art.id ~revision:multi_rev1.revision () with
   | Error (Store.Open_publication_moved { latest }) ->
     Alcotest.(check int) "reports latest revision 2" multi_rev2.revision latest
   | Ok _ -> Alcotest.fail "stale revision must not create an unpublishable draft"
   | Error err -> Alcotest.fail ("unexpected error: " ^ Store.open_error_message err));
  (match Store.read ~base_path ~artifact_id:multi_art.id () with
   | Error Store.Read_missing -> ()
   | Ok _ -> Alcotest.fail "refused stale open must not write any draft file"
   | Error err -> Alcotest.fail ("unexpected read error: " ^ Store.read_error_message err));
  match Store.open_draft ~base_path ~actor:"op" ~artifact_id:multi_art.id ~revision:multi_rev2.revision () with
  | Ok view ->
    Alcotest.(check int) "opened latest base_publication" multi_rev2.revision view.draft.base_publication
  | Error err -> Alcotest.fail ("expected latest open to succeed: " ^ Store.open_error_message err)

let test_concurrent_merge_partial_conflict_and_idempotency () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown"
      ~content:"```txt\nline1\nline2\nline3\n```\n\n```txt\nsecond-line1\nsecond-line2\n```\n\npara-line1\npara-line2\n"
  in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let b1, b2, b3 =
    match view.blocks with
    | [ a; b; c ] -> a, b, c
    | _ -> Alcotest.fail "expected 3 blocks"
  in
  (* Disjoint concurrent edits on line-mergeable Code block at expected=0 *)
  let req1 = Draft_block.Draft_request_id.fresh () in
  let save1 =
    { Draft.target = view.draft.target
    ; expected = 0
    ; request = req1
    ; ops = [ Draft.Update { id = b1.id; body = code_txt "LINE1\nline2\nline3" } ]
    ; answering = None
    }
  in
  (match Store.save ~base_path ~actor:"alice" save1 with
   | Draft.Saved { rev = 1; merged = []; _ } -> ()
   | _ -> Alcotest.fail "expected Saved rev 1");
  (* Idempotent replay of req1 does not bump rev *)
  (match Store.save ~base_path ~actor:"alice" save1 with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected idempotent Saved rev 1");
  (* Reusing req1 with different ops returns Request_reused *)
  (match Store.save ~base_path ~actor:"alice"
           { save1 with ops = [ Draft.Update { id = b2.id; body = code_txt "other" } ] } with
   | Draft.Invalid Draft.Request_reused -> ()
   | _ -> Alcotest.fail "expected Request_reused");
  (* Bob edits b1 bottom line at expected=0 -> 3-way auto-merge with Alice's top line! *)
  let save2 =
    { Draft.target = view.draft.target
    ; expected = 0
    ; request = Draft_block.Draft_request_id.fresh ()
    ; ops = [ Draft.Update { id = b1.id; body = code_txt "line1\nline2\nLINE3" } ]
    ; answering = None
    }
  in
  (match Store.save ~base_path ~actor:"bob" save2 with
   | Draft.Saved { rev = 2; blocks; merged } ->
     Alcotest.(check int) "1 merged block id" 1 (List.length merged);
     (match blocks with
      | [ updated ] ->
        Alcotest.(check string) "3-way merged content"
          "```txt\nLINE1\nline2\nLINE3\n```" (Draft_block_markdown.render_body updated.body)
      | _ -> Alcotest.fail "expected 1 updated block")
   | _ -> Alcotest.fail "expected clean 3-way auto-merge");
  (* Now Alice edits b1 line1 and b2 line1 -> rev 3 *)
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 2
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Update { id = b1.id; body = code_txt "LINE1-a\nline2\nLINE3" }
               ; Draft.Update { id = b2.id; body = code_txt "SECOND-ALICE\nsecond-line2" }
               ]
           ; answering = None
           } with
   | Draft.Saved { rev = 3; _ } -> ()
   | _ -> Alcotest.fail "expected rev 3");
  (* Bob at expected=2 edits b1 bottom line (auto-merges!) AND b2 line1 (overlaps!) *)
  let partial =
    Store.save ~base_path ~actor:"bob"
      { Draft.target = view.draft.target
      ; expected = 2
      ; request = Draft_block.Draft_request_id.fresh ()
      ; ops =
          [ Draft.Update { id = b1.id; body = code_txt "LINE1\nline2\nLINE3-b" }
          ; Draft.Update { id = b2.id; body = code_txt "SECOND-BOB\nsecond-line2" }
          ]
      ; answering = None
      }
  in
  (match partial with
   | Draft.Conflict { current_rev = 3; conflicts; merged } ->
     Alcotest.(check int) "1 conflict" 1 (List.length conflicts);
     Alcotest.(check int) "1 merged block carried over" 1 (List.length merged);
     let merged_b1 =
       match merged with [ m ] -> m | _ -> Alcotest.fail "expected 1 merged block"
     in
     Alcotest.(check string) "carried merged b1 combines alice+bob"
       "```txt\nLINE1-a\nline2\nLINE3-b\n```" (Draft_block_markdown.render_body merged_b1.body);
     (* Retry carrying merged_b1 + resolved b2 at expected=3 *)
     (match Store.save ~base_path ~actor:"bob"
              { Draft.target = view.draft.target
              ; expected = 3
              ; request = Draft_block.Draft_request_id.fresh ()
              ; ops =
                  [ Draft.Update { id = b1.id; body = merged_b1.body }
                  ; Draft.Update { id = b2.id; body = code_txt "SECOND-RESOLVED\nsecond-line2" }
                  ]
              ; answering = None
              } with
      | Draft.Saved { rev = 4; _ } -> ()
      | _ -> Alcotest.fail "expected retry save rev 4")
   | _ -> Alcotest.fail "expected partial Conflict with merged carry-over");
  (* RFC §4.2: Paragraph blocks conflict as whole blocks rather than line-merging *)
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 4
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Update { id = b3.id; body = para "PARA-LINE1\npara-line2" } ]
           ; answering = None
           } with
   | Draft.Saved { rev = 5; _ } -> ()
   | _ -> Alcotest.fail "expected paragraph save rev 5");
  match Store.save ~base_path ~actor:"bob"
          { Draft.target = view.draft.target
          ; expected = 4
          ; request = Draft_block.Draft_request_id.fresh ()
          ; ops = [ Draft.Update { id = b3.id; body = para "para-line1\nPARA-LINE2" } ]
          ; answering = None
          } with
  | Draft.Conflict { current_rev = 5; conflicts = [ { block; reason = Draft.Overlap _ } ]; merged = [] }
    when Draft_block.Block_id.equal block b3.id -> ()
  | _ -> Alcotest.fail "expected whole-block Overlap conflict on concurrent Paragraph edits"

let test_structure_delta_attachments_and_discussion () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown" ~content:"Intro paragraph\n"
  in
  let view =
    match Store.open_draft ~base_path ~actor:"keeper-a" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let intro =
    match view.blocks with [ b ] -> b | _ -> Alcotest.fail "expected 1 block"
  in
  let tog_id = Draft_block.Block_id.fresh () in
  let child_id = Draft_block.Block_id.fresh () in
  (* Insert under non-toggle -> Structure Parent_not_toggle *)
  (match Store.save ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Insert
                   { id = child_id
                   ; at = { parent = Some intro.id; after = None }
                   ; body = para "bad child"
                   }
               ]
           ; answering = None
           } with
   | Draft.Conflict { conflicts = [ { reason = Draft.Structure Draft.Parent_not_toggle; _ } ]; _ } -> ()
   | _ -> Alcotest.fail "expected Parent_not_toggle conflict");
  (* Insert toggle + child in one batch -> rev 1 *)
  (match Store.save ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Insert
                   { id = tog_id
                   ; at = { parent = None; after = Some intro.id }
                   ; body = toggle_body "Details"
                   }
               ; Draft.Insert
                   { id = child_id
                   ; at = { parent = Some tog_id; after = None }
                   ; body = para "Nested detail"
                   }
               ]
           ; answering = None
           } with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected toggle+child insert rev 1");
  (* Deleting toggle with children -> Structure Has_children *)
  (match Store.save ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 1
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Delete tog_id ]
           ; answering = None
           } with
   | Draft.Conflict { conflicts = [ { reason = Draft.Structure Draft.Has_children; _ } ]; _ } -> ()
   | _ -> Alcotest.fail "expected Has_children conflict");
  (* Moving toggle under its own child -> Structure Cycle *)
  (match Store.save ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 1
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Move
                   { id = tog_id
                   ; at = { parent = Some child_id; after = None }
                   }
               ]
           ; answering = None
           } with
   | Draft.Conflict { conflicts = [ { reason = Draft.Structure Draft.Cycle; _ } ]; _ } -> ()
   | _ -> Alcotest.fail "expected Cycle conflict");
  (* Read delta since rev 0 includes block_order *)
  (match Store.read ~since_generation:view.draft.target.generation ~since:0
           ~base_path ~artifact_id:art.id () with
   | Ok (Store.Delta d) ->
     Alcotest.(check int) "delta rev" 1 d.delta.rev;
     Alcotest.(check int) "2 changed blocks" 2 (List.length d.delta.changed_blocks);
     Alcotest.(check int) "3 blocks in block_order" 3 (List.length d.delta.block_order)
   | Ok (Store.Full _) -> Alcotest.fail "expected Delta view"
   | Error err -> Alcotest.fail (Store.read_error_message err));
  (* Ephemeral attachment authorization & durable promotion *)
  let att_store = Attachment_store.create ~base_path in
  let meta =
    match Attachment_store.put att_store ~origin:Attachment_store.Tool_capture
            ~created_by:"keeper-a"
            ~retention:(Attachment_store.Ephemeral { keeper = "keeper-a" })
            ~bytes:minimal_png_bytes with
    | Ok m -> m
    | Error err -> Alcotest.fail (Attachment_store.put_error_to_string err)
  in
  let media_body =
    Draft_block.media ~attachment:meta.sha256 ~caption:[ Draft_block.Text "Chart" ]
    |> Result.map_error Draft_block.body_error_to_string
    |> require
  in
  let media_block_id = Draft_block.Block_id.fresh () in
  (* keeper-b cannot attach keeper-a's ephemeral capture *)
  (match Store.save ~actor_is_keeper:true ~base_path ~actor:"keeper-b"
           { Draft.target = view.draft.target
           ; expected = 1
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Insert
                   { id = media_block_id
                   ; at = { parent = None; after = Some tog_id }
                   ; body = media_body
                   }
               ]
           ; answering = None
           } with
   | Draft.Invalid (Draft.Attachment_unreadable _) -> ()
   | _ -> Alcotest.fail "keeper-b must not attach keeper-a ephemeral capture");
  (* keeper-a succeeds and promotes attachment to Durable *)
  (match Store.save ~actor_is_keeper:true ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 1
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops =
               [ Draft.Insert
                   { id = media_block_id
                   ; at = { parent = None; after = Some tog_id }
                   ; body = media_body
                   }
               ]
           ; answering = None
           } with
   | Draft.Saved { rev = 2; _ } -> ()
   | _ -> Alcotest.fail "keeper-a media insert must succeed");
  (match Attachment_store.get_meta_by_sha256 att_store ~sha256:meta.sha256 with
   | Ok (Some m) ->
     (match m.retention with
      | Attachment_store.Durable -> ()
      | Attachment_store.Ephemeral _ -> Alcotest.fail "attachment must be promoted to Durable")
   | Ok None | Error _ -> Alcotest.fail "attachment metadata missing");
  (* Comment + proposal + Accept + answering *)
  let tid = Random_id.uuid_v7 () in
  let comment_req =
    { Discussion.id = tid
    ; command =
        Discussion.Comment
          { anchor =
              { block = intro.id; quote = "Intro"; prefix = ""; suffix = " paragraph" }
          ; body = [ Draft_block.Text "Tighten opener" ]
          ; proposal = Some "Executive"
          }
    }
  in
  (match Store.discuss ~base_path ~actor:"reviewer" ~target:view.draft.target comment_req with
   | Ok { replayed = false; _ } -> ()
   | Ok { replayed = true; _ } -> Alcotest.fail "should not be replayed"
   | Error err -> Alcotest.fail (Store.discuss_error_message err));
  let accept_req =
    { Discussion.id = Random_id.uuid_v7 ()
    ; command = Discussion.Accept tid
    }
  in
  (match Store.discuss ~base_path ~actor:"keeper-a" ~target:view.draft.target accept_req with
   | Ok { view = after_accept; _ } ->
     Alcotest.(check int) "accept bumps rev to 3" 3 after_accept.draft.rev;
     let updated_intro =
       match Draft.find_block after_accept.draft intro.id with
       | Some b -> b
       | None -> Alcotest.fail "intro block missing after accept"
     in
     Alcotest.(check string) "proposal applied"
       "Executive paragraph" (Draft_block_markdown.render_body updated_intro.body)
   | Error err -> Alcotest.fail (Store.discuss_error_message err));
  (* Answering thread on save *)
  (match Store.save ~base_path ~actor:"keeper-a"
           { Draft.target = view.draft.target
           ; expected = 3
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Update { id = intro.id; body = para "Executive summary" } ]
           ; answering = Some tid
           } with
   | Draft.Saved { rev = 4; _ } -> ()
   | _ -> Alcotest.fail "expected save with answering=Some tid to succeed");
  (* Accept proposal referencing Media attachment enforces authorization and promotes to Durable *)
  let meta2 =
    match Attachment_store.put att_store ~origin:Attachment_store.Tool_capture
            ~created_by:"keeper-a"
            ~retention:(Attachment_store.Ephemeral { keeper = "keeper-a" })
            ~bytes:minimal_png_bytes_2 with
    | Ok m -> m
    | Error err -> Alcotest.fail (Attachment_store.put_error_to_string err)
  in
  let media_tid = Random_id.uuid_v7 () in
  let media_comment =
    { Discussion.id = media_tid
    ; command =
        Discussion.Comment
          { anchor =
              { block = intro.id; quote = "Executive summary"; prefix = ""; suffix = "" }
          ; body = [ Draft_block.Text "Replace with diagram" ]
          ; proposal = Some (Printf.sprintf "![Diagram](/api/v1/attachments/%s)" meta2.id)
          }
    }
  in
  (match Store.discuss ~base_path ~actor:"keeper-a" ~target:view.draft.target media_comment with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Store.discuss_error_message err));
  (* Non-owner keeper and HTTP actor cannot accept an ephemeral keeper-a attachment *)
  (match Store.discuss ~actor_is_keeper:true ~base_path ~actor:"keeper-b"
           ~target:view.draft.target
           { Discussion.id = Random_id.uuid_v7 (); command = Discussion.Accept media_tid } with
   | Error (Store.Discuss_invalid _) -> ()
   | Ok _ -> Alcotest.fail "keeper-b must not accept keeper-a ephemeral media proposal"
   | Error err -> Alcotest.fail ("unexpected error: " ^ Store.discuss_error_message err));
  (match Store.discuss ~actor_is_keeper:false ~base_path ~actor:"operator"
           ~target:view.draft.target
           { Discussion.id = Random_id.uuid_v7 (); command = Discussion.Accept media_tid } with
   | Error (Store.Discuss_invalid _) -> ()
   | Ok _ -> Alcotest.fail "HTTP actor must not accept ephemeral media proposal"
   | Error err -> Alcotest.fail ("unexpected error: " ^ Store.discuss_error_message err));
  (* Owner keeper-a succeeds and promotes meta2 to Durable *)
  (match Store.discuss ~actor_is_keeper:true ~base_path ~actor:"keeper-a"
           ~target:view.draft.target
           { Discussion.id = Random_id.uuid_v7 (); command = Discussion.Accept media_tid } with
   | Ok { view = after_media; _ } ->
     Alcotest.(check int) "media accept bumps rev to 5" 5 after_media.draft.rev
   | Error err -> Alcotest.fail (Store.discuss_error_message err));
  match Attachment_store.get_meta_by_sha256 att_store ~sha256:meta2.sha256 with
  | Ok (Some m) ->
    (match m.retention with
     | Attachment_store.Durable -> ()
     | Attachment_store.Ephemeral _ ->
       Alcotest.fail "accepted media proposal attachment must be promoted to Durable")
  | Ok None | Error _ -> Alcotest.fail "meta2 missing after promote"

let test_publish_base_uncertain_recovery_and_preflight () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown" ~content:"# Original\n"
  in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let b1 = match view.blocks with [ b ] -> b | _ -> Alcotest.fail "expected 1 block" in
  let h1_updated =
    Draft_block.heading ~level:Draft_block.H1 ~text:[ Draft_block.Text "Updated" ]
    |> Result.map_error Draft_block.body_error_to_string
    |> require
  in
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Update { id = b1.id; body = h1_updated } ]
           ; answering = None
           } with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected save rev 1");
  (* Simulate crash right after Artifacts.publish before draft Published line *)
  (match Store.For_testing.publish_with_draft_append_hook
           ~after_publish:(fun () -> Error "simulated crash")
           ~base_path ~actor:"alice" ~target:view.draft.target ~draft_revision:1 () with
   | Store.Base_uncertain { publication = 2 } -> ()
   | _ -> Alcotest.fail "expected Base_uncertain { publication = 2 }");
  let recover ?title draft_revision publication =
    Store.publish ~base_path ~actor:"alice" ~target:view.draft.target
      ~draft_revision ~recover_publication:publication ?title ()
  in
  (match recover 1 1 with
   | Store.Publication_moved { latest = 2 } -> ()
   | _ -> Alcotest.fail "recovery cannot adopt a different publication");
  (match recover 1 2 with
   | Store.Published { publication; draft; already_current = false } ->
     Alcotest.(check int) "still publication rev 2" 2 publication.revision;
     Alcotest.(check int) "draft base_publication updated" 2 draft.base_publication
   | _ -> Alcotest.fail "expected idempotent recovery to publication rev 2");
  (match recover 0 2 with
   | Store.Publish_invalid _ -> ()
   | _ -> Alcotest.fail "recovery published the old body");
  (match recover ~title:"A new title" 1 2 with
   | Store.Publish_invalid _ -> ()
   | _ -> Alcotest.fail "recovery changed publication metadata");
  (match recover 1 2 with
   | Store.Published { publication; already_current = true; _ } ->
     Alcotest.(check int) "already recorded" 2 publication.revision
   | _ -> Alcotest.fail "expected recovery of the same base");
  (* The base is recorded now. The same call with its title named again
     publishes nothing. *)
  let _, published, _ =
    match Artifacts.read ~base_path ~id:art.id ~revision:None with
    | Ok found -> found
    | Error err -> Alcotest.fail (Artifacts.error_message err)
  in
  Alcotest.(check int) "recovery created no publication" 2 published.revision;
  (match Store.publish ~base_path ~actor:"alice" ~target:view.draft.target ~draft_revision:1
           ~title:published.title ~summary:published.summary () with
   | Store.Published { publication; already_current = true; _ } ->
     Alcotest.(check int) "same metadata keeps publication rev 2" 2 publication.revision
   | _ -> Alcotest.fail "expected already_current at publication rev 2");
  (* External publish causes Publication_moved *)
  let ext_req =
    Artifact.request_of_json
      (`Assoc
         [ "id", `String art.id
         ; "expected_revision", `Int 2
         ; "title", `String "External"
         ; "summary", `String "External"
         ; "format", `String "markdown"
         ; "content", `String "# External\n"
         ])
    |> require
  in
  (match Artifacts.publish ~base_path ~author:"external" ext_req with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Artifacts.error_message err));
  (match Store.publish ~base_path ~actor:"alice" ~target:view.draft.target ~draft_revision:1 () with
   | Store.Publication_moved { latest = 3 } -> ()
   | _ -> Alcotest.fail "expected Publication_moved { latest = 3 }");
  (match recover 1 2 with
   | Store.Publication_moved { latest = 3 } -> ()
   | _ -> Alcotest.fail "publication changed before recovery");
  (* Keeper_durable_store preflight accepts valid v3 draft, rejects legacy v2 Yjs draft *)
  let scan =
    match Masc.Keeper_durable_store.preflight_scan Masc.Keeper_durable_store.Id.Artifact_drafts with
    | Some s -> s
    | None -> Alcotest.fail "Artifact_drafts must have preflight scan"
  in
  (match Masc.Keeper_durable_store.run scan ~base_path |> require with
   | { rows = 1; refused = 0; first_refusal = None } -> ()
   | report -> Alcotest.failf "expected 1 valid v3 row, got rows=%d refused=%d" report.rows report.refused);
  let legacy_file =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) Store.dirname)
      "artifact-00000000000000000000000000000001.json"
  in
  Fs_compat.save_file legacy_file
    "{\"schema\":\"masc.artifact_draft.v2\",\"state\":\"AAAA\"}\n";
  match Masc.Keeper_durable_store.run scan ~base_path |> require with
  | { rows = 2; refused = 1; first_refusal = Some _ } -> ()
  | report ->
    Alcotest.failf "expected legacy v2 file refused, got rows=%d refused=%d"
      report.rows report.refused

let test_stale_move_conflict () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown"
      ~content:"First paragraph\n\nSecond paragraph\n\nThird paragraph\n"
  in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let b1, b2, b3 =
    match view.blocks with
    | [ a; b; c ] -> a, b, c
    | _ -> Alcotest.fail "expected 3 blocks"
  in
  (* Alice moves b2 to the top (before b1) -> rev 1 *)
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Move { id = b2.id; at = { parent = None; after = None } } ]
           ; answering = None
           } with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected Alice move to succeed at rev 1");
  (* Bob with stale expected=0 attempts to move b2 after b3 -> Changed_meanwhile *)
  (match Store.save ~base_path ~actor:"bob"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Move { id = b2.id; at = { parent = None; after = Some b3.id } } ]
           ; answering = None
           } with
   | Draft.Conflict { current_rev = 1; conflicts = [ { block; reason = Draft.Changed_meanwhile } ]; merged = [] }
     when Draft_block.Block_id.equal block b2.id -> ()
   | _ -> Alcotest.fail "expected stale Move after concurrent Move to conflict with Changed_meanwhile");
  (* Alice edits b1 content -> rev 2 *)
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 1
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Update { id = b1.id; body = para "Edited first paragraph" } ]
           ; answering = None
           } with
   | Draft.Saved { rev = 2; _ } -> ()
   | _ -> Alcotest.fail "expected Alice update to succeed at rev 2");
  (* Bob with stale expected=1 attempts to move edited b1 -> Changed_meanwhile *)
  match Store.save ~base_path ~actor:"bob"
          { Draft.target = view.draft.target
          ; expected = 1
          ; request = Draft_block.Draft_request_id.fresh ()
          ; ops = [ Draft.Move { id = b1.id; at = { parent = None; after = Some b3.id } } ]
          ; answering = None
          } with
  | Draft.Conflict { current_rev = 2; conflicts = [ { block; reason = Draft.Changed_meanwhile } ]; merged = [] }
    when Draft_block.Block_id.equal block b1.id -> ()
  | _ -> Alcotest.fail "expected stale Move after concurrent Update to conflict with Changed_meanwhile"

let test_publish_again_compares_the_named_metadata () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown" ~content:"# Original\n"
  in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let publish ?title ?summary ?task_id ?goal_id () =
    match
      Store.publish ~base_path ~actor:"alice" ~target:view.draft.target
        ~draft_revision:view.draft.rev ?title ?summary ?task_id ?goal_id ()
    with
    | Store.Published { publication; already_current; _ } ->
      publication.revision, already_current
    | _ -> Alcotest.fail "expected Published"
  in
  (* The body never changes. Each call names one new value, so it publishes;
     sent again, it names what is published, so it does not. *)
  List.iteri
    (fun i (name, call) ->
       let revision = rev.revision + i + 1 in
       Alcotest.(check (pair int bool)) name (revision, false) (call ());
       Alcotest.(check (pair int bool)) (name ^ ", sent again") (revision, true) (call ()))
    [ "title", (fun () -> publish ~title:"Renamed" ())
    ; "summary", (fun () -> publish ~summary:"Resummarized" ())
    ; "task link", (fun () -> publish ~task_id:(Artifact.Set "task-1") ())
    ; "goal link", (fun () -> publish ~goal_id:(Artifact.Set "goal-1") ())
    ; "another task", (fun () -> publish ~task_id:(Artifact.Set "task-2") ())
    ; "task link cleared", (fun () -> publish ~task_id:Artifact.Clear ())
    ; "goal link cleared", (fun () -> publish ~goal_id:Artifact.Clear ())
    ]

let test_publish_does_not_drop_the_named_title () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  (* No final newline: this is byte for byte what the draft renders. *)
  let content = "# Original" in
  let art, rev = publish_doc ~base_path ~format:"markdown" ~content in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  Alcotest.(check string) "the draft renders the published body" content view.content;
  (* Someone else keeps the body and changes only the title. *)
  let renamed =
    Artifact.request_of_json
      (`Assoc
         [ "id", `String art.id
         ; "expected_revision", `Int rev.revision
         ; "title", `String "Theirs"
         ; "summary", `String rev.summary
         ; "format", `String "markdown"
         ; "content", `String content
         ])
    |> require
  in
  let theirs =
    match Artifacts.publish ~base_path ~author:"bob" renamed with
    | Ok (_, published) -> published.revision
    | Error err -> Alcotest.fail (Artifacts.error_message err)
  in
  let publish ?title () =
    Store.publish ~base_path ~actor:"alice" ~target:view.draft.target
      ~draft_revision:view.draft.rev ?title ()
  in
  (match publish ~title:"Mine" () with
   | Store.Publication_moved { latest } ->
     Alcotest.(check int) "names their revision" theirs latest
   | Store.Published { publication; _ } ->
     Alcotest.failf "said published while the title is %S" publication.title
   | _ -> Alcotest.fail "expected Publication_moved");
  (* Without a title the draft takes their revision, and then mine publishes. *)
  (match publish () with
   | Store.Published { publication; draft; _ } ->
     Alcotest.(check int) "no new revision" theirs publication.revision;
     Alcotest.(check int) "draft base" theirs draft.base_publication
   | _ -> Alcotest.fail "expected Published at their revision");
  (match publish ~title:"Mine" () with
   | Store.Published { publication; already_current = false; _ } ->
     Alcotest.(check int) "next revision" (theirs + 1) publication.revision;
     Alcotest.(check string) "my title" "Mine" publication.title
   | _ -> Alcotest.fail "expected my title published");
  (* A call that names a title and is left uncertain still recovers when the
     same call is sent again. *)
  (match
     Store.For_testing.publish_with_draft_append_hook
       ~after_publish:(fun () -> Error "simulated crash")
       ~base_path ~actor:"alice" ~target:view.draft.target
       ~draft_revision:view.draft.rev ~title:"Mine again" ()
   with
   | Store.Base_uncertain { publication } ->
     Alcotest.(check int) "landed revision" (theirs + 2) publication
   | _ -> Alcotest.fail "expected Base_uncertain");
  match publish ~title:"Mine again" () with
  | Store.Published { publication; draft; already_current = false } ->
    Alcotest.(check int) "recovered, not published twice" (theirs + 2) publication.revision;
    Alcotest.(check int) "draft base recorded" (theirs + 2) draft.base_publication
  | _ -> Alcotest.fail "expected recovery of the named title"

let test_publish_preserves_untouched_bare_urls () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let url_blocks =
    [ "See https://github.com/o/r/pulls?q=is%3Apr&sort=updated and https://example.com/_next/static/app.js"
    ; "Wiki https://en.wikipedia.org/wiki/Foo_(bar)_ plus https://x.com/a?b=$ref[0] and done https://x.com/yay!"
    ; "Also www.example.com/?a=1&b=2"
    ; "- https://claude.ai/_x/__init__.py"
    ]
  in
  let original_content = String.concat "\n\n" ("# Release Notes" :: url_blocks) in
  let art, rev =
    publish_doc ~base_path ~format:"markdown" ~content:original_content
  in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  Alcotest.(check string) "open_draft preserves bare URLs verbatim" original_content view.content;
  let heading_block =
    match view.blocks with
    | b1 :: _ :: _ :: _ :: _ :: [] -> b1
    | blocks ->
      Alcotest.failf "expected 5 blocks, got %d" (List.length blocks)
  in
  let updated_heading =
    Draft_block.heading ~level:Draft_block.H1 ~text:[ Draft_block.Text "Updated Release Notes" ]
    |> Result.map_error Draft_block.body_error_to_string
    |> require
  in
  (match Store.save ~base_path ~actor:"alice"
           { Draft.target = view.draft.target
           ; expected = 0
           ; request = Draft_block.Draft_request_id.fresh ()
           ; ops = [ Draft.Update { id = heading_block.id; body = updated_heading } ]
           ; answering = None
           } with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected heading update to save at rev 1");
  let pub_rev =
    match Store.publish ~base_path ~actor:"alice" ~target:view.draft.target ~draft_revision:1 () with
    | Store.Published { publication; already_current = false; _ } ->
      Alcotest.(check int) "published revision 2" 2 publication.revision;
      publication.revision
    | _ -> Alcotest.fail "expected publish to create revision 2"
  in
  let _, _, published_content =
    match Artifacts.read ~base_path ~id:art.id ~revision:(Some pub_rev) with
    | Ok triple -> triple
    | Error err -> Alcotest.fail (Artifacts.error_message err)
  in
  let expected_content =
    String.concat "\n\n" ("# Updated Release Notes" :: url_blocks)
  in
  Alcotest.(check string)
    "untouched bare URL blocks preserved verbatim after publish"
    expected_content
    published_content

let minimal_gif_bytes =
  "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"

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

let contains_substr ~sub s =
  let n = String.length sub in
  let m = String.length s in
  if n = 0 then true
  else
    let rec loop i =
      if i + n > m then false
      else if String.sub s i n = sub then true
      else loop (i + 1)
    in
    loop 0

let test_hwpx_inline_text () =
  let project ?prefix ?suffix text =
    let spans = Draft_block.parse_inline ~is_keeper:(fun _ -> true) text in
    Masc.Draft_hwpx_inline.encode ?prefix ?suffix (Draft_block.inline_to_string spans)
  in
  let runs json =
    let open Yojson.Safe.Util in
    let links = json |> member "links" in
    json |> member "runs" |> to_list |> List.map (fun node ->
      ( node |> member "text" |> to_string
      , node |> member "bold" |> to_bool
      , node |> member "italic" |> to_bool
      , Option.map (fun i -> links |> index i |> to_string)
          (node |> member "link" |> to_int_option) ))
  in
  let open Alcotest in
  let check_runs label expected json =
    let actual = runs json in
    check int (label ^ " run count") (List.length expected) (List.length actual);
    List.iter2 (fun (s, b, i, h) (text, bold, italic, href) ->
        check string (label ^ " text") s text;
        check bool (label ^ " bold") b bold;
        check bool (label ^ " italic") i italic;
        check (option string) (label ^ " href") h href) expected actual
  in
  let target = "https://example.org:8443/report?q=a&b=b#part" in
  check_runs "nested link"
    [ "[x] ", false, false, None
    ; "서울 ", true, false, None
    ; "하나", true, true, None
    ; " ", false, false, None
    ; "관련 ", false, false, Some target
    ; "자료", true, false, Some target
    ; " (a*b*.pdf)", false, false, None ]
    (project ~prefix:"[x] " ~suffix:" (a*b*.pdf)"
       ("**서울 *하나*** [관련 **자료**](" ^ target ^ ")"));
  check_runs "across mention boundaries"
    [ "@keeper", true, false, None; " 😊 ", false, false, None; "다음", false, true, None ]
    (project "**@keeper** 😊 *다음*");
  List.iter (fun (source, expected) ->
      check string "literal content" expected (project source |> Yojson.Safe.Util.to_string))
    [ "2 * 3", "2 * 3"
    ; "닫히지 않은 **강조", "닫히지 않은 **강조"
    ; {|\*문자\*|}, "*문자*"
    ; "`[링크](https://example.org) **그대로**`", "[링크](https://example.org) **그대로**"
    ; "  공백  ", "  공백  "
    ; "A&#1;B", "A&#1;B"
    ; "$**a**$", "$**a**$" ];
  List.iter (fun dest ->
      let source = "[문서](" ^ dest ^ ")" in
      check string "not an active web link" source (project source |> Yojson.Safe.Util.to_string))
    [ "file:///example"; "/relative"; "javascript:void(0)"; "https://guest@example.org/x"
    ; "https://example.org:99999"; "https://example.org/with\u{a0}space" ];
  let outer = "https://outer.example/" in
  check_runs "unsupported numeric character reference"
    [ "A&#1;B", true, false, None ] (project "**A&#1;B**");
  let label = project ("[설명 <https://inner.example/>](" ^ outer ^ ")") in
  check string "the entire label belongs to the outer link" "설명 https://inner.example/"
    (String.concat "" (List.map (fun (s, _, _, _) -> s) (runs label)));
  List.iter (fun (_, _, _, href) ->
      check (option string) "the inner URL does not take over" (Some outer) href)
    (runs label);
  let many = String.concat " " (List.init 500 (fun _ -> "*a*")) in
  let long_url = "https://example.org/" ^ String.make 4096 'a' in
  let mixed = project ("[" ^ many ^ "](" ^ long_url ^ ")") in
  check (list string) "a mixed label sends the address once" [ long_url ]
    Yojson.Safe.Util.(mixed |> member "links" |> to_list |> List.map to_string);
  (* The suffix and the escaped colon add eight UTF-16 units. *)
  let prefix = "https://example.org/" in
  let max_url = prefix ^ String.make (0xffff - 8 - String.length prefix) 'a' in
  check_runs "largest field" [ "x", false, false, Some max_url ]
    (project ("[x](" ^ max_url ^ ")"));
  let too_long = "[x](" ^ max_url ^ "a)" in
  check string "oversize targets stay literal" too_long
    (project too_long |> Yojson.Safe.Util.to_string)

let test_export_prechecks_media_and_ledger () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let att_store = Attachment_store.create ~base_path in
  let put_durable ~declared_mime ~filename ~bytes =
    match
      Attachment_store.put att_store
        ~declared_mime ~filename
        ~origin:Attachment_store.User_upload
        ~created_by:"alice"
        ~retention:Attachment_store.Durable
        ~bytes
    with
    | Ok meta -> meta
    | Error err -> Alcotest.fail (Attachment_store.put_error_to_string err)
  in
  let png_meta =
    put_durable ~declared_mime:"image/png" ~filename:"chart.png" ~bytes:minimal_png_bytes
  in
  let gif_meta =
    put_durable ~declared_mime:"image/gif" ~filename:"anim.gif" ~bytes:minimal_gif_bytes
  in
  let pdf_meta =
    put_durable ~declared_mime:"application/pdf" ~filename:"spec.pdf" ~bytes:minimal_pdf_bytes
  in
  let md =
    Printf.sprintf
      "# Quarterly Report\n\n\
       Summary paragraph.\n\n\
       ![Revenue chart](/api/v1/attachments/%s)\n\n\
       ![Source PDF](/api/v1/attachments/%s)\n\n\
       ![youtube](https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42)\n"
      png_meta.id pdf_meta.id
  in
  let art, rev = publish_doc ~base_path ~format:"markdown" ~content:md in
  let view =
    match Store.open_draft ~base_path ~actor:"alice" ~artifact_id:art.id ~revision:rev.revision () with
    | Ok v -> v
    | Error err -> Alcotest.fail (Store.open_error_message err)
  in
  let runner_calls = ref 0 in
  let captured_stdin = ref "" in
  let renderer : Masc.Document_renderer.renderer =
    { runtime = Masc.Lane_addon_types.Docker
    ; image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
    ; revision = "1"
    }
  in
  let runner : Masc.Document_renderer.runner =
    { resolve_renderer = (fun () -> Ok renderer)
    ; run =
        (fun ~renderer:_ ~base_path:_ ~op ~stdin ->
          incr runner_calls;
          captured_stdin := stdin;
          match op with
          | Masc.Document_renderer.Export Export_format.Docx ->
            let manifest =
              Printf.sprintf
                {|{"format":"docx","filename":"export.docx","bytes":%d}|}
                (String.length minimal_docx_bytes)
            in
            let tar =
              Masc.Document_renderer_tar.create_tar
                [ "manifest.json", manifest; "export.docx", minimal_docx_bytes ]
              |> require
            in
            Masc.Document_renderer.Reply_tar { stdout = tar; stderr = "" }
          | Masc.Document_renderer.Render _
          | Masc.Document_renderer.Page _
          | Masc.Document_renderer.Pdf _
          | Masc.Document_renderer.Export
              ( Export_format.Pptx
              | Export_format.Pdf
              | Export_format.Xlsx
              | Export_format.Hwpx
              | Export_format.Hwp )
          | Masc.Document_renderer.Export_page _
          | Masc.Document_renderer.Look _
          | Masc.Document_renderer.Workbook_losses ->
            Masc.Document_renderer.Reply_unavailable
              (Masc.Document_renderer.Output_invalid "unexpected op"))
    ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
    }
  in
  (* 1. Xlsx with zero Table blocks fails BEFORE invoking container. *)
  (match
     Store.export_draft ~runner ~base_path ~actor:"alice"
       ~artifact_id:art.id ~format:Export_format.Xlsx ()
   with
   | Store.No_table ->
     Alcotest.(check int) "xlsx pre-check did not call runner" 0 !runner_calls
   | Store.Exported _
   | Store.Unsupported_hwpx_export _
   | Store.Export_invalid _
   | Store.Export_missing
   | Store.Export_generation_changed _
   | Store.Export_refused _
   | Store.Export_unavailable _
   | Store.Export_store_unavailable _ ->
     Alcotest.fail "expected No_table for table-free draft");
  (* 2. Docx export packs relative media/ PNG, non-image caption+filename, YouTube URL,
     persists a Durable attachment, and appends an Exported journal record. *)
  let exported_att_id =
    match
      Store.export_draft ~runner ~base_path ~actor:"alice"
        ~expected_generation:view.draft.target.generation
        ~artifact_id:art.id ~format:Export_format.Docx ()
    with
    | Store.Exported { target; format; draft_revision; attachment; record; exports } ->
      Alcotest.(check bool) "renderer and ledger use the opened generation" true
        (Draft.equal_target view.draft.target target);
      Alcotest.(check bool) "format docx" true (format = Export_format.Docx);
      Alcotest.(check int) "draft revision 0" 0 draft_revision;
      Alcotest.(check string) "durable retention" "durable"
        (Attachment_store.retention_to_wire_string attachment.retention);
      Alcotest.(check string) "record attachment matches meta"
        attachment.id (Attachment_store.id_of_sha256 record.attachment);
      Alcotest.(check int) "exports list length 1" 1 (List.length exports);
      Alcotest.(check int) "runner invoked once" 1 !runner_calls;
      Alcotest.(check bool) "stdin tar contains relative image path" true
        (contains_substr ~sub:("media/" ^ png_meta.id ^ ".png") !captured_stdin);
      Alcotest.(check bool) "stdin tar renders non-image caption + filename" true
        (contains_substr ~sub:"Source PDF (spec.pdf)" !captured_stdin);
      Alcotest.(check bool) "stdin tar renders YouTube URL" true
        (contains_substr ~sub:"https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s" !captured_stdin);
      attachment.id
    | Store.No_table
    | Store.Unsupported_hwpx_export _
    | Store.Export_invalid _
    | Store.Export_missing
    | Store.Export_generation_changed _
    | Store.Export_refused _
    | Store.Export_unavailable _
    | Store.Export_store_unavailable _ ->
      Alcotest.fail "expected Docx export to succeed"
  in
  (* 3. Full and Delta reads expose the persisted export ledger record. *)
  (match Store.read ~base_path ~artifact_id:art.id () with
   | Ok (Store.Full fv) ->
     Alcotest.(check int) "full read has 1 export" 1 (List.length fv.draft.exports);
     let first = List.hd fv.draft.exports in
     Alcotest.(check string) "persisted export attachment"
       exported_att_id (Attachment_store.id_of_sha256 first.attachment)
   | Ok (Store.Delta _) | Error _ -> Alcotest.fail "expected Full read");
  (match Store.read ~base_path ~artifact_id:art.id ~since:0 () with
   | Ok (Store.Delta dv) ->
     Alcotest.(check int) "delta read has 1 export" 1 (List.length dv.exports)
   | Ok (Store.Full _) | Error _ -> Alcotest.fail "expected Delta read");
  (* 4. HWPX export refuses GIF image cleanly BEFORE invoking container. *)
  let gif_block =
    Draft_block.media ~attachment:gif_meta.sha256 ~caption:[ Draft_block.Text "Animated" ]
    |> Result.map_error Draft_block.body_error_to_string
    |> require
  in
  (match
     Store.save ~base_path ~actor:"alice"
       { Draft.target = view.draft.target
       ; expected = 0
       ; request = Draft_block.Draft_request_id.fresh ()
       ; ops =
           [ Draft.Insert
               { id = Draft_block.Block_id.fresh ()
               ; at = { parent = None; after = None }
               ; body = gif_block
               }
           ]
       ; answering = None
       }
   with
   | Draft.Saved { rev = 1; _ } -> ()
   | _ -> Alcotest.fail "expected GIF media insert at rev 1");
  (match
     Store.export_draft ~runner ~base_path ~actor:"alice"
       ~artifact_id:art.id ~format:Export_format.Hwpx ()
   with
   | Store.Unsupported_hwpx_export { reason } ->
     Alcotest.(check bool) "reason mentions PNG and JPEG" true
       (contains_substr ~sub:"PNG and JPEG" reason);
     Alcotest.(check int) "hwpx pre-check did not call runner" 1 !runner_calls
   | Store.Exported _
   | Store.No_table
   | Store.Export_invalid _
   | Store.Export_missing
   | Store.Export_generation_changed _
   | Store.Export_refused _
   | Store.Export_unavailable _
   | Store.Export_store_unavailable _ ->
     Alcotest.fail "expected Unsupported_hwpx_export for GIF image")

let test_typed_store_unavailable_causes () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir @@ fun base_path ->
  let art, rev =
    publish_doc ~base_path ~format:"markdown" ~content:"# Cause check\n"
  in
  let drafts_path =
    Filename.concat (Common.masc_dir_from_base_path ~base_path) Store.dirname
  in
  Fs_compat.save_file drafts_path "not-a-directory";
  (match Store.read ~base_path ~artifact_id:art.id () with
   | Error (Store.Read_unavailable cause as err) ->
     (match cause with
      | Store.Fs_read fs_err ->
        let expected = Fs_compat.owned_regular_file_read_error_to_string fs_err in
        Alcotest.(check string) "store_unavailable_to_string matches inner Fs_read"
          expected (Store.store_unavailable_to_string cause);
        Alcotest.(check string) "read_error_message matches inner Fs_read"
          expected (Store.read_error_message err)
      | Store.Journal_admission _ | Store.Journal_tx _ | Store.Attachment_read _
      | Store.Journal_undecodable _ | Store.Store_io _ ->
        Alcotest.fail
          ("expected Fs_read inner cause, got: " ^ Store.read_error_message err))
   | Ok _ -> Alcotest.fail "expected Read_unavailable (Fs_read _), got Ok"
   | Error (Store.Read_invalid _ | Store.Read_missing | Store.Read_generation_changed _ as err) ->
     Alcotest.fail
       ("expected Read_unavailable (Fs_read _), got: "
        ^ Store.read_error_message err));
  (match
     Store.open_draft ~base_path ~actor:"op" ~artifact_id:art.id
       ~revision:rev.revision ()
   with
   | Error (Store.Open_unavailable cause) ->
     (match cause with
      | Store.Fs_read _ -> ()
      | Store.Journal_admission _ | Store.Journal_tx _ | Store.Attachment_read _
      | Store.Journal_undecodable _ | Store.Store_io _ ->
        Alcotest.fail
          ("expected Fs_read inner cause, got: "
           ^ Store.store_unavailable_to_string cause))
   | Ok _ -> Alcotest.fail "expected Open_unavailable (Fs_read _), got Ok"
   | Error
       ((Store.Open_invalid _
        | Store.Html_publication
        | Store.Open_publication_moved _
        | Store.Unsupported_markdown _
        | Store.Open_parse_error _
        | Store.Open_artifact_error _
        | Store.Open_commit_uncertain) as err) ->
     Alcotest.fail
       ("expected Open_unavailable (Fs_read _), got: "
        ^ Store.open_error_message err));
  let target = { Draft.artifact_id = art.id; generation = Random_id.uuid_v7 () } in
  match Store.publish ~base_path ~actor:"op" ~target ~draft_revision:0 () with
  | Store.Publish_unavailable cause ->
    (match cause with
     | Store.Fs_read _ -> ()
     | Store.Journal_admission _ | Store.Journal_tx _ | Store.Attachment_read _
     | Store.Journal_undecodable _ | Store.Store_io _ ->
       Alcotest.fail
         ("expected Fs_read inner cause, got: "
          ^ Store.store_unavailable_to_string cause))
  | Store.Published _
  | Store.Publication_moved _
  | Store.Base_uncertain _
  | Store.Publish_invalid _
  | Store.Publish_missing
  | Store.Publish_generation_changed _
  | Store.Publish_artifact_error _ ->
    Alcotest.fail "expected Publish_unavailable (Fs_read _)"

let () =
  Alcotest.run "artifact_drafts"
    [ "open", [ Alcotest.test_case "html, unsupported markdown & stale revision rejected" `Quick test_open_restrictions ]
    ; "merge",
      [ Alcotest.test_case "3-way merge, partial conflict & idempotency" `Quick test_concurrent_merge_partial_conflict_and_idempotency
      ; Alcotest.test_case "stale move conflicts with Changed_meanwhile" `Quick test_stale_move_conflict
      ]
    ; "structure_media_discussion",
      [ Alcotest.test_case "structure, delta, attachment promotion, discussion" `Quick test_structure_delta_attachments_and_discussion ]
    ; "publish_preflight",
      [ Alcotest.test_case "publish, base_uncertain recovery & preflight v2 refusal" `Quick test_publish_base_uncertain_recovery_and_preflight
      ; Alcotest.test_case "publish again compares the named metadata" `Quick test_publish_again_compares_the_named_metadata
      ; Alcotest.test_case "publish does not drop the named title" `Quick test_publish_does_not_drop_the_named_title
      ; Alcotest.test_case "publish preserves untouched bare URLs verbatim" `Quick test_publish_preserves_untouched_bare_urls
      ]
    ; "export",
      [ Alcotest.test_case "HWPX inline text, mentions and links" `Quick test_hwpx_inline_text
      ; Alcotest.test_case "export pre-checks, media packaging & JSONL ledger" `Quick test_export_prechecks_media_and_ledger ]
    ; "typed_errors",
      [ Alcotest.test_case "store_unavailable preserves inner Fs_read cause" `Quick
          test_typed_store_unavailable_causes
      ]
    ]
