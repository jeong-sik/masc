open Test_verification_fixture

module V = Masc.Verification

module VS = Workspace_verification_store
module W = Workspace_core

let test_submitted_evidence_inspection_is_authority_scoped_and_contained () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "artifact-task-001.txt" in
    Fs_compat.save_file artifact_path "verified artifact\nsecond line";
    let request_id = "vrf-evidence-inspection" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    (match
       inspect_evidence
         ~base_path
         ~request_id
         ()
     with
     | VS.Evidence_available
         { items =
             VS.Evidence_artifact { content; _ }
             :: VS.Evidence_note "producer summary"
             :: []
         ; _
         } ->
       Alcotest.(check string)
         "completion authority reads producer artifact"
         "verified artifact\nsecond line"
         content
     | _ -> Alcotest.fail "expected completion-authority evidence projection");
    match
      VS.inspect_submitted_evidence_for_authority
        ~base_path
        ~request_id
        ~task_id:"task-001"
        ~task_worker:"omega"
        ~authority:(Masc_domain.Human_operator { operator_id = "" })
    with
    | VS.Evidence_unavailable _ -> ()
    | _ -> Alcotest.fail "empty completion-authority identity must expose no evidence")

let test_submit_snapshot_resolves_docker_relative_artifact_and_explicit_note () =
  with_eio_temp_dir (fun base_path ->
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let artifact_dir =
      Filename.concat
        (VS.producer_host_root
           ~base_path
           ~producer:"omega")
        "artifacts"
    in
    Fs_compat.mkdir_p artifact_dir;
    Fs_compat.save_file
      (Filename.concat artifact_dir "proof.txt")
      "docker-relative-proof";
    let request_id = "vrf-docker-relative-snapshot" in
    let task =
      create_protocol_evidence_request
        ~sandbox_profile:"docker"
        ~base_path
        ~request_id
        ~evidence_refs:
          [ "artifact:artifacts/proof.txt"; "note:producer summary" ]
    in
    match
      inspect_evidence
        ~task_id:task.id
        ~base_path
        ~request_id
        ()
    with
    | VS.Evidence_available
        { items =
            VS.Evidence_artifact
              { reference = "artifact:artifacts/proof.txt"; content; _ }
            :: VS.Evidence_note "producer summary"
            :: []
        ; _
        } ->
      Alcotest.(check string)
        "snapshot persists the bounded artifact content"
        "docker-relative-proof"
        content
    | _ ->
      (match
         inspect_evidence
           ~task_id:task.id
           ~base_path
           ~request_id
           ()
       with
       | VS.Evidence_available
           { items =
               VS.Evidence_artifact_unreadable { reason; _ } :: _
           ; _
           } ->
         Alcotest.failf
           "Docker-relative artifact snapshot unreadable: %s"
           (VS.evidence_read_failure_code reason)
       | VS.Evidence_available { items; _ } ->
         Alcotest.failf
           "expected explicit artifact and note snapshot, got %d items"
           (List.length items)
       | VS.Evidence_unavailable { request_id; reason } ->
         Alcotest.failf
           "persisted evidence snapshot unavailable: %s"
           (VS.evidence_access_failure_to_string ~request_id reason)))

let test_submit_snapshot_survives_mutation_deletion_and_authority_cwd () =
  with_eio_temp_dir (fun base_path ->
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let artifact_dir =
      Filename.concat
        (VS.producer_host_root
           ~base_path
           ~producer:"omega")
        "artifacts"
    in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "immutable.txt" in
    Fs_compat.save_file artifact_path "submit-time-content";
    let request_id = "vrf-immutable-snapshot" in
    let task =
      create_protocol_evidence_request
        ~sandbox_profile:"docker"
        ~base_path
        ~request_id
        ~evidence_refs:[ "artifact:artifacts/immutable.txt" ]
    in
    Fs_compat.save_file artifact_path "mutated-after-submit";
    Sys.remove artifact_path;
    let verifier_cwd = Filename.concat base_path "verifier-cwd" in
    Fs_compat.mkdir_p verifier_cwd;
    let original_cwd = Sys.getcwd () in
    Fun.protect
      ~finally:(fun () -> Sys.chdir original_cwd)
      (fun () ->
        Sys.chdir verifier_cwd;
        match
          inspect_evidence
            ~task_id:task.id
            ~base_path
            ~request_id
            ()
        with
        | VS.Evidence_available
            { items =
                VS.Evidence_artifact
                  { content = "submit-time-content"; _ }
                :: []
            ; _
            } ->
          ()
        | _ ->
          (match
             inspect_evidence
               ~task_id:task.id
               ~base_path
               ~request_id
               ()
           with
           | VS.Evidence_available
               { items =
                   VS.Evidence_artifact_unreadable { reason; _ } :: _
               ; _
               } ->
             Alcotest.failf
               "immutable artifact snapshot unreadable: %s"
               (VS.evidence_read_failure_code reason)
           | VS.Evidence_available { items; _ } ->
             Alcotest.failf
               "expected one immutable artifact snapshot, got %d items"
               (List.length items)
           | VS.Evidence_unavailable { request_id; reason } ->
             Alcotest.failf
               "persisted evidence snapshot unavailable: %s"
               (VS.evidence_access_failure_to_string ~request_id reason))))

let test_submit_snapshot_rejects_relative_traversal_and_symlink_escape () =
  with_eio_temp_dir (fun base_path ->
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let producer_root =
      VS.producer_host_root
        ~base_path
        ~producer:"omega"
    in
    let artifact_dir = Filename.concat producer_root "artifacts" in
    Fs_compat.mkdir_p artifact_dir;
    let outside_path = Filename.concat base_path "outside-relative-secret.txt" in
    Fs_compat.save_file outside_path "outside";
    let symlink_path = Filename.concat artifact_dir "escape.txt" in
    Unix.symlink outside_path symlink_path;
    let request_id = "vrf-relative-boundary-snapshot" in
    let task =
      create_protocol_evidence_request
        ~sandbox_profile:"docker"
        ~base_path
        ~request_id
        ~evidence_refs:
          [ "artifact:../outside-relative-secret.txt"
          ; "artifact:artifacts/escape.txt"
          ]
    in
    Fun.protect
      ~finally:(fun () ->
        try Unix.unlink symlink_path with
        | Unix.Unix_error (Unix.ENOENT, _, _) -> ())
      (fun () ->
        match
          inspect_evidence
            ~task_id:task.id
            ~base_path
            ~request_id
            ()
        with
        | VS.Evidence_available
            { items =
                VS.Evidence_invalid_reference
                :: VS.Evidence_artifact_unreadable
                     { reason = VS.Evidence_symbolic_link; _ }
                :: []
            ; _
            } ->
          ()
        | _ ->
          Alcotest.fail
            "relative traversal and symlink escape must persist typed unreadable snapshots"))

let test_submit_snapshot_rejects_bare_and_absolute_references () =
  with_eio_temp_dir (fun base_path ->
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let producer_root =
      VS.producer_host_root
        ~base_path
        ~producer:"omega"
    in
    Fs_compat.mkdir_p producer_root;
    let absolute_path = Filename.concat producer_root "absolute.txt" in
    Fs_compat.save_file absolute_path "must-not-be-read";
    let request_id = "vrf-explicit-reference-hard-cut" in
    let snapshot =
      captured_evidence_json
        ~base_path
        ~worker:"omega"
        [ "artifacts/bare.txt"; absolute_path ]
    in
    let persisted_snapshot = Yojson.Safe.to_string snapshot in
    Alcotest.(check bool)
      "invalid references are absent from the persisted snapshot"
      false
      (String_util.contains_substring persisted_snapshot "artifacts/bare.txt"
       || String_util.contains_substring persisted_snapshot absolute_path);
    ignore
      (match
         V.create_request
           ~base_path
           ~request_id
           ~task_id:"task-001"
           ~output:(`Assoc [ "submitted_evidence", snapshot ])
           ~criteria:[ "inspect explicit refs" ]
           ~worker:"omega"
           ()
       with
       | Ok request -> request
       | Error detail -> Alcotest.fail detail);
    match
      inspect_evidence
        ~base_path
        ~request_id
        ()
    with
    | VS.Evidence_available
        { items =
            VS.Evidence_invalid_reference
            :: VS.Evidence_invalid_reference
            :: []
        ; _
        } ->
      ()
    | _ ->
      Alcotest.fail
        "bare and absolute references must remain typed invalid without file reads")

let test_submitted_evidence_inspection_rejects_cross_playground_path () =
  with_eio_temp_dir (fun base_path ->
    let other_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/other"
    in
    Fs_compat.mkdir_p other_dir;
    let artifact_path = Filename.concat other_dir "secret.txt" in
    Fs_compat.save_file artifact_path "must not leak";
    let request_id = "vrf-cross-playground" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match
      inspect_evidence
        ~base_path
        ~request_id
        ()
    with
    | VS.Evidence_available
        { items =
            VS.Evidence_invalid_reference
            :: _
        ; _
        } ->
      ()
    | _ -> Alcotest.fail "cross-playground artifact must remain unreadable")

let test_submitted_evidence_rejects_unknown_artifact_field () =
  with_eio_temp_dir (fun base_path ->
    let profile_path =
      Config_dir_resolver.keeper_toml_path_for_base_path
        ~base_path
        "omega"
    in
    Fs_compat.mkdir_p (Filename.dirname profile_path);
    Fs_compat.save_file profile_path "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n";
    let request_id = "vrf-unknown-artifact-field" in
    let content = "artifact body" in
    let snapshot =
      `List
        [ `Assoc
            [ "kind", `String "artifact"
            ; "reference", `String "artifact:artifacts/current.txt"
            ; "content", `String content
            ; "bytes", `Int (String.length content)
            ; "unexpected_field", `String "not part of the current contract"
            ]
        ; `Assoc [ "kind", `String "note"; "content", `String "producer summary" ]
        ]
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output:(`Assoc [ "submitted_evidence", snapshot ])
         ~criteria:[ "inspect artifact" ]
         ~worker:"omega"
         ()
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_unavailable { reason = VS.Evidence_snapshot_invalid detail; _ } ->
      Alcotest.(check bool)
        "unknown artifact field is named"
        true
        (Astring.String.is_infix ~affix:"unexpected_field" detail)
    | VS.Evidence_unavailable { reason; _ } ->
      Alcotest.failf
        "wrong rejection: %s"
        (VS.evidence_access_failure_to_string ~request_id reason)
    | VS.Evidence_available _ -> Alcotest.fail "unknown artifact field accepted")

let test_submitted_evidence_stores_a_large_text_whole () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "large-artifact.txt" in
    let cap = VS.verification_evidence_max_bytes in
    let full_artifact = String.make (cap - 1) 'a' ^ "한글" ^ String.make 250_000 'z' in
    Fs_compat.save_file artifact_path full_artifact;
    let request_id = "vrf-bounded-evidence" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available { items = VS.Evidence_artifact_body { blob; _ } :: _; _ } ->
      Alcotest.(check int) "full artifact byte count preserved"
        (String.length full_artifact) blob.Tool_output.bytes;
      Alcotest.(check string) "every byte is in the blob store" full_artifact
        (match
           Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
             ~sha256:blob.Tool_output.sha256
         with
        | Ok (Some body) -> body
        | Ok None -> Alcotest.fail "stored body is absent from the blob store"
        | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error))
    | _ -> Alcotest.fail "expected a text over the inline cap to be stored whole")

(* The ceiling is applied before the read. A text file over it is not read:
   the item is unreadable, names the ceiling and the size, and no body is
   stored for it. *)
(* A text file of an exact size, written in mebibytes so the ceiling can be
   reached without one large string literal. *)
let write_text_of_size path bytes =
  let out = open_out_bin path in
  let mebibyte = String.make (1024 * 1024) 'z' in
  for _ = 1 to bytes / String.length mebibyte do
    output_string out mebibyte
  done;
  output_string out (String.make (bytes mod String.length mebibyte) 'z');
  close_out out

let test_submitted_evidence_refuses_a_text_over_the_ceiling () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "huge-artifact.txt" in
    let ceiling = VS.text_artifact_max_bytes in
    let size = ceiling + 1 in
    write_text_of_size artifact_path size;
    let request_id = "vrf-over-ceiling" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available
        { items =
            VS.Evidence_artifact_unreadable
              { reference; reason = VS.Too_large { cap; at_least } }
            :: _
        ; _
        } ->
      Alcotest.(check int) "the ceiling is named" ceiling cap;
      Alcotest.(check int) "the file size is named" size at_least;
      Alcotest.(check string) "the reference stays with the unreadable item"
        "artifact:huge-artifact.txt" reference;
      Alcotest.(check (list string)) "nothing is stored for it" []
        (List.map Agent_core_sha256.to_hex
           (Result.get_ok (Tool_blob_store.list_all_putting_back (Tool_blob_store.create ~base_path))))
    | other -> Alcotest.failf "expected an unreadable over-ceiling text, got %d items" (match other with VS.Evidence_available { items; _ } -> List.length items | _ -> -1))

(* Filling the budget in submission order let one large-but-under-cap artifact
   spend it all and push every later item to a link, so which evidence the
   judge could read depended on the order the producer happened to list it in.
   The big artifact goes first here; the small ones must still arrive with
   their content. *)
let test_transport_projection_keeps_the_most_items_it_can () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir = Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let cap = VS.verification_evidence_max_bytes in
    let sizes = [ "big", cap - 1_000; "s1", 400; "s2", 400; "s3", 400 ] in
    List.iter
      (fun (name, size) ->
        Fs_compat.save_file
          (Filename.concat artifact_dir (name ^ "-proof.json"))
          (String.make size 'x'))
      sizes;
    let request_id = "vrf-transport-most-items" in
    let evidence_snapshot =
      captured_evidence_json
        ~base_path
        ~worker:"omega"
        (List.map (fun (name, _) -> "artifact:" ^ name ^ "-proof.json") sizes)
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output:(`Assoc [ "submitted_evidence", evidence_snapshot ])
         ~criteria:[ "inspect artifact" ]
         ~worker:"omega"
         ()
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available _ as access ->
      let rendered =
        match VS.submitted_evidence_access_transport_to_yojson access with
        | `Assoc fields ->
          (match List.assoc "items" fields with
           | `List rendered ->
             List.map
               (function
                 | `Assoc item -> item
                 | _ -> Alcotest.fail "transport item must be an object")
               rendered
           | _ -> Alcotest.fail "transport items must be a list")
        | _ -> Alcotest.fail "transport access must be an object"
      in
      let reference_of item =
        match List.assoc_opt "reference" item with
        | Some (`String value) -> value
        | _ -> ""
      in
      let carried =
        List.filter_map
          (fun item ->
            if List.mem_assoc "content" item then Some (reference_of item) else None)
          rendered
      in
      Alcotest.(check int) "three small artifacts keep their content" 3 (List.length carried);
      List.iter
        (fun name ->
          Alcotest.(check bool)
            ("small artifact " ^ name ^ " is readable")
            true
            (List.mem ("artifact:" ^ name ^ "-proof.json") carried))
        [ "s1"; "s2"; "s3" ];
      Alcotest.(check bool)
        "the one that does not fit is the large one"
        false
        (List.mem "artifact:big-proof.json" carried);
      Alcotest.(check bool)
        "submission order is preserved in the emitted list"
        true
        (List.map reference_of rendered
         = List.map (fun (name, _) -> "artifact:" ^ name ^ "-proof.json") sizes)
    | VS.Evidence_unavailable _ -> Alcotest.fail "evidence must be available")
;;

(* #29596: the per-item cap bounds one artifact, not their sum. A submission of
   many sub-cap artifacts still built a request no verifier_exact slot could
   carry — 12 complete artifacts, 1,005,015 bytes in the
   atom that stalled task-465 (2026-08-25). Each artifact here is far under the
   inline cap on its own; only their total crosses it. *)
let test_transport_projection_bounds_the_evidence_total () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir = Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let cap = VS.verification_evidence_max_bytes in
    let each = cap / 3 in
    let names = [ "a"; "b"; "c"; "d"; "e" ] in
    List.iter
      (fun name ->
        Fs_compat.save_file
          (Filename.concat artifact_dir (name ^ "-proof.json"))
          (String.make each 'x'))
      names;
    let request_id = "vrf-transport-total" in
    let evidence_snapshot =
      captured_evidence_json
        ~base_path
        ~worker:"omega"
        (List.map (fun name -> "artifact:" ^ name ^ "-proof.json") names)
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output:(`Assoc [ "submitted_evidence", evidence_snapshot ])
         ~criteria:[ "inspect artifact" ]
         ~worker:"omega"
         ()
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available { items; _ } as access ->
      List.iter
        (fun item ->
          match item with
          | VS.Evidence_artifact _ -> ()
          | VS.Evidence_note _ | VS.Evidence_invalid_reference
          | VS.Evidence_artifact_unreadable _ | VS.Evidence_artifact_binary _
          | VS.Evidence_artifact_body _ | VS.Evidence_collaboration _
          | VS.Evidence_check _ ->
            Alcotest.fail "each artifact here is under the inline cap on its own")
        items;
      Alcotest.(check bool)
        "the stored snapshot carries every byte"
        true
        (String.length
           (Yojson.Safe.to_string (VS.submitted_evidence_access_to_yojson access))
         > cap);
      let transport =
        Yojson.Safe.to_string (VS.submitted_evidence_access_transport_to_yojson access)
      in
      Alcotest.(check bool)
        "the judge request stays inside the cap"
        true
        (String.length transport <= cap + 4_096);
      let rendered =
        match VS.submitted_evidence_access_transport_to_yojson access with
        | `Assoc fields ->
          (match List.assoc "items" fields with
           | `List rendered -> List.map (function
               | `Assoc item -> item
               | _ -> Alcotest.fail "transport item must be an object") rendered
           | _ -> Alcotest.fail "transport items must be a list")
        | _ -> Alcotest.fail "transport access must be an object"
      in
      let carried = List.filter (List.mem_assoc "content") rendered in
      let withheld = List.filter (List.mem_assoc "content_omitted") rendered in
      Alcotest.(check int) "every artifact is still listed" 5 (List.length rendered);
      Alcotest.(check bool)
        "the ones that fit keep their content"
        true
        (List.length carried > 0);
      Alcotest.(check bool)
        "the ones past the cap are withheld"
        true
        (List.length withheld > 0);
      Alcotest.(check int)
        "each artifact is carried or withheld, never both"
        5
        (List.length carried + List.length withheld);
      List.iter
        (fun item ->
          Alcotest.(check bool)
            "a withheld artifact still names its reference"
            true
            (List.mem_assoc "reference" item && List.mem_assoc "bytes" item))
        withheld
    | VS.Evidence_unavailable _ -> Alcotest.fail "evidence must be available")
;;

(* A text too large for the record needs the blob store. When the store
   cannot take the bytes, the item is unreadable and names a storage failure,
   which is not a fault of the producer's file. *)
let test_submitted_evidence_names_a_blob_store_failure () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "large-artifact.txt" in
    Fs_compat.save_file artifact_path
      (String.make (VS.verification_evidence_max_bytes + 1) 'x');
    (* A file where the store keeps its root directory. *)
    Fs_compat.save_file
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) Tool_blob_store.dirname)
      "not a directory";
    let request_id = "vrf-store-failure" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available
        { items =
            VS.Evidence_artifact_unreadable
              { reference; reason = VS.Storage_failed _ }
            :: _
        ; _
        } ->
      Alcotest.(check string)
        "the reference stays with the unreadable item"
        "artifact:large-artifact.txt" reference
    | other ->
      Alcotest.failf "expected a storage failure to be recorded, got %d items"
        (match other with VS.Evidence_available { items; _ } -> List.length items | _ -> -1))

(* The ceiling itself is under it: a text of exactly that many bytes is
   stored whole, not refused. *)
let test_submitted_evidence_stores_a_text_at_the_ceiling () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat base_path ".masc/playground/docker/omega" in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "limit-artifact.txt" in
    let ceiling = VS.text_artifact_max_bytes in
    write_text_of_size artifact_path ceiling;
    let request_id = "vrf-at-ceiling" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available { items = VS.Evidence_artifact_body { blob; _ } :: _; _ } ->
      Alcotest.(check int) "a text of exactly the ceiling is stored whole" ceiling
        blob.Tool_output.bytes
    | _ -> Alcotest.fail "expected a text at the ceiling to be stored whole")

(* The persisted shape is a hard cut. An artifact item written by the previous
   build carries a truncation flag; it no longer decodes, so its evidence
   reads as unavailable instead of as something it is not. *)
let test_submitted_evidence_rejects_the_old_truncated_artifact () =
  with_eio_temp_dir (fun base_path ->
    let request_id = "vrf-old-truncated-artifact" in
    let content = "artifact body" in
    let snapshot =
      `List
        [ `Assoc
            [ "kind", `String "artifact"
            ; "reference", `String "artifact:artifacts/current.txt"
            ; "content", `String content
            ; "bytes", `Int (String.length content)
            ; "truncated", `Bool false
            ]
        ]
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output:(`Assoc [ "submitted_evidence", snapshot ])
         ~criteria:[ "inspect artifact" ]
         ~worker:"omega"
         ()
     with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_unavailable { reason = VS.Evidence_snapshot_invalid detail; _ } ->
      Alcotest.(check bool)
        "the old field is named"
        true
        (Astring.String.is_infix ~affix:"truncated" detail)
    | VS.Evidence_unavailable { reason; _ } ->
      Alcotest.failf
        "wrong rejection: %s"
        (VS.evidence_access_failure_to_string ~request_id reason)
    | VS.Evidence_available _ -> Alcotest.fail "an old artifact item was accepted")

(* #29615: a text too large for the record must not travel to the judge as a
   prefix or as a whole. It is stored in the blob store at submission; the
   record and the transport name its size and content address. The length
   guard is the regression: one large artifact plus a readable one must not
   push the review request toward any slot's input budget. *)
let test_transport_projection_omits_a_stored_body () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat base_path ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    write_keeper_profile
      ~base_path
      ~keeper_name:"omega"
      ~sandbox_profile:"docker";
    let cap = VS.verification_evidence_max_bytes in
    let large = String.make (cap + 50_000) 'x' in
    Fs_compat.save_file (Filename.concat artifact_dir "large-proof.json") large;
    Fs_compat.save_file
      (Filename.concat artifact_dir "small-proof.txt")
      "small readable proof";
    let request_id = "vrf-transport-projection" in
    let evidence_snapshot =
      captured_evidence_json
        ~base_path
        ~worker:"omega"
        [ "artifact:large-proof.json"
        ; "artifact:small-proof.txt"
        ; "note:producer summary"
        ]
    in
    (match
       V.create_request
         ~base_path
         ~request_id
         ~task_id:"task-001"
         ~output:(`Assoc [ "submitted_evidence", evidence_snapshot ])
         ~criteria:[ "inspect artifact" ]
         ~worker:"omega"
         ()
     with
    | Ok _ -> ()
    | Error detail -> Alcotest.fail detail);
    match inspect_evidence ~base_path ~request_id () with
    | VS.Evidence_available _ as access ->
      let open Yojson.Safe.Util in
      let persisted_item reference =
        VS.submitted_evidence_access_to_yojson access
        |> member "items" |> to_list
        |> List.find (fun item -> member "reference" item = `String reference) in
      Alcotest.(check bool)
        "persistence serializer carries no content for a stored body"
        true
        (member "content" (persisted_item "artifact:large-proof.json") = `Null);
      Alcotest.(check int)
        "the record names the whole size under the blob store's reference"
        (String.length large)
        (persisted_item "artifact:large-proof.json"
         |> member "blob" |> member "_blob" |> member "bytes" |> to_int);
      let transport =
        Yojson.Safe.to_string
          (VS.submitted_evidence_access_transport_to_yojson access)
      in
      Alcotest.(check bool)
        "transport stays far under the snapshot cap"
        true
        (String.length transport < cap / 2);
      let items =
        match
          VS.submitted_evidence_access_transport_to_yojson access
        with
        | `Assoc fields ->
          (match List.assoc "items" fields with
           | `List items -> items
           | _ -> Alcotest.fail "transport items must be a list")
        | _ -> Alcotest.fail "transport access must be an object"
      in
      let fields_of = function
        | `Assoc fields -> fields
        | _ -> Alcotest.fail "transport item must be an object"
      in
      let by_reference reference =
        List.find_opt
          (fun item ->
             match List.assoc_opt "reference" (fields_of item) with
             | Some (`String value) -> String.equal value reference
             | _ -> false)
          items
        |> Option.get
      in
      let large_item = fields_of (by_reference "artifact:large-proof.json") in
      Alcotest.(check string)
        "a stored body is its own kind"
        "artifact_body"
        (match List.assoc_opt "kind" large_item with
         | Some (`String kind) -> kind
         | _ -> "other");
      Alcotest.(check bool)
        "a stored body carries no content key"
        true
        (not (List.mem_assoc "content" large_item));
      Alcotest.(check bool)
        "a stored body declares content_omitted"
        true
        (List.assoc_opt "content_omitted" large_item = Some (`Bool true));
      Alcotest.(check bool)
        "a stored body names its content address"
        true
        (match List.assoc_opt "sha256" large_item with
         | Some (`String sha256) -> String.length sha256 = 64
         | _ -> false);
      (match List.assoc_opt "bytes" large_item with
       | Some (`Int bytes) ->
         Alcotest.(check int) "transport keeps the full byte count"
           (String.length large) bytes
       | _ -> Alcotest.fail "a stored body must keep its byte count");
      (match List.assoc_opt "content_note" large_item with
       | Some (`String note) ->
         Alcotest.(check bool)
           "note states the file size"
           true
           (Astring.String.is_infix
              ~affix:(string_of_int (String.length large))
              note);
         Alcotest.(check bool)
           "note points at the reader"
           true
           (Astring.String.is_infix ~affix:"keeper_artifact_read" note)
       | _ -> Alcotest.fail "a stored body must explain the omission");
      let small_item = fields_of (by_reference "artifact:small-proof.txt") in
      Alcotest.(check string)
        "readable artifact still travels in full"
        "small readable proof"
        (match List.assoc "content" small_item with
         | `String content -> content
         | _ -> Alcotest.fail "readable artifact content must be a string")
    | VS.Evidence_unavailable { reason; _ } ->
      Alcotest.failf
        "evidence unavailable: %s"
        (VS.evidence_access_failure_to_string
           ~request_id
           reason))

let test_submitted_evidence_rejects_malformed_utf8 () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "malformed.txt" in
    Fs_compat.save_file artifact_path "\xC3\x28";
    let request_id = "vrf-malformed-evidence" in
    ignore (create_evidence_request ~base_path ~request_id ~artifact_path);
    match
      inspect_evidence
        ~base_path
        ~request_id
        ()
    with
    | VS.Evidence_available
        { items =
            VS.Evidence_artifact_unreadable
              { reason = VS.Evidence_invalid_utf8; _ }
            :: _
        ; _
        } ->
      ()
    | _ -> Alcotest.fail "malformed UTF-8 must remain unreadable")

let test_submitted_evidence_rejects_symlink_escape_and_fifo () =
  with_eio_temp_dir (fun base_path ->
    let artifact_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    let outside_path = Filename.concat base_path "outside-secret.txt" in
    Fs_compat.save_file outside_path "outside-secret";
    let symlink_path = Filename.concat artifact_dir "outside-link.txt" in
    Unix.symlink outside_path symlink_path;
    let symlink_request_id = "vrf-symlink-evidence" in
    ignore
      (create_evidence_request
         ~base_path
         ~request_id:symlink_request_id
         ~artifact_path:symlink_path);
    (match
       inspect_evidence
         ~base_path
         ~request_id:symlink_request_id
         ()
     with
     | VS.Evidence_available
         { items =
             VS.Evidence_artifact_unreadable
               { reason = VS.Evidence_symbolic_link; _ }
             :: _
         ; _
         } ->
       ()
     | _ -> Alcotest.fail "symlink escape must remain unreadable");
    let fifo_path = Filename.concat artifact_dir "evidence.fifo" in
    Unix.mkfifo fifo_path 0o600;
    let fifo_request_id = "vrf-fifo-evidence" in
    ignore
      (create_evidence_request
         ~base_path
         ~request_id:fifo_request_id
         ~artifact_path:fifo_path);
    match
      inspect_evidence
        ~base_path
        ~request_id:fifo_request_id
        ()
    with
    | VS.Evidence_available
        { items =
            VS.Evidence_artifact_unreadable
              { reason = VS.Evidence_not_regular_file; _ }
            :: _
        ; _
        } ->
      ()
    | _ -> Alcotest.fail "FIFO evidence must remain unreadable")

let test_changed_during_read_maps_to_typed_unreadable_reason () =
  Alcotest.(check string)
    "exact-read race remains typed"
    "changed_during_read"
    (VS.evidence_read_failure_of_owned_read_failure
       (Fs_compat.Filesystem_identity_changed { path = "artifact.txt" })
     |> VS.evidence_read_failure_code)

let test_submitted_evidence_requires_exact_task_assignment_identity () =
  with_eio_temp_dir (fun base_path ->
    let config = W.default_config base_path in
    ensure_keeper_meta config "omega";
    let artifact_dir =
      Filename.concat
        base_path
        ".masc/playground/docker/omega"
    in
    Fs_compat.mkdir_p artifact_dir;
    let artifact_path = Filename.concat artifact_dir "assignment.txt" in
    Fs_compat.save_file artifact_path "assignment-secret";
    let request_id = "vrf-assignment-authority" in
    let pending =
      match
        V.create_request
          ~base_path
          ~request_id
          ~task_id:"task-001"
          ~output:
            (`Assoc
                [ ( "submitted_evidence"
                  , captured_evidence_json
                      ~base_path
                      ~worker:"omega"
                      [ "artifact:assignment.txt" ] )
                ])
          ~criteria:[ "inspect artifact" ]
          ~worker:"omega"
          ()
      with
      | Ok request -> request
      | Error detail -> Alcotest.fail detail
    in
    let check_unavailable label = function
      | VS.Evidence_unavailable _ -> ()
      | _ -> Alcotest.fail label
    in
    (match
       inspect_evidence
         ~base_path
         ~request_id:pending.id
         ()
     with
     | VS.Evidence_available _ -> ()
     | _ -> Alcotest.fail "pending evidence must be available to the completion authority");
    check_unavailable
      "task id mismatch must not expose bytes"
      (inspect_evidence
         ~task_id:"task-other"
         ~base_path
         ~request_id:pending.id
         ());
    check_unavailable
      "producer mismatch must not expose bytes"
      (inspect_evidence
         ~task_worker:"keeper-other-agent"
         ~base_path
         ~request_id:pending.id
         ()))

let suites =
  [ ( "submitted evidence"
    , [ Alcotest.test_case "submitted evidence authority-scoped and contained" `Quick
        test_submitted_evidence_inspection_is_authority_scoped_and_contained
      ; Alcotest.test_case "submit snapshot resolves Docker relative refs" `Quick
        test_submit_snapshot_resolves_docker_relative_artifact_and_explicit_note
      ; Alcotest.test_case "submit snapshot is immutable and cwd-independent" `Quick
        test_submit_snapshot_survives_mutation_deletion_and_authority_cwd
      ; Alcotest.test_case "submit snapshot rejects traversal and symlink escape" `Quick
        test_submit_snapshot_rejects_relative_traversal_and_symlink_escape
      ; Alcotest.test_case "submit snapshot rejects bare and absolute refs" `Quick
        test_submit_snapshot_rejects_bare_and_absolute_references
      ; Alcotest.test_case "submitted evidence rejects cross playground" `Quick
        test_submitted_evidence_inspection_rejects_cross_playground_path
      ; Alcotest.test_case "submitted evidence stores a large text whole" `Quick
        test_submitted_evidence_stores_a_large_text_whole
      ; Alcotest.test_case "submitted evidence refuses a text over the ceiling" `Quick
        test_submitted_evidence_refuses_a_text_over_the_ceiling
      ; Alcotest.test_case "submitted evidence stores a text at the ceiling" `Quick
        test_submitted_evidence_stores_a_text_at_the_ceiling
      ; Alcotest.test_case "submitted evidence names a blob store failure" `Quick
        test_submitted_evidence_names_a_blob_store_failure
      ; Alcotest.test_case "transport projection omits a stored body" `Quick
        test_transport_projection_omits_a_stored_body
      ; Alcotest.test_case "transport projection bounds the evidence total" `Quick
        test_transport_projection_bounds_the_evidence_total
      ; Alcotest.test_case "transport projection keeps the most items it can" `Quick
        test_transport_projection_keeps_the_most_items_it_can
      ; Alcotest.test_case "submitted evidence rejects unknown artifact field" `Quick
        test_submitted_evidence_rejects_unknown_artifact_field
      ; Alcotest.test_case "submitted evidence rejects the old truncation flag" `Quick
        test_submitted_evidence_rejects_the_old_truncated_artifact
      ; Alcotest.test_case "submitted evidence rejects malformed UTF-8" `Quick
        test_submitted_evidence_rejects_malformed_utf8
      ; Alcotest.test_case "submitted evidence rejects symlink and FIFO" `Quick
        test_submitted_evidence_rejects_symlink_escape_and_fifo
      ; Alcotest.test_case "submitted evidence race remains typed" `Quick
        test_changed_during_read_maps_to_typed_unreadable_reason
      ; Alcotest.test_case "submitted evidence requires exact assignment identity" `Quick
        test_submitted_evidence_requires_exact_task_assignment_identity
      ] )
  ]
