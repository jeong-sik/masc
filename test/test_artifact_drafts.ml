module Draft = Masc.Artifact_draft
module Store = Masc.Artifact_draft_store
module Discussion = Masc.Artifact_discussion
module Artifacts = Masc.Published_artifact_store
module Artifact = Masc.Published_artifact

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
  let base = Filename.temp_file "artifact_drafts_v3_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f (Unix.realpath base))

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
  let att_id = Draft_block.Attachment_id.of_string meta.id |> require in
  let media_body =
    Draft_block.media ~attachment:att_id ~caption:[ Draft_block.Text "Chart" ]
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
  (match Attachment_store.get_meta att_store ~id:meta.id with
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
  match Attachment_store.get_meta att_store ~id:meta2.id with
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
  (* Retrying publish recovers idempotently without creating revision 3 *)
  (match Store.publish ~base_path ~actor:"alice" ~target:view.draft.target ~draft_revision:1 () with
   | Store.Published { publication; draft; already_current = false } ->
     Alcotest.(check int) "still publication rev 2" 2 publication.revision;
     Alcotest.(check int) "draft base_publication updated" 2 draft.base_publication
   | _ -> Alcotest.fail "expected idempotent recovery to publication rev 2");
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
      ; Alcotest.test_case "publish preserves untouched bare URLs verbatim" `Quick test_publish_preserves_untouched_bare_urls
      ]
    ]
