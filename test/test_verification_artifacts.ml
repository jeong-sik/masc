open Test_verification_fixture

module V = Masc.Verification

module VS = Workspace_verification_store
module W = Workspace_core

module CA = Masc.Completion_authority_agent

let test_keeper_task_projection_never_exposes_snapshot_or_verdict_action () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:None);
    ignore
      (Masc_test_deps.add_task
         config
         ~title:"Produce one verifiable artifact"
         ~priority:1
         ~description:"");
    let artifact_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "artifact-task-001.txt" in
    Fs_compat.save_file artifact_path "full-cycle-evidence";
    let request_id = "vrf-task-list-projection" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    let backlog = W.read_backlog config in
    let tasks =
      List.map
        (fun (task : Masc_domain.task) ->
           { task with
             task_status =
               Masc_domain.AwaitingVerification
                 { assignee = "omega"
                 ; started_at = "2026-07-27T23:59:00Z"
                 ; submitted_at = "2026-07-28T00:00:00Z"
                 ; verification_id = request_id
                 }
           })
        backlog.tasks
    in
    W.write_backlog config { backlog with tasks };
    let projection = W.list_tasks config in
    Alcotest.(check bool)
      "row identifies the completion-authority wait"
      true
      (String_util.contains_substring projection
         "awaiting_completion_authority task_id=task-001");
    Alcotest.(check bool)
      "keeper row does not choose a verdict action"
      false
      (String_util.contains_substring projection "ACTION:");
    (match
       W.claim_task_r config ~agent_name:"omega" ~task_id:"task-001" ()
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "producer must not claim its pending obligation");
    (match
       W.claim_task_r config ~agent_name:"keeper-verifier-agent" ~task_id:"task-001" ()
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "no Keeper may claim a pending obligation");
    (match
       W.claim_task_r config ~agent_name:"keeper-alpha-agent" ~task_id:"task-001" ()
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "another Keeper claimed the pending obligation");
    Alcotest.(check bool)
      "task projection contains no evidence bytes"
      false
      (String_util.contains_substring projection "full-cycle-evidence");
    Alcotest.(check bool)
      "task projection keeps request metadata"
      true
      (String_util.contains_substring projection request_id);
    Alcotest.(check bool)
      "task projection has no assigned verifier"
      false
      (String_util.contains_substring projection "assigned_verifier=");
    Alcotest.(check bool)
      "task projection has no verdict action"
      false
      (String_util.contains_substring projection "ACTION:"))

(* The store resolves an artifact reference against the producer's sandbox
   root and nowhere else.

   It used to guess further: on a miss it enumerated [<root>/repos/*] and read
   the file when exactly one entry held it. A keeper puts its checkouts where
   it likes — [Keeper_playground_checkouts] exists because three scans each
   hardcoded [repos/] and disagreed — so that guess missed every top-level
   checkout, and where a keeper holds one repository several times the file
   sits in several of them with different content. Reading a file the
   submitter did not name hands the judge content without its provenance.

   The miss is now typed and travels to the judge, which holds Read/Grep on
   this root and a root_layout naming every checkout under it. *)
(* The injected artifact read: where the producer's sandbox keeps the file,
   the snapshot records what the reader answered -- the whole text on Ok, the
   typed reason on Error -- instead of reading the host bundle the store can
   reach (#33745). *)
let test_injected_artifact_read_answers_the_snapshot () =
  with_eio_temp_dir (fun base_path ->
      let content = "captured-by-backend" in
      let bytes = String.length content in
      let large = String.make (VS.verification_evidence_max_bytes + 1) 'z' in
      let artifact_read =
        Some
          (fun ~worker ~relative ->
             if
               String.equal worker "endpoint-worker"
               && String.equal relative "evidence.txt"
             then
               Ok (VS.Text_payload { content; bytes })
             else if String.equal relative "large.txt" then
               Ok (VS.Text_payload { content = large; bytes = String.length large })
             else if String.equal relative "incomplete.txt" then
               Ok (VS.Text_payload { content; bytes = bytes + 1 })
             else Error (VS.Evidence_read_error "backend: not found"))
      in
      let json =
        captured_evidence_json
          ?artifact_read
          ~base_path
          ~worker:"endpoint-worker"
          [ "artifact:evidence.txt"; "artifact:missing.txt"; "artifact:incomplete.txt"
          ; "artifact:large.txt" ]
      in
      let open Yojson.Safe.Util in
      let items = json |> to_list in
      let kind_of item = item |> member "kind" |> to_string in
      Alcotest.(check string) "the reader's artifact is recorded"
        "artifact" (kind_of (List.nth items 0));
      Alcotest.(check string) "with the reader's content"
        "captured-by-backend"
        (List.nth items 0 |> member "content" |> to_string);
      Alcotest.(check string) "the reader's failure is typed"
        "artifact_unreadable" (kind_of (List.nth items 1));
      Alcotest.(check string) "carrying the reader's reason code"
        "read_error"
        (List.nth items 1 |> member "reason" |> member "code" |> to_string);
      Alcotest.(check string) "an incomplete capture cannot supply a text identity"
        "artifact_unreadable" (kind_of (List.nth items 2));
      let request_id = "vrf-mixed-text" in
      (match V.create_request ~base_path ~request_id ~task_id:"task-001" ~worker:"endpoint-worker"
               ~output:(`Assoc ["submitted_evidence", json]) ~criteria:["compare both files"] () with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      let receipt =
        match VS.submission_receipt ~base_path ~request_id ~task_id:"task-001"
                ~worker:"endpoint-worker" with
        | Ok receipt -> receipt
        | Error err -> Alcotest.fail (VS.evidence_access_failure_to_string ~request_id err) in
      (match receipt |> member "text_files" |> to_list with
       | [inline; stored] ->
         Alcotest.(check string) "inline digest identifies the text"
           (Agent_core_sha256.hex content) (inline |> member "content_sha256" |> to_string);
         Alcotest.(check bool) "inline text names no blob" true (member "sha256" inline = `Null);
         let address = stored |> member "sha256" |> to_string in
         Alcotest.(check string) "stored text content address" (Agent_core_sha256.hex large) address;
         Alcotest.(check bool) "receipt omits the large body" true (member "content" stored = `Null)
       | _ -> Alcotest.fail "unreadable files must stay out of the captured text list");
      (* An older request may already contain the inconsistent count. Both
         its submission receipt and its operator read must reject it. *)
      let fields = to_assoc (List.hd items) in
      let invalid = `Assoc (("bytes", `Int (bytes + 1)) :: List.remove_assoc "bytes" fields) in
      let request_id = "vrf-missing-byte" in
      (match V.create_request ~base_path ~request_id ~task_id:"task-001" ~worker:"omega"
               ~output:(`Assoc ["submitted_evidence", `List [invalid]])
               ~criteria:["check the file"] () with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      match VS.submission_receipt ~base_path ~request_id ~task_id:"task-001" ~worker:"omega",
            inspect_evidence ~base_path ~request_id () with
      | Error (VS.Evidence_snapshot_invalid _),
        VS.Evidence_unavailable {reason = VS.Evidence_snapshot_invalid _; _} -> ()
      | (Ok _ | Error _), (VS.Evidence_available _ | VS.Evidence_unavailable _) ->
        Alcotest.fail "a short text was accepted as a complete submitted file")

(* An injected reader answers under the same text line the direct read
   holds: bytes that are not valid UTF-8 are typed invalid_utf8, a codepoint
   cut in the middle included. *)
let test_an_injected_reader_answers_under_the_text_line () =
  with_temp_dir (fun base_path ->
      let artifact_read =
        Some
          (fun ~worker ~relative ->
             ignore worker;
             if String.equal relative "logo.png" then
               (* a reader that hands non-text bytes to the text payload
                  still meets the store's own line *)
               Ok
                 ((VS.Text_payload { content = "\xff\xd8\xff\xe0garbage"; bytes = 12 })
                   : VS.artifact_payload)
             else if String.equal relative "cut.txt" then
               Ok
                 ((VS.Text_payload { content = "abc\xe2\x82"; bytes = 5 })
                   : VS.artifact_payload)
             else Error (VS.Evidence_read_error "backend: not found"))
      in
      let json =
        captured_evidence_json
          ?artifact_read
          ~base_path
          ~worker:"endpoint-worker"
          [ "artifact:logo.png"; "artifact:cut.txt" ]
      in
      let open Yojson.Safe.Util in
      let items = json |> to_list in
      Alcotest.(check string) "binary bytes are refused, typed"
        "artifact_unreadable"
        (List.nth items 0 |> member "kind" |> to_string);
      Alcotest.(check string) "with the text-line reason"
        "invalid_utf8"
        (List.nth items 0 |> member "reason" |> member "code" |> to_string);
      Alcotest.(check string) "a codepoint cut in the middle is refused too"
        "artifact_unreadable"
        (List.nth items 1 |> member "kind" |> to_string);
      Alcotest.(check string) "with the text-line reason"
        "invalid_utf8"
        (List.nth items 1 |> member "reason" |> member "code" |> to_string))

(* A reader that stopped at the text ceiling answers Too_large. The record
   keeps the ceiling and the size it could name, and reads back the same. *)
let test_an_injected_reader_answers_too_large () =
  with_temp_dir (fun base_path ->
      let artifact_read =
        Some
          (fun ~worker:_ ~relative:_ ->
             Error ((VS.Too_large { cap = 100; at_least = 101 }) : VS.evidence_read_failure))
      in
      let json =
        captured_evidence_json
          ?artifact_read
          ~base_path
          ~worker:"endpoint-worker"
          [ "artifact:huge.log" ]
      in
      match json with
      | `List [ item ] ->
        (match VS.submitted_evidence_item_of_yojson item with
         | Ok
             (VS.Evidence_artifact_unreadable
                { reference; reason = VS.Too_large { cap; at_least } }) ->
           Alcotest.(check string) "the reference stays" "artifact:huge.log" reference;
           Alcotest.(check int) "the ceiling is kept" 100 cap;
           Alcotest.(check int) "the size is kept" 101 at_least
         | Ok _ -> Alcotest.fail "an over-ceiling text must be unreadable"
         | Error detail -> Alcotest.fail detail)
      | _ -> Alcotest.fail "snapshot must hold one item")

(* Endpoint-owned trees (microvm, remote-ssh) read through the backend;
   a shared-mount (Docker) tree keeps the store's direct host read. The
   returned closure is not called here -- the routing is the unit. *)
let test_reader_routes_by_where_the_tree_lives () =
  with_temp_dir (fun base_path ->
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:None);
      (* The profile is set on the meta this case hands over, not written into
         the keeper TOML for [read_effective_meta] to overlay. Read that way,
         a microvm profile makes the store resolve a host microvm backend
         first, and a Linux runner with no microvm runtime answers
         [microvm_backend_unresolved] -- so the case failed before it reached
         the routing it is named after (#33849).

         [evidence_artifact_reader] routes on [meta.sandbox_profile] alone,
         through [tree_location_of_profile]. Owning that one field is what the
         case is entitled to; where a TOML-owned field comes from is
         [test_keeper_effective_meta_overlay]'s subject, and host capability
         resolution is the sandbox backend's. *)
      let route sandbox_profile =
        ensure_keeper_meta config "route-worker";
        match Masc.Keeper_meta_store.read_meta config "route-worker" with
        | Ok (Some meta) ->
            Option.is_some
              (Masc.Keeper_tool_task_runtime.evidence_artifact_reader
                 ~config
                 ~meta:{ meta with sandbox_profile }
                 ())
        | Ok None -> Alcotest.fail "meta did not load (none)"
        | Error detail -> Alcotest.failf "meta did not load: %s" detail
      in
      (* All three arms of the profile variant, so adding a fourth has to
         decide its side here. Remote_ssh routes to [Endpoint_owned] like
         Micro_vm and was the arm neither assertion reached. *)
      Alcotest.(check bool) "microvm reads through the backend" true
        (route Masc.Keeper_types_profile.Micro_vm);
      Alcotest.(check bool) "remote ssh reads through the backend too" true
        (route Masc.Keeper_types_profile.Remote_ssh);
      Alcotest.(check bool) "docker keeps the direct host read" false
        (route Masc.Keeper_types_profile.Docker))

(* The submit boundary reads a microvm producer's artifact where that
   producer's sandbox keeps it, not from the operator-side bookkeeping
   bundle. The bundle copy is left stale on purpose: it is the decoy that
   made every Endpoint_owned artifact read back as the wrong bytes (the
   9/9 Evidence_artifact_unreadable(read_error) class on task-1386's
   completion submits). Uses only the existing API -- the reader wiring
   inside prepare_submit_request is what is under test. Without a live
   guest the backend answers a typed unreadable, so the invariant a unit
   test can hold is the one the incident demands: the bundle's bytes are
   never presented as the producer's artifact. *)
let test_submit_snapshot_reads_microvm_artifacts_where_the_producer_keeps_them
    () =
  with_eio_temp_dir (fun base_path ->
      let bundle_artifact =
        Filename.concat base_path ".masc/playground/omega/evidence.txt"
      in
      let producer_artifact =
        Filename.concat base_path ".masc/playground/microvm/omega/evidence.txt"
      in
      Fs_compat.mkdir_p (Filename.dirname bundle_artifact);
      Fs_compat.mkdir_p (Filename.dirname producer_artifact);
      Fs_compat.save_file bundle_artifact "bundle decoy\n";
      Fs_compat.save_file producer_artifact "producer content\n";
      let request_id = "vrf-microvm-submit-snapshot" in
      ignore
        (create_protocol_evidence_request
           ~sandbox_profile:"microvm"
           ~base_path
           ~request_id
           ~evidence_refs:[ "artifact:evidence.txt"; "note:producer summary" ]);
      match inspect_evidence ~base_path ~request_id () with
      | VS.Evidence_available
          { items = VS.Evidence_artifact { content; _ } :: _; _ } ->
        Alcotest.failf
          "the submit snapshot presented bundle bytes as the producer's artifact: %s"
          content
      | VS.Evidence_available
          { items =
              VS.Evidence_artifact_unreadable { reference; _ }
              :: VS.Evidence_note "producer summary"
              :: []
          ; _
          } ->
        Alcotest.(check string)
          "the producer's artifact is answered by the backend path, never by the bundle"
          "artifact:evidence.txt"
          reference
      | _ -> Alcotest.fail "expected completion-authority evidence projection")

(* #38583: a producer whose keeper TOML is refused has no known tree
   location, so the host bundle is not its artifact. The artifact submit is
   refused and records nothing; a note-only submit reads no artifact and
   still lands. *)
let test_submit_with_unreadable_producer_meta_refuses_artifacts () =
  with_eio_temp_dir (fun base_path ->
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:None);
      ensure_keeper_meta config "omega";
      let bundle_artifact =
        Filename.concat base_path ".masc/playground/omega/evidence.txt"
      in
      Fs_compat.mkdir_p (Filename.dirname bundle_artifact);
      Fs_compat.save_file bundle_artifact "bundle decoy\n";
      let toml_path =
        Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "omega"
      in
      Fs_compat.mkdir_p (Filename.dirname toml_path);
      Fs_compat.save_file toml_path "[keeper\nsandbox_profile = \"microvm\"\n";
      ignore
        (Masc_test_deps.add_task config ~title:"Produce evidence" ~priority:1 ~description:"");
      let task =
        match (W.read_backlog config).tasks with
        | [ task ] -> task
        | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)
      in
      let submit ~request_id evidence_refs =
        submit_request ~config ~task ~assignee:"omega" ~verification_id:request_id evidence_refs
      in
      (match submit ~request_id:"vrf-meta-unreadable"
               [ "artifact:evidence.txt"; "note:producer summary" ] with
       | Ok () ->
         Alcotest.fail "an artifact submit passed with the producer meta unreadable"
       | Error _ -> ());
      (match inspect_evidence ~base_path ~request_id:"vrf-meta-unreadable" () with
       | VS.Evidence_unavailable { reason = VS.Request_not_found; _ } -> ()
       | VS.Evidence_available { items = VS.Evidence_artifact { content; _ } :: _; _ } ->
         Alcotest.failf "the refused submit still recorded host bytes: %s" content
       | _ -> Alcotest.fail "the refused submit left a request record");
      match submit ~request_id:"vrf-meta-unreadable-note" [ "note:producer summary" ] with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "a note-only submit was refused: %s" detail)

(* A binary payload is adopted, not refused -- the
   snapshot keeps the hash, size and format, and files the bytes as the
   evidence body when the caller names the request. *)
let large_binary_format_fixtures () =
  let pcm = String.make (2 * 1024 * 1024) '\000' in
  let le32 value = let b = Bytes.create 4 in Bytes.set_int32_le b 0 (Int32.of_int value); Bytes.to_string b in
  let wav = "RIFF" ^ le32 (36 + String.length pcm) ^ "WAVEfmt " ^ le32 16
    ^ "\001\000\001\000" ^ le32 44100 ^ le32 88200 ^ "\002\000\016\000data"
    ^ le32 (String.length pcm) ^ pcm in
  let tiny_gif = Base64.decode_exn "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" in
  let comments = String.concat "" (List.init 8192 (fun _ -> "\033\254\255" ^ String.make 255 'x' ^ "\000")) in
  let gif = String.sub tiny_gif 0 (String.length tiny_gif - 1) ^ comments ^ ";" in
  let contents = String.concat "" (List.init 8192 (fun _ -> "%" ^ String.make 255 'x' ^ "\n")) in
  let objects = ["<< /Type /Catalog /Pages 2 0 R >>";
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>";
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>";
    Printf.sprintf "<< /Length %d >>\nstream\n%sendstream" (String.length contents) contents] in
  let pdf = Buffer.create (String.length contents + 1024) in
  Buffer.add_string pdf "%PDF-1.7\n";
  let offsets = List.mapi (fun index body -> let offset = Buffer.length pdf in
    Buffer.add_string pdf (Printf.sprintf "%d 0 obj\n%s\nendobj\n" (index + 1) body); offset) objects in
  let xref = Buffer.length pdf in
  Buffer.add_string pdf "xref\n0 5\n0000000000 65535 f \n";
  List.iter (fun offset -> Buffer.add_string pdf (Printf.sprintf "%010d 00000 n \n" offset)) offsets;
  Buffer.add_string pdf (Printf.sprintf "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" xref);
  ["wav", wav; "pdf", Buffer.contents pdf; "gif", gif]

let test_complete_large_binary_snapshots () =
  with_temp_dir (fun base_path ->
    let config = Workspace_core.default_config base_path in
    let worker = "large-binary-owner" in
    write_keeper_profile ~base_path ~keeper_name:worker ~sandbox_profile:"docker";
    ensure_producer_playground config worker;
    let root = VS.producer_host_root
        ~base_path ~producer:worker in
    List.iteri (fun index (extension, bytes) ->
      let name = "complete." ^ extension in
      let source = Filename.concat root name in
      Fs_compat.save_file source bytes;
      let snapshot = captured_evidence_json
          ~request_id:("large-" ^ string_of_int index) ~base_path ~worker
          ["artifact:" ^ name] in
      let open Yojson.Safe.Util in
      let item = List.hd (to_list snapshot) in
      Alcotest.(check string) "binary retained" "artifact_binary" (item |> member "kind" |> to_string);
      Alcotest.(check int) "full size" (String.length bytes) (item |> member "bytes" |> to_int);
      Alcotest.(check string) "full SHA" (Agent_core_sha256.hex bytes)
        (item |> member "sha256" |> to_string);
      let body = Filename.concat (Common.masc_dir_from_base_path ~base_path)
          (item |> member "body" |> to_string) in
      Fs_compat.save_file source "changed";
      Unix.unlink source;
      Alcotest.(check string) "immutable full snapshot" bytes (Fs_compat.load_file body))
      (large_binary_format_fixtures ()))

let test_a_binary_payload_is_adopted_and_filed () =
  with_temp_dir (fun base_path ->
      let png_bytes = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" in
      let artifact_read =
        Some
          (fun ~worker ~relative ->
             ignore worker;
             if String.equal relative "shot.png" then
               Ok
                 (VS.Binary_payload
                    { data = png_bytes
                    ; bytes = String.length png_bytes
                    ; sha256 = Agent_core_sha256.digest_string png_bytes
                    ; format = Option.get (VS.binary_format_of_string "png")
                    })
             else Error (VS.Evidence_read_error "backend: not found"))
      in
      let filed =
        captured_evidence_json
          ?artifact_read
          ~request_id:"vrf-binary-test"
          ~base_path
          ~worker:"endpoint-worker"
          [ "artifact:shot.png" ]
      in
      let open Yojson.Safe.Util in
      let item = List.nth (filed |> to_list) 0 in
      Alcotest.(check string) "adopted as a binary artifact"
        "artifact_binary" (item |> member "kind" |> to_string);
      Alcotest.(check int) "with its byte count"
        (String.length png_bytes) (item |> member "bytes" |> to_int);
      Alcotest.(check string) "with its format" "png"
        (item |> member "format" |> to_string);
      let body_path = item |> member "body" |> to_string in
      Alcotest.(check string) "the body is filed under the request"
        "evidence/vrf-binary-test/0.bin" body_path;
      let masc_dir = Common.masc_dir_from_base_path ~base_path in
      let filed_bytes = Fs_compat.load_file (Filename.concat masc_dir body_path) in
      Alcotest.(check string) "the filed bytes are the read bytes" png_bytes filed_bytes;
      let unfiled =
        captured_evidence_json
          ?artifact_read
          ~base_path
          ~worker:"endpoint-worker"
          [ "artifact:shot.png" ]
      in
      let open Yojson.Safe.Util in
      let bare = List.nth (unfiled |> to_list) 0 in
      Alcotest.(check bool) "without a request id there is no body field"
        false (bare |> member "body" != `Null))

(* The judge reads a filed binary body back as base64, and
   only an image format counts as an attached image. A body that was never
   filed is an error, not a guess. *)
let test_a_filed_binary_body_reads_back_and_only_images_attach () =
  with_temp_dir (fun base_path ->
      let png_bytes = "\x89PNG\r\n\x1a\n" in
      let body =
        VS.persist_binary_body
          ~base_path ~request_id:"vrf-readback" ~index:0 png_bytes
      in
      let image_item =
        VS.Evidence_artifact_binary
          { reference = "artifact:shot.png"
          ; bytes = String.length png_bytes
          ; sha256 = Agent_core_sha256.digest_string png_bytes
          ; format = Option.get (VS.binary_format_of_string "png")
          ; body
          }
      in
      (match VS.read_binary_body_base64 ~base_path image_item with
       | Ok encoded ->
         Alcotest.(check string)
           "the body reads back as base64"
           (Base64.encode_string png_bytes) encoded
       | Error VS.Not_binary -> Alcotest.fail "a filed image is a binary item"
       | Error VS.Body_not_filed -> Alcotest.fail "the body was filed"
       | Error (VS.Body_unreadable reason) ->
         Alcotest.failf "the filed body was unreadable: %s" reason
       | Error (VS.Body_identity_mismatch _) -> Alcotest.fail "the filed bytes match the snapshot"
       | Error (VS.Over_delivery_ceiling { bytes; ceiling }) ->
         Alcotest.failf "%d bytes is not over the %d ceiling" bytes ceiling);
      (match
         VS.read_binary_body_base64 ~base_path
           (VS.Evidence_artifact_binary
              { reference = "artifact:gone.bin"
              ; bytes = 1
              ; sha256 = Agent_core_sha256.digest_string "x"
              ; format = VS.binary_format_of_word "bin"
              ; body = None
              })
       with
       | Ok _ -> Alcotest.fail "a bodyless item must not read back"
       | Error VS.Body_not_filed -> ()
       | Error VS.Not_binary -> Alcotest.fail "a bodyless binary is still binary"
       | Error (VS.Body_unreadable reason) ->
         Alcotest.failf "no body was filed, nothing to read: %s" reason
       | Error (VS.Body_identity_mismatch _) -> Alcotest.fail "no body was filed, nothing to compare"
       | Error (VS.Over_delivery_ceiling _) ->
         Alcotest.fail "no body was filed, nothing to measure");
      (* A body above the capture ceiling is not delivered — the judge falls
         back to the reference-and-hash line. *)
      let oversized =
        String.make (VS.verification_evidence_max_bytes + 1) 'x'
      in
      let big_body =
        VS.persist_binary_body
          ~base_path ~request_id:"vrf-readback" ~index:1 oversized
      in
      (match
         VS.read_binary_body_base64 ~base_path
           (VS.Evidence_artifact_binary
              { reference = "artifact:big.png"
              ; bytes = String.length oversized
              ; sha256 = Agent_core_sha256.digest_string oversized
              ; format = Option.get (VS.binary_format_of_string "png")
              ; body = big_body
              })
       with
       | Ok _ -> Alcotest.fail "an oversized body must not be delivered"
       | Error (VS.Over_delivery_ceiling { bytes; ceiling }) ->
         (* Proves the refusal is the typed ceiling case carrying the
            measured size and the ceiling it was judged against, not a
            sentence a caller would have to search for the word
            "delivery" in (F460). *)
         Alcotest.(check int)
           "the refusal carries the body size" (String.length oversized) bytes;
         Alcotest.(check int)
           "the refusal carries the ceiling it was judged against"
           VS.verification_evidence_max_bytes ceiling
       | Error VS.Not_binary -> Alcotest.fail "an oversized image is binary"
       | Error VS.Body_not_filed -> Alcotest.fail "the oversized body was filed"
       | Error (VS.Body_identity_mismatch _) -> Alcotest.fail "the delivery ceiling is checked before comparing bytes"
       | Error (VS.Body_unreadable reason) ->
         Alcotest.failf "the oversized body was unreadable: %s" reason);
      Alcotest.(check (option string))
        "png attaches as an image" (Some "image/png")
        (VS.image_media_type_of_binary_format (Option.get (VS.binary_format_of_string "png")));
      Alcotest.(check (option string))
        "jpg attaches as image/jpeg" (Some "image/jpeg")
        (VS.image_media_type_of_binary_format (Option.get (VS.binary_format_of_string "jpg")));
      Alcotest.(check (option string))
        "a markdown diff does not attach" None
        (VS.image_media_type_of_binary_format (VS.binary_format_of_word "md")))

(* A stored binary item names its bytes by their digest. A text that is no
   digest names no bytes, so the item is refused where it is read. *)
let test_a_stored_binary_item_reads_back_only_under_a_digest () =
  let digest = Agent_core_sha256.digest_string "x" in
  let item =
    VS.Evidence_artifact_binary
      { reference = "artifact:shot.png"
      ; bytes = 1
      ; sha256 = digest
      ; format = Option.get (VS.binary_format_of_string "png")
      ; body = None
      }
  in
  let fields =
    match VS.submitted_evidence_item_to_yojson item with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "a stored item is an object"
  in
  let read_with_sha256 text =
    VS.submitted_evidence_item_of_yojson
      (`Assoc (("sha256", `String text) :: List.remove_assoc "sha256" fields))
  in
  let hex = Agent_core_sha256.to_hex digest in
  Alcotest.(check bool) "the digest as it is stored" true (read_with_sha256 hex = Ok item);
  List.iter
    (fun text ->
      Alcotest.(check bool) (Printf.sprintf "%S is no digest" text) true
        (Result.is_error (read_with_sha256 text)))
    [ String.uppercase_ascii hex; String.sub hex 0 63; "" ]

let test_changed_filed_binary_bodies_do_not_reach_the_judge () =
  with_temp_dir (fun base_path ->
      let original = "\x89PNG\r\n\x1a\nA" in
      let sha256 = Agent_core_sha256.digest_string and hex = Agent_core_sha256.to_hex in
      let changed = [ "\x89PNG\r\n\x1a\nB"; "short"; original ^ "extra" ] in
      let items = List.mapi
        (fun index replacement ->
          let body = VS.persist_binary_body ~base_path ~request_id:"vrf-changed" ~index original in
          let path = match body with
            | Some relative -> Filename.concat (Common.masc_dir_from_base_path ~base_path) relative
            | None -> Alcotest.fail "the captured body was filed" in
          Fs_compat.save_file path replacement;
          let item = VS.Evidence_artifact_binary
            { reference = Printf.sprintf "artifact:changed-%d.png" index
            ; bytes = String.length original; sha256 = sha256 original; format = Option.get (VS.binary_format_of_string "png"); body } in
          (match VS.read_binary_body_base64 ~base_path item with
           | Error (VS.Body_identity_mismatch mismatch) ->
             Alcotest.(check (pair int int)) "both measured sizes are retained"
               (String.length original, String.length replacement)
               (mismatch.expected_bytes, mismatch.actual_bytes);
             Alcotest.(check (pair string string)) "both content digests are retained"
               (hex (sha256 original), hex (sha256 replacement))
               (hex mismatch.expected_sha256, hex mismatch.actual_sha256)
           | Ok _ -> Alcotest.fail "changed bytes must not be delivered"
           | Error (VS.Not_binary | VS.Body_not_filed | VS.Body_unreadable _
                   | VS.Over_delivery_ceiling _) ->
             Alcotest.fail "a complete readable replacement has an identity mismatch");
          item) changed in
      let request : VS.request_header =
        { id = "vrf-changed"; task_id = "task-changed"; worker = "omega"; created_at = 42.0 } in
      let { CA.For_testing.images; unread } =
        CA.For_testing.evidence_images_of_snapshot ~base_path
          (VS.Evidence_available { request; items }) in
      Alcotest.(check int) "no replacement is attached to the judge" 0 (List.length images);
      Alcotest.(check int) "every changed body remains in the unread evidence" 3 (List.length unread);
      List.iter (fun (_, reason) -> match reason with
        | VS.Body_identity_mismatch _ -> ()
        | VS.Not_binary | VS.Body_not_filed | VS.Body_unreadable _ | VS.Over_delivery_ceiling _ ->
          Alcotest.fail "the judge must retain the identity mismatch") unread)

let test_filed_binary_symlinks_are_not_read () =
  with_temp_dir (fun base_path ->
      let data = "\x89PNG\r\n\x1a\n" in
      let body = VS.persist_binary_body ~base_path ~request_id:"vrf-symlink" ~index:0 data in
      let path = match body with
        | Some relative -> Filename.concat (Common.masc_dir_from_base_path ~base_path) relative
        | None -> Alcotest.fail "the captured body was filed" in
      let target = Filename.concat base_path "other.png" in
      Fs_compat.save_file target data;
      Unix.unlink path;
      Unix.symlink target path;
      let item = VS.Evidence_artifact_binary
        { reference = "artifact:shot.png"; bytes = String.length data
        ; sha256 = Agent_core_sha256.digest_string data; format = Option.get (VS.binary_format_of_string "png"); body } in
      match VS.read_binary_body_base64 ~base_path item with
      | Error (VS.Body_unreadable _) -> ()
      | Ok _ -> Alcotest.fail "a symlink must not borrow a matching file's bytes"
      | Error (VS.Not_binary | VS.Body_not_filed | VS.Body_identity_mismatch _
              | VS.Over_delivery_ceiling _) ->
        Alcotest.fail "the symlink is refused at the file read boundary")

(* F401: an image artifact whose filed body is gone used to vanish from the
   review with its read failure discarded, so the committed verdict read as
   if the judge had looked at every picture. Proves that
   [evidence_images_of_snapshot] keeps the reference with the store's typed
   reason under [unread] instead of dropping it, that a readable sibling
   still attaches, and that [review_notes] names the unread image with that
   reason under [review.unread_images]. *)
let test_an_unreadable_image_body_is_named_in_the_review_record () =
  with_temp_dir (fun base_path ->
      let png_bytes = "\x89PNG\r\n\x1a\n" in
      let gone_body =
        VS.persist_binary_body
          ~base_path ~request_id:"vrf-unread" ~index:0 png_bytes
      in
      let kept_body =
        VS.persist_binary_body
          ~base_path ~request_id:"vrf-unread" ~index:1 png_bytes
      in
      let masc_dir = Common.masc_dir_from_base_path ~base_path in
      (match gone_body with
       | Some relative -> Sys.remove (Filename.concat masc_dir relative)
       | None -> Alcotest.fail "the body was filed under a request id");
      let binary ~reference ~body =
        VS.Evidence_artifact_binary
          { reference
          ; bytes = String.length png_bytes
          ; sha256 = Agent_core_sha256.digest_string png_bytes
          ; format = Option.get (VS.binary_format_of_string "png")
          ; body
          }
      in
      let request : V.verification_request =
        { id = "vrf-unread"
        ; task_id = "task-unread"
        ; output = `Assoc []
        ; criteria = []
        ; worker = "omega"
        ; created_at = 42.0
        ; origin_turn_ref = None
        ; causal_origin = None
        }
      in
      let evidence_access : VS.submitted_evidence_access =
        VS.Evidence_available
          { request =
              { id = request.id
              ; task_id = request.task_id
              ; worker = request.worker
              ; created_at = request.created_at
              }
          ; items =
              [ binary ~reference:"artifact:gone.png" ~body:gone_body
              ; binary ~reference:"artifact:kept.png" ~body:kept_body
              ]
          }
      in
      let { CA.For_testing.images; unread } =
        CA.For_testing.evidence_images_of_snapshot ~base_path evidence_access
      in
      Alcotest.(check (list string))
        "the readable sibling still attaches"
        [ "artifact:kept.png" ]
        (List.map
           (fun (img : Masc.Task.Anti_rationalization.evidence_image) ->
              img.image_reference)
           images);
      (match unread with
       | [ ("artifact:gone.png", VS.Body_unreadable _) ] -> ()
       | [ ("artifact:gone.png", VS.Not_binary) ] ->
         Alcotest.fail "a png artifact is a binary item"
       | [ ("artifact:gone.png", VS.Body_not_filed) ] ->
         Alcotest.fail "the body was filed before it was removed"
       | [ ("artifact:gone.png", VS.Over_delivery_ceiling _) ] ->
         Alcotest.fail "an 8-byte body is under the ceiling"
       | [ ("artifact:gone.png", VS.Body_identity_mismatch _) ] ->
         Alcotest.fail "the missing body is not a different readable body"
       | [] -> Alcotest.fail "the removed body must be kept as unread"
       | (reference, _) :: _ ->
         Alcotest.failf "unexpected unread list starting at %s" reference);
      let result : Masc.Task.Anti_rationalization.review_result =
        { verdict = Some (Masc.Task.Anti_rationalization.Approve "looked fine")
        ; evaluator_runtime = "review-runtime"
        ; generator_runtime = None
    ; evaluator_execution = None
        ; gate = Masc.Task.Anti_rationalization.Structured_tool
        ; fallback_reason = None
        ; retryable_runtimes = []; model_absent_runtimes = []
        }
      in
      let notes =
        CA.For_testing.review_notes
          ~request
          ~evidence_access
          ~unread_images:
            (List.map
               (fun (reference, reason) -> reference, CA.For_testing.Read_failed reason)
               unread)
          ~result
          ~authority:(Masc_domain.System_llm_agent { agent_run_id = "system-run" })
      in
      let open Yojson.Safe.Util in
      let unread_json =
        Yojson.Safe.from_string notes
        |> member "review" |> member "unread_images" |> to_list
      in
      Alcotest.(check (list string))
        "the verdict names the image the judge did not see"
        [ "artifact:gone.png" ]
        (List.map (fun entry -> entry |> member "reference" |> to_string) unread_json);
      Alcotest.(check (list string))
        "with the typed reason it was not delivered for"
        [ "body_unreadable" ]
        (List.map
           (fun entry -> entry |> member "reason" |> member "kind" |> to_string)
           unread_json))

let test_checkout_relative_artifact_is_not_guessed () =
  with_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "checkout-worker"));
    ensure_keeper_meta config "checkout-worker";
    ensure_producer_playground config "checkout-worker";
    let root =
      VS.producer_host_root
        ~base_path:config.base_path
        ~producer:"checkout-worker"
    in
    let write relative contents =
      let path = Filename.concat root relative in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_text path (fun channel ->
        Out_channel.output_string channel contents)
    in
    (* Two checkouts of the same repository, one under [repos/] and one at the
       top level, each holding the same relative path with different content.
       This is the polisher layout that produced task-785. *)
    write "repos/masc/lib/proof.ml" "content from repos checkout";
    write "masc/lib/proof.ml" "content from top-level checkout";
    let item reference =
      captured_evidence_json
        ~base_path:config.base_path
        ~worker:"checkout-worker"
        [ reference ]
      |> Yojson.Safe.Util.to_list
      |> List.hd
    in
    let open Yojson.Safe.Util in
    let checkout_relative = item "artifact:lib/proof.ml" in
    Alcotest.(check string)
      "a checkout-relative path resolves to no file and says so"
      "artifact_unreadable"
      (checkout_relative |> member "kind" |> to_string);
    Alcotest.(check string)
      "the judge is told which reference missed"
      "artifact:lib/proof.ml"
      (checkout_relative |> member "reference" |> to_string);
    Alcotest.(check string)
      "and why"
      (VS.evidence_read_failure_code VS.Evidence_missing)
      (checkout_relative |> member "reason" |> member "code" |> to_string);
    (* The path the submitter can write instead still reads, and it reads the
       checkout it names rather than whichever one sorted first. *)
    let named = item "artifact:masc/lib/proof.ml" in
    Alcotest.(check string)
      "a root-relative path reads"
      "artifact"
      (named |> member "kind" |> to_string);
    Alcotest.(check string)
      "and reads the checkout it named"
      "content from top-level checkout"
      (named |> member "content" |> to_string))
;;

(* task-808 was refused for a missing artifact and approved four minutes later
   with the file still absent. The answer has to be the same both times, and
   after 2026-08-29 the judge is the one giving it: an unreadable artifact no
   longer stops the review before an evaluator runs. What this pins is that
   the judge is handed enough to answer with — which reference failed and why
   — rather than a bundle that silently omits it. *)
(* A producer that joined over MCP has no keeper TOML and nothing created a
   playground for it. Resolving its artifact root used to ask the sandbox
   profile resolver, which raises for every undeclared producer, so a submit
   carrying an artifact reference died in the resolver instead of recording
   what the judge needs: the reference, and that it could not be read. *)
(* [#55887 follow-up]: a producer-relative artifact path resolves against the
   producer's sandbox root and nowhere else. #55887's project-root fallback
   made server state, sibling playgrounds and the server checkout resolvable
   behind the submitter's reference. These fixtures put files where only that
   fallback can reach them and hold the typed miss. *)

let test_server_masc_state_is_not_captured_as_evidence () =
  with_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "fallback-worker"));
    ensure_keeper_meta config "fallback-worker";
    ensure_producer_playground config "fallback-worker";
    (* project_root/.masc is the server's own state directory and
       config/runtime.toml is where keys can live. Naming it in a reference
       must answer a typed miss, never a capture of the file. *)
    let runtime =
      Filename.concat
        (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config")
        "runtime.toml"
    in
    Fs_compat.mkdir_p (Filename.dirname runtime);
    Fs_compat.save_file runtime "server_side_keys_live_here = true\n";
    let snapshot =
      captured_evidence_json
        ~base_path:config.base_path
        ~worker:"fallback-worker"
        [ "artifact:.masc/config/runtime.toml" ]
    in
    let open Yojson.Safe.Util in
    let item = snapshot |> to_list |> List.hd in
    match item |> member "kind" |> to_string with
    | "artifact_unreadable" ->
      Alcotest.(check string)
        "the server .masc miss is typed missing"
        (VS.evidence_read_failure_code VS.Evidence_missing)
        (item |> member "reason" |> member "code" |> to_string);
      (* The judge-facing record, not only the snapshot JSON: the stored
         request's submitted_evidence must carry the typed miss. *)
      let request_id = "vrf-fallback-masc" in
      let receipt =
        match
          V.create_request
            ~base_path:config.base_path
            ~request_id
            ~task_id:"task-4223"
            ~worker:"fallback-worker"
            ~criteria:[ "inspect the submitted artifact" ]
            ~output:(`Assoc [ ("submitted_evidence", snapshot) ])
            ()
        with
        | Error detail -> Alcotest.failf "request creation refused: %s" detail
        | Ok _ ->
          VS.submission_receipt
            ~base_path:config.base_path
            ~request_id
            ~task_id:"task-4223"
            ~worker:"fallback-worker"
      in
      let open Yojson.Safe.Util in
      let diagnostics =
        match receipt with
        | Error _ -> Alcotest.fail "no submission receipt for the stored request"
        | Ok receipt_json -> receipt_json |> member "diagnostics" |> to_list
      in
      Alcotest.(check bool)
        "the stored request's submitted_evidence shows the typed miss" true
        (List.exists
           (fun item -> member "kind" item = `String "artifact_unreadable")
           diagnostics);
      Alcotest.(check bool)
        "no captured body reached the stored record" false
        (List.exists
           (fun item -> member "kind" item = `String "artifact")
           diagnostics)
    | captured -> Alcotest.failf "server .masc state was captured as %s" captured)

let test_a_sibling_playground_is_not_captured_as_evidence () =
  with_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "fallback-worker"));
    ensure_keeper_meta config "fallback-worker";
    ensure_producer_playground config "fallback-worker";
    let project_root = VS.project_root_of_base_path config.base_path in
    let sibling_root =
      VS.producer_host_root ~base_path:config.base_path ~producer:"sibling-keeper"
    in
    let secret_path = Filename.concat sibling_root "secret.txt" in
    Fs_compat.mkdir_p (Filename.dirname secret_path);
    Fs_compat.save_file secret_path "another keeper's private notes\n";
    let prefix =
      if String.starts_with ~prefix:(project_root ^ "/") sibling_root
      then
        String.sub sibling_root (String.length project_root + 1)
          (String.length sibling_root - String.length project_root - 1)
      else sibling_root
    in
    let reference = "artifact:" ^ Filename.concat prefix "secret.txt" in
    let snapshot =
      captured_evidence_json
        ~base_path:config.base_path
        ~worker:"fallback-worker"
        [ reference ]
    in
    let open Yojson.Safe.Util in
    let item = snapshot |> to_list |> List.hd in
    Alcotest.(check string) "the judge is told which reference missed"
      reference (item |> member "reference" |> to_string);
    match item |> member "kind" |> to_string with
    | "artifact_unreadable" ->
      Alcotest.(check string)
        "a sibling playground's file is not captured"
        (VS.evidence_read_failure_code VS.Evidence_missing)
        (item |> member "reason" |> member "code" |> to_string)
    | captured -> Alcotest.failf "a sibling playground was captured as %s" captured)

(* #27552 spelled evidence repository-relative ("lib/..."). That spelling is
   the server checkout's tree, not the producer's; the policy above the
   reader keeps it a typed miss for the judge, who holds Read/Grep and a
   [root_layout] naming the checkouts, to resolve. *)
let test_a_repo_relative_path_stays_a_typed_miss () =
  with_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ignore (W.init config ~agent_name:(Some "fallback-worker"));
    ensure_keeper_meta config "fallback-worker";
    ensure_producer_playground config "fallback-worker";
    let server_copy =
      Filename.concat (VS.project_root_of_base_path config.base_path) "lib/proof.ml"
    in
    Fs_compat.mkdir_p (Filename.dirname server_copy);
    Fs_compat.save_file server_copy "the server checkout's copy\n";
    let snapshot =
      captured_evidence_json
        ~base_path:config.base_path
        ~worker:"fallback-worker"
        [ "artifact:lib/proof.ml" ]
    in
    let open Yojson.Safe.Util in
    let item = snapshot |> to_list |> List.hd in
    match item |> member "kind" |> to_string with
    | "artifact_unreadable" ->
      Alcotest.(check string)
        "a repo-relative path stays a typed miss"
        (VS.evidence_read_failure_code VS.Evidence_missing)
        (item |> member "reason" |> member "code" |> to_string)
    | captured -> Alcotest.failf "the server checkout was captured as %s" captured)

let test_undeclared_producer_artifact_is_typed_missing () =
  with_eio_temp_dir (fun base_path ->
    let snapshot =
      captured_evidence_json
        ~base_path
        ~worker:"mcp-client"
        [ "artifact:proof.txt"; "note:summary" ]
    in
    let open Yojson.Safe.Util in
    let unreadable =
      snapshot
      |> to_list
      |> List.filter_map (fun item ->
        match item |> member "kind" |> to_string with
        | "artifact_unreadable" ->
          Some
            ( item |> member "reference" |> to_string
            , item |> member "reason" |> member "code" |> to_string )
        | _ -> None)
    in
    Alcotest.(check (list (pair string string)))
      "the artifact is recorded as missing under the producer's own root"
      [ "artifact:proof.txt", VS.evidence_read_failure_code VS.Evidence_missing ]
      unreadable)
;;

let test_unreadable_artifacts_reach_the_judge () =
  let items =
    [ VS.Evidence_note "narrative evidence"
    ; VS.Evidence_artifact
        { reference = "artifact:proof.txt"
        ; content = "read from disk"
        ; bytes = 14
        }
    ; VS.Evidence_artifact_unreadable
        { reference = "artifact:missing.txt"; reason = VS.Evidence_missing }
    ; VS.Evidence_artifact_unreadable
        { reference = "artifact:locked.txt"
        ; reason = VS.Evidence_read_error "Unix.Unix_error(EACCES, open, _)"
        }
    ]
  in
  let transported =
    VS.submitted_evidence_access_transport_to_yojson
      (VS.Evidence_available
         { request =
             { id = "vrf-001"
             ; task_id = "task-001"
             ; worker = "producer"
             ; created_at = 0.0
             }
         ; items
         })
  in
  let open Yojson.Safe.Util in
  let carried =
    transported
    |> member "items"
    |> to_list
    |> List.filter_map (fun item ->
      match item |> member "kind" |> to_string with
      | "artifact_unreadable" ->
        Some
          ( item |> member "reference" |> to_string
          , item |> member "reason" |> to_string )
      | _ -> None)
  in
  Alcotest.(check (list (pair string string)))
    "every unreadable artifact reaches the judge with its reference and reason"
    [ "artifact:missing.txt", VS.evidence_read_failure_code VS.Evidence_missing
    ; ( "artifact:locked.txt"
      , VS.evidence_read_failure_code
          (VS.Evidence_read_error "Unix.Unix_error(EACCES, open, _)") )
    ]
    carried
;;

let suites =
  [ ( "artifacts the judge reads"
    , [ Alcotest.test_case "keeper task projection has no evidence or verdict action" `Quick
        test_keeper_task_projection_never_exposes_snapshot_or_verdict_action
      ; Alcotest.test_case "an unreadable artifact reaches the judge, not a defer" `Quick
        test_unreadable_artifacts_reach_the_judge
      ; Alcotest.test_case "an undeclared producer's artifact is typed missing, not a raise" `Quick
        test_undeclared_producer_artifact_is_typed_missing
      ; Alcotest.test_case "a checkout-relative artifact path is not guessed" `Quick
        test_checkout_relative_artifact_is_not_guessed
      ; Alcotest.test_case "server .masc state is not captured as evidence" `Quick
        test_server_masc_state_is_not_captured_as_evidence
      ; Alcotest.test_case "a sibling playground is not captured as evidence" `Quick
        test_a_sibling_playground_is_not_captured_as_evidence
      ; Alcotest.test_case "a repo-relative path stays a typed miss" `Quick
        test_a_repo_relative_path_stays_a_typed_miss
      ; Alcotest.test_case "an injected artifact read answers the snapshot" `Quick
        test_injected_artifact_read_answers_the_snapshot
      ; Alcotest.test_case "the reader routes by where the tree lives" `Quick
        test_reader_routes_by_where_the_tree_lives
      ; Alcotest.test_case
        "the submit snapshot reads microvm artifacts where the producer keeps them"
        `Quick
        test_submit_snapshot_reads_microvm_artifacts_where_the_producer_keeps_them
      ; Alcotest.test_case
        "an artifact submit is refused when the producer meta is unreadable"
        `Quick
        test_submit_with_unreadable_producer_meta_refuses_artifacts
      ; Alcotest.test_case "an injected reader answers under the text line" `Quick
        test_an_injected_reader_answers_under_the_text_line
      ; Alcotest.test_case "an injected reader answers too large" `Quick
        test_an_injected_reader_answers_too_large
      ; Alcotest.test_case "large binary snapshots retain complete immutable bytes" `Quick test_complete_large_binary_snapshots
      ; Alcotest.test_case "a binary payload is adopted and filed" `Quick
        test_a_binary_payload_is_adopted_and_filed
      ; Alcotest.test_case "a filed body reads back and only images attach" `Quick
        test_a_filed_binary_body_reads_back_and_only_images_attach
      ; Alcotest.test_case "a stored binary item reads back only under a digest" `Quick
        test_a_stored_binary_item_reads_back_only_under_a_digest
      ; Alcotest.test_case "changed filed bodies do not reach the judge" `Quick
        test_changed_filed_binary_bodies_do_not_reach_the_judge
      ; Alcotest.test_case "filed binary symlinks are not read" `Quick
        test_filed_binary_symlinks_are_not_read
      ; Alcotest.test_case "an unreadable image body is named in the review record" `Quick
        test_an_unreadable_image_body_is_named_in_the_review_record
      ] )
  ]
