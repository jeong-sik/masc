(** Explicit Memory writes through the Keeper's write tool. *)

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current
module Render = Masc.Keeper_memory_os_render

let ordinary_facts_for ~keeper_id ~keepers_dir =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok None -> Ok []
  | Ok (Some snapshot) -> Ok snapshot.Current.facts
  | Error message -> Error message
;;

external unsetenv : string -> unit = "masc_test_unsetenv"

let recall_history config ~keeper =
  Dated_jsonl.open_store
    (Dated_jsonl.Store.keeper
       (Masc.Workspace.dated_store_root config)
       ~keeper
       Memory_recall_artifacts)

let make_args ~title ~content =
  `Assoc [ "title", `String title; "content", `String content ]
;;

let make_source_args ~title ~content ~source_path =
  `Assoc
    [ "title", `String title
    ; "content", `String content
    ; "source_path", `String source_path
    ]
;;

let make_derived_args ~content ~rule_id ~premise_ids =
  `Assoc
    [ "content", `String content
    ; "rule_id", `String rule_id
    ; "premise_ids", `List (List.map (fun premise_id -> `String premise_id) premise_ids)
    ]
;;

let make_retract_args ~memory_id ~reason =
  `Assoc [ "memory_id", `String memory_id; "reason", `String reason ]
;;

let memory_id digit = "sha256:" ^ String.make 64 digit

let error_label = Runtime.memory_write_error_kind_to_string

let assert_invalid ~expected = function
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.(check string) "error kind" expected (error_label error_kind)
  | Runtime.Memory_write_ok _ ->
    Alcotest.failf "expected invalid memory write: %s" expected
;;

let assert_ok ~body = function
  | Runtime.Memory_write_ok valid ->
    Alcotest.(check string) "body" body valid.body
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.failf "unexpected validation error: %s" (error_label error_kind)
;;

(* [lstat], not [Sys.is_directory]: a symlink to a directory outside the
   temporary tree is removed as a link, never followed into. *)
let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path
    |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK; _ } ->
    Unix.unlink path
;;

let with_temp_dir f =
  let dir = Filename.temp_file "keeper-memory-write-" ".tmp" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)
;;

let with_env name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      (match previous with
       | Some old -> Unix.putenv name old
       | None -> unsetenv name);
      Config_dir_resolver.reset ())
    f
;;

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String name
        ; "trace_id", `String ("trace-" ^ name)
        ])
  with
  | Error error -> Alcotest.fail ("meta fixture failed: " ^ error)
  | Ok meta ->
    let usage = { meta.runtime.usage with total_turns = 7 } in
    { meta with runtime = { meta.runtime with usage } }
;;

(* The Memory tools write through the Keeper's Memory writer, so every case
   runs in an Eio loop and a Keeper gets its writer before its first tool
   call. *)
let tool_case name speed body =
  Alcotest.test_case name speed (Masc_test_deps.Memory_tool_case.run body)
;;

let empty_ctx () = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:""

let write_tool ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~args =
  Masc_test_deps.Memory_tool_case.writer ~config meta.name;
  Runtime.keeper_memory_write_with_outcome ~config ~meta ~args
;;

let retract_tool ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~args =
  Masc_test_deps.Memory_tool_case.writer ~config meta.name;
  Runtime.keeper_memory_retract_with_outcome ~config ~meta ~args
;;

let json_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some value -> value
     | None -> Alcotest.failf "missing JSON field: %s" key)
  | _ -> Alcotest.fail "expected JSON object"
;;

let string_field key json =
  match json_field key json with
  | `String value -> value
  | _ -> Alcotest.failf "expected string field: %s" key
;;

let int_field key json =
  match json_field key json with
  | `Int value -> value
  | _ -> Alcotest.failf "expected int field: %s" key
;;

let string_list_field key json =
  match json_field key json with
  | `List values ->
    List.map
      (function
        | `String value -> value
        | _ -> Alcotest.failf "expected string list field: %s" key)
      values
  | _ -> Alcotest.failf "expected list field: %s" key
;;

let match_texts json =
  match json_field "matches" json with
  | `List matches ->
    List.map
      (function
        | `Assoc _ as match_json -> string_field "text" match_json
        | _ -> Alcotest.fail "expected a match object")
      matches
  | _ -> Alcotest.fail "expected matches array"
;;

let check_current_search_selection
    ?(source_unverified = 0)
    ?(source_changed = 0)
    ~eligible
    ~offset
    ~reasons
    response
  =
  let expected =
    `Assoc
      [ "eligible_matches", `Int eligible
      ; "page_offset", `Int offset
      ; "source_unverified", `Int source_unverified
      ; "source_changed", `Int source_changed
      ; "duplicate_matches_removed", `Int 0
      ; "match_reasons", `List (List.map (fun reason -> `String reason) reasons)
      ]
  in
  let actual = json_field "selection_evidence" response in
  if not (Yojson.Safe.equal expected actual)
  then Alcotest.failf "selection evidence: expected %s, got %s"
    (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)
;;

let check_no_search_selection response =
  match response with
  | `Assoc fields ->
    Alcotest.(check bool) "scope without current search evidence omits the field" false
      (List.mem_assoc "selection_evidence" fields)
  | _ -> Alcotest.fail "memory search result must be an object"
;;

let contains ~needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop index =
    if index + needle_length > haystack_length
    then false
    else if String.sub haystack index needle_length = needle
    then true
    else loop (index + 1)
  in
  needle_length = 0 || loop 0
;;

let fact claim : Masc.Keeper_memory_os_types.fact =
  let now = Time_compat.now () in
  Masc.Keeper_memory_os_types.observed ~claim
    ~category:Masc.Keeper_memory_os_types.Fact ~now
    ~origin:{ kind = Masc.Keeper_memory_os_types.Authored; trace_id = "" }
;;

let current_facts ~keepers_dir ~keeper_id =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok None -> []
  | Ok (Some snapshot) -> snapshot.facts
  | Error detail -> Alcotest.fail detail
;;

let write_current_snapshot ~keepers_dir ~keeper_id ~revision ~now ~source ~facts () =
  Fs_compat.mkdir_p keepers_dir;
  let snapshot : Current.t =
    { revision
    ; updated_at = now
    ; source
    ; facts
    ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
    }
  in
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  match Fs_compat.save_file_atomic path (Yojson.Safe.to_string (Current.to_json snapshot)) with
  | Ok () -> snapshot
  | Error detail -> Alcotest.fail detail
;;

let replace_current_facts ?expected_revision ~keepers_dir ~keeper_id facts =
  let current_rev =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok None -> 0
    | Ok (Some snap) -> snap.revision
    | Error detail -> Alcotest.fail detail
  in
  (match expected_revision with
   | Some expected when expected <> current_rev ->
     Alcotest.failf "expected revision %d, found %d" expected current_rev
   | Some _ | None -> ());
  ignore
    (write_current_snapshot
       ~keepers_dir
       ~keeper_id
       ~revision:(current_rev + 1)
       ~now:(Time_compat.now ())
       ~source:{ Current.kind = Current.Librarian; trace_id = "seed" }
       ~facts
       ())
;;

let seed_current ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) claim =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Masc.Workspace.base_path in
  let value = fact claim in
  let existing = current_facts ~keepers_dir ~keeper_id:meta.name in
  let id = Masc.Keeper_memory_os_types.memory_id value in
  let facts =
    if List.exists (fun f -> String.equal (Masc.Keeper_memory_os_types.memory_id f) id) existing
    then existing
    else existing @ [ value ]
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name facts;
  id
;;

(* A Board reference names where an observation was read. It is an observation
   source, so it cannot ride a derivation or a source-bound claim, and a comment
   needs its post. The ids are checked against the Board grammar only. *)
let test_board_reference_validation () =
  let post_id = "p-0123456789abcdef0123456789abcdef" in
  let comment_id = "c-0123456789abcdef0123456789abcdef" in
  let board_ref ?comment_id post_id =
    match Masc.Keeper_memory_os_types.board_ref_of_ids ~post_id ~comment_id with
    | Ok board -> board
    | Error error ->
      Alcotest.failf
        "board ref fixture: %s"
        (Masc.Keeper_memory_os_types.wire_error_to_string error)
  in
  let board_args ?comment_id ?(content = "read on the board") extra =
    `Assoc
      ([ "content", `String content; "board_post_id", `String post_id ]
       @ (match comment_id with
          | None -> []
          | Some comment_id -> [ "board_comment_id", `String comment_id ])
       @ extra)
  in
  (match Runtime.validate_memory_write_args (board_args []) with
   | Runtime.Memory_write_ok { basis; _ } ->
     Alcotest.(check bool)
       "post reference is an observation from the board"
       true
       (basis
        = Masc.Keeper_memory_os_types.Observed
            (Masc.Keeper_memory_os_types.Board (board_ref post_id)))
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "post reference rejected: %s" (error_label error_kind));
  (match Runtime.validate_memory_write_args (board_args ~comment_id []) with
   | Runtime.Memory_write_ok { basis; _ } ->
     Alcotest.(check bool)
       "comment reference carries the comment id"
       true
       (basis
        = Masc.Keeper_memory_os_types.Observed
            (Masc.Keeper_memory_os_types.Board (board_ref ~comment_id post_id)))
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "comment reference rejected: %s" (error_label error_kind));
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_post_id", `String "p-1 2" ])
  |> assert_invalid ~expected:"board_ref_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_post_id", `List [] ])
  |> assert_invalid ~expected:"board_ref_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "x"; "board_comment_id", `String comment_id ])
  |> assert_invalid ~expected:"board_comment_without_post";
  Runtime.validate_memory_write_args
    (board_args
       [ "rule_id", `String "rule"; "premise_ids", `List [ `String (memory_id 'a') ] ])
  |> assert_invalid ~expected:"board_ref_with_derivation_unsupported";
  Runtime.validate_memory_write_args (board_args [ "source_path", `String "notes.md" ])
  |> assert_invalid ~expected:"board_ref_with_source_path_unsupported";
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"plain")
  |> function
  | Runtime.Memory_write_ok { basis; _ } ->
    Alcotest.(check bool)
      "no board field means the transcript"
      true
      (basis
       = Masc.Keeper_memory_os_types.Observed Masc.Keeper_memory_os_types.Transcript)
  | Runtime.Memory_write_invalid { error_kind; _ } ->
    Alcotest.failf "plain write rejected: %s" (error_label error_kind)
;;

let test_validation_taxonomy () =
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"")
  |> assert_invalid ~expected:"content_empty";
  Runtime.validate_memory_write_args
    (make_source_args ~title:"" ~content:"body" ~source_path:"   ")
  |> assert_invalid ~expected:"source_path_invalid";
  Runtime.validate_memory_write_args
    (`Assoc
       [ "title", `String ""
       ; "content", `String "body"
       ; "source_path", `List []
       ])
  |> assert_invalid ~expected:"source_path_invalid";
  Runtime.validate_memory_write_args
    (`Assoc [ "content", `String "derived"; "rule_id", `String "rule" ])
  |> assert_invalid ~expected:"derivation_incomplete";
  Runtime.validate_memory_write_args
    (make_derived_args
       ~content:"derived"
       ~rule_id:"rule"
       ~premise_ids:[ memory_id 'a'; memory_id 'a' ])
  |> assert_invalid ~expected:"derivation_invalid";
  List.iter
    (fun premise_id ->
       Runtime.validate_memory_write_args
         (make_derived_args
            ~content:"derived"
            ~rule_id:"rule"
            ~premise_ids:[ premise_id ])
       |> assert_invalid ~expected:"derivation_invalid")
    [ "sha256:" ^ String.make 63 'a'
    ; "sha256:" ^ String.make 65 'a'
    ; "sha256:" ^ String.make 64 'A'
    ; memory_id 'a' ^ "\n"
    ];
  Runtime.validate_memory_write_args
    (`Assoc
       [ "content", `String "derived"
       ; "rule_id", `String "rule"
       ; "premise_ids", `List [ `String (memory_id 'a') ]
       ; "source_path", `String "evidence.txt"
       ])
  |> assert_invalid ~expected:"derived_source_path_unsupported"
;;

let mentions ~what text =
  let width = String.length what
  and length = String.length text in
  let rec scan index =
    index + width <= length
    && (String.equal (String.sub text index width) what || scan (index + 1))
  in
  scan 0
;;

(* A refusal that named only its kind left the model to pick a field, and the
   pick was to drop the derivation: of the 54 derivation refusals in
   2026-09-01..15, one was later written again with rule_id and premise_ids
   intact. The refusal has to name the field and what it takes. *)
let test_a_refused_derivation_names_the_field_and_what_it_takes () =
  let refusal args =
    match Runtime.validate_memory_write_args args with
    | Runtime.Memory_write_ok _ -> Alcotest.failf "expected a refused derivation"
    | Runtime.Memory_write_invalid { error_kind; _ } ->
      let fields = Runtime.memory_write_rejection_fields error_kind in
      let string_field name =
        match List.assoc_opt name fields with
        | Some (`String value) -> value
        | Some _ | None ->
          Alcotest.failf "%s refusal carries no %s" (error_label error_kind) name
      in
      string_field "rejected_field", string_field "expected"
  in
  let derived premise_ids =
    make_derived_args ~content:"derived" ~rule_id:"rule" ~premise_ids
  in
  let check_field what expected args =
    Alcotest.(check string) what expected (fst (refusal args))
  in
  check_field
    "a rule without premises names premise_ids"
    "premise_ids"
    (`Assoc [ "content", `String "derived"; "rule_id", `String "rule" ]);
  check_field
    "premises without a rule name rule_id"
    "rule_id"
    (`Assoc
       [ "content", `String "derived"
       ; "premise_ids", `List [ `String (memory_id 'a') ]
       ]);
  check_field
    "a blank rule names rule_id"
    "rule_id"
    (make_derived_args
       ~content:"derived"
       ~rule_id:"  "
       ~premise_ids:[ memory_id 'a' ]);
  check_field "an empty premise list names premise_ids" "premise_ids" (derived []);
  (* The index is the element that broke, not the first one. *)
  check_field
    "a repeated premise names the repeat"
    "premise_ids[1]"
    (derived [ memory_id 'a'; memory_id 'a' ]);
  check_field
    "a premise that is not a memory identity names its own position"
    "premise_ids[1]"
    (derived [ memory_id 'a'; "mem_01K4Z5BGD2FC555J0HVRNQ3959" ]);
  (* What the model actually needs: the value it sent back, the shape it
     missed, and a tool that hands out a real one. The shape is quoted from the
     predicate, so changing the grammar without the sentence fails here. *)
  let _, expected = refusal (derived [ "premise-1" ]) in
  Alcotest.(check bool)
    "the refusal quotes the value it rejected"
    true
    (mentions ~what:"premise-1" expected);
  Alcotest.(check bool)
    "the refusal states the shape the predicate accepts"
    true
    (mentions ~what:Masc.Keeper_memory_os_types.memory_id_shape expected);
  Alcotest.(check bool)
    "the refusal names a tool that returns one"
    true
    (mentions ~what:"keeper_memory_search" expected)
;;

let test_retract_validation_taxonomy () =
  let error_label = Runtime.memory_retract_error_kind_to_string in
  let assert_invalid expected = function
    | Runtime.Memory_retract_invalid kind ->
      Alcotest.(check string) "retract error kind" expected (error_label kind)
    | Runtime.Memory_retract_ok _ ->
      Alcotest.failf "expected invalid memory retraction: %s" expected
  in
  Runtime.validate_memory_retract_args
    (make_retract_args ~memory_id:"not-an-id" ~reason:"incorrect")
  |> assert_invalid "memory_id_invalid";
  Runtime.validate_memory_retract_args
    (make_retract_args ~memory_id:(memory_id 'a') ~reason:"   ")
  |> assert_invalid "reason_empty";
  match
    Runtime.validate_memory_retract_args
      (make_retract_args ~memory_id:(memory_id 'a') ~reason:"  corrected  ")
  with
  | Runtime.Memory_retract_ok { memory_id = identity; reason } ->
    Alcotest.(check string) "exact identity" (memory_id 'a') identity;
    Alcotest.(check string) "normalized reason" "corrected" reason
  | Runtime.Memory_retract_invalid kind ->
    Alcotest.failf "valid memory retraction rejected: %s" (error_label kind)
;;

let test_valid_body_composition () =
  Runtime.validate_memory_write_args (make_args ~title:"" ~content:"body")
  |> assert_ok ~body:"body";
  Runtime.validate_memory_write_args
    (make_args ~title:"hook" ~content:"body text")
  |> assert_ok ~body:"**hook** body text";
  let large_title = String.make 256 't' in
  let large_content = String.make 8192 'c' in
  Runtime.validate_memory_write_args
    (make_args ~title:large_title ~content:large_content)
  |> assert_ok ~body:(Printf.sprintf "**%s** %s" large_title large_content);
  (match
     Runtime.validate_memory_write_args
       (make_derived_args
          ~content:"derived"
          ~rule_id:"rule"
          ~premise_ids:[ memory_id 'a'; memory_id 'b' ])
   with
   | Runtime.Memory_write_ok
       { basis = Masc.Keeper_memory_os_types.Derived [ derivation ]; _ } ->
     Alcotest.(check string) "rule identity" "rule" derivation.rule_id;
     Alcotest.(check (list string))
       "exact premise identities"
       [ memory_id 'a'; memory_id 'b' ]
       derivation.premise_ids
   | Runtime.Memory_write_ok _ -> Alcotest.fail "derived input decoded as observed"
   | Runtime.Memory_write_invalid { error_kind; _ } ->
     Alcotest.failf "unexpected validation error: %s" (error_label error_kind))
;;

(* A plain observation commits to the current snapshot and is recallable
   immediately. *)
let test_an_ordinary_write_lands_in_current_memory () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "ordinary-write" in
  let args = make_args ~title:"t" ~content:"the standby region is eu-west-2" in
  let receipt =
    (write_tool ~config ~meta ~args)
      .Masc.Keeper_tool_execution.raw_output
  in
  let json = Yojson.Safe.from_string receipt in
  Alcotest.(check string) "the write lands in current Memory"
    "persisted_current_snapshot" (string_field "outcome" json);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Alcotest.(check int) "the fact is recallable immediately" 1
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))

(* Writing a claim Memory already holds moves the snapshot's stamps and nothing
   else, so the repeat guard reads every such rewrite as the same answer. *)
let test_a_rewrite_receipt_has_the_same_answer () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "rewrite-answer" in
  let args = make_args ~title:"t" ~content:"the deployment region is eu-west-1" in
  let write () =
    (write_tool ~config ~meta ~args)
      .Masc.Keeper_tool_execution.raw_output
  in
  let fingerprint receipt =
    match
      Masc.Keeper_tool_progress_identity.digest_tool_io
        ~tool_name:"keeper_memory_write" ~input:args ~output_text:receipt ()
    with
    | Some io -> io.Masc.Keeper_tool_progress_identity.output_fingerprint
    | None -> Alcotest.fail "no fingerprint for a memory write receipt"
  in
  let first = write () in
  let second = write () in
  let third = write () in
  let disposition receipt = string_field "identity_disposition" (Yojson.Safe.from_string receipt) in
  Alcotest.(check string) "the first write inserts the claim" "inserted" (disposition first);
  Alcotest.(check string) "the second sees it again" "reobserved" (disposition second);
  Alcotest.(check string) "snapshot stamps cannot manufacture progress"
    (fingerprint second) (fingerprint third);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Alcotest.(check int) "Memory holds the claim once" 1
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))
;;

let test_write_comes_back_through_recall () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "durable-write" in
  let execution =
    write_tool
      ~config
      ~meta
      ~args:
        (make_args
           ~title:""
           ~content:"reasoning_content must be replayed unmodified")
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool)
    "write succeeds"
    true
    (match json_field "ok" response with
     | `Bool value -> value
     | _ -> false);
  Alcotest.(check string) "stored in the current snapshot" "current_memory_snapshot"
    (string_field "store" response);
  let recorded_at = string_field "recorded_at" response in
  Alcotest.(check bool) "receipt carries a UTC stamp" true
    (String.length recorded_at = 20 && String.ends_with ~suffix:"Z" recorded_at);
  let search () = Runtime.keeper_memory_search_json ~config ~meta
    ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
    ~args:(`Assoc ["query",`String "reasoning_content";"source",`String "current"])
    |> Yojson.Safe.from_string |> match_texts in
  Alcotest.(check (list string)) "the claim reaches demand recall"
    ["reasoning_content must be replayed unmodified"] (search ())
;;

(* The commit lines of a Keeper's commit log, oldest first. The Memory tools
   write through the Keeper's writer, whose record of a write is that log. *)
let commit_lines ~keepers_dir ~keeper_id : Masc.Librarian_log.commit list =
  let module Store = Masc.Librarian_log_store in
  match
    Store.fold
      (Store.path_for_keepers_dir ~keepers_dir ~keeper_id)
      ~init:[]
      ~f:(fun seen (scanned : Store.scanned) ->
        match scanned.line with
        | Ok (Committed commit) -> commit :: seen
        | Ok (Started _) -> seen
        | Error (_ : Store.undecodable) -> Alcotest.fail "a commit log line does not decode")
  with
  | Ok seen -> List.rev seen
  | Error error -> Alcotest.fail (Masc.Private_jsonl_scan.error_to_string error)
;;

(* Each fact a commit removed, with why it left. *)
let removed_by (commit : Masc.Librarian_log.commit) =
  List.map
    (fun ((fact : Masc.Keeper_memory_os_types.fact), (removal : Masc.Librarian_effects.removal)) ->
       ( Masc.Keeper_memory_os_types.memory_id fact
       , match removal with
         | Retracted { by = Keeper; reason } -> "retracted by the keeper: " ^ reason
         | Retracted { by = Operator operator; reason } ->
           "retracted by " ^ operator ^ ": " ^ reason
         | Support_lost { missing } -> "support lost: " ^ String.concat "," missing
         | Superseded_by successor -> "superseded by " ^ successor
         | Dropped { reason } -> "dropped: " ^ reason
         | Merged_into successor -> "merged into " ^ successor
         | Revised_into successor -> "revised into " ^ successor
         | Molted { reason } -> "molted: " ^ reason ))
    commit.effects.removed
;;

let test_retract_cascades_through_public_tool_and_journals_reason () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "retract-support-chain" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let write args =
    write_tool ~config ~meta ~args
    |> fun execution ->
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  let first_id = seed_current ~config ~meta "manifest selects region A" in
  let second_id = seed_current ~config ~meta "region A capacity is healthy" in
  let conclusion =
    write
      (make_derived_args
         ~content:"deployment may proceed"
         ~rule_id:"deployment_ready"
         ~premise_ids:[ first_id; second_id ])
  in
  let conclusion_id = string_field "memory_id" conclusion in
  let consequence =
    write
      (make_derived_args
         ~content:"announce the rollout"
         ~rule_id:"announce_when_ready"
         ~premise_ids:[ conclusion_id ])
  in
  let consequence_id = string_field "memory_id" consequence in
  let execution =
    retract_tool
      ~config
      ~meta
      ~args:
        (make_retract_args
           ~memory_id:first_id
           ~reason:"manifest now selects region B")
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool)
    "retraction succeeds"
    true
    (json_field "ok" response = `Bool true);
  Alcotest.(check (list string))
    "direct target and both unsupported conclusions are removed"
    [ first_id; conclusion_id; consequence_id ]
    (string_list_field "removed_memory_ids" response);
  let invalidations =
    match json_field "support_invalidations" response with
    | `List values -> values
    | _ -> Alcotest.fail "support_invalidations is not a list"
  in
  Alcotest.(check (list string))
    "receipt names cascaded identities"
    [ conclusion_id; consequence_id ]
    (List.map (string_field "memory_id") invalidations);
  Alcotest.(check (list string))
    "first conclusion names the direct missing premise"
    [ first_id ]
    (string_list_field "missing_premise_ids" (List.hd invalidations));
  Alcotest.(check (list string))
    "second conclusion names its now-missing conclusion premise"
    [ conclusion_id ]
    (string_list_field "missing_premise_ids" (List.nth invalidations 1));
  (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
   | Ok (Some snapshot) ->
     Alcotest.(check int)
       "receipt revision names the committed snapshot"
       snapshot.Current.revision
       (int_field "revision" response)
   | Ok None -> Alcotest.fail "successful memory retract left no current snapshot"
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (list string))
    "recall authority retains only the independent observation"
    [ second_id ]
    (current_facts ~keepers_dir ~keeper_id:meta.name
     |> List.map Masc.Keeper_memory_os_types.memory_id);
  (* The two premises were in the snapshot the writer's store opened on. The
     two derived writes and the retraction are its commit lines. *)
  let commits = commit_lines ~keepers_dir ~keeper_id:meta.name in
  Alcotest.(check int) "two writes and one retract are commit lines" 3 (List.length commits);
  (match List.rev commits with
   | retraction :: _ ->
     Alcotest.(check (list (pair string string)))
       "the line keeps each removed fact with why it left"
       [ first_id, "retracted by the keeper: manifest now selects region B"
       ; conclusion_id, "support lost: " ^ first_id
       ; consequence_id, "support lost: " ^ conclusion_id
       ]
       (removed_by retraction)
   | [] -> Alcotest.fail "no commit line");
  (* source=dropped reads the same line: each fact that left with nothing in
     its place, with why. *)
  let dropped =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String ""; "source", `String "dropped"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  check_no_search_selection dropped;
  (match json_field "matches" dropped with
   | `List rows ->
     Alcotest.(check (list (pair string string)))
       "the retracted fact and the two conclusions that lost their premise"
       [ first_id, "retracted"; conclusion_id, "support_lost"; consequence_id, "support_lost" ]
       (List.map (fun row -> string_field "memory_id" row, string_field "removal" row) rows);
     (match rows with
      | first :: _ ->
        Alcotest.(check string) "the reason the Keeper gave"
          "manifest now selects region B" (string_field "reason" first);
        Alcotest.(check string) "and who removed it" "keeper" (string_field "removed_by" first)
      | [] -> Alcotest.fail "no dropped row")
   | _ -> Alcotest.fail "matches is a list");
  let revision_before_missing = int_field "revision" response in
  let missing =
    retract_tool
      ~config
      ~meta
      ~args:
        (make_retract_args
           ~memory_id:first_id
           ~reason:"duplicate retraction must not commit")
  in
  let missing_json =
    missing.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "missing fact is typed"
    "fact_not_found"
    (string_field "error_kind" missing_json);
  Alcotest.(check bool)
    "missing fact is proven before domain effect"
    true
    (missing.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  Alcotest.(check string)
    "the refusal tells the model nothing committed"
    (Tool_result.failure_effect_disposition_to_string Tool_result.Proven_pre_effect)
    (string_field "effect_disposition" missing_json);
  let current =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "retract snapshot disappeared"
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check int) "missing target does not advance revision" revision_before_missing current.revision;
  Alcotest.(check int)
    "missing target does not append a commit line"
    3
    (List.length (commit_lines ~keepers_dir ~keeper_id:meta.name))
;;

let test_derived_write_uses_exact_premise_receipt () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "derived-write" in
  let write args =
    write_tool ~config ~meta ~args
  in
  let premise_id = seed_current ~config ~meta "dependency failed" in
  let conclusion =
    write
      (make_derived_args
         ~content:"rollout is blocked"
         ~rule_id:"RULE_ID_MUST_STAY_OUT_OF_WRITE_RECEIPT"
         ~premise_ids:[ premise_id ])
  in
  let response =
    conclusion.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "derived write succeeds" true
    (json_field "ok" response = `Bool true);
  let basis = json_field "basis" response in
  Alcotest.(check string) "receipt declares derived basis" "derived"
    (string_field "kind" basis);
  Alcotest.(check int) "one proof path" 1 (int_field "proof_count" basis);
  Alcotest.(check bool) "raw rule identity omitted from write receipt" false
    (String_util.contains_substring
       conclusion.Masc.Keeper_tool_execution.raw_output
       "RULE_ID_MUST_STAY_OUT_OF_WRITE_RECEIPT");
  let stored =
    current_facts
      ~keepers_dir:
        (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
      ~keeper_id:meta.name
  in
  Alcotest.(check int) "premise and conclusion persist" 2 (List.length stored);
  Alcotest.(check string) "conclusion receipt resolves exact fact"
    (string_field "memory_id" response)
    (Masc.Keeper_memory_os_types.memory_id (List.nth stored 1))
;;

let test_unsupported_derived_write_is_proven_pre_effect () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unsupported-derived-write" in
  let execution =
    write_tool
      ~config
      ~meta
      ~args:
        (make_derived_args
           ~content:"unsupported conclusion"
           ~rule_id:"requires_missing"
           ~premise_ids:[ memory_id 'c' ])
  in
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string) "typed rejection" "unsupported_derivation"
    (string_field "error_kind" response);
  Alcotest.(check string) "the payload names the field to change" "premise_ids"
    (string_field "rejected_field" response);
  Alcotest.(check bool) "no snapshot effect is possible" true
    (execution.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  Alcotest.(check int) "no ordinary fact was persisted" 0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name))
;;

let test_demand_recall_does_not_materialize_or_verify_all_memory () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "demand-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let claim = "Remember the deployment decision only when it is relevant." in
  let memory_id = seed_current ~config ~meta claim in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "deployment.txt" in
  let host_path = Filename.concat sandbox_root source_path in
  Fs_compat.save_file host_path "old bytes";
  let source_claim = "The source-bound deployment claim is not a standing instruction." in
  let write = write_tool ~config ~meta
      ~args:(make_source_args ~title:"" ~content:source_claim ~source_path) in
  Alcotest.(check bool) "source write succeeds" true
    (json_field "ok" (Yojson.Safe.from_string write.raw_output) = `Bool true);
  let source_file = Masc.Keeper_memory_source_current.path_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name in
  let before = Fs_compat.load_file source_file in
  Fs_compat.save_file host_path "changed bytes";
  let render ~search ~reader ~now =
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_search_available:search ~artifact_reader_available:reader
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get in
  let prompt = render ~search:true ~reader:true ~now:100. in
  Alcotest.(check bool) "notice injects frozen-epoch Tier-1 ordinary digest" true
    (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" prompt
     && contains ~needle:("memory_id=" ^ memory_id) prompt
     && contains ~needle:claim prompt
     && not (contains ~needle:"bodies omitted" prompt));
  List.iter (fun text -> Alcotest.(check bool) "notice omits deferred source claim bodies and paths" false
      (contains ~needle:text prompt)) [source_claim; source_path];
  Alcotest.(check string) "prompt preparation performs no source invalidation write"
    before (Fs_compat.load_file source_file);
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
  Alcotest.(check bool) "default recall publishes no current artifact pin" false
    (Sys.file_exists (Filename.concat keeper_dir "memory-recall-current.json"));
  Alcotest.(check bool) "default recall creates no complete blob store" false
    (Sys.file_exists (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path)));
  Alcotest.(check string) "reader availability does not change a search notice" prompt
    (render ~search:true ~reader:false ~now:200.);
  let no_tools = render ~search:false ~reader:false ~now:200. in
  Alcotest.(check bool) "retrieval-less fallback keeps frozen-epoch Tier-1 ordinary digest" true
    (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" no_tools
     && contains ~needle:claim no_tools
     && not (contains ~needle:"bodies omitted" no_tools));
  List.iter (fun text -> Alcotest.(check bool) "retrieval-less fallback omits deferred source claims" false
      (contains ~needle:text no_tools)) [source_claim; source_path];
  Alcotest.(check bool) "retrieval-less state explicitly withdraws prior authority" true
    (contains ~needle:"Memory retrieval is unavailable" no_tools
     && contains ~needle:"this notice verifies no claim" no_tools);
  Alcotest.(check string) "notice is independent of wall clock" prompt
    (render ~search:true ~reader:true ~now:300.);
  let cache_path =
    Masc.Keeper_memory_digest.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name
  in
  let fields = match Yojson.Safe.from_string (Fs_compat.load_file cache_path) with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "expected a digest cache object"
  in
  let previous_format =
    `Assoc (("rendered", `String "digest without fact identities")
            :: List.remove_assoc "format_version" (List.remove_assoc "rendered" fields))
  in
  Fs_compat.save_file cache_path (Yojson.Safe.to_string previous_format);
  Alcotest.(check string) "an old digest cache is rebuilt for the same snapshot" prompt
    (render ~search:true ~reader:true ~now:400.);
  (* Construct request access from the offered surface: a deferred name alone
     cannot promise that selection can be loaded. None of these notice requests
     should inspect the changed source or materialize its stored claim. *)
  let tool name = Agent_core.Tool.create ~name ~description:"notice fixture"
      ~parameters:[] (fun _ -> Alcotest.fail "notice must not execute a tool") in
  let select = tool "keeper_memory_select" in
  let loader = tool "keeper_tool_search" in
  let key = "MASC_TEST_MEMORY_NOTICE_KEY" in
  let with_policy ~enabled ~excluded f =
    Masc_test_deps.with_process_env key (Some "synthetic-notice-key") @@ fun () ->
    Masc_test_deps.with_typesafeai_policy
      {(Masc_test_deps.shipped_typesafeai ()) with
       lane_enabled=true; workspace_memory_selection_enabled=enabled;
       excluded_keepers=(if excluded then [meta.name] else []);
       destinations=({Runtime_schema.endpoint="http://127.0.0.1:1";
                      model="notice-only"; api_key_env=key},[])} f in
  let notice ~offered ~loader_alive ~search ~reader =
    let access = Masc.Keeper_request_tool_access.create ~offered
        ~deferred_names:["keeper_memory_select"] ~loader_alive in
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_select_route:(Masc.Keeper_request_tool_access.route access
        ~name:"keeper_memory_select")
      ~memory_search_available:search ~artifact_reader_available:reader
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:300. () |> Option.get in
  with_policy ~enabled:true ~excluded:false (fun () ->
    let direct = notice ~offered:[select] ~loader_alive:false ~search:false ~reader:true in
    Alcotest.(check bool) "select-only request offers purpose-scoped selection" true
      (contains ~needle:"Use keeper_memory_select" direct
       && contains ~needle:"current_decision versus comparison" direct);
    Alcotest.(check bool) "select-only request does not invent lexical access" false
      (contains ~needle:"keeper_memory_search" direct);
    let both = notice ~offered:[select] ~loader_alive:false ~search:true ~reader:false in
    Alcotest.(check bool) "selection also describes available lexical history" true
      (contains ~needle:"keeper_memory_search remains available for lexical lookup" both);
    let discoverable = notice ~offered:[loader] ~loader_alive:true ~search:false ~reader:true in
    Alcotest.(check bool) "live offered loader gives truthful discovery instruction" true
      (contains ~needle:"load keeper_memory_select, then call it" discoverable);
    List.iter (fun (offered, loader_alive) ->
      Alcotest.(check string) "unloadable selection preserves lexical notice" prompt
        (notice ~offered ~loader_alive ~search:true ~reader:true);
      Alcotest.(check string) "unloadable selection preserves no-tool notice" no_tools
        (notice ~offered ~loader_alive ~search:false ~reader:false))
      [([loader],false); ([],true); ([],false)];
    List.iter (fun body ->
      Alcotest.(check bool) "selection notice injects frozen-epoch Tier-1 ordinary digest" true
        (contains ~needle:"Current ordinary memory digest (epoch revision=1; 1 stored facts;" body
         && contains ~needle:claim body
         && not (contains ~needle:"bodies omitted" body));
      List.iter (fun text ->
        Alcotest.(check bool) "selection notice omits deferred source bodies and paths" false
          (contains ~needle:text body)) [source_claim; source_path])
      [direct; both; discoverable]);
  List.iter (fun (enabled, excluded) ->
    with_policy ~enabled ~excluded (fun () ->
      Alcotest.(check string) "policy denial preserves lexical fallback" prompt
        (notice ~offered:[select] ~loader_alive:false ~search:true ~reader:true);
      Alcotest.(check string) "policy denial cannot advertise selection without other tools" no_tools
        (notice ~offered:[loader] ~loader_alive:true ~search:false ~reader:false)))
    [(false,false);(true,true)];
  Alcotest.(check string) "all selection notices leave changed-source state untouched"
    before (Fs_compat.load_file source_file);
  List.iter (fun path -> Alcotest.(check bool) "notice creates no artifact or evaluation journal"
      false (Sys.file_exists path))
    [Filename.concat keeper_dir "memory-recall-current.json";
     Filename.concat keeper_dir "memory-selection-evaluations.jsonl";
     Tool_blob_store.root_dir (Tool_blob_store.create ~base_path)];
  let search = Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["query", `String "deployment"; "limit", `Int 10])
      |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "demand search withholds changed source and keeps ordinary fact"
    [claim] (match_texts search);
  Alcotest.(check bool) "lookup revalidates and updates the changed source" false
    (String.equal before (Fs_compat.load_file source_file));
  with_policy ~enabled:false ~excluded:false (fun () ->
    let artifact_notice = notice ~offered:[select] ~loader_alive:false
        ~search:false ~reader:true in
    Alcotest.(check bool) "denied selection retains the offered artifact fallback" true
      (contains ~needle:"Use keeper_artifact_read" artifact_notice);
    let reference = List.hd (List.rev (String.split_on_char '\n' artifact_notice))
        |> Yojson.Safe.from_string |> Tool_output.normalized_artifact_ref_of_json in
    match reference with
    | Tool_output.Decoded_normalized_artifact_ref artifact ->
      let _, page = Masc.Keeper_artifact_read.handle_with_page
        ~base_path ~args:(`Assoc ["sha256", `String artifact.sha256]) in
      let body = match page with
        | Some page -> page.Masc.Keeper_artifact_read.content
        | None -> Alcotest.fail "expected readable memory recall artifact"
      in
      Alcotest.(check bool) "artifact shows the same ordinary identity" true
        (contains ~needle:("memory_id=" ^ memory_id) body)
    | _ -> Alcotest.fail "artifact-only fallback must publish a real artifact reference")
;;

let test_same_count_replacement_updates_notice_and_demand_search () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "revision-demand-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let old =
    { (fact "Deployment A17 remains under investigation.") with
      origin = { kind = Injected; trace_id = "librarian-write" }
    }
  in
  let old_id = Masc.Keeper_memory_os_types.memory_id old in
  let current = fact "Deployment A17 was investigated and is now resolved." in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [old];
  let read () = match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some value) -> value
    | Ok None -> Alcotest.fail "current snapshot missing"
    | Error detail -> Alcotest.fail detail in
  let render now = Masc.Keeper_memory_os_recall.render_if_enabled
    ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get in
  let before = read () in
  let first_notice = render 100. in
  Alcotest.(check string) "unchanged store does not change with time" first_notice (render 200.);
  Alcotest.(check bool) "initial frozen-epoch digest includes prior claim only" true
    (contains ~needle:(Printf.sprintf "revision=%d" before.revision) first_notice
     && contains ~needle:old.claim first_notice
     && contains ~needle:("memory_id=" ^ old_id) first_notice
     && not (contains ~needle:current.claim first_notice)
     && not (contains ~needle:"bodies omitted" first_notice));
  let execution = write_tool ~config ~meta
    ~args:(`Assoc ["content", `String current.claim; "supersedes", `String old_id]) in
  Alcotest.(check bool) "Keeper can supersede a Librarian fact using the recall ID" true
    (json_field "ok" (Yojson.Safe.from_string execution.raw_output) = `Bool true);
  let after = read () in
  let next_notice = render 400. in
  Alcotest.(check int) "replacement preserves count" (List.length before.facts) (List.length after.facts);
  Alcotest.(check bool) "same-count transition changes notice" true (first_notice <> next_notice);
  Alcotest.(check string) "successor epoch digest stays byte-stable across turns" next_notice (render 500.);
  Alcotest.(check bool) "notice identifies actual stored revision" true
    (contains ~needle:(Printf.sprintf "revision=%d" after.revision) next_notice);
  Alcotest.(check bool) "successor digest drops historical claim and renders current claim" true
    (not (contains ~needle:old.claim next_notice)
     && contains ~needle:current.claim next_notice
     && not (contains ~needle:"bodies omitted" next_notice));
  let search = Runtime.keeper_memory_search_json ~config ~meta
    ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
    ~args:(`Assoc ["query", `String "deployment"]) |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "demand lookup returns only the successor" [current.claim]
    (match_texts search)
;;

let test_search_revalidates_query_sources_only () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "selective-source-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let write path claim =
    Fs_compat.save_file (Filename.concat sandbox_root path) "original";
    let output = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    Alcotest.(check bool) "source write succeeds" true
      (json_field "ok" (Yojson.Safe.from_string output.raw_output) = `Bool true) in
  write "unrelated.txt" "The unrelated astronomy claim.";
  write "stale.txt" "Deployment stale candidate.";
  write "valid.txt" "Deployment valid candidate.";
  Fs_compat.save_file (Filename.concat sandbox_root "unrelated.txt") "changed";
  Fs_compat.save_file (Filename.concat sandbox_root "stale.txt") "changed";
  let read () = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source snapshot absent"
    | Error detail -> Alcotest.fail detail in
  let before = read () in
  let search query limit = Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["query", `String query; "limit", `Int limit])
      |> Yojson.Safe.from_string in
  let response = search "Deployment" 1 in
  Alcotest.(check (list string)) "stale match does not crowd out valid successor"
    ["Deployment valid candidate."] (match_texts response);
  check_current_search_selection ~source_changed:1 ~eligible:1 ~offset:0
    ~reasons:["whole_query"] response;
  let after = read () in
  Alcotest.(check (list string)) "only selected changed source is invalidated"
    ["stale.txt"] (List.map (fun (i : Source.invalidation) -> i.source_path) after.invalidations);
  Alcotest.(check bool) "unrelated stored claim survives without being read" true
    (List.exists (fun (fact : Source.fact) -> fact.source.path = "unrelated.txt") after.facts);
  let saved = Fs_compat.load_file (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name) in
  ignore (search "no matching celestial word" 5);
  Alcotest.(check string) "no-match search does not invalidate unrelated source"
    saved (Fs_compat.load_file (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name));
  Alcotest.(check int) "selected invalidation is one durable revision" (before.revision + 1) after.revision;
  ignore (search "astronomy" 5);
  Alcotest.(check bool) "later relevant lookup invalidates the unrelated changed source" true
    (List.exists (fun (i : Source.invalidation) -> i.source_path = "unrelated.txt") (read ()).invalidations)
;;

let test_source_locator_finds_claim_and_revalidates_only_named_files () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "locator-recall" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let first = "west/service.toml" and second = "east/service.toml" in
  let nearby = "old/service.toml.bak" and spaced = "docs/Release Notes.txt" in
  let set path bytes = Fs_compat.save_file (Filename.concat root path) bytes in
  let bind path claim =
    Fs_compat.mkdir_p (Filename.dirname (Filename.concat root path));
    set path "original";
    let result = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    Alcotest.(check bool) "file claim was written" true
      (json_field "ok" (Yojson.Safe.from_string result.raw_output) = `Bool true) in
  bind first "배포 리전은 서쪽이다.";
  bind second "다른 서비스의 설정이다.";
  bind nearby "An archived claim.";
  bind spaced "Reviewed.";
  set nearby "changed";
  let search ?(limit=10) scope query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String query; "source", `String scope; "limit", `Int limit])
    |> Yojson.Safe.from_string |> json_field "matches" |> Yojson.Safe.Util.to_list
    |> List.map (string_field "source_path") in
  List.iter (fun scope ->
    Alcotest.(check (list string)) "full path distinguishes files of the same name"
      [first] (search scope first);
    Alcotest.(check (list string)) "basename inside a multi-term query"
      [first;second] (search scope "service.toml region");
    Alcotest.(check (list string)) "whole filename can contain spaces"
      [spaced] (search scope "Release Notes.txt");
    Alcotest.(check (list string)) "an interior path component does not name a file"
      [] (search scope "old");
    Alcotest.(check (list string)) "case belongs to the file identity"
      [] (search scope "SERVICE.TOML"))
    ["current"; "all"];
  set first "changed";
  Alcotest.(check (list string)) "stale first file cannot crowd out verified second file"
    [second] (search ~limit:1 "all" "service.toml");
  let snapshot = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot | Ok None -> Alcotest.fail "missing source snapshot"
    | Error detail -> Alcotest.fail detail in
  Alcotest.(check (list string)) "directory and filename prefixes did not select the backup"
    [first] (List.map (fun (row : Source.invalidation) -> row.source_path) snapshot.invalidations)
;;

let test_search_retains_only_this_lookup_invalidations () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "file-invalidation-receipts" in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let on_disk path = Filename.concat root path in
  let changed = "a/service.toml" and missing = "b/service.toml" in
  let current = "c/service.toml" and unrelated = "ignored.toml" in
  let bind path claim =
    Fs_compat.mkdir_p (Filename.dirname (on_disk path));
    Fs_compat.save_file (on_disk path) ("initial bytes of " ^ path);
    let result = write_tool ~config ~meta
        ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) in
    string_field "source_sha256" (Yojson.Safe.from_string result.raw_output) in
  let changed_sha = bind changed "Obsolete west." in
  let missing_sha = bind missing "Obsolete east." in
  let _ = bind current "Current north." in
  let _ = bind unrelated "Separate claim." in
  let search scope query =
    Runtime.keeper_memory_search_with_outcome ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["source", `String scope; "query", `String query; "limit", `Int 1]) () in
  let rows receipt =
    json_field "invalidated_sources" receipt |> Yojson.Safe.Util.to_list in
  let row_signature row =
    string_field "source_path" row,
    (string_field "reason" row, string_field "previous_sha256" row) in
  Fs_compat.save_file (on_disk unrelated) "replaced first";
  let previous = search "current" unrelated in
  let single = Yojson.Safe.from_string previous.raw_output |> json_field "source_verification" in
  Alcotest.(check (list string)) "one removal fits inline" [unrelated]
    (List.map (string_field "source_path") (rows single));
  Alcotest.(check int) "inline receipt needs no blob" 0 (List.length previous.retained_artifacts);
  Fs_compat.save_file (on_disk changed) "changed bytes";
  Unix.unlink (on_disk missing);
  let execution = search "all" "service.toml region" in
  let response = Yojson.Safe.from_string execution.raw_output in
  Alcotest.(check (list string)) "only the surviving claim is a match" ["Current north."]
    (match_texts response);
  let receipt = json_field "source_verification" response in
  Alcotest.(check string) "both sources gave definitive outcomes" "complete"
    (string_field "status" receipt);
  Alcotest.(check int) "only this lookup's removals count" 2
    (int_field "invalidated_sources_total" receipt);
  let expected = [changed, ("source_changed", changed_sha); missing, ("source_unavailable", missing_sha)] in
  let signature = Alcotest.(list (pair string (pair string string))) in
  Alcotest.check signature "inline page follows the requested limit" (List.take 1 expected)
    (List.map row_signature (rows receipt));
  let reference = match Tool_output.normalized_artifact_ref_of_json
      (json_field "invalidated_sources_artifact" receipt) with
    | Tool_output.Decoded_normalized_artifact_ref ref -> ref
    | _ -> Alcotest.fail "missing normalized invalidation artifact" in
  Alcotest.(check (list string)) "execution retains the advertised receipt" [reference.sha256]
    (List.map (fun (ref : Tool_output.artifact_ref) -> ref.sha256) execution.retained_artifacts);
  let bytes = match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256:reference.sha256 with
    | Ok (Some bytes) -> bytes
    | Ok None -> Alcotest.fail "invalidation receipt could not be retrieved"
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
  Alcotest.check signature "full receipt binds both prior versions and their reason" expected
    (Yojson.Safe.from_string bytes |> Yojson.Safe.Util.to_list |> List.map row_signature);
  Alcotest.(check bool) "removed claim text stays out of output and artifacts" false
    (contains ~needle:"Obsolete" (bytes ^ execution.raw_output));
  let repeated = search "current" "service.toml region" in
  Alcotest.(check bool) "pending old invalidations do not replay as fresh search evidence" true
    (Yojson.Safe.Util.member "source_verification" (Yojson.Safe.from_string repeated.raw_output) = `Null)
;;

let test_selected_source_rebound_digest_stays_unverified () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "rebound-source-query" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let path = "config.txt" in
  let host_path = Filename.concat sandbox_root path in
  Fs_compat.save_file host_path "first bytes";
  let write claim = write_tool ~config ~meta
      ~args:(make_source_args ~title:"" ~content:claim ~source_path:path) |> ignore in
  let read () = match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "missing snapshot"
    | Error detail -> Alcotest.fail detail in
  write "Original selected source claim.";
  let selected = (List.hd (read ()).facts).source in
  Fs_compat.save_file host_path "second bytes";
  write "Replacement source claim.";
  let file = Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let before = Fs_compat.load_file file in
  Fs_compat.save_file host_path "third bytes";
  let projection = match Source.revalidate ~scope:(Source.Selected_sources [selected])
      ~config ~meta ~keepers_dir ~now:200. () with
    | Ok projection -> projection
    | Error detail -> Alcotest.fail detail in
  Alcotest.(check (list string)) "old query cannot verify replacement identity" [path]
    projection.unverified_paths;
  Alcotest.(check string) "replacement identity is not read or invalidated" before
    (Fs_compat.load_file file);
  Alcotest.(check int) "replacement stays stored" 1 (List.length projection.facts)
;;

let test_recall_artifacts_follow_history_retention () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "recall-retention" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let store = Tool_blob_store.create ~base_path in
  let write content = ignore (seed_current ~config ~meta content) in
  let render now =
    Masc.Keeper_memory_os_recall.render_if_enabled ~memory_search_available:false
      ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now () |> Option.get
  in
  let artifact prompt =
    let json = List.hd (List.rev (String.split_on_char '\n' prompt))
        |> Yojson.Safe.from_string in
    match Tool_output.normalized_artifact_ref_of_json json with
    | Tool_output.Decoded_normalized_artifact_ref reference -> reference
    | _ -> Alcotest.fail "expected published recall artifact"
  in
  let sweep mode =
    match Tool_blob_maintenance.run ~base_path
        ~scope:Server_tool_blob_scope.scope ~mode with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
  in
  let present (reference : Tool_output.artifact_ref) =
    match Tool_blob_store.fetch store ~sha256:reference.sha256 with
    | Ok value -> Option.is_some value
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
  in
  write "The first historical memory remains readable.";
  let first = artifact (render 1.) in
  write "A later decision changes the complete snapshot.";
  let latest = artifact (render 2.) in
  Alcotest.(check bool) "changed memory creates a distinct snapshot" false
    (String.equal first.sha256 latest.sha256);
  sweep Tool_blob_maintenance.Observe_only;
  sweep Tool_blob_maintenance.Delete_previous_candidates;
  Alcotest.(check bool) "historical snapshot survives GC" true (present first);
  Alcotest.(check bool) "latest snapshot survives GC" true (present latest);
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
  ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
  sweep Tool_blob_maintenance.Observe_only;
  sweep Tool_blob_maintenance.Delete_previous_candidates;
  Alcotest.(check bool) "expired historical snapshot becomes collectable" false (present first);
  Alcotest.(check bool) "current snapshot stays reachable" true (present latest);
  let current_pin = Filename.concat keeper_dir "memory-recall-current.json" in
  Sys.remove current_pin;
  Unix.mkdir current_pin 0o700;
  let failed = render (Time_compat.now ()) in
  Alcotest.(check bool) "failed retention does not publish an artifact" false
    (contains ~needle:"keeper_artifact_read" failed);
  Alcotest.(check bool) "failed retention preserves readable store availability" false
    (contains ~needle:"memory is unavailable" failed);
  Alcotest.(check bool) "artifact-only failure does not offer absent search" false
    (contains ~needle:"keeper_memory_search" failed);
  let search = Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ["query", `String "later decision";
                    "source", `String "current"; "limit", `Int 10])
      |> Yojson.Safe.from_string in
  Alcotest.(check (list string)) "search still retrieves the readable snapshot"
    ["A later decision changes the complete snapshot."] (match_texts search)
;;

let test_superseded_recall_pin_releases_only_after_history_retention () =
  List.iter (fun demand -> with_temp_dir @@ fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "pin-retirement" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let store = Tool_blob_store.create ~base_path in
    (* An ordinary write now waits for Librarian admission, so the fixture
       seeds the current fact the pin is rendered from. *)
    let memory_id = seed_current ~config ~meta "Memory later becomes historical." in
    let render search = Masc.Keeper_memory_os_recall.render_if_enabled
        ~memory_search_available:search ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:1. ()
        |> Option.get in
    let prompt = render false in
    let reference = List.hd (List.rev (String.split_on_char '\n' prompt)) |> Yojson.Safe.from_string in
    let reference = match Tool_output.normalized_artifact_ref_of_json reference with
      | Tool_output.Decoded_normalized_artifact_ref reference -> reference
      | _ -> Alcotest.fail "expected artifact before retirement" in
    let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) meta.name in
    let pin = Filename.concat keeper_dir "memory-recall-current.json" in
    let prior_pin = Fs_compat.load_file pin in
    if not demand then begin
      let retracted = retract_tool ~config ~meta
          ~args:(make_retract_args ~memory_id
            ~reason:"The last current fact was retracted.") in
      Alcotest.(check bool) "last fact retracts" true
        (json_field "ok" (Yojson.Safe.from_string retracted.Masc.Keeper_tool_execution.raw_output) = `Bool true)
    end;
    (* Neither a failed demand read nor a failed artifact revalidation is an
       empty authority. They leave the last complete pin intact. *)
    let source_path = Masc.Keeper_memory_source_current.path_for_keepers_dir
        ~keepers_dir ~keeper_id:meta.name in
    Fs_compat.save_file source_path "not a source snapshot";
    ignore (render demand);
    Alcotest.(check string) "unavailable source preserves current pin" prior_pin (Fs_compat.load_file pin);
    Sys.remove source_path;
    let ordinary_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let ordinary = Fs_compat.load_file ordinary_path in
    Fs_compat.save_file ordinary_path "not an ordinary snapshot";
    ignore (render demand);
    Alcotest.(check string) "unavailable ordinary source preserves current pin" prior_pin (Fs_compat.load_file pin);
    Fs_compat.save_file ordinary_path ordinary;
    ignore (render demand);
    Alcotest.(check bool) "superseded current root is empty" true
      (Yojson.Safe.from_string (Fs_compat.load_file pin) = `Null);
    let sweep () = List.iter (fun mode -> match Tool_blob_maintenance.run ~base_path
          ~scope:Server_tool_blob_scope.scope ~mode with
      | Ok _ -> () | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error))
        [Tool_blob_maintenance.Observe_only; Delete_previous_candidates] in
    let present () = match Tool_blob_store.fetch store ~sha256:reference.sha256 with
      | Ok value -> Option.is_some value
      | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
    sweep ();
    Alcotest.(check bool) "retirement preserves dated historical artifact" true (present ());
    ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
    sweep ();
    Alcotest.(check bool) "normal history retention makes retired artifact collectable" false (present ()))
    [true; false]
;;

let test_late_pin_retirement_preserves_new_same_artifact_publication () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let module Pin = Masc.Keeper_recall_artifact in
  let ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let store = Tool_blob_store.create ~base_path in
  let artifact = Tool_blob_store.put_durable_reuse store
      ~bytes:"same memory snapshot" ~mime:"text/plain" in
  let retain () = ok (Pin.retain ~config ~keeper_id:"keeper" ~kind:Memory_os ~now:1. artifact) in
  let keeper_dir = Filename.concat (Masc.Workspace.keepers_runtime_dir config) "keeper" in
  let pin = Filename.concat keeper_dir "memory-recall-current.json" in
  let generation () = string_field "generation" (Yojson.Safe.from_string (Fs_compat.load_file pin)) in
  retain ();
  let first_generation = generation () in
  let observed = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  retain ();
  let second_generation = generation () in
  retain ();
  let third_generation = generation () in
  Alcotest.(check bool) "identical publications have independent persisted generations" true
    (first_generation <> second_generation && second_generation <> third_generation
     && first_generation <> third_generation);
  let newer = Fs_compat.load_file pin in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os observed);
  Alcotest.(check string) "late retirement cannot release newer same-hash publication" newer (Fs_compat.load_file pin);
  ignore (Dated_jsonl.prune (recall_history config ~keeper:(Filename.basename keeper_dir)) ~days:1);
  let sweep () = List.iter (fun mode -> match Tool_blob_maintenance.run ~base_path
        ~scope:Server_tool_blob_scope.scope ~mode with
    | Ok _ -> () | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error))
      [Tool_blob_maintenance.Observe_only; Delete_previous_candidates] in
  let present () = match Tool_blob_store.fetch store ~sha256:artifact.sha256 with
    | Ok value -> Option.is_some value
    | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
  sweep ();
  Alcotest.(check bool) "actual maintenance sees nested current artifact without dated history" true (present ());
  let current = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os current);
  Alcotest.(check bool) "current owner can retire its exact generation" true
    (Yojson.Safe.from_string (Fs_compat.load_file pin) = `Null);
  let snapshot () = match Fs_compat.load_owned_regular_file_with_snapshot
      ~ownership_root:(Masc.Workspace.keepers_runtime_dir config) pin with
    | Ok (Some contents) -> contents.snapshot
    | Ok None -> Alcotest.fail "retired pin is absent"
    | Error error -> Alcotest.fail (Fs_compat.owned_regular_file_read_error_to_string error) in
  let retired_snapshot = snapshot () in
  let retired = ok (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os) in
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os retired);
  ok (Pin.retire_current ~config ~keeper_id:"keeper" ~kind:Memory_os current);
  Alcotest.(check bool) "retired observation and stale generation never rewrite null" true
    (Fs_compat.equal_owned_regular_file_snapshot retired_snapshot (snapshot ()));
  sweep ();
  Alcotest.(check bool) "retired generation becomes collectable through normal maintenance" false (present ());
  (* Unversioned roots do not carry publication identity. No observation
     fabricates a generation or rewrites these roots as a hidden migration. *)
  let unversioned = Yojson.Safe.to_string (Tool_output.normalized_artifact_ref_to_json artifact) in
  Fs_compat.save_file pin unversioned;
  Alcotest.(check bool) "unversioned pin is a conservative read error" true
    (Result.is_error (Pin.observe_current ~config ~keeper_id:"keeper" ~kind:Memory_os));
  let meta = make_meta "keeper" in
  ignore (Masc.Keeper_memory_os_recall.render_if_enabled ~config ~meta
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
      ~keeper_id:meta.name ~now:1. ());
  Alcotest.(check string) "authoritative demand does not silently stamp or retire unversioned roots"
    unversioned (Fs_compat.load_file pin)
;;

let test_source_bound_write_discards_stale_claim_and_recreates () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-bound-write" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "config/region.txt" in
  let host_source_path = Filename.concat sandbox_root source_path in
  Fs_compat.mkdir_p (Filename.dirname host_source_path);
  let write_source contents =
    match Fs_compat.save_file_atomic host_source_path contents with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let write_claim content =
    write_tool
      ~config
      ~meta
      ~args:(make_source_args ~title:"" ~content ~source_path)
    |> fun execution -> execution.Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let render_prompt ~now =
    Masc.Keeper_memory_os_recall.render_if_enabled
      ~memory_search_available:false
      ~config
      ~meta
      ~keepers_dir
      ~keeper_id:meta.name
      ~now
      ()
    |> Option.value ~default:""
  in
  let render_at ~now =
    let prompt = render_prompt ~now in
    match List.rev (String.split_on_char '\n' prompt) with
    | reference :: _ ->
      (match Yojson.Safe.from_string reference with
       | json ->
         (match Tool_output.normalized_artifact_ref_of_json json with
          | Tool_output.Decoded_normalized_artifact_ref artifact ->
            (match Tool_blob_store.fetch
               (Tool_blob_store.create ~base_path:config.base_path)
               ~sha256:artifact.sha256 with
             | Ok (Some body) -> body
             | Ok None -> Alcotest.fail "recall artifact is missing"
             | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error))
          | _ -> prompt)
       | exception Yojson.Json_error _ -> prompt)
    | [] -> prompt
  in
  let render () = render_at ~now:(Time_compat.now ()) in
  write_source "region=us-west-1\n";
  let first_write = write_claim "The deployment region is us-west-1." in
  Alcotest.(check string)
    "source-bound store is explicit"
    "source_bound_current_memory"
    (string_field "store" first_write);
  Alcotest.(check int)
    "ordinary current memory remains untouched"
    0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name));
  let source_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "us-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "a source-only read has no ordinary snapshot receipt" true
    (Yojson.Safe.Util.member "retrieval_id" source_search = `Null);
  (match json_field "matches" source_search with
   | `List [ (`Assoc fields as matched) ] ->
     Alcotest.(check string) "source search names its store"
       "source_bound_current_memory"
       (string_field "store" matched);
     Alcotest.(check bool) "source identity is not mislabeled as memory_id" true
       (Option.is_none (List.assoc_opt "memory_id" fields));
     Alcotest.(check bool) "source-bound matches carry no ordinary fact version" true
       (Option.is_none (List.assoc_opt "fact_version" fields));
     Alcotest.(check string) "source receipt and search share exact identity"
       (string_field "source_sha256" first_write)
       (string_field "source_sha256" matched);
     Alcotest.(check string) "source match shows when the claim was bound"
       (match Masc.Keeper_memory_source_current.read_for_keepers_dir
                ~keepers_dir ~keeper_id:meta.name with
        | Ok (Some { Masc.Keeper_memory_source_current.facts = [ stored ]; _ }) ->
          Masc_domain.iso8601_of_unix_seconds stored.first_seen
        | Ok _ -> Alcotest.fail "expected one stored source-bound fact"
        | Error detail -> Alcotest.fail detail)
       (string_field "first_seen" matched);
     Alcotest.(check bool) "a file-bound claim has no re-observation time" true
       (Option.is_none (List.assoc_opt "last_seen" fields))
   | _ -> Alcotest.fail "expected one source-bound memory match");
  let first_prompt = render () in
  let index_prompt = render_prompt ~now:(Time_compat.now ()) in
  Alcotest.(check bool) "stored claim is not copied into the model prompt" false
    (contains ~needle:"deployment region is us-west-1" index_prompt);
  Alcotest.(check bool) "complete memory is reachable through a paged reader" true
    (contains ~needle:"keeper_artifact_read" index_prompt);
  let no_reader = Masc.Keeper_memory_os_recall.render_if_enabled
    ~artifact_reader_available:false ~config ~meta ~keepers_dir
    ~keeper_id:meta.name ~now:(Time_compat.now ()) ()
    |> Option.value ~default:"" in
  Alcotest.(check bool) "search remains available without an artifact reader" true
    (contains ~needle:"keeper_memory_search" no_reader);
  Alcotest.(check bool) "missing reader does not fall back to full injection" false
    (contains ~needle:"deployment region is us-west-1" no_reader);
  let no_tools = Masc.Keeper_memory_os_recall.render_if_enabled
    ~artifact_reader_available:false ~memory_search_available:false
    ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:(Time_compat.now ()) ()
    |> Option.value ~default:"" in
  Alcotest.(check bool) "a tool-less runtime does not bulk-inject its snapshot" false
    (contains ~needle:"deployment region is us-west-1" no_tools);
  Alcotest.(check bool) "a tool-less runtime is not directed to absent tools" false
    (contains ~needle:"keeper_memory_search" no_tools
     || contains ~needle:"keeper_artifact_read" no_tools);
  Alcotest.(check bool)
    "unchanged source claim reaches recall"
    true
    (contains ~needle:"deployment region is us-west-1" first_prompt);
  Alcotest.(check bool)
    "source digest is visible"
    true
    (contains ~needle:"source_sha256=sha256:" first_prompt);
  Alcotest.(check string)
    "unchanged memory renders the same block at a later clock"
    first_prompt
    (render_at ~now:(Time_compat.now () +. 3600.0));
  with_env "MASC_KEEPER_MEMORY_OS_RECALL" "0" (fun () ->
    let disabled = render () in
    Alcotest.(check bool) "disabled recall suspends prior facts explicitly" true
      (contains ~needle:"Recall is disabled" disabled);
    Alcotest.(check string) "disabled state is stable" disabled (render ()));
  Alcotest.(check string) "re-enabling restores exact prior block" first_prompt (render ());
  let source_snapshot_path = Masc.Keeper_memory_source_current.path_for_keepers_dir
    ~keepers_dir ~keeper_id:meta.name in
  let saved_source_snapshot = Fs_compat.load_file source_snapshot_path in
  let source_before = match Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source snapshot missing"
    | Error detail -> Alcotest.fail detail in
  let recommitted_source = { source_before with revision = source_before.revision + 1;
    updated_at = source_before.updated_at +. 3600.0 } in
  Fs_compat.save_file source_snapshot_path
    (Yojson.Safe.to_string (Masc.Keeper_memory_source_current.to_json recommitted_source));
  Alcotest.(check string) "source commit metadata does not replay unchanged facts"
    first_prompt (render ());
  Fs_compat.save_file source_snapshot_path "{ not json";
  let source_unavailable = render () in
  Alcotest.(check bool) "source-store failure explicitly marks uncertainty" true
    (contains ~needle:"Source-bound memory is unavailable" source_unavailable);
  Alcotest.(check string) "source-store failure is stable" source_unavailable (render ());
  Fs_compat.save_file source_snapshot_path saved_source_snapshot;
  Alcotest.(check string) "source recovery restores the exact prior block" first_prompt (render ());
  let ordinary_snapshot_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  Fs_compat.save_file ordinary_snapshot_path "{ not json";
  let ordinary_unavailable = render () in
  Alcotest.(check bool) "ordinary failure is not rendered as empty" true
    (contains ~needle:"Ordinary memory is unavailable" ordinary_unavailable);
  Alcotest.(check bool) "readable source facts survive ordinary failure" true
    (contains ~needle:"deployment region is us-west-1" ordinary_unavailable);
  Sys.remove ordinary_snapshot_path;
  Alcotest.(check string) "ordinary absence recovery restores the prior block" first_prompt (render ());
  write_source "region=eu-west-1\n";
  let invalidated_prompt = render () in
  Alcotest.(check bool)
    "stale claim is absent after source change"
    false
    (contains ~needle:"deployment region is us-west-1" invalidated_prompt);
  Alcotest.(check bool)
    "typed invalidation persists in recall"
    true
    (contains ~needle:"reason=source_changed" invalidated_prompt);
  let without_reader_rendered = Masc.Keeper_memory_os_recall.render_if_enabled_with_delivered
    ~artifact_reader_available:false ~config ~meta ~keepers_dir
    ~keeper_id:meta.name ~now:(Time_compat.now ()) () |> Option.get in
  let without_reader = without_reader_rendered.text in
  Alcotest.(check bool) "search notice reports pending invalidations and delivers invalidated source" true
    (contains ~needle:"1 pending invalidations" without_reader
     && contains ~needle:source_path without_reader
     && contains ~needle:"reason=source_changed" without_reader);
  Alcotest.(check int) "search notice records exact delivered invalidations without retiring pre-commit" 1
    (List.length without_reader_rendered.delivered_invalidations);
  let blob_root = Tool_blob_store.root_dir
      (Tool_blob_store.create ~base_path) in
  let saved_blob_root = blob_root ^ ".saved" in
  Sys.rename blob_root saved_blob_root;
  Fs_compat.save_file blob_root "not a directory";
  Fun.protect ~finally:(fun () -> Sys.remove blob_root; Sys.rename saved_blob_root blob_root)
    (fun () ->
      let failed_publication = render_prompt ~now:(Time_compat.now ()) in
      Alcotest.(check bool) "publication failure does not report source-store failure" false
        (contains ~needle:"Source-bound memory is unavailable" failed_publication);
      Alcotest.(check bool) "publication failure retains the invalidation" true
        (contains ~needle:"reason=source_changed" failed_publication);
      Alcotest.(check bool) "artifact-only failure does not offer absent search" false
        (contains ~needle:"keeper_memory_search" failed_publication));
  Alcotest.(check string)
    "a retained invalidation renders the same block at a later clock"
    invalidated_prompt
    (render_at ~now:(Time_compat.now () +. 3600.0));
  let stale_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "us-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string))
    "memory search cannot recover the stale claim"
    []
    (match_texts stale_search);
  let status =
    (Runtime.keeper_context_status_with_outcome
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")).raw_output
    |> Yojson.Safe.from_string
  in
  Alcotest.(check int)
    "status exposes the pending invalidation"
    1
    (int_field "source_memory_invalidations_total" status);
  let source_snapshot =
    match
      Masc.Keeper_memory_source_current.read_for_keepers_dir
        ~keepers_dir
        ~keeper_id:meta.name
    with
    | Ok (Some snapshot) -> snapshot
    | Ok None -> Alcotest.fail "source-bound snapshot disappeared"
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check int)
    "stale source fact removed"
    0
    (List.length source_snapshot.facts);
  Alcotest.(check int)
    "pending invalidation retained"
    1
    (List.length source_snapshot.invalidations);
  let replacement_write = write_claim "The deployment region is eu-west-1." in
  Alcotest.(check string)
    "replacement uses source-bound store"
    "source_bound_current_memory"
    (string_field "store" replacement_write);
  let replacement_prompt = render () in
  Alcotest.(check bool)
    "replacement claim reaches recall"
    true
    (contains ~needle:"deployment region is eu-west-1" replacement_prompt);
  Alcotest.(check bool)
    "replacement clears pending invalidation"
    false
    (contains ~needle:"reason=source_changed" replacement_prompt);
  let replacement_search =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String "eu-west-1"
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string))
    "memory search sees the recreated claim"
    [ "The deployment region is eu-west-1." ]
    (match_texts replacement_search)
;;

(* An endpoint-owned tree (microVM, remote) is read by running this argv on
   the endpoint. Running it here checks the shell text: the bytes, the byte
   bound, and that absence and a non-file come back as exit statuses rather
   than as stderr text to parse. *)
let run_endpoint_source ?root path ~max_bytes =
  (* The script asks [/proc/self/fd/0] which file it opened, as every
     endpoint (a Linux guest) can; a host without [/proc] skips. *)
  if not (Sys.file_exists "/proc/self/fd") then Alcotest.skip ();
  (* The root is checked against its own resolved spelling, so a temporary
     directory reached through a symlink is spelled resolved here. *)
  let root = Unix.realpath (Option.value root ~default:(Filename.dirname path)) in
  let argv =
    Masc.Keeper_memory_source_current.endpoint_source_argv
      ~confined:{ Masc.Keeper_sandbox_read_backend.root; path } ~max_bytes
  in
  let ic = Unix.open_process_args_in (List.hd argv) (Array.of_list argv) in
  let out = In_channel.input_all ic in
  (Unix.close_process_in ic, out)
;;

let test_endpoint_source_read_reports_by_exit_status () =
  with_temp_dir
  @@ fun dir ->
  let file = Filename.concat dir "source.txt" in
  Out_channel.with_open_bin file (fun oc -> output_string oc "authoritative value\n");
  let exit_of code = Unix.WEXITED code in
  let module B = Masc.Keeper_sandbox_read_backend in
  (match run_endpoint_source file ~max_bytes:64 with
   | Unix.WEXITED 0, out -> Alcotest.(check string) "file bytes" "authoritative value\n" out
   | _, out -> Alcotest.fail ("file read failed: " ^ out));
  (match run_endpoint_source file ~max_bytes:5 with
   | Unix.WEXITED 0, out -> Alcotest.(check string) "byte bound" "autho" out
   | _, out -> Alcotest.fail ("bounded read failed: " ^ out));
  Alcotest.(check bool) "missing path exits with the missing status" true
    (fst (run_endpoint_source (Filename.concat dir "absent.txt") ~max_bytes:64)
     = exit_of (B.confined_open_exit B.Path_missing));
  Alcotest.(check bool) "a directory exits with the not-regular status" true
    (fst (run_endpoint_source ~root:dir dir ~max_bytes:64)
     = exit_of (B.confined_open_exit B.Not_a_regular_file));
  (* #35934: a link inside the tree to a file outside it is not read. *)
  let outside = Filename.temp_file "endpoint-source-outside-" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove outside) (fun () ->
    Out_channel.with_open_bin outside (fun oc -> output_string oc "outside-secret\n");
    let link = Filename.concat dir "link-out" in
    Unix.symlink outside link;
    let status, out = run_endpoint_source ~root:dir link ~max_bytes:64 in
    Alcotest.(check bool) "a link out of the tree exits with the outside-root status" true
      (status = exit_of (B.confined_open_exit B.Outside_root));
    Alcotest.(check string) "no outside byte" "" out);
  if Unix.geteuid () <> 0
  then (
    let unreadable = Filename.concat dir "unreadable.txt" in
    Out_channel.with_open_bin unreadable (fun oc -> output_string oc "hidden\n");
    Unix.chmod unreadable 0o000;
    let status =
      Fun.protect
        ~finally:(fun () -> Unix.chmod unreadable 0o600)
        (fun () -> fst (run_endpoint_source unreadable ~max_bytes:64))
    in
    Alcotest.(check bool) "an unreadable file exits with the unreadable status" true
      (status = exit_of (B.confined_open_exit B.Open_failed)))
;;

(* A source the store cannot read this time is not an answer about the
   source. The fact stays, nothing is invalidated, and the recall is told it
   was not re-read. A permission-denied host file is Source_io_failed. *)
let test_unreadable_source_keeps_its_fact_marked_unverified () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir
  @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-unreadable" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  let host_path = Filename.concat sandbox_root source_path in
  Fs_compat.mkdir_p sandbox_root;
  (match Fs_compat.save_file_atomic host_path "value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:100.0 ~claim:"the value is set" ~source_path ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Unix.chmod host_path 0o000;
  let revalidated =
    Fun.protect
      ~finally:(fun () -> Unix.chmod host_path 0o600)
      (fun () -> Source.revalidate ~config ~meta ~keepers_dir ~now:200.0 ())
  in
  match revalidated with
  | Error detail -> Alcotest.fail detail
  | Ok projection ->
    Alcotest.(check int) "the fact is kept" 1 (List.length projection.Source.facts);
    Alcotest.(check int)
      "nothing is invalidated" 0 (List.length projection.Source.invalidations);
    Alcotest.(check (list string))
      "the recall is told it was not re-read"
      [ source_path ]
      projection.Source.unverified_paths
;;

(* One file that cannot be read says nothing about the other sources. The
   pass goes on: the unreadable fact is kept unverified, the source that
   changed on disk after it is read and invalidated, and the unchanged one is
   re-verified. *)
let test_one_unreadable_source_does_not_stop_the_pass () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir
  @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-unreadable-pass" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let write_source path content =
    match Fs_compat.save_file_atomic (Filename.concat sandbox_root path) content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let record_fact path =
    match
      Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config ~meta ~keepers_dir ~now:100.0 ~claim:("claim about " ^ path)
        ~source_path:path ()
    with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let unreadable = "unreadable.txt" in
  let changed = "changed.txt" in
  let unchanged = "unchanged.txt" in
  List.iter
    (fun path ->
       write_source path "value\n";
       record_fact path)
    [ unreadable; changed; unchanged ];
  write_source changed "another value\n";
  let unreadable_host = Filename.concat sandbox_root unreadable in
  Unix.chmod unreadable_host 0o000;
  let revalidated =
    Fun.protect
      ~finally:(fun () -> Unix.chmod unreadable_host 0o600)
      (fun () ->
        let prompt = Masc.Keeper_memory_os_recall.render_if_enabled
            ~memory_search_available:false ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:200.0 () |> Option.get in
        let reference = List.hd (List.rev (String.split_on_char '\n' prompt))
          |> Yojson.Safe.from_string in
        let body = match Tool_output.normalized_artifact_ref_of_json reference with
          | Tool_output.Decoded_normalized_artifact_ref artifact ->
            let execution, page = Masc.Keeper_artifact_read.handle_with_page
                ~base_path ~args:(`Assoc ["sha256", `String artifact.sha256]) in
            (match page with
             | Some page ->
               Alcotest.(check bool) "reader returns the whole small fixture" true page.eof;
               Alcotest.(check bool) "reader returns text" true
                 (page.encoding = Masc.Keeper_artifact_read.Utf_8);
               page.content
             | None -> Alcotest.fail execution.Masc.Keeper_tool_execution.raw_output)
          | _ -> Alcotest.fail "expected recall artifact" in
        Alcotest.(check bool) "unreadable claim is absent from the complete artifact" false
          (contains ~needle:("claim about " ^ unreadable) body);
        Alcotest.(check bool) "verified claim survives alongside deferred source" true
          (contains ~needle:("claim about " ^ unchanged) body);
        Alcotest.(check bool) "artifact retains deferred identity and invalidation" true
          (contains ~needle:"reason=source_unreadable_this_turn" body
           && contains ~needle:unreadable body
           && contains ~needle:"reason=source_changed" body);
        let inline = Masc.Keeper_memory_os_recall.render_if_enabled
            ~artifact_reader_available:false ~memory_search_available:false
            ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now:200.0 () |> Option.get in
        Alcotest.(check bool) "tool-less fallback also withholds unreadable claim" false
          (contains ~needle:("claim about " ^ unreadable) inline);
        Alcotest.(check bool) "tool-less fallback does not bulk-inject verified facts" false
          (contains ~needle:("claim about " ^ unchanged) inline);
        let search = Runtime.keeper_memory_search_json ~config ~meta
            ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
            ~args:(`Assoc ["query", `String "claim about";
                          "source", `String "current"; "limit", `Int 10])
            |> Yojson.Safe.from_string in
        Alcotest.(check (list string)) "search returns only revalidated source claims"
          ["claim about " ^ unchanged] (match_texts search);
        Alcotest.(check string) "partial search reports incomplete verification" "incomplete"
          (string_field "status" (json_field "source_verification" search));
        check_current_search_selection ~source_unverified:1 ~eligible:1 ~offset:0
          ~reasons:["whole_query"] search;
        List.iter (fun scope ->
          let result = Runtime.keeper_memory_search_json ~config ~meta
              ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
              ~args:(`Assoc ["query", `String unreadable;
                            "source", `String scope; "limit", `Int 10])
              |> Yojson.Safe.from_string in
          Alcotest.(check (list string)) "unverified-only search supplies no claim" []
            (match_texts result);
          (* The producer either asserts no_match = true or omits the key
             (keeper_tool_memory_runtime.ml); it never writes null, and
             json_field fails on an absent key. A non-definitive miss is the
             absent key. *)
          Alcotest.(check bool) "unverified-only search is not a definitive miss" false
            (match result with
             | `Assoc fields -> List.mem_assoc "no_match" fields
             | _ -> Alcotest.fail "memory search result must be an object");
          Alcotest.(check string) "current and all expose incomplete verification" "incomplete"
            (string_field "status" (json_field "source_verification" result));
          (if scope = "current"
           then check_current_search_selection ~source_unverified:1 ~eligible:0 ~offset:0
               ~reasons:[] result
           else check_no_search_selection result);
          Alcotest.(check bool) "deferred identity does not leak withheld claim" false
            (contains ~needle:("claim about " ^ unreadable) (Yojson.Safe.to_string result)))
          ["current"; "all"];
        let unrelated = Runtime.keeper_memory_search_json ~config ~meta
            ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
            ~args:(`Assoc ["query", `String "no matching astronomy"; "limit", `Int 10])
            |> Yojson.Safe.from_string in
        (* An unrelated query has neither a deferred source nor a newly
           invalidated one. No verification metadata is needed. *)
        Alcotest.(check bool) "unselected unreadable sources do not make a lookup incomplete" true
          ((match unrelated with
            | `Assoc fields -> not (List.mem_assoc "source_verification" fields)
            | _ -> Alcotest.fail "memory search result must be an object")
           && json_field "no_match" unrelated = `Bool true);
        Source.revalidate ~config ~meta ~keepers_dir ~now:200.0 ())
  in
  match revalidated with
  | Error detail -> Alcotest.fail detail
  | Ok projection ->
    Alcotest.(check (list string))
      "the unreadable and the unchanged facts are kept"
      [ unreadable; unchanged ]
      (List.map (fun (fact : Source.fact) -> fact.source.path) projection.Source.facts);
    Alcotest.(check (list string))
      "the changed source after the unreadable one is still read and invalidated"
      [ changed ]
      (List.map
         (fun (invalidation : Source.invalidation) -> invalidation.source_path)
         projection.Source.invalidations);
    Alcotest.(check (list string))
      "only the unreadable fact is unverified"
      [ unreadable ]
      projection.Source.unverified_paths
;;

(* What an endpoint run says about the source. A run that reached none of
   the command's declared exits is the endpoint not answering, which stops
   the revalidation pass; an unreadable file is a declared exit and is about
   that file only. The stop itself has no seam here: an endpoint that does
   not answer cannot be produced in this test without a new test hook. *)
let test_endpoint_source_outcome_separates_endpoint_from_file () =
  let module S = Masc.Keeper_memory_source_current in
  let module B = Masc.Keeper_sandbox_read_backend in
  let describe = function
    | Ok content -> "ok:" ^ content
    | Error (S.Source_endpoint_unanswered _) -> "endpoint_unanswered"
    | Error (S.Source_io_failed _) -> "file_unreadable"
    | Error S.Source_missing -> "missing"
    | Error S.Source_not_a_regular_file -> "not_regular"
    | Error (S.Source_over_limit _) -> "over_limit"
    | Error (S.Source_too_large _) -> "too_large"
    | Error (S.Source_path_rejected _) -> "path_rejected"
  in
  let check label expected outcome =
    Alcotest.(check string) label expected (describe (S.endpoint_source_read_of_outcome outcome))
  in
  (* Error texts in the shape Keeper_sandbox_read_backend's
     classify_read_outcome_with_limit gives them; the mapping reads only the
     Error case, never the text. *)
  check "a transport failure is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_transport_failed: endpoint=guest reason=exec failed stderr=");
  check "a signalled run is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_signaled: endpoint=guest signal=9 stderr=");
  check "an undeclared exit (no head on the endpoint) is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_failed: endpoint=guest exit=127 stderr=head: not found");
  let exit_of refusal = Ok (Unix.WEXITED (B.confined_open_exit refusal), "") in
  check "the unreadable exit is the file" "file_unreadable" (exit_of B.Open_failed);
  check "the missing exit" "missing" (exit_of B.Path_missing);
  check "the not-regular exit" "not_regular" (exit_of B.Not_a_regular_file);
  check "the outside-root exit rejects the path" "path_rejected" (exit_of B.Outside_root);
  check "an unresolvable open is the endpoint" "endpoint_unanswered"
    (exit_of B.Opened_file_unresolved);
  check "a moved sandbox root rejects the path" "path_rejected" (exit_of B.Root_moved);
  check "exit 0 carries the bytes" "ok:value\n" (Ok (Unix.WEXITED 0, "value\n"))
;;

let test_source_bound_write_is_not_gated_by_recall_size () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  Fs_compat.mkdir_p sandbox_root;
  (match
     Fs_compat.save_file_atomic
       (Filename.concat sandbox_root source_path)
       "authoritative value\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let response =
    write_tool
      ~config
      ~meta
      ~args:
        (make_source_args
           ~title:""
           ~content:(String.make 512 'x')
           ~source_path)
    |> fun execution -> execution.Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "large source truth persists" true
    (Yojson.Safe.Util.member "ok" response |> Yojson.Safe.Util.to_bool);
  match
    Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir
      ~keeper_id:meta.name
  with
  | Ok (Some snapshot) -> Alcotest.(check int) "source fact persisted" 1 (List.length snapshot.facts)
  | Ok None -> Alcotest.fail "source fact was hidden by a size threshold"
  | Error detail -> Alcotest.fail detail
;;

let test_source_bound_rewrite_renews_first_seen () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-rewrite-time" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  Fs_compat.mkdir_p sandbox_root;
  (match
     Fs_compat.save_file_atomic (Filename.concat sandbox_root source_path) "value\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let write ~now ~claim =
    match
      Masc.Keeper_memory_source_current.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config
        ~meta
        ~keepers_dir
        ~now
        ~claim
        ~source_path
        ()
    with
    | Ok snapshot -> List.hd snapshot.facts
    | Error failure -> Alcotest.fail (Masc.Keeper_memory_source_current.write_error_to_string failure)
  in
  let first = write ~now:100.0 ~claim:"first wording" in
  let rewritten = write ~now:200.0 ~claim:"corrected wording" in
  Alcotest.(check (float 0.0)) "initial claim timestamp" 100.0 first.first_seen;
  Alcotest.(check (float 0.0))
    "corrected claim gets its own timestamp"
    200.0
    rewritten.first_seen
;;

let test_invalidation_rendering_is_monotone () =
  let module Source = Masc.Keeper_memory_source_current in
  let source_path = String.make 512 'p' in
  let fact : Source.fact =
    { claim = "x"
    ; first_seen = 100.0
    ; source =
        { path = source_path
        ; sha256 = "sha256:" ^ String.make 64 'a'
        }
    }
  in
  let fact_bytes = String.length (Source.render_fact fact) in
  List.iter
    (fun reason ->
       let invalidation : Source.invalidation =
         { source_path; invalidated_at = 200.0; reason }
       in
       Alcotest.(check bool)
         "invalidation never consumes more bytes than the removed fact"
         true
         (String.length (Source.render_invalidation invalidation) < fact_bytes))
    [ Source.Source_changed; Source.Source_unavailable ]
;;

let test_invalid_write_is_proven_pre_effect () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let result =
    write_tool
      ~config
      ~meta:(make_meta "invalid-write")
      ~args:(make_args ~title:"" ~content:"")
  in
  (match result.Masc.Keeper_tool_execution.disposition with
   | Tool_result.Failed Tool_result.Policy_rejection -> ()
   | Tool_result.Completed () | Tool_result.Deferred () ->
     Alcotest.fail "invalid memory write did not fail"
   | Tool_result.Failed _ ->
     Alcotest.fail "invalid memory write used the wrong failure class");
  Alcotest.(check bool)
    "validation failure is known to precede persistence"
    true
    (result.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect)
;;

let with_history_search ~checkpoint_texts ~current_texts check =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-search" in
  let user text =
    Agent_core.Types.make_message ~role:Agent_core.Types.User [ Agent_core.Types.Text text ]
  in
  let persist trace texts =
    let session =
      Masc.Keeper_context_runtime.create_session
        ~session_id:trace
        ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
    in
    List.iteri
      (fun index text ->
         let turn_ref = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:(index + 1) in
         Masc.Keeper_context_runtime.persist_message
           ~keeper_name:trace ~turn_ref ~source:Masc.Keeper_types_support.Direct_user session (user text);
         Masc.Keeper_context_runtime.persist_message
           ~keeper_name:trace ~turn_ref ~source:Masc.Keeper_types_support.Direct_assistant session
           (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
              [ Agent_core.Types.Text "Recorded." ]))
      texts;
    if texts <> [] then
      Alcotest.(check int) "all fixture messages remain in History"
        (2 * List.length texts)
        (In_channel.with_open_bin
           (Masc.Keeper_types_support.keeper_history_path config trace)
           (fun input -> List.length (In_channel.input_lines input)))
  in
  persist (Keeper_id.Trace_id.to_string meta.runtime.trace_id) current_texts;
  let ctx_work =
    List.fold_left
      (fun context text -> Masc.Keeper_context_runtime.append context (user text))
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      checkpoint_texts
  in
  let search ?(limit = 10) query =
    let result =
      Runtime.keeper_memory_search_json
        ~config ~meta ~ctx_work
        ~args:(`Assoc [ "source", `String "history"; "query", `String query; "limit", `Int limit ])
      |> Yojson.Safe.from_string
    in
    Alcotest.(check bool) "a clean search has no read-error warning"
      true (Yojson.Safe.Util.member "history_read_errors" result = `Null);
    match_texts result
  in
  check search
;;

let history_search_prefix =
  "The warehouse migration checklist records the database, region, approval, and rollback prerequisites before the final endpoint setting: "
;;

let test_history_search_preserves_distinct_message_endings () =
  let checkpoint_text = history_search_prefix ^ "checkpoint-east" in
  let current_text = history_search_prefix ^ "current-west" in
  with_history_search ~checkpoint_texts:[ checkpoint_text ]
    ~current_texts:[ current_text ]
  @@ fun search ->
  Alcotest.(check (list string))
    "different messages from both stores survive a shared prefix"
    (List.sort String.compare [ checkpoint_text; current_text ])
    (List.sort String.compare (search "warehouse"));
  Alcotest.(check (list string))
    "current history remains searchable by its distinct ending"
    [ current_text ] (search "current-west")
;;

let test_history_search_deduplicates_identical_messages () =
  let text = history_search_prefix ^ "shared-endpoint" in
  with_history_search ~checkpoint_texts:[ text ] ~current_texts:[ text ]
  @@ fun search ->
  Alcotest.(check (list string))
    "the same complete message appears once across stores"
    [ text ] (search "shared-endpoint")
;;

let test_history_search_excludes_runtime_context () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-provenance" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let user ?(origin=Agent_core.Types.Conversation) ~metadata text =
    Agent_core.Types.make_message ~origin ~role:Agent_core.Types.User ~metadata
      [ Agent_core.Types.Text text ]
  in
  let carriers location =
    List.map (fun origin -> user ~origin ~metadata:[]
      ("history-provenance runtime-context-only-sentinel " ^ location))
      Agent_core.Types.[System_context; Historical_system_context;
        Recovery_instruction; Tool_result_followup; Agent_instruction]
  in
  let ordinary location =
    user ~metadata:[ "unrelated", `String "preserve user text" ]
      ("history-provenance ordinary " ^ location)
  in
  let ctx_work =
    List.fold_left Masc.Keeper_context_runtime.append
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      (ordinary "checkpoint" :: carriers "checkpoint")
  in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  List.iteri
    (fun index message ->
       Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
         ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn:(index + 1))
         ~source:Masc.Keeper_types_support.Direct_user session message)
    (ordinary "disk" :: carriers "disk");
  let malformed_metadata =
    match Masc.Keeper_context_core.message_to_json
            (user ~metadata:[] "history-provenance runtime-context-only-sentinel malformed") with
    | `Assoc fields -> `Assoc (("metadata", `List []) :: fields)
    | _ -> Alcotest.fail "message serializer returned a non-object"
  in
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600
    (Masc.Keeper_types_support.keeper_history_path config trace_id)
    (fun output ->
       List.iter (fun json -> output_string output (Yojson.Safe.to_string json ^ "\n"))
         (malformed_metadata :: List.map (fun origin ->
           match Masc.Keeper_context_core.message_to_json (user ~metadata:[] "invalid stored origin") with
           | `Assoc fields -> `Assoc (("origin", origin) :: List.remove_assoc "origin" fields)
           | _ -> Alcotest.fail "message serializer returned a non-object")
           [`String "unknown"; `Null]));
  List.iter
    (fun source ->
       let search query =
         Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
           ~args:(`Assoc [ "source", `String source; "query", `String query ])
         |> Yojson.Safe.from_string
       in
       let result = search "history-provenance" in
       Alcotest.(check (list string))
         "only user text is searchable from checkpoint and disk"
         [ "history-provenance ordinary checkpoint"; "history-provenance ordinary disk" ]
         (List.sort String.compare (match_texts result));
       Alcotest.(check int) "invalid provenance and malformed metadata are reported" 3
         (int_field "unreadable_rows" (json_field "history_read_errors" result));
       Alcotest.(check (list string)) "context alone cannot become a history match" []
         (match_texts (search "runtime-context-only-sentinel")))
    [ "history"; "all" ]
;;

let history_search_noise count =
  List.init count (fun index -> Printf.sprintf "Routine deployment note %d" index)
;;

let check_retained_history_match ~checkpoint_texts ~current_texts () =
  with_history_search ~checkpoint_texts ~current_texts
  @@ fun search ->
  Alcotest.(check (list string)) "the retained matching message is searchable"
    [ "Migration prerequisite: amber database" ]
    (search ~limit:1 "amber");
  Alcotest.(check (list string)) "an absent query has no matches"
    [] (search "absent-query")
;;

let test_history_complete_query_outranks_retained_fragments () =
  let exact = "alpha tuesday exact decision" in
  let fragments =
    List.init 30 (fun index ->
      Printf.sprintf "alpha deployment note %d for tuesday" index)
  in
  (* [exact] is written first, so it sits behind every fragment in the
     newest-first retained scan. The complete-query tier must still reach it
     before [limit] is allowed to admit a fragment. *)
  with_history_search ~checkpoint_texts:[]
    ~current_texts:(exact :: fragments)
  @@ fun search ->
  Alcotest.(check (list string))
    "a retained complete-query match outranks newer fragment matches"
    [ exact ]
    (search ~limit:1 "alpha tuesday")
;;

let test_history_search_limits_distinct_matches () =
  with_history_search ~checkpoint_texts:[]
    ~current_texts:
      ([ "amber database"; "amber cluster" ] @ List.init 12 (fun _ -> "amber database"))
  @@ fun search ->
  Alcotest.(check (list string)) "duplicate messages do not fill the result limit"
    [ "amber cluster"; "amber database" ]
    (List.sort String.compare (search ~limit:2 "amber"))
;;

let test_history_search_order () =
  with_history_search
    ~checkpoint_texts:[ "amber checkpoint older"; "amber checkpoint newer" ]
    ~current_texts:[ "amber current older"; "amber current newer"; "amber checkpoint newer" ]
  @@ fun search ->
  Alcotest.(check (list string)) "each source is newest-first, with exact cross-source duplicates removed"
    [ "amber checkpoint newer"; "amber checkpoint older"
    ; "amber current newer"; "amber current older"
    ]
    (search ~limit:4 "amber");
  Alcotest.(check (list string)) "the caller limit applies to the selected result order"
    [ "amber checkpoint newer"; "amber checkpoint older"; "amber current newer" ]
    (search ~limit:3 "amber");
  Alcotest.(check (list string))
    "history still needs every term: one shared term is not a match"
    []
    (search "amber gamma")
;;

(* The turn read the end of its saved history only. *)
let test_history_search_goes_on_before_the_messages_the_turn_read () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-tail" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session_dir = Masc.Keeper_types_support.keeper_session_dir config trace_id in
  Closed_turns_fixture.save ~keeper_name:meta.name ~session_dir ~session_id:trace_id
    (Closed_turns_fixture.exchanges ~session_id:trace_id 3)
    [ 2; 4; 6 ];
  let history =
    match
      Masc.Keeper_turn_history.load ~keeper_name:meta.name ~session_dir ~session_id:trace_id ~from:4
    with
    | Ok history -> history
    | Error error ->
      Alcotest.fail (Masc.Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  in
  Alcotest.(check int) "the turn read the last exchange" 4
    (Masc.Keeper_turn_history.first_message history);
  let ctx_work = Masc.Keeper_context_runtime.context_of_turn_history history in
  let search ~limit query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
      ~args:(`Assoc [ "source", `String "history"; "query", `String query; "limit", `Int limit ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string)) "the whole saved history is searched, newest first"
    [ "saved question 3"; "saved question 2"; "saved question 1" ]
    (match_texts (search ~limit:10 "saved question"));
  Alcotest.(check (list string)) "up to the limit"
    [ "saved question 3"; "saved question 2" ]
    (match_texts (search ~limit:2 "saved question"));
  Sys.remove (Masc.Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:trace_id);
  let unread = search ~limit:10 "question 1" in
  let open Yojson.Safe.Util in
  Alcotest.(check (list string)) "a message that could not be read is not found" []
    (match_texts unread);
  Alcotest.(check bool) "the answer says what was not read" true
    (member "saved_history" (member "history_read_errors" unread) <> `Null);
  Alcotest.(check bool) "and does not say that nothing matches" true
    (member "no_match" unread = `Null)
;;

(* What was said is in two files: the conversation in one, and what the Keeper
   wrote in turns of its own in the other. *)
let test_history_search_says_who_said_it () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-authors" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let persist absolute_turn source role text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source session
      (Agent_core.Types.make_message ~role [ Agent_core.Types.Text text ])
  in
  persist 1 Masc.Keeper_types_support.Direct_user Agent_core.Types.User "amber question";
  persist 1 Masc.Keeper_types_support.Direct_assistant Agent_core.Types.Assistant "cedar answer";
  Masc.Keeper_context_runtime.persist_tool_observation ~keeper_name:meta.name
    ~turn_ref:(turn 2) session ~tool_name:"birch" ~outcome:Tool_result.Ok;
  persist 2 Masc.Keeper_types_support.Internal_assistant Agent_core.Types.Assistant "maple note";
  let said source query =
    let answer =
      Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
        ~args:(`Assoc [ "source", `String source; "query", `String query ])
      |> Yojson.Safe.from_string
    in
    let open Yojson.Safe.Util in
    Alcotest.(check bool) "every row was read" true
      (member "history_read_errors" answer = `Null);
    member "matches" answer
    |> to_list
    |> List.map (fun row -> string_field "author" row, string_field "text" row)
  in
  List.iter
    (fun source ->
       List.iter
         (fun (query, expected) ->
            Alcotest.(check (list (pair string string))) (source ^ ": " ^ query) expected
              (said source query))
         [ "amber", [ "other_side", "amber question" ]
         ; "cedar", [ "this_keeper", "cedar answer" ]
         ; "maple", [ "this_keeper", "maple note" ]
         ; "birch", []
         ])
    [ "history"; "all" ]
;;

(* A Keeper may repeat a word many times after someone said it once. Its newer
   replies do not take the place of the words they answer, nor does one that
   says the same text. An answer cut at its limit is the start of the whole
   one. *)
let test_history_search_lists_the_other_side_first () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-places" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let user = Masc.Keeper_types_support.Direct_user, Agent_core.Types.User in
  let reply = Masc.Keeper_types_support.Direct_assistant, Agent_core.Types.Assistant in
  let own_turn = Masc.Keeper_types_support.Internal_assistant, Agent_core.Types.Assistant in
  List.iteri
    (fun index ((source, role), text) ->
       Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
         ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn:(index + 1))
         ~source session
         (Agent_core.Types.make_message ~role [ Agent_core.Types.Text text ]))
    [ user, "amber database question"
    ; user, "which database holds amber"
    ; reply, "amber database reply"
    ; reply, "amber database question"
    ; own_turn, "amber database note"
    ; own_turn, "a database note on amber"
    ];
  let search limit =
    let answer =
      Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
        ~args:
          (`Assoc
             [ "source", `String "history"
             ; "query", `String "amber database"
             ; "limit", `Int limit
             ])
      |> Yojson.Safe.from_string
    in
    Yojson.Safe.Util.(member "matches" answer |> to_list)
    |> List.map (fun row -> string_field "author" row, string_field "text" row)
  in
  let whole_answer =
    [ "other_side", "amber database question"
    ; "other_side", "which database holds amber"
    ; "this_keeper", "amber database question"
    ; "this_keeper", "amber database reply"
    ; "this_keeper", "amber database note"
    ; "this_keeper", "a database note on amber"
    ]
  in
  List.iteri
    (fun index _ ->
       let limit = index + 1 in
       Alcotest.(check (list (pair string string))) (Printf.sprintf "limit %d" limit)
         (List.take limit whole_answer) (search limit))
    whole_answer
;;

(* A clear leaves the history files, and what a guest wrote before it is not
   the next conversation's to find. A record that does not read says nothing of
   where that conversation starts, so no row of the files is given. *)
let test_history_search_stays_in_the_running_conversation () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-conversation" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let said absolute_turn text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source:Masc.Keeper_types_support.Direct_user session
      (Agent_core.Types.make_message ~role:Agent_core.Types.User [ Agent_core.Types.Text text ])
  in
  let noted absolute_turn text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source:Masc.Keeper_types_support.Internal_assistant session
      (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant [ Agent_core.Types.Text text ])
  in
  let search source =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "source", `String source; "query", `String "harbour" ])
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  let place = Masc.Keeper_session_record.place ~base_path ~keeper_name:meta.name in
  Masc_test_deps.start_session_record place;
  said 1 "harbour plan of a guest";
  noted 1 "harbour note of the ended conversation";
  Masc_test_deps.clear_session_record place ~next_turn:(turn 2) ~chat_end:0;
  said 2 "harbour plan after the clear";
  noted 3 "harbour note after the clear";
  List.iter
    (fun source ->
       let found = search source in
       Alcotest.(check (list string)) "only the running conversation is searched"
         [ "harbour plan after the clear"; "harbour note after the clear" ]
         (match_texts found);
       Alcotest.(check bool) "and nothing is left unread" true
         (member "history_read_errors" found = `Null))
    [ "history"; "all" ];
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600
    (Masc.Keeper_session_record.path place)
    (fun output -> output_string output "{}\n");
  List.iter
    (fun source ->
       let refused = search source in
       Alcotest.(check (list string)) "a record that does not read gives no row" []
         (match_texts refused);
       Alcotest.(check bool) "the answer says why" true
         (member "conversation_start" (member "history_read_errors" refused) <> `Null);
       Alcotest.(check bool) "and does not say that nothing matches" true
         (member "no_match" refused = `Null))
    [ "history"; "all" ]
;;

let test_history_search_reports_read_errors ~malformed () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-read-errors" in
  let current_trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let amber = Agent_core.Types.make_message ~role:Agent_core.Types.User
      [ Agent_core.Types.Text "amber database" ] in
  let session = Masc.Keeper_context_runtime.create_session
      ~session_id:current_trace ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config) in
  let persist source message =
    Masc.Keeper_context_runtime.persist_message
      ~keeper_name:meta.name
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:current_trace ~absolute_turn:1)
      ~source session message
  in
  persist Masc.Keeper_types_support.Direct_user amber;
  (* The other History file stays readable, so its rows are found all the same. *)
  persist Masc.Keeper_types_support.Internal_assistant
    (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
       [ Agent_core.Types.Text "cedar note" ]);
  let path = Masc.Keeper_types_support.keeper_history_path config current_trace in
  if malformed then
    Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600 path
      (fun output -> output_string output "{invalid JSON}\n")
  else (Sys.remove path; Unix.mkdir path 0o700);
  (* The working context keeps a readable copy, so the incomplete History read
     must still surface it alongside the reported read error. *)
  let ctx_work =
    Masc.Keeper_context_runtime.append
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      amber
  in
  List.iter
    (fun source ->
       List.iter
         (fun query ->
            let result = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
                ~args:(`Assoc [ "source", `String source; "query", `String query ])
                |> Yojson.Safe.from_string in
            let open Yojson.Safe.Util in
            Alcotest.(check int) "readable matches survive an incomplete search"
              (if query = "absent-query" then 0 else 1)
              (member "match_count" result |> to_int);
            Alcotest.(check bool) "an incomplete empty search is not no_match"
              true (member "no_match" result = `Null);
            let errors = member "history_read_errors" result in
            Alcotest.(check int) "visited undecodable rows are reported"
              (if malformed then 1 else 0)
              (member "unreadable_rows" errors |> to_int);
            let unavailable = member "unavailable_traces" errors |> to_list in
            Alcotest.(check int) "unreadable files are reported by trace"
              (if malformed then 0 else 1) (List.length unavailable);
            if not malformed then
              match unavailable with
              | [ error ] ->
                Alcotest.(check string) "the failed trace is named" current_trace
                  (member "trace_id" error |> to_string);
                Alcotest.(check string) "the failure has a bounded error class" "io_error"
                  (member "error_kind" error |> to_string)
              | _ -> Alcotest.fail "missing failed trace")
         [ "absent-query"; "amber"; "cedar" ])
    [ "history"; "all" ]
;;

let test_short_acronym_search_does_not_select_word_interiors () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "short-acronym-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let noise = ["source revalidation"; "SRC policy"; "city notes"] in
  let useful = ["RC는 보류한다"; "RC-12 release"; "CI가 끝났다"] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    (List.map fact (noise @ useful));
  let ctx_work = List.fold_left (fun context text ->
    Masc.Keeper_context_runtime.append context
      (Agent_core.Types.make_message ~role:Agent_core.Types.User [Agent_core.Types.Text text]))
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"") (noise @ useful) in
  List.iter (fun source ->
    let search query =
      let response = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
        ~args:(`Assoc ["query", `String query; "source", `String source; "limit", `Int 10])
        |> Yojson.Safe.from_string in
      if source <> "current" then check_no_search_selection response;
      match_texts response
    in
    let rc = search "RC" in
    Alcotest.(check bool) (source ^ " finds Korean suffixed acronym") true
      (List.mem "RC는 보류한다" rc);
    Alcotest.(check bool) (source ^ " finds punctuated release identifier") true
      (List.mem "RC-12 release" rc);
    List.iter (fun unrelated ->
      Alcotest.(check bool) (source ^ " excludes " ^ unrelated) false (List.mem unrelated rc)) noise;
    Alcotest.(check bool) (source ^ " CI excludes city") false (List.mem "city notes" (search "CI")))
    ["current"; "history"; "all"]
;;

let test_legacy_memory_time () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Version = Masc.Keeper_memory_os_fact_version in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "legacy-clock" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let held = { (fact "amber deployment") with first_seen = 1e18; last_seen = 2e18 } in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ held ];
  let before = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name |> Fs_compat.load_file in
  let search =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String "amber"; "source", `String "current"])
    |> Yojson.Safe.from_string
  in
  let matched = json_field "matches" search |> Yojson.Safe.Util.to_list |> List.hd in
  let version fact = Option.get (Runtime.ordinary_fact_version fact) in
  Alcotest.(check string) "claim available" held.claim (string_field "text" matched);
  Alcotest.(check string) "same id" (Types.memory_id held) (string_field "memory_id" matched);
  Alcotest.(check string) "same version" (version held) (string_field "fact_version" matched);
  let selection = Types.fact_to_tool_json held in
  List.iter (fun name ->
    Alcotest.(check bool) "search preserves unavailable date" true (json_field name matched = `Null);
    Alcotest.(check bool) "selection agrees" true (json_field name selection = `Null))
    ["first_seen"; "last_seen"];
  let later = { held with last_seen = Float.succ held.last_seen } in
  Alcotest.(check bool) "versions retain numeric time even for two absent displays" false
    (String.equal (version held) (version later));
  let module Render = Masc.Keeper_memory_os_render in
  let line = Render.render_fact held in
  Alcotest.(check int) "budget includes the actual historical row" (String.length line)
    (Render.facts_payload_bytes ~ordinary_facts:[held] ~source_lines:[]);
  Alcotest.(check string) "observation did not repair persisted times" before
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name |> Fs_compat.load_file);
  (* Some old gmtime implementations can print a five-digit year.
     Keep previously issued versions without exposing that invalid date. *)
  let compatible first_seen last_seen =
    let fact = { held with first_seen; last_seen } in
    let fields = Version.fields ~claim:fact.claim ~category:(Types.category_to_string fact.category)
        ~basis:fact.basis ~first_seen ~memory_id:(Types.memory_id fact)
        ~origin:fact.origin.kind ~last_seen in
    let prior =
      List.map (function
        | ("first_seen" as key), _ -> key, `String (Masc_domain.iso8601_of_unix_seconds first_seen)
        | ("last_seen" as key), _ -> key, `String (Masc_domain.iso8601_of_unix_seconds last_seen)
        | pair -> pair) fields
    in
    Alcotest.(check string) "old identity still resolves"
      (Version.of_fields ~first_seen ~last_seen prior) (version fact);
    fields
  in
  let past = compatible (-0.5) 100.875 in
  Alcotest.(check bool) "valid displayed seconds unchanged" true
    (List.assoc "first_seen" past = `String (Masc_domain.iso8601_of_unix_seconds (-0.5)));
  let extended = compatible 201.5 253402300800. in
  Alcotest.(check bool) "no unsupported year in a UTC field" true
    (List.assoc "last_seen" extended = `Null)
;;

let test_search_keeps_exact_matches_in_store_order () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-order" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let first_match =
    { (fact "prefix alpha beta suffix") with first_seen = 100.0 }
  in
  let newer_match =
    { (fact "alpha beta newer") with first_seen = 1_000.0 }
  in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ fact "alpha only"; first_match; newer_match ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String query
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  let response = search "alpha beta" in
  Alcotest.(check (list string))
    "complete-query matches keep store order, and a claim holding one term follows"
    [ first_match.claim; newer_match.claim; "alpha only" ]
    (match_texts response);
  check_current_search_selection ~eligible:3 ~offset:0
    ~reasons:["whole_query"; "whole_query"; "query_terms"] response;
  let browse = search "" in
  Alcotest.(check (list string)) "unfiltered browsing preserves store order"
    ["alpha only"; first_match.claim; newer_match.claim] (match_texts browse);
  check_current_search_selection ~eligible:3 ~offset:0
    ~reasons:["unfiltered"; "unfiltered"; "unfiltered"] browse;
  match json_field "matches" response with
  | `List matches ->
    Alcotest.(check bool)
      "search emits no heuristic score"
      true
      (List.for_all
         (function
           | `Assoc fields -> Option.is_none (List.assoc_opt "score" fields)
           | _ -> false)
         matches);
    let first = List.hd matches in
    Alcotest.(check string) "ordinary match names premise-eligible store"
      "current_memory_snapshot"
      (string_field "store" first);
    Alcotest.(check string) "match exposes exact memory identity"
      (Masc.Keeper_memory_os_types.memory_id first_match)
      (string_field "memory_id" first);
    Alcotest.(check string) "match exposes observed basis" "observed"
      (string_field "kind" (json_field "basis" first));
    Alcotest.(check string) "match shows when the claim entered memory"
      (Masc_domain.iso8601_of_unix_seconds first_match.first_seen)
      (string_field "first_seen" first);
    Alcotest.(check string) "match shows when the claim was last observed again"
      (Masc_domain.iso8601_of_unix_seconds first_match.last_seen)
      (string_field "last_seen" first)
  | _ -> Alcotest.fail "expected matches array"
;;

let test_tools_isolate_workspace_base_path_from_ambient_decoy () =
  with_temp_dir
  @@ fun target_base ->
  with_temp_dir
  @@ fun other_base ->
  with_temp_dir
  @@ fun decoy_base ->
  let config = Masc.Workspace.default_config target_base in
  let meta = make_meta "base-path-isolated-tools" in
  let keepers_dir base_path =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  let target_keepers = keepers_dir target_base in
  let other_keepers = keepers_dir other_base in
  let decoy_keepers = keepers_dir decoy_base in
  replace_current_facts
    ~keepers_dir:other_keepers
    ~keeper_id:meta.name
    [ fact "workspace B only" ];
  replace_current_facts
    ~keepers_dir:decoy_keepers
    ~keeper_id:meta.name
    [ fact "ambient decoy workspace only" ];
  Masc_test_deps.with_workspace decoy_base (fun () ->
    let write_response =
      write_tool
        ~config
        ~meta
        ~args:(make_args ~title:"" ~content:"workspace A only")
      |> fun result -> result.Masc.Keeper_tool_execution.raw_output
      |> Yojson.Safe.from_string
    in
    Alcotest.(check bool)
      "write uses config base path"
      true
      (match json_field "ok" write_response with
       | `Bool value -> value
       | _ -> false);
    let claims_at keepers_dir =
      current_facts ~keepers_dir ~keeper_id:meta.name
      |> List.map (fun fact -> fact.Masc.Keeper_memory_os_types.claim)
    in
    Alcotest.(check (list string))
      "target receives only its write"
      [ "workspace A only" ]
      (claims_at target_keepers);
    Alcotest.(check (list string))
      "other workspace remains isolated"
      [ "workspace B only" ]
      (claims_at other_keepers);
    Alcotest.(check (list string))
      "ambient decoy remains untouched"
      [ "ambient decoy workspace only" ]
      (claims_at decoy_keepers);
    let search =
      Runtime.keeper_memory_search_json
        ~config
        ~meta
        ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
        ~args:
          (`Assoc
             [ "query", `String "workspace"
             ; "source", `String "current"
             ; "limit", `Int 10
             ])
      |> Yojson.Safe.from_string
    in
    Alcotest.(check (list string))
      "search sees only the target workspace"
      [ "workspace A only" ]
      (match_texts search);
    let status =
      (Runtime.keeper_context_status_with_outcome
        ~config
        ~meta
        ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")).raw_output
      |> Yojson.Safe.from_string
    in
    Alcotest.(check int)
      "context status counts only target facts"
      1
      (int_field "memory_facts_total" status);
    Alcotest.(check string)
      "context status leaves repository checkouts uninspected"
      "not_inspected"
      Yojson.Safe.Util.(
        status
        |> member "sandbox_live"
        |> member "repository_checkouts"
        |> member "state"
        |> to_string))
;;

(* The source parser sits behind Safe_ops.json_string, which returns its
   default for both an absent key and a key holding a non-string. Before the
   fix {"source": ["current"]} reached Current while {"source": "currnt"} was
   refused, so a type error was treated more permissively than a value error.
   These pin the parser itself; the handler now feeds it the member directly. *)
let test_source_parser_accepts_every_supported_value () =
  List.iter
    (fun s ->
      match Runtime.memory_search_source_of_string_opt s with
      | Some _ -> ()
      | None -> Alcotest.failf "supported source %S rejected" s)
    Runtime.valid_memory_search_source_strings
;;

let test_source_parser_rejects_unknown_value () =
  Alcotest.(check bool)
    "misspelled source is not a source"
    true
    (Runtime.memory_search_source_of_string_opt "currnt" = None)
;;

let test_source_parser_rejects_removed_memory_alias () =
  Alcotest.(check bool)
    "the ambiguous memory alias is a hard-cut rejection"
    true
    (Runtime.memory_search_source_of_string_opt "memory" = None)
;;

let test_source_parser_rejects_json_rendering_of_a_non_string () =
  Alcotest.(check bool)
    "a rendered JSON array is not a source"
    true
    (Runtime.memory_search_source_of_string_opt
       (Yojson.Safe.to_string (`List [ `String "current" ]))
     = None)
;;

(* --- The failure class names which side failed ------------------------ *)

let failure_class_of (execution : Masc.Keeper_tool_execution.t) =
  match execution.Masc.Keeper_tool_execution.disposition with
  | Tool_result.Failed class_ -> Some class_
  | Tool_result.Completed () | Tool_result.Deferred () -> None
;;

let check_failure_class label expected execution =
  Alcotest.(check (option string))
    label
    (Some (Tool_result.tool_failure_class_to_string expected))
    (Option.map Tool_result.tool_failure_class_to_string (failure_class_of execution))
;;

(* A Keeper's write that supersedes [old] with [claim]. The commit log keeps
   the fact that left and names the claim that took its place, which is what
   source=absorbed reads. *)
let supersede_tool ~config ~meta ~old claim =
  let response =
    (write_tool ~config ~meta
       ~args:(`Assoc [ "content", `String claim; "supersedes", `String old ]))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  if json_field "ok" response <> `Bool true
  then Alcotest.failf "the superseding write was refused: %s" (Yojson.Safe.to_string response)
;;

(* A store the runtime cannot decode is a dependency that did not answer.
   Before, [read_current_facts] raised and the dispatcher printed
   [Failure("...invalid current Memory OS snapshot...")] back to the model,
   which then retried the search with other arguments (79 such failures on
   2026-09-01, 65 of them one keeper's corrupt file). *)
let test_corrupt_snapshot_is_a_dependency_failure () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "corrupt-store" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  let snapshot_path = Filename.concat keepers_dir (meta.name ^ ".memory-current.json") in
  let oc = open_out_bin snapshot_path in
  output_string oc "{ this is not a snapshot";
  close_out oc;
  let execution =
    Runtime.keeper_memory_search_with_outcome
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String "anything"; "source", `String "current" ])
      ()
  in
  check_failure_class "corrupt store" Tool_result.Dependency_unavailable execution;
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "the store, not the query, is named"
    "snapshot_read_failed"
    (string_field "error_kind" response);
  let detail = string_field "detail" response in
  let rec mentions_path i =
    i + String.length snapshot_path <= String.length detail
    && (String.equal (String.sub detail i (String.length snapshot_path)) snapshot_path
        || mentions_path (i + 1))
  in
  Alcotest.(check bool) "the detail names the file" true (mentions_path 0)
;;

(* A keeper asks in several words, and a claim rarely holds them as one run of
   text. A claim answers when it holds the whole query, or any word of it.
   The whole-query answers come first in store order, so a search the
   substring rule answered is still answered the same way at its head; the
   rest are ranked by BM25, so a claim holding every word comes before one
   holding a single word. The absorbed facts follow the same rule, so there
   too the kind of match comes before the order they left in. *)
let test_a_query_of_several_words_is_answered () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "several-words" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let id = Masc.Keeper_memory_os_types.memory_id in
  let apart = fact "the alpha service deploys every tuesday" in
  let together = fact "alpha tuesday checklist lives in the wiki" in
  let other = fact "beta ships on tuesday" in
  let retired = fact "tuesday was chosen for alpha after the outage" in
  let retired_later = fact "the alpha tuesday window moved once" in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ apart; together; other; retired; retired_later ];
  (* [retired] leaves first, so it is first among the absorbed facts. The
     second write supersedes into the claim the first one wrote. *)
  let merged = "alpha deploys on a fixed weekday" in
  supersede_tool ~config ~meta ~old:(id retired) merged;
  supersede_tool ~config ~meta ~old:(id retired_later) merged;
  let search ?(limit = 10) ~source query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:
        (`Assoc [ "query", `String query; "source", `String source; "limit", `Int limit ])
    |> Yojson.Safe.from_string
  in
  let texts response =
    match json_field "matches" response with
    | `List items -> List.map (string_field "text") items
    | _ -> Alcotest.fail "matches is a list"
  in
  Alcotest.(check (list string))
    "the claims holding the whole query, current then absorbed, then the ones \
     holding both words apart, then the ones holding one"
    [ "alpha tuesday checklist lives in the wiki"
    ; "the alpha tuesday window moved once"
    ; "the alpha service deploys every tuesday"
    ; "tuesday was chosen for alpha after the outage"
    ; "beta ships on tuesday"
    ; "alpha deploys on a fixed weekday"
    ]
    (texts (search ~source:"all" "alpha tuesday"));
  Alcotest.(check (list string))
    "what the substring rule alone returned is the head of the result"
    [ "alpha tuesday checklist lives in the wiki" ]
    (texts (search ~limit:1 ~source:"all" "alpha tuesday"));
  Alcotest.(check (list string))
    "word order does not matter: claims holding both words come before claims \
     holding one"
    [ "the alpha tuesday window moved once"
    ; "the alpha service deploys every tuesday"
    ; "alpha tuesday checklist lives in the wiki"
    ; "tuesday was chosen for alpha after the outage"
    ; "beta ships on tuesday"
    ; "alpha deploys on a fixed weekday"
    ]
    (texts (search ~source:"all" "tuesday alpha"));
  let absorbed = search ~source:"absorbed" "alpha tuesday" in
  check_no_search_selection absorbed;
  Alcotest.(check (list string))
    "the absorbed facts answer by the same rule: the fact holding the whole \
     query comes before the one that left earlier holding only its words"
    [ "the alpha tuesday window moved once"; "tuesday was chosen for alpha after the outage" ]
    (texts absorbed);
  Alcotest.(check (list string))
    "and it is the fact holding only the words that the limit cuts"
    [ "the alpha tuesday window moved once" ]
    (texts (search ~limit:1 ~source:"absorbed" "alpha tuesday"));
  Alcotest.(check (list string))
    "a word no claim holds does not take away the claims holding the others"
    [ "alpha deploys on a fixed weekday"
    ; "the alpha service deploys every tuesday"
    ; "alpha tuesday checklist lives in the wiki"
    ]
    (texts (search ~source:"current" "alpha gamma"));
  let unanswered = search ~source:"current" "gamma delta" in
  Alcotest.(check (list string))
    "a query none of whose words any claim holds is unanswered"
    []
    (texts unanswered);
  Alcotest.(check bool) "and the answer says so" true
    (json_field "no_match" unanswered = `Bool true)
;;

(* [source=all] applies the match tier before the store order. A weaker current
   fact must not consume [limit] before an exact absorbed or history result.
   Complete-query results keep the current/source-bound/absorbed/history
   order; the claims after them are ranked by BM25 across the stores they came
   from (the shorter of two claims holding the same words ranks first). The
   default current search does not include either historical store. *)
let test_all_ranks_complete_queries_before_fragments_across_stores () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "all-match-tiers" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let ordinary_fragment = fact "ordinary alpha deploys each tuesday" in
  let absorbed_exact = fact "absorbed alpha tuesday exact" in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ ordinary_fragment; absorbed_exact ];
  supersede_tool
    ~config
    ~meta
    ~old:(Masc.Keeper_memory_os_types.memory_id absorbed_exact)
    "merged weekday decision";
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "facts/source.txt" in
  Fs_compat.mkdir_p (Filename.dirname (Filename.concat sandbox_root source_path));
  (match
     Fs_compat.save_file_atomic
       (Filename.concat sandbox_root source_path)
       "source truth\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Masc.Keeper_memory_source_current.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config
       ~meta
       ~keepers_dir
       ~now:(Time_compat.now ())
       ~claim:"source alpha deploys each tuesday"
       ~source_path
       ()
   with
   | Ok _ -> ()
   | Error error ->
     let detail =
       Masc.Keeper_memory_source_current.write_error_to_string error
     in
     Alcotest.fail detail);
  let ctx_work =
    Masc.Keeper_context_runtime.append
      (empty_ctx ())
      (Agent_core.Types.user_msg "history alpha tuesday exact")
  in
  let search ?(source = "all") limit =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work
      ~args:
        (`Assoc
           [ "query", `String "alpha tuesday"
           ; "source", `String source
           ; "limit", `Int limit
           ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "limit one keeps the first complete-query result"
    [ "absorbed alpha tuesday exact" ]
    (search 1);
  Alcotest.(check (list string))
    "limit two keeps complete-query results from later stores"
    [ "absorbed alpha tuesday exact"; "history alpha tuesday exact" ]
    (search 2);
  Alcotest.(check (list string))
    "word matches follow every complete-query result, ranked across stores"
    [ "absorbed alpha tuesday exact"
    ; "history alpha tuesday exact"
    ; "source alpha deploys each tuesday"
    ; "ordinary alpha deploys each tuesday"
    ]
    (search 4);
  Alcotest.(check (list string))
    "the default current search starts with the first current fragment"
    [ "ordinary alpha deploys each tuesday" ]
    (search ~source:"current" 1);
  Alcotest.(check (list string))
    "current scope contains ordinary and source-bound facts only"
    [ "ordinary alpha deploys each tuesday"
    ; "source alpha deploys each tuesday"
    ]
    (search ~source:"current" 4)
;;

let test_search_preserves_file_identity_when_contents_match () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "matching-file-contents" in
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let first = "sources/first.toml" and second = "sources/second.toml" in
  let bytes = "region = \"east\"\n" and claim = "The deployment region is east." in
  Fs_compat.mkdir_p (Filename.concat root "sources");
  let write path bytes =
    match Fs_compat.save_file_atomic (Filename.concat root path) bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail in
  let bind source_path =
    write source_path bytes;
    let result = write_tool ~config ~meta ~args:(make_source_args ~title:"" ~content:claim ~source_path) in
    let receipt = Yojson.Safe.from_string result.Masc.Keeper_tool_execution.raw_output in
    string_field "source_path" receipt, string_field "source_sha256" receipt in
  let first_id = bind first in
  let second_id = bind second in
  Alcotest.(check string) "equal source bytes" (snd first_id) (snd second_id);
  let identities source =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String claim; "source", `String source])
    |> Yojson.Safe.from_string |> json_field "matches" |> Yojson.Safe.Util.to_list
    |> List.map (fun row -> string_field "source_path" row, string_field "source_sha256" row) in
  List.iter (fun scope -> Alcotest.(check (list (pair string string))) scope
    [first_id; second_id] (identities scope)) ["current"; "all"];
  write first "region = \"west\"\n";
  Alcotest.(check (list (pair string string))) "only the unchanged file still supports its claim"
    [second_id] (identities "current")
;;

let test_source_write_checks_observed_bytes_before_commit () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "observed-source-write" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "config/region.txt" in
  let target = Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta) source_path in
  Fs_compat.mkdir_p (Filename.dirname target);
  let set_bytes bytes =
    match Fs_compat.save_file_atomic target bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail in
  let write fields = write_tool ~config ~meta ~args:(`Assoc fields) in
  let claim text = "content", `String text in
  let path = "source_path", `String source_path in
  let sha value = "source_sha256", `String value in
  let receipt result = Yojson.Safe.from_string result.Masc.Keeper_tool_execution.raw_output in
  set_bytes "region=east\n";
  let original = write [claim "region east"; path] |> receipt in
  let old_digest = string_field "source_sha256" original in
  let new_bytes = "region=west\n" in
  set_bytes new_bytes;
  let snapshot_path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let snapshot_bytes () = Fs_compat.load_file snapshot_path in
  let wakes = ref [] in
  let unsubscribe = Notifications.subscribe (fun event ->
    if event.Notifications.store = Source_bound && String.equal event.keeper_id meta.name then
      wakes := event.revision :: !wakes) in
  Fun.protect ~finally:unsubscribe (fun () ->
    let reject ~kind ~class_ fields =
      let before = snapshot_bytes () and previous_wakes = !wakes in
      let result = write fields in
      check_failure_class kind class_ result;
      Alcotest.(check string) "typed refusal" kind (string_field "error_kind" (receipt result));
      Alcotest.(check bool) "no domain effect" true
        (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
      Alcotest.(check string) "persisted bytes and revision preserved" before (snapshot_bytes ());
      Alcotest.(check (list int)) "no commit notification" previous_wakes !wakes in
    let stale () = reject ~kind:"source_changed_since_read" ~class_:Tool_result.Workflow_rejection
      [claim "region east"; path; sha old_digest] in
    stale ();
    List.iter (fun digests -> reject ~kind:"source_sha256_invalid" ~class_:Tool_result.Policy_rejection
      (claim "region east" :: path :: digests))
      [[sha "invalid"]; ["source_sha256", `Null]; [sha old_digest; sha old_digest]];
    reject ~kind:"source_sha256_without_path" ~class_:Tool_result.Policy_rejection
      [claim "region east"; sha old_digest];
    let invalidated = match Source.revalidate ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) () with
      | Ok projection -> projection | Error detail -> Alcotest.fail detail in
    Alcotest.(check (list string)) "change is awaiting a fresh observation" [source_path]
      (List.map (fun (i : Source.invalidation) -> i.source_path) invalidated.invalidations);
    stale ();
    let current_digest = "sha256:" ^ Agent_core_sha256.hex new_bytes in
    let current = write [claim "region west"; path; sha current_digest] |> receipt in
    Alcotest.(check string) "receipt binds the new bytes" current_digest (string_field "source_sha256" current);
    match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) ->
      Alcotest.(check (list string)) "only the new claim survives" ["region west"]
        (List.map (fun (fact : Source.fact) -> fact.claim) snapshot.facts);
      Alcotest.(check int) "successful recreation clears invalidation" 0 (List.length snapshot.invalidations);
      Alcotest.(check (list int)) "only invalidation and recreation notify"
        [snapshot.revision; snapshot.revision - 1] !wakes
    | Ok None -> Alcotest.fail "source snapshot disappeared"
    | Error detail -> Alcotest.fail detail)
;;

let test_exact_memory_answers_do_not_build_a_ranking_index () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "exact-only-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let claims = ["release region west"; "release region east"] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name (List.map fact claims);
  let index = Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:meta.name in
  let search query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String query; "source", `String "current"])
    |> Yojson.Safe.from_string |> match_texts in
  Alcotest.(check (list string)) "whole phrase keeps store order" claims (search "release region");
  Alcotest.(check bool) "no ranking database was created" false (Sys.file_exists index);
  Alcotest.(check (list string)) "mixed terms still find both facts"
    (List.sort String.compare claims) (List.sort String.compare (search "west east"))
;;

let test_fragment_contract_is_whitespace_split_substring_matching () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "fragment-contract" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ fact "concatenate task-10 safely"
    ; fact "alpha deploys tuesday"
    ; fact "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEC\xA2\x8B\xEC\x95\x84\xED\x95\x9C\xEB\x8B\xA4" (* 소주를 좋아한다 *)
    ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String query; "source", `String "current" ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "ASCII fragments are substrings rather than lexical words"
    [ "concatenate task-10 safely" ]
    (search "cat task-1");
  Alcotest.(check (list string))
    "punctuation stays in a whitespace-delimited term"
    []
    (search "alpha,");
  Alcotest.(check (list string))
    "and a term that does not match leaves the others answering"
    [ "alpha deploys tuesday" ]
    (search "alpha, tuesday");
  Alcotest.(check (list string))
    "a term of three or more characters matches inside a word, so a Korean \
     suffix does not hide the claim"
    [ "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEC\xA2\x8B\xEC\x95\x84\xED\x95\x9C\xEB\x8B\xA4" ]
    (search "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEB\xA7\x88\xEC\x85\xA8\xEB\x8B\xA4" (* 소주를 마셨다 *));
  let history_empty =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:
        (Masc.Keeper_context_runtime.append
           (empty_ctx ())
           (Agent_core.Types.user_msg "history row"))
      ~args:(`Assoc [ "query", `String ""; "source", `String "history" ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "history requires a non-empty query"
    []
    history_empty
;;

(* The commit log is read only by source=absorbed, source=dropped and
   source=all. When it cannot be read, current still answers independently;
   all answers from the current facts and names the log it went without. *)
let test_an_unreadable_memory_log_leaves_all_its_current_facts () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "memory-log-unreadable" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ fact "gamma deploys on friday" ];
  Unix.mkdir
    (Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
    0o700;
  let search source =
    Runtime.keeper_memory_search_with_outcome
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String "deploy"; "source", `String source ])
      ()
  in
  List.iter
    (fun source ->
       let alone = search source in
       check_failure_class (source ^ " alone") Tool_result.Dependency_unavailable alone;
       Alcotest.(check string) (source ^ ": the log is named")
         "memory_log_read_failed"
         (string_field "error_kind"
            (Yojson.Safe.from_string alone.Masc.Keeper_tool_execution.raw_output)))
    [ "absorbed"; "dropped" ];
  let answered source =
    (search source).Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  let default_search = answered "current" in
  (match json_field "matches" default_search with
   | `List [ matched ] ->
     Alcotest.(check string) "the current search still answers its current fact"
       "gamma deploys on friday" (string_field "text" matched)
   | _ -> Alcotest.fail "expected the one fact from the current search");
  Alcotest.(check bool) "current never touches or reports the log" true
    (match default_search with
     | `Assoc fields -> Option.is_none (List.assoc_opt "unavailable_stores" fields)
     | _ -> false);
  (match json_field "memory_writer" default_search with
   | `Assoc _ as writer ->
     Alcotest.(check string)
       "a process with no writer says the snapshot was not checked against the log"
       "none_in_process"
       (string_field "state" writer)
   | _ -> Alcotest.fail "expected the writer's state");
  let all = answered "all" in
  (match json_field "matches" all with
   | `List [ matched ] ->
     Alcotest.(check string) "the current fact is still answered"
       "gamma deploys on friday" (string_field "text" matched)
   | _ -> Alcotest.fail "expected the one current fact");
  match json_field "unavailable_stores" all with
  | `List [ store ] ->
    Alcotest.(check string) "and the missing log is named" "memory_log"
      (string_field "store" store)
  | _ -> Alcotest.fail "expected the commit log to be named unavailable"
;;

(* A preflight failure cannot append. If the request reached the journal
   and the result could not be confirmed, the next request is different. *)
let test_unconfirmed_mutation_receipts () =
  let module Journal = Masc.Librarian_log_store in
  let module Validation = Masc.Keeper_tool_memory_validation in
  let run retract =
    with_temp_dir @@ fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "uncertain-writer" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let path = Journal.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let args = make_args ~title:"" ~content:"The release branch is current." in
    let first = write_tool ~config ~meta ~args in
    let memory_id = string_field "memory_id" (Yojson.Safe.from_string first.raw_output) in
    let commit =
      match Journal.confirmed_tail path with
      | Ok (Written { last = Committed line; _ }) -> line
      | Ok _ | Error _ -> Alcotest.fail "expected a confirmed direct commit"
    in
    let evidence : Masc.Librarian_store.recovery = Snapshot_pending commit in
    let pending = Validation.Recovery_required evidence in
    let disposition, _ =
      if retract
      then Validation.memory_retract_failure_effect (Retract_unwritable pending)
      else Validation.memory_write_failure_effect (Memory_unwritable pending)
    in
    Alcotest.(check bool) "a durable commit must not be retried" true
      (disposition = Tool_result.Proven_post_effect);
    let receipt = `Assoc (Validation.recovery_fields evidence) in
    Alcotest.(check int) "which commit" commit.seq (int_field "commit_seq" receipt);
    Alcotest.(check int) "which revision" commit.revision (int_field "revision" receipt);
    let attempt () =
      if retract
      then retract_tool ~config ~meta ~args:(make_retract_args ~memory_id ~reason:"moved")
      else write_tool ~config ~meta ~args
    in
    let check why disposition (answer : Masc.Keeper_tool_execution.t) =
      check_failure_class "store needs recovery" Tool_result.Dependency_unavailable answer;
      Alcotest.(check bool) "caller sees the matching disposition" true
        (answer.failure_effect_disposition = disposition);
      let json = Yojson.Safe.from_string answer.raw_output in
      Alcotest.(check string) "reason" why (string_field "unwritable" json);
      Alcotest.(check string) "effect" (Tool_result.failure_effect_disposition_to_string disposition)
        (string_field "effect_disposition" json);
      json
    in
    let alias = path ^ ".alias" in
    Unix.link path alias;
    let uncertain = Fun.protect ~finally:(fun () -> Sys.remove alias) attempt in
    let json = check "append_unconfirmed" Tool_result.Effect_outcome_unknown uncertain in
    Alcotest.(check string) "identity for recovery" memory_id (string_field "memory_id" json);
    ignore (check "store_stopped_store_unwritable" Tool_result.Proven_pre_effect (attempt ()))
  in
  run false;
  run true
;;

(* The open journal can still grow while its directory is read-only.
   Publishing a replacement snapshot requires creating a temporary file. *)
let test_pending_snapshot () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "pending-writer" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let file = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let snapshot () = In_channel.with_open_bin file In_channel.input_all in
    let remember content = write_tool ~config ~meta ~args:(make_args ~title:"" ~content) in
    ignore (remember "We run the launch." : Masc.Keeper_tool_execution.t);
    let previous = snapshot () in
    let perm = (Unix.stat keepers_dir).st_perm in
    Unix.chmod keepers_dir 0o500;
    let execution = Fun.protect ~finally:(fun () -> Unix.chmod keepers_dir perm)
      (fun () -> remember "It is our release.") in
    let receipt = Yojson.Safe.from_string execution.raw_output in
    Alcotest.(check string) "needs publication" "snapshot_pending" (string_field "unwritable" receipt);
    Alcotest.(check int) "second commit durable" 2 (int_field "commit_seq" receipt);
    Alcotest.(check bool) "no automatic retry" true
        (execution.failure_effect_disposition = Tool_result.Proven_post_effect);
    Alcotest.(check string) "same file" previous (snapshot ());
    let writers =
      match Masc.Keeper_memory_writers.find ~base_path with
      | Some writers -> writers
      | None -> Alcotest.fail "the writer table ended"
    in
    (match Masc.Librarian_writers.resume writers meta.name with
     | Done -> ()
     | Not_done _ -> Alcotest.fail "resume failed");
    Alcotest.(check bool) "replay updated the file" true (snapshot () <> previous);
    let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    match Masc.Librarian_log_store.confirmed_tail path with
    | Ok (Written { last = Committed line; _ }) ->
       Alcotest.(check int) "no duplicate" 2 line.seq;
       Alcotest.(check string) "digest" (line.after :> string)
         (Agent_core.Checkpoint_objects.digest_of_bytes (snapshot ()) :> string)
    | Ok _ | Error _ -> Alcotest.fail "lost the original commit")
;;

(* The snapshot is unreadable before the writer can attempt this mutation. *)
let test_unwritable_store_is_a_dependency_failure () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unwritable-store" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  (* A directory where the snapshot file belongs: the writer's store cannot
     read it as a snapshot, whatever user the test runs as. *)
  Fs_compat.mkdir_p (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name);
  let execution =
    write_tool
      ~config
      ~meta
      ~args:(make_args ~title:"" ~content:"a claim that cannot be saved")
  in
  check_failure_class "unwritable store" Tool_result.Dependency_unavailable execution;
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "Memory did not take the write"
    "memory_unwritable"
    (string_field "error_kind" response);
  Alcotest.(check string)
    "the writer's store stopped on a snapshot it cannot read"
    "store_stopped_memory_unreadable"
    (string_field "unwritable" response);
  Alcotest.(check bool)
    "nothing was committed"
    true
    (execution.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  Alcotest.(check string)
    "the payload names the same disposition"
    (Tool_result.failure_effect_disposition_to_string Tool_result.Proven_pre_effect)
    (string_field "effect_disposition" response)
;;

(* A store that commits a revision without the claim in it is past the
   effect: a revision was written. No store here produces it, so the kind's
   own disposition is what keeps it from being reported as unknown. *)
let test_a_commit_that_omits_the_claim_is_after_the_effect () =
  Alcotest.(check bool)
    "commit_receipt_inconsistent is after the effect"
    true
    (fst (Masc.Keeper_tool_memory_validation.memory_write_failure_effect Commit_receipt_inconsistent)
     = Tool_result.Proven_post_effect)
;;

(* Input the caller can correct is a policy rejection, like a schema
   rejection; a fact that is not there is the state refusing, a workflow
   rejection. *)
let test_input_and_state_failures_keep_their_own_classes () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "classes" in
  check_failure_class
    "empty content is the caller's to fix"
    Tool_result.Policy_rejection
    (write_tool
       ~config
       ~meta
       ~args:(make_args ~title:"" ~content:""));
  check_failure_class
    "a malformed memory id is the caller's to fix"
    Tool_result.Policy_rejection
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:"not-an-id" ~reason:"incorrect"));
  check_failure_class
    "an absent fact is the state refusing"
    Tool_result.Workflow_rejection
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:(memory_id 'a') ~reason:"incorrect"))
;;

(* A source path the caller can fix -- missing, outside the read boundary --
   is refused before any store is touched and says so with Policy_rejection;
   only a filesystem that does not answer is a dependency failure. *)
let test_search_uses_snapshot_when_ranking_cache_is_unavailable () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unavailable-ranking-cache" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let west = "release west" and east = "another release to east" in
  let coffee = "coffee at CAFÉ" and id = "ID용 설정" and deployment = "배포 계획" in
  let claims = [west; east; coffee; id; deployment] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name (List.map fact claims);
  let index = Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:meta.name in
  let search scope query = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String scope; "query", `String query])
      |> Yojson.Safe.from_string in
  let cases =
    ["west east", [west; east]; "café absent", [coffee]; "ID nope", [id]; "배포 없음", [deployment]] in
  let check scope =
    List.map (fun (query, expected) ->
      let result = match_texts (search scope query) in
      Alcotest.(check (list string)) query (List.sort String.compare expected)
        (List.sort String.compare result);
      result) cases in
  let baseline = List.map (fun scope -> scope, check scope) ["current"; "all"] in
  let saved = index ^ ".saved" in
  Unix.rename index saved;
  Unix.mkdir index 0o700;
  List.iter (fun (scope, expected) ->
    Alcotest.(check (list (list string))) "same ordered answers while the cache is unavailable"
      expected (check scope);
    Alcotest.(check bool) "a complete negative remains conclusive" true
      (Yojson.Safe.Util.member "no_match" (search scope "astronomy") = `Bool true))
    baseline;
  Alcotest.(check bool) "search leaves the unavailable cache in place" true (Sys.is_directory index);
  Unix.rmdir index;
  Unix.rename saved index;
  List.iter (fun (scope, expected) ->
    Alcotest.(check (list (list string))) "restored cache returns the same ranks" expected (check scope)) baseline
;;

let test_failed_memory_ranking_reports_partial_results () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-ranking" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = fact "west deployment" and accented = fact "coffee at CAFÉ" in
  let retired = fact "west legacy plan" and removed = fact "west discarded plan" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ordinary; accented; retired; removed];
  let id = Masc.Keeper_memory_os_types.memory_id in
  supersede_tool ~config ~meta ~old:(id retired) "use the new plan";
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:(id removed) ~reason:"discarded") in
  Alcotest.(check bool) "fact entered dropped history" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let search source query = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String source; "query", `String query])
      |> Yojson.Safe.from_string in
  let partial response =
    Alcotest.(check bool) "the lookup exposes its incomplete ranking" true
      (Yojson.Safe.Util.member "ranking_unavailable" response = `Bool true);
    Alcotest.(check bool) "partial coverage cannot certify absence" true
      (Yojson.Safe.Util.member "no_match" response = `Null) in
  (* SQLite FTS5 rejects a quoted expression containing NUL. Another token
     of the same legal JSON string still names a stored fact. *)
  List.iter (fun (scope, expected) ->
    let found = search scope "west x\000y" in
    partial found;
    Alcotest.(check (list string)) ("scan " ^ scope) expected (match_texts found);
    let unseen = search scope "café x\000y" in
    partial unseen;
    Alcotest.(check (list string)) "partial scan cannot recover the accented case fold" [] (match_texts unseen))
    ["current", [ordinary.claim]; "absorbed", [retired.claim]; "dropped", [removed.claim];
     "all", [ordinary.claim; retired.claim; removed.claim]];
  List.iter (fun (scope, expected) ->
    let response = search scope "west" in
    Alcotest.(check (list string)) ("healthy " ^ scope) [expected] (match_texts response);
    Alcotest.(check bool) "a healthy left store supplies complete coverage" true
      (Yojson.Safe.Util.member "ranking_unavailable" response = `Null))
    ["absorbed", retired.claim; "dropped", removed.claim];
  let healthy = search "current" "café absent" in
  Alcotest.(check (list string)) "indexed search supplies its Unicode match" [accented.claim] (match_texts healthy);
  Alcotest.(check bool) "a later healthy query has complete coverage" true
    (Yojson.Safe.Util.member "ranking_unavailable" healthy = `Null)
;;

let test_partial_ranking_current_cursor () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-ranking-cursor" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    (List.map fact ["west alpha"; "west beta"; "unrelated"]);
  let search query ?cursor limit =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc (["source", `String "current"; "query", `String query;
                      "limit", `Int limit] @ Option.to_list (Option.map (fun c -> "cursor", c) cursor)))
    |> Yojson.Safe.from_string in
  let partial = search "west x\000y" in
  let whole = partial 10 and first = partial 1 in
  let second = partial ~cursor:(json_field "next_cursor" first) 1 in
  List.iter (fun page ->
    Alcotest.(check bool) "both pages identify partial ranking" true
      (Yojson.Safe.Util.member "ranking_unavailable" page = `Bool true);
    Alcotest.(check int) "one item per page" 1 (int_field "match_count" page))
    [first; second];
  Alcotest.(check (list string)) "cursor keeps every partial match in order"
    (match_texts whole) (match_texts first @ match_texts second);
  Alcotest.(check bool) "no cursor after the final partial match" true
    (Yojson.Safe.Util.member "next_cursor" second = `Null);
  (* Construct a cursor from the documented former page payload. The fixtures
     keep its query, ordered matches and persisted corpus fixed while changing
     only whether the previous read had complete ranking. *)
  let corpus = Masc.Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-corpus"
      (`Assoc ["ordinary", `List (List.map Masc.Keeper_memory_os_types.fact_to_json
                            (current_facts ~keepers_dir ~keeper_id:meta.name));
               "source", `Null; "unverified_paths", `List []]) in
  (* The revision hashes the ranked answer without [fact_version]. An emitted
     ordinary match carries it (#57005), but it is read from the facts the
     corpus revision already binds, so the cursor calculation leaves it out. *)
  let ranked_answer response =
    match json_field "matches" response with
    | `List matches ->
      `List (List.map (function
        | `Assoc fields when List.mem_assoc "fact_version" fields ->
          `Assoc (List.remove_assoc "fact_version" fields)
        | other -> Alcotest.failf "expected an emitted ordinary match: %s" (Yojson.Safe.to_string other))
        matches)
    | other -> Alcotest.failf "expected a match list: %s" (Yojson.Safe.to_string other) in
  let cursor query response ~incomplete =
    let fields = ["corpus", `String corpus; "keeper", `String meta.name;
                  "workspace", `String config.base_path; "query", `String query;
                  "matches", ranked_answer response] in
    let revision = Masc.Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-search-page"
        (`Assoc (if incomplete then fields @ ["ranking_unavailable", `Bool true] else fields)) in
    `String (Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
       (Yojson.Safe.to_string (`Assoc ["revision", `String revision; "offset", `Int 1]))) in
  let check_transition query ~incomplete =
    let answer = search query 10 in
    let continuing = search query ~cursor:(cursor query answer ~incomplete) 1 in
    Alcotest.(check (list string)) "same coverage resumes at the next match"
      (List.drop 1 (match_texts answer)) (match_texts continuing);
    let changed = search query ~cursor:(cursor query answer ~incomplete:(not incomplete)) 1 in
    Alcotest.(check string) "a change in ranking coverage alone rejects the old page"
      "stale_memory_search_cursor" (string_field "error_kind" changed) in
  check_transition "west" ~incomplete:false;
  check_transition "west x\000y" ~incomplete:true
;;

let test_only_dropped_ranking_failure_keeps_all_partial () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-dropped-only" in
  let saved = write_tool ~config ~meta ~args:(make_args ~title:"" ~content:"CAFÉ") in
  let id = string_field "memory_id" (Yojson.Safe.from_string saved.raw_output) in
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:id ~reason:"discarded") in
  Alcotest.(check bool) "only the dropped store holds the fact" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let search scope = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String scope; "query", `String "café x\000y"])
      |> Yojson.Safe.from_string in
  List.iter (fun scope ->
    let response = search scope in
    Alcotest.(check bool) "empty peer store has complete coverage" true
      (Yojson.Safe.Util.member "no_match" response = `Bool true))
    ["current"; "absorbed"];
  Alcotest.(check bool) "dropped store could not rank" true
    (Yojson.Safe.Util.member "ranking_unavailable" (search "dropped") = `Bool true);
  let partial_reads () =
    Masc.Otel_metric_store.snapshot_named "masc_keeper_memory_search_total"
    |> List.fold_left (fun count (m : Masc.Otel_metric_store.metric) ->
      if List.assoc_opt "source" m.labels = Some "all"
         && List.assoc_opt "outcome" m.labels = Some "no_match_partial_read"
      then count +. m.value else count) 0. in
  let before = partial_reads () in
  let response = search "all" in
  Alcotest.(check (list string)) "no conclusive match in the combined answer" [] (match_texts response);
  Alcotest.(check bool) "the failing store prevents a definitive negative" true
    (Yojson.Safe.Util.member "ranking_unavailable" response = `Bool true
     && Yojson.Safe.Util.member "no_match" response = `Null);
  Alcotest.(check (float 0.)) "the observation records a partial miss" (before +. 1.) (partial_reads ())
;;

let test_unreadable_source_path_is_the_callers_to_fix () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-path" in
  let write source_path =
    write_tool
      ~config
      ~meta
      ~args:(make_source_args ~title:"" ~content:"a claim" ~source_path)
  in
  let missing = write "does-not-exist.txt" in
  check_failure_class "missing source" Tool_result.Policy_rejection missing;
  let response =
    missing.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string) "named as a source read failure" "source_read_failed"
    (string_field "error_kind" response);
  check_failure_class "outside the read boundary" Tool_result.Policy_rejection
    (write "../../outside.txt")
;;

module Events = Masc.Keeper_memory_os_events

let events_for ~keepers_dir ~keeper_id =
  match Events.read ~keepers_dir ~keeper_id with
  | Error error -> Alcotest.fail (Events.file_read_error_to_string error)
  | Ok rows ->
    List.map (fun (index, row) ->
      match row with
      | Ok event -> event
      | Error error ->
        Alcotest.failf
          "events line %d unreadable: %s"
          index
          (Events.read_error_to_string error)) rows
;;

let string_list_field key json =
  match json_field key json with
  | `List items ->
    List.map
      (function
        | `String s -> s
        | _ -> Alcotest.failf "%s holds a non-string" key)
      items
  | _ -> Alcotest.failf "expected list field: %s" key
;;

(* Every ordinary fact a search returns is a retrieval of that fact,
   recorded with the query and the turn. A miss records nothing. The
   decision-log line names the same ids, so the two records agree, and counts
   the facts searched, so a miss can be told from an empty store. *)
let test_current_search_pages_all_matching_memory () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "current-pages" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = List.init 23 (fun index -> fact (Printf.sprintf "deployment decision %02d" index)) in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name ordinary;
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  List.iter (fun index ->
    let source_path = Printf.sprintf "decision-%02d.txt" index in
    Fs_compat.save_file (Filename.concat sandbox_root source_path) "original decision";
    let written = write_tool ~config ~meta
        ~args:(make_source_args ~title:""
          ~content:(Printf.sprintf "deployment source decision %02d" index) ~source_path) in
    Alcotest.(check bool) "source fact persisted" true
      (json_field "ok" (Yojson.Safe.from_string written.raw_output) = `Bool true))
    (List.init 12 Fun.id);
  let search ?cursor ?(source = "current") ?(query = "deployment") ?(limit = 10) () =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ([ "query", `String query; "source", `String source; "limit", `Int limit ]
        @ match cursor with None -> [] | Some cursor -> [ "cursor", cursor ]))
    |> Yojson.Safe.from_string in
  let first = search () in
  Alcotest.(check int) "first page respects existing page size" 10 (int_field "match_count" first);
  let cursor = json_field "next_cursor" first in
  let rec pages offset response =
    let matches = match_texts response in
    let count = List.length matches in
    check_current_search_selection
      ~eligible:35 ~offset ~reasons:(List.init count (fun _ -> "whole_query")) response;
    if json_field "truncated" response = `Bool true then
      matches @ pages (offset + count) (search ~cursor:(json_field "next_cursor" response) ())
    else (
      (* The last page leaves the field out; [json_field] fails on a missing
         one, so read it as optional. *)
      Alcotest.(check bool) "last page has no next cursor" true
        (Yojson.Safe.Util.member "next_cursor" response = `Null);
      matches) in
  let all = pages 0 first in
  let source_snapshot = match Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | _ -> Alcotest.fail "source snapshot missing" in
  Alcotest.(check (list string)) "every ordinary and source fact appears once in store order"
    (List.map (fun (f : Masc.Keeper_memory_os_types.fact) -> f.claim) ordinary
     @ List.map (fun (f : Masc.Keeper_memory_source_current.fact) -> f.claim) source_snapshot.facts)
    all;
  Alcotest.(check (list string)) "only emitted ordinary facts receive retrievals"
    (List.map Masc.Keeper_memory_os_types.memory_id ordinary)
    (List.map (fun (event : Events.event) -> event.memory_id)
       (events_for ~keepers_dir ~keeper_id:meta.name));
  let count = List.length (events_for ~keepers_dir ~keeper_id:meta.name) in
  let rejected kind response =
    Alcotest.(check string) "cursor rejection is explicit" kind (string_field "error_kind" response);
    Alcotest.(check int) "rejected cursor emits no retrieval" count
      (List.length (events_for ~keepers_dir ~keeper_id:meta.name)) in
  rejected "stale_memory_search_cursor" (search ~cursor ~query:"decision" ());
  rejected "unsupported_memory_search_cursor_scope" (search ~cursor ~source:"all" ());
  rejected "invalid_memory_search_cursor" (search ~cursor:(`String "malformed") ());
  rejected "invalid_memory_search_cursor" (search ~cursor:(`Int 10) ());
  (* The snapshot seeded above is revision 1; replacing it names that one. *)
  replace_current_facts ~expected_revision:1 ~keepers_dir ~keeper_id:meta.name
    (ordinary @ [fact "unrelated new fact changes the corpus"]);
  rejected "stale_memory_search_cursor" (search ~cursor ());
  let restart = search () in
  Alcotest.(check int) "restart after corpus change returns first page" 10 (int_field "match_count" restart);
  let source_cursor = json_field "next_cursor" restart in
  Fs_compat.save_file (Filename.concat sandbox_root "decision-00.txt") "changed source";
  let refused = Runtime.keeper_memory_search_with_outcome ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String "deployment"; "cursor", source_cursor ]) () in
  Alcotest.(check string) "source invalidation makes the old page cursor stale"
    "stale_memory_search_cursor"
    (string_field "error_kind" (Yojson.Safe.from_string refused.raw_output));
  Alcotest.(check bool) "stale cursor reports the committed source removal" true
    (refused.failure_effect_disposition = Tool_result.Proven_post_effect);
  let verification = Yojson.Safe.from_string refused.raw_output |> json_field "source_verification" in
  let changes = json_field "invalidated_sources" verification |> Yojson.Safe.Util.to_list in
  Alcotest.(check (list string)) "refused page retains the path removed by its own read"
    ["decision-00.txt"] (List.map (string_field "source_path") changes)
;;

let personal_memory_fixture_basis () =
  let module Types = Masc.Keeper_memory_os_types in
  let scope_json =
    `Assoc
      [ "account", `Assoc
          [ "kind", `String "discord_user"; "version", `Int 1
          ; "user_id", `String "900000000000000001" ]
      ; "destination", `Assoc
          [ "kind", `String "discord"; "channel_id", `String "900000000000000002"
          ; "guild_id", `String "900000000000000003" ] ]
  in
  let scope =
    match Masc.Connector_memory_scope.of_json scope_json with
    | Ok scope -> scope
    | Error error -> Alcotest.fail error
  in
  match Types.personal_observation ~scope ~message_ids:[ "900000000000000004" ] with
  | Some personal -> Types.Observed (Types.Personal personal)
  | None -> Alcotest.fail "could not create a personal observation"
;;

let test_search_versions_the_ordinary_fact_observed_by_each_call () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Store = Masc.Librarian_store in
  let module Direct = Masc.Librarian_direct in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-versions" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let turns_dir = Masc.Workspace.keepers_runtime_dir config in
  let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  ignore
    (Masc_test_deps.write_closed_turn_log ~keepers_dir:turns_dir
       ~keeper_name:meta.name ~trace_id:trace []);
  let store =
    match Store.boot ~memory_dir:keepers_dir ~turns_dir ~keeper_id:meta.name ~at:100.0 with
    | Ok store -> store
    | Error _ -> Alcotest.fail "could not start the fixture Memory store"
  in
  let remember store ~at ~basis claim =
    let by = Masc.Librarian_effects.Keeper in
    let write = Direct.Remember { claim; category = Types.Fact; basis } in
    match Direct.plan ~by ~at ~trace_id:trace (Store.memory store).facts write with
    | Direct.Writes { effects; _ } ->
      (match Store.commit_direct store ~by ~at ~trace write effects with
       | Store.Committed { store; _ } -> store
       | Store.Recovery_required _ | Store.Stopped _ | Store.Not_a_snapshot _ ->
         Alcotest.fail "the fixture update did not publish Memory")
    | Direct.Already_held | Direct.Already_done | Direct.Already_absent | Direct.Refused _ ->
      Alcotest.fail "the fixture update was not planned"
  in
  let transcript = Types.Observed Types.Transcript in
  let first_claim = "deployment tolerance is 8397 microseconds" in
  let second_claim = "deployment also records the measurement date" in
  let store = remember store ~at:100.125 ~basis:transcript first_claim in
  let store = remember store ~at:100.25 ~basis:transcript second_claim in
  let ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
  let search ?cursor source =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
      ~args:(`Assoc
        ([ "query", `String "deployment"; "source", `String source; "limit", `Int 1 ]
         @ match cursor with None -> [] | Some cursor -> [ "cursor", cursor ]))
  in
  let sole_match response =
    match json_field "matches" (Yojson.Safe.from_string response) with
    | `List [ matched ] -> matched
    | _ -> Alcotest.fail "expected one Memory match"
  in
  let fact_version matched =
    let version = string_field "fact_version" matched in
    let prefix = "sha256:" in
    let prefix_bytes = String.length prefix in
    let is_hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false in
    Alcotest.(check bool) "fact version is a SHA-256 identifier" true
      (String.length version = prefix_bytes + 64
       && String.starts_with ~prefix version
       && String.for_all is_hex (String.sub version prefix_bytes 64));
    version
  in
  let check_receipt response matched (snapshot : Current.t) =
    let response = Yojson.Safe.from_string response in
    let retrieval_id = string_field "retrieval_id" response in
    Alcotest.(check bool) "model input omits exact whole-store snapshot metadata" true
      (Yojson.Safe.Util.member "observed_snapshot" response = `Null
       && Yojson.Safe.Util.member "snapshot_sha256" response = `Null);
    let decisions =
      Fs_compat.load_jsonl (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)
      |> List.filter (fun row ->
        Yojson.Safe.Util.member "retrieval_id" row = `String retrieval_id)
    in
    (match decisions with
     | [ decision ] ->
       Alcotest.(check bool) "the generic decision record contains no private snapshot metadata" true
         (Yojson.Safe.Util.member "observed_snapshot" decision = `Null
          && Yojson.Safe.Util.member "snapshot_sha256" decision = `Null)
     | _ -> Alcotest.fail "expected one decision for this retrieval");
    let receipts =
      events_for ~keepers_dir ~keeper_id:meta.name
      |> List.filter_map (fun (event : Events.event) ->
        match event.observed_version with
        | Some version when String.equal version.retrieval_id retrieval_id ->
          Some (event.memory_id, version)
        | Some _ | None -> None)
    in
    (match receipts with
     | [ memory_id, observed ] ->
       Alcotest.(check int) "receipt names the revision read by this call" snapshot.revision
         observed.snapshot_revision;
       Alcotest.(check bool) "receipt records that snapshot's exact write time" true
         (Float.equal snapshot.updated_at observed.snapshot_updated_at);
       Alcotest.(check (option string)) "receipt records the SHA-256 of the captured stored snapshot"
         (Some (Current.snapshot_sha256 snapshot))
         (Option.map
            (fun (digest : Agent_core.Checkpoint_objects.digest) -> (digest :> string))
            observed.snapshot_sha256);
       Alcotest.(check string) "receipt binds the emitted ordinary fact"
         (string_field "memory_id" matched) memory_id;
       Alcotest.(check string) "receipt binds the emitted fact version"
         (string_field "fact_version" matched) observed.fact_version
     | _ -> Alcotest.fail "expected one stored receipt for this retrieval");
    retrieval_id
  in
  let captured_snapshot = Store.memory store in
  let captured = search "current" in
  let first = sole_match captured in
  let prior_version = fact_version first in
  let retrieval_id = check_receipt captured first captured_snapshot in
  let cursor = json_field "next_cursor" (Yojson.Safe.from_string captured) in
  let all = search "all" in
  let all_match = sole_match all in
  Alcotest.(check string) "all and current identify the same observed fact version"
    prior_version (fact_version all_match);
  Alcotest.(check bool) "repeated searches each name their own exact read" true
    (not (String.equal retrieval_id (check_receipt all all_match captured_snapshot)));
  let personal_basis = personal_memory_fixture_basis () in
  let store = remember store ~at:100.5 ~basis:personal_basis "deployment private note" in
  let after_private = search "current" in
  let private_match = sole_match after_private in
  ignore (check_receipt after_private private_match (Store.memory store) : string);
  Alcotest.(check string) "a personal-only commit leaves the ordinary version stable"
    prior_version (fact_version private_match);
  Alcotest.(check bool) "a personal-only commit leaves the ordinary cursor stable"
    true (cursor = json_field "next_cursor" (Yojson.Safe.from_string after_private));
  Alcotest.(check string) "the old cursor still reads its ordinary second page"
    second_claim (string_field "text" (sole_match (search ~cursor "current")));
  ignore (remember store ~at:100.875 ~basis:transcript first_claim : Store.t);
  let touched = sole_match (search "current") in
  Alcotest.(check string) "touch keeps the memory identity"
    (string_field "memory_id" first) (string_field "memory_id" touched);
  Alcotest.(check string) "touch within one second keeps the displayed timestamp"
    (string_field "last_seen" first) (string_field "last_seen" touched);
  Alcotest.(check bool) "touch changes the version despite the same displayed timestamp"
    true (not (String.equal prior_version (fact_version touched)));
  let rejected = Yojson.Safe.from_string (search ~cursor "current") in
  Alcotest.(check string) "touch makes the previous page cursor stale"
    "stale_memory_search_cursor" (string_field "error_kind" rejected);
  Alcotest.(check string) "the captured pre-touch input still opens its original receipt"
    retrieval_id (check_receipt captured (sole_match captured) captured_snapshot)
;;

let test_automatic_recall_versions_only_the_ordinary_facts_that_fit () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Recall = Masc.Keeper_memory_os_recall in
  let module Digest = Masc.Keeper_memory_digest in
  let module Bytes_digest = Agent_core.Checkpoint_objects in
  let config = Masc.Workspace.default_config base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let keeper_id = "automatic-recall-proof" in
  let first =
    { (fact "deployment requires an amber database") with
      category = Code_change; first_seen = 100.125; last_seen = 100.125 }
  in
  let second =
    { (fact "rollout requires an overnight hold") with
      category = Constraint; first_seen = 100.0; last_seen = 100.0 }
  in
  let overflow = fact ("oversized claim " ^ String.make (Digest.max_rendered_bytes ()) 'x') in
  let personal =
    { (fact "personal deployment note") with basis = personal_memory_fixture_basis () }
  in
  let revision = 7 in
  let write facts =
    ignore
      (write_current_snapshot ~keepers_dir ~keeper_id ~revision ~now:101.0
         ~source:{ Current.kind = Current.Librarian; trace_id = "seed" } ~facts ()
        : Current.t);
    let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
    Bytes_digest.digest_of_bytes (Fs_compat.load_file path)
  in
  let render () =
    let observed = Masc.Keeper_recall_artifact.observe_current ~config ~keeper_id ~kind:Memory_os in
    Recall.render_demand_notice ~memory_select_route:Unavailable ~memory_search_available:true
      ~config ~keepers_dir ~keeper_id ~observed
  in
  let proof_for (rendered : Recall.rendered_recall) =
    match rendered.ordinary_digest with
    | Some proof -> proof
    | None -> Alcotest.fail "expected proof for the rendered ordinary facts"
  in
  let version fact =
    match Runtime.ordinary_fact_version fact with
    | Some version -> version
    | None -> Alcotest.fail "expected an ordinary fixture fact"
  in
  let initial_digest = write [ personal; overflow; second; first ] in
  let initial = render () in
  Alcotest.(check bool) "both short ordinary claims appear with the overflow notice" true
    (contains ~needle:first.claim initial.text
     && contains ~needle:second.claim initial.text
     && contains ~needle:"+1 more fact(s)" initial.text);
  Alcotest.(check bool) "the oversized and personal claims are absent" false
    (contains ~needle:"oversized claim" initial.text || contains ~needle:personal.claim initial.text);
  (match initial.memory_block with
   | None -> Alcotest.fail "expected the division of the rendered block"
   | Some block ->
     Alcotest.(check string) "the head, the rows and the tail are the text sent" initial.text
       (block.memory_head
        ^ String.concat "" (List.map snd block.memory_rows)
        ^ block.memory_tail);
     Alcotest.(check (list string)) "one row for each fact carried inline"
       initial.inline_memory_ids
       (List.map fst block.memory_rows));
  let touched = { first with last_seen = 100.875 } in
  let touched_digest = write [ personal; overflow; second; touched ] in
  let next = render () in
  Alcotest.(check string) "the same epoch still renders identical text" initial.text next.text;
  Alcotest.(check bool) "the subsecond touch changes the ordinary fact version" true
    (not (String.equal (version first) (version touched)));
  let check_proof rendered (digest : Bytes_digest.digest) first_at_read =
    let proof = proof_for rendered in
    Alcotest.(check int) "snapshot revision" revision proof.snapshot_revision;
    Alcotest.(check string) "deferred digest hashes the bytes of this read"
      (digest :> string) (proof.snapshot_digest () :> string);
    Alcotest.(check (list (pair string string))) "only emitted ordinary facts in render order"
      [ Types.memory_id first_at_read, version first_at_read; Types.memory_id second, version second ]
      (List.map (fun (row : Recall.ordinary_fact) -> row.memory_id, row.fact_version) proof.facts)
  in
  check_proof initial initial_digest first;
  check_proof next touched_digest touched;
  ignore (write [ personal; overflow ] : Bytes_digest.digest);
  let only_omitted = render () in
  Alcotest.(check bool) "an overflow notice without fact lines gives no proof" true
    (Option.is_none only_omitted.ordinary_digest)
;;

let test_search_records_a_retrieval_per_ordinary_match () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-events" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let hit_a = fact "alpha beta first" in
  let hit_b = fact "second alpha beta" in
  let miss = fact "gamma only" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ hit_a; miss; hit_b ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String query; "source", `String "current"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  let response = search "alpha beta" in
  Alcotest.(check int) "two matches" 2 (int_field "match_count" response);
  let id = Masc.Keeper_memory_os_types.memory_id in
  let events = events_for ~keepers_dir ~keeper_id:meta.name in
  Alcotest.(check (list string))
    "one retrieval per matched fact, in result order"
    [ id hit_a; id hit_b ]
    (List.map (fun (e : Events.event) -> e.memory_id) events);
  List.iter
    (fun (e : Events.event) ->
       (match e.kind with
        | Events.Retrieved { query } ->
          Alcotest.(check string) "the query is recorded" "alpha beta" query);
       Alcotest.(check string)
         "the turn is recorded"
         (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         e.trace_id)
    events;
  ignore (search "nothing here");
  Alcotest.(check int)
    "a miss records nothing"
    2
    (List.length (events_for ~keepers_dir ~keeper_id:meta.name));
  let log_lines =
    Fs_compat.load_jsonl
      (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)
  in
  match List.rev log_lines with
  | miss_line :: hit_line :: _ ->
    Alcotest.(check (list string))
      "the hit line names the retrieved ids"
      [ id hit_a; id hit_b ]
      (string_list_field "matched_memory_ids" hit_line);
    Alcotest.(check (list string))
      "the miss line names none"
      []
      (string_list_field "matched_memory_ids" miss_line);
    Alcotest.(check int) "the miss line counts no match" 0
      (int_field "match_count" miss_line);
    Alcotest.(check (list int))
      "both lines count the current facts searched"
      [ 3; 3 ]
      [ int_field "durable_candidates" hit_line; int_field "durable_candidates" miss_line ];
    Alcotest.(check bool) "the miss read every store" false
      (match json_field "read_errors" miss_line with
       | `Bool value -> value
       | _ -> Alcotest.fail "expected bool field: read_errors")
  | _ -> Alcotest.fail "expected one decision-log line per search"
;;

(* A fact that left Memory and comes back in a search answer is retrieved
   like a current one: source=absorbed, source=dropped and source=all record
   it, so whether a fact was needed after it left can be counted (RFC
   a-memory-found-after-it-left-is-recorded-as-found). A miss records
   nothing. *)
let test_search_records_a_retrieval_of_a_fact_that_left () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "left-search-events" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = fact "west deployment" in
  let retired = fact "west legacy plan" and removed = fact "west discarded plan" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ ordinary; retired; removed ];
  let id = Masc.Keeper_memory_os_types.memory_id in
  supersede_tool ~config ~meta ~old:(id retired) "use the new plan";
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:(id removed) ~reason:"discarded") in
  Alcotest.(check bool) "fact entered dropped history" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let recorded () =
    List.map (fun (e : Events.event) -> e.memory_id) (events_for ~keepers_dir ~keeper_id:meta.name) in
  (* The ids one search adds to the sidecar, sorted: the answer order is
     tested elsewhere. *)
  let search source query =
    let before = List.length (recorded ()) in
    ignore (Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "source", `String source; "query", `String query ]));
    List.filteri (fun index _ -> index >= before) (recorded ()) |> List.sort String.compare in
  Alcotest.(check (list string)) "an absorbed fact in the answer is retrieved"
    [ id retired ] (search "absorbed" "west");
  Alcotest.(check (list string)) "a dropped fact in the answer is retrieved"
    [ id removed ] (search "dropped" "west");
  (match List.rev (events_for ~keepers_dir ~keeper_id:meta.name) with
   | { Events.kind = Events.Retrieved { query }; trace_id; _ } :: _ ->
     Alcotest.(check string) "the query is recorded" "west" query;
     Alcotest.(check string) "the turn is recorded"
       (Keeper_id.Trace_id.to_string meta.runtime.trace_id) trace_id
   | [] -> Alcotest.fail "no event after a dropped search");
  (match List.rev (Fs_compat.load_jsonl
                     (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)) with
   | line :: _ ->
     Alcotest.(check (list string)) "the decision-log line names the same ids"
       [ id removed ] (string_list_field "matched_memory_ids" line)
   | [] -> Alcotest.fail "no decision-log line after a dropped search");
  Alcotest.(check (list string)) "source=all records current and left facts alike"
    (List.sort String.compare [ id ordinary; id retired; id removed ]) (search "all" "west");
  Alcotest.(check (list string)) "a miss records nothing" [] (search "dropped" "nothing here")
;;

(* A successful retract records removal in its own journal row, which
   outlives the fact; it writes no sidecar event (#37433). A retract of an id
   no fact has records nothing. *)
let test_retract_records_a_retraction () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "retract-events" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let write () =
    (write_tool ~config ~meta ~args:(make_args ~title:"" ~content:"the deploy needs assets"))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let written_id = string_field "memory_id" (write ()) in
  let retract id =
    retract_tool
      ~config
      ~meta
      ~args:(make_retract_args ~memory_id:id ~reason:"superseded by the runbook")
  in
  let response =
    Yojson.Safe.from_string (retract written_id).Masc.Keeper_tool_execution.raw_output
  in
  Alcotest.(check bool) "retraction succeeds" true (json_field "ok" response = `Bool true);
  (* Every retraction the commit log holds, as the fact and why it left. *)
  let retractions () =
    List.concat_map removed_by (commit_lines ~keepers_dir ~keeper_id:meta.name)
  in
  let recorded = [ written_id, "retracted by the keeper: superseded by the runbook" ] in
  Alcotest.(check (list (pair string string)))
    "the commit line keeps the retracted fact with its reason" recorded (retractions ());
  Alcotest.(check int)
    "a retract writes no sidecar event" 0
    (List.length (events_for ~keepers_dir ~keeper_id:meta.name));
  ignore (retract (memory_id 'f'));
  Alcotest.(check (list (pair string string)))
    "a retract of an unknown id records nothing" recorded (retractions ());
  Alcotest.(check int) "the retracted fact is no longer current" 0
    (List.length (current_facts ~keepers_dir ~keeper_id:meta.name));
  let restored = write () in
  Alcotest.(check string)
    "the claim written again keeps its content identity" written_id
    (string_field "memory_id" restored);
  Alcotest.(check string)
    "and is a new fact, not the retracted one seen again" "inserted"
    (string_field "identity_disposition" restored);
  Alcotest.(check (list string))
    "it is current again" [ written_id ]
    (current_facts ~keepers_dir ~keeper_id:meta.name
     |> List.map Masc.Keeper_memory_os_types.memory_id);
  Alcotest.(check (list (pair string string)))
    "and the earlier retraction stays in the commit log" recorded (retractions ())
;;

(* task-1644: one turn wrote and retracted the same claim ten times each, and
   every write receipt said "inserted" as if for the first time. Each receipt
   now carries what the commit log says that id has been through, counting
   the commit it reports, while the answer the repeat guard reads stays the
   same so the loop still looks like a loop. *)
let test_alternating_write_and_retract_receipts_carry_the_id_history () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "alternating-write-retract" in
  let args = make_args ~title:"" ~content:"the build cache lives on volume b" in
  let write () =
    (write_tool ~config ~meta ~args).Masc.Keeper_tool_execution.raw_output
  in
  let retract id =
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:id ~reason:"rechecking the volume"))
      .Masc.Keeper_tool_execution.raw_output
    |> Yojson.Safe.from_string
  in
  let history json = json_field "memory_id_history" json in
  let count key json =
    match json_field key (history json) with
    | `Int n -> n
    | _ -> Alcotest.failf "expected int history field: %s" key
  in
  let check_counts label ~inserted ~retracted json =
    Alcotest.(check (pair int int))
      label
      (inserted, retracted)
      (count "inserted" json, count "retracted" json)
  in
  let fingerprint receipt =
    match
      Masc.Keeper_tool_progress_identity.digest_tool_io
        ~tool_name:"keeper_memory_write" ~input:args ~output_text:receipt ()
    with
    | Some io -> io.Masc.Keeper_tool_progress_identity.output_fingerprint
    | None -> Alcotest.fail "no fingerprint for a memory write receipt"
  in
  let first_raw = write () in
  let first = Yojson.Safe.from_string first_raw in
  let id = string_field "memory_id" first in
  check_counts "a first insert has no past" ~inserted:1 ~retracted:0 first;
  Alcotest.(check bool) "nothing was retracted yet" true
    (json_field "last_retracted_at" (history first) = `Null);
  check_counts "the retraction is counted with it" ~inserted:1 ~retracted:1 (retract id);
  let second_raw = write () in
  let second = Yojson.Safe.from_string second_raw in
  Alcotest.(check string) "the re-insert is still an insert" "inserted"
    (string_field "identity_disposition" second);
  check_counts "but it says the id was inserted and retracted before"
    ~inserted:2 ~retracted:1 second;
  (match json_field "last_retracted_at" (history second) with
   | `String _ -> ()
   | _ -> Alcotest.fail "the re-insert names when the id was last retracted");
  check_counts "the second retraction" ~inserted:2 ~retracted:2 (retract id);
  let third_raw = write () in
  check_counts "the third insert" ~inserted:3 ~retracted:2
    (Yojson.Safe.from_string third_raw);
  Alcotest.(check string) "the history stays out of the answer the repeat guard reads"
    (fingerprint first_raw) (fingerprint third_raw);
  ignore (fingerprint second_raw);
  ignore (retract id : Yojson.Safe.t);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
  let archive = Masc.Librarian_log_store.archive_path_of_log_path path in
  let old = `List [`String "librarian.id_count.v1"; `String id; `Int 0;
                   `Int 1; `Int 0; `Float 1e18] in
  let left = List.hd (Result.get_ok (Masc.Librarian_archive.read path ~current:[])).left in
  let sidecar = `Assoc
    [ "fact", Masc.Keeper_memory_os_types.fact_to_json left.fact
    ; "removal", Masc.Librarian_log_codec.removal_to_json left.removal
    ; "at", `Float 1e18
    ; "line_at", `Int left.line_at ]
  in
  Fs_compat.save_file archive
    (Yojson.Safe.to_string sidecar ^ "\n[\"librarian.id_counts.v1\",0,true]\n"
     ^ Yojson.Safe.to_string old ^ "\n");
  let committed = Yojson.Safe.from_string (write ()) in
  Alcotest.(check string) "the successful insert survives an invalid historical date"
    "inserted" (string_field "identity_disposition" committed);
  Alcotest.(check bool) "only the history is unavailable" true
    (String.length (string_field "memory_id_history_unavailable" committed) > 0)
;;

(* A folded log keeps only the last removal per id, so retractions can vanish
   with the folded detail rows; the receipt must then say every count is a
   lower bound, not only inserts (reviews on #55484). *)
let test_of_history_marks_folded_history_as_lower_bounds () =
  with_temp_dir
  @@ fun base_path ->
  let log_path = Filename.concat base_path "keeper-log.jsonl" in
  let base = Result.get_ok (Masc.Librarian_archive.history log_path) in
  let folded_fact = fact "folded away" in
  let id = Masc.Keeper_memory_os_types.memory_id folded_fact in
  let left : Masc.Librarian_archive.left =
    { fact = folded_fact
    ; removal =
        Masc.Librarian_effects.Retracted
          { by = Masc.Librarian_effects.Keeper; reason = "folded away" }
    ; at = 5.
    ; line_at = 0
    }
  in
  let folded_marker : Masc.Librarian_archive.folded =
    { through_seq = 10; min_revision = 1; max_revision = 10; min_at = 1.; max_at = 10. }
  in
  let check_folded label ~retracted history =
    let t = Masc.Keeper_memory_id_history.of_history ~memory_id:id history in
    Alcotest.(check bool) (label ^ ": folded flag set") true t.folded;
    Alcotest.(check int) (label ^ ": retracted count") retracted t.retracted;
    let key, json = Masc.Keeper_memory_id_history.receipt_field (Ok t) in
    Alcotest.(check string) (label ^ ": receipt key") "memory_id_history" key;
    (match json with
     | `Assoc fields ->
       Alcotest.(check bool)
         (label ^ ": every count is marked a lower bound")
         true
         (List.assoc "older_history_folded" fields = `Bool true)
     | _ -> Alcotest.fail (label ^ ": receipt is not an object"))
  in
  check_folded "compaction fold + sidecar" ~retracted:1
    { base with folded = Some folded_marker; unsequenced = [left] };
  check_folded "sidecar left row only" ~retracted:1 { base with unsequenced = [left] };
  check_folded "compaction marker alone" ~retracted:0
    { base with folded = Some folded_marker };
  let old = Masc.Keeper_memory_id_history.of_history ~memory_id:id
      { base with unsequenced = [{ left with at = 1e18 }] } in
  (match Masc.Keeper_memory_id_history.receipt_field (Ok old) with
   | "memory_id_history_unavailable", `String reason when String.length reason > 0 -> ()
   | _ -> Alcotest.fail "invalid archive time should affect only the history field");
  let plain = Masc.Keeper_memory_id_history.of_history ~memory_id:id base in
  Alcotest.(check bool) "unfolded log: folded flag clear" false plain.folded;
  (match Masc.Keeper_memory_id_history.receipt_field (Ok plain) with
   | key, `Assoc fields ->
     Alcotest.(check string) "unfolded log: receipt key" "memory_id_history" key;
     Alcotest.(check bool) "unfolded log: no folded marker"
       false (List.mem_assoc "older_history_folded" fields)
   | _ -> Alcotest.fail "unfolded log: receipt is not an object");
  ()
;;

let test_source_revision_boundary () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-revision" in
  let keeper_id = meta.name in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  let source_path = "plan.txt" in
  let source = Filename.concat sandbox source_path in
  let path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let save ?(now = 1.) claim =
    Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id)
      ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
    |> Result.map_error Source.write_error_to_string
  in
  let revalidate () = Source.revalidate ~config ~meta ~keepers_dir ~now:2. () in
  let retire delivered = Source.retire_delivered_invalidations ~keepers_dir ~keeper_id ~delivered () in
  let expect = function Ok row -> row | Error detail -> Alcotest.fail detail in
  let read () = match expect (Source.read_for_keepers_dir ~keepers_dir ~keeper_id) with
    | Some snapshot -> snapshot
    | None -> Alcotest.fail "source snapshot lost"
  in
  let near_limit (saved : Source.t) =
    Fs_compat.save_file path
      (Yojson.Safe.to_string (Source.to_json { saved with revision = Int.max_int - 1 }))
  in
  Fs_compat.save_file source "v1";
  let initial = expect (save ~now:253402300799. "initial") in
  Alcotest.(check int) "first revision" 1 initial.revision;
  near_limit initial;
  let revisions = ref [] in
  let stop = Notifications.subscribe (fun (event : Notifications.event) ->
    if event.store = Source_bound && String.equal event.keeper_id keeper_id then
      revisions := event.revision :: !revisions)
  in
  Fun.protect ~finally:stop @@ fun () ->
  let refuses label f =
    let before = Fs_compat.load_file path in
    let published = !revisions in
    (match f () with
     | Error reason ->
       Alcotest.(check bool) label true (contains ~needle:"revision exhausted" reason)
     | Ok _ -> Alcotest.fail (label ^ " published after the final revision"));
    Alcotest.(check string) "refusal preserves the exact snapshot" before (Fs_compat.load_file path);
    Alcotest.(check (list int)) "refusal sends no receipt" published !revisions
  in
  let before = Fs_compat.load_file path in
  Alcotest.(check bool) "unrenderable source time is refused" true
    (Result.is_error (save ~now:1e18 "initial"));
  Alcotest.(check string) "timestamp refusal precedes publication" before (Fs_compat.load_file path);
  Alcotest.(check (list int)) "no receipt for invalid time" [] !revisions;
  ignore (expect (save "last"));
  Alcotest.(check int) "last readable revision" Int.max_int (read ()).revision;
  Alcotest.(check int) "unchanged read at capacity" 1 (List.length (expect (revalidate ())).facts);
  refuses "upsert" (fun () -> save "too late");
  Fs_compat.save_file source "v2";
  refuses "invalidating read" revalidate;
  near_limit initial;
  let removed = (expect (revalidate ())).invalidations in
  Alcotest.(check int) "last invalidation" 1 (List.length removed);
  let pending = read () in
  let capture () = match expect (Source.read_for_recall ~keepers_dir ~keeper_id) with
    | Some (_, delivered) -> delivered
    | None -> Alcotest.fail "missing source revision"
  in
  let other = List.map (fun (inv : Source.invalidation) -> { inv with invalidated_at = 99. }) removed in
  Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json {pending with invalidations = other}));
  let unrelated = capture () in
  Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json pending));
  Alcotest.(check int) "unrelated retirement is a no-op" 0 (expect (retire unrelated));
  refuses "retirement" (fun () -> retire (capture ()));
  near_limit pending;
  Alcotest.(check int) "last retirement" 1 (expect (retire (capture ())));
  Alcotest.(check int) "no invalidations remain" 0 (List.length (read ()).invalidations);
  Alcotest.(check (list int)) "only the three final commits publish"
    [Int.max_int; Int.max_int; Int.max_int] !revisions
;;

let test_source_snapshot_commit_notifications () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Notifications = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-commit-notifications" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
  Fs_compat.mkdir_p keepers_dir;
  let physical_keepers_dir = Unix.realpath keepers_dir in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  let absolute = Filename.concat sandbox_root source_path in
  let write_bytes bytes = match Fs_compat.save_file_atomic absolute bytes with
    | Ok () -> () | Error detail -> Alcotest.fail detail
  in
  let observed = ref [] in
  let stop = Notifications.subscribe (fun (event : Notifications.event) ->
    if String.equal event.keepers_dir physical_keepers_dir then (
      let snapshot =
        File_lock_eio.with_lock
          (Source.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
          (fun () -> Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
      in
      observed := (event, snapshot) :: !observed))
  in
  let upsert ~ordinary_facts =
    Source.upsert_file_fact ~ordinary_facts ~config ~meta ~keepers_dir
      ~now:100. ~claim:"source-backed fact" ~source_path ()
  in
  let write () = match upsert ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name) with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let revalidate () = match Source.revalidate ~config ~meta ~keepers_dir ~now:200. () with
    | Ok projection -> projection | Error detail -> Alcotest.fail detail
  in
  let for_this_keeper f ~keepers_dir ~keeper_id =
    if String.equal keepers_dir physical_keepers_dir && String.equal keeper_id meta.name then f ()
  in
  let observed_commits_at_attempt = ref [] in
  let restore = Source.install_commit_observer (for_this_keeper (fun () ->
    observed_commits_at_attempt := List.length !observed :: !observed_commits_at_attempt))
  in
  Fun.protect ~finally:(fun () -> restore (); stop ()) (fun () ->
    ignore (revalidate ());
    Alcotest.(check int) "absent revalidation is not a write" 0 (List.length !observed);
    write_bytes "first source\n";
    (match upsert ~ordinary_facts:(fun ~keepers_dir:_ -> Error "ordinary facts unavailable") with
     | Error (Source.Store_write_failed detail) ->
       Alcotest.(check string) "rejected write" "ordinary facts unavailable" detail
     | Ok _ | Error (Source.Source_read_failed _ | Source.Source_changed_since_read) -> Alcotest.fail "expected a rejected write");
    let cancelled = Eio.Cancel.Cancelled Exit in
    Alcotest.check_raises "interrupted write" cancelled (fun () ->
      ignore (upsert ~ordinary_facts:(fun ~keepers_dir:_ -> raise cancelled)));
    write ();
    ignore (revalidate ());
    Alcotest.(check int) "unchanged revalidation emits nothing" 1 (List.length !observed);
    Alcotest.(check (list int)) "attempt observer sees the commits already announced"
      [0; 0; 0; 1; 1] (List.rev !observed_commits_at_attempt);
    let override_calls = ref 0 in
    let release_from_callback = ref (fun () -> ()) in
    let override = for_this_keeper (fun () -> incr override_calls; !release_from_callback ()) in
    let release_older = Source.install_commit_observer override in
    let release_newer = Source.install_commit_observer override in
    release_from_callback := release_newer;
    Fun.protect ~finally:(fun () -> release_newer (); release_older ()) (fun () ->
      release_older ();
      release_older ();
      let previous_attempts = !observed_commits_at_attempt in
      write_bytes "changed source\n";
      let invalidated = revalidate () in
      Alcotest.(check int) "source change persists invalidation" 1 (List.length invalidated.invalidations);
      Alcotest.(check int) "newer registration of the same callback is still active" 1 !override_calls;
      Alcotest.(check (list int)) "only the newest registration receives the attempt"
        previous_attempts !observed_commits_at_attempt;
      ignore (revalidate ());
      Alcotest.(check int) "a released registration stays retired" 1 !override_calls;
      Alcotest.(check (list int)) "the original observer resumes after the override"
        (2 :: previous_attempts) !observed_commits_at_attempt);
    Alcotest.(check int) "pending invalidation recheck emits nothing" 2 (List.length !observed);
    write ();
    Sys.remove absolute;
    ignore (revalidate ());
    (match Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name) ~config ~meta ~keepers_dir ~now:300.
      ~claim:"missing source" ~source_path () with
     | Error (Source.Source_read_failed _) -> ()
     | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
     | Ok _ -> Alcotest.fail "missing source unexpectedly committed");
    Alcotest.(check int) "only four snapshot commits notify" 4 (List.length !observed);
    List.rev !observed |> List.iteri (fun index (event, snapshot) ->
      Alcotest.(check int) "source revision" (index + 1) event.Notifications.revision;
      Alcotest.(check bool) "source-bound store" true (event.store = Notifications.Source_bound);
      match snapshot with
      | Ok (Some snapshot) -> Alcotest.(check int) "committed state readable outside locks" event.revision snapshot.Source.revision
      | Ok None | Error _ -> Alcotest.fail "notification preceded source commit");
    stop ();
    write_bytes "recreated source\n";
    write ();
    Alcotest.(check int) "unsubscribe detaches source listener" 4 (List.length !observed))
;;

let test_source_tool_persistence_evidence () =
  let module Source = Masc.Keeper_memory_source_current in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-effect" in
  let keeper_id = meta.name in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "input.txt" in
  let path = Source.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  Fs_compat.mkdir_p keepers_dir;
  Fs_compat.save_file (Filename.concat sandbox source_path) "bytes";
  let attempt expected =
    let args = make_source_args ~title:"Observation" ~content:"read the file" ~source_path in
    let result = Runtime.keeper_memory_write_with_outcome ~config ~meta ~args in
    let json = Yojson.Safe.from_string result.raw_output in
    Alcotest.(check bool) "failed" true (json_field "ok" json = `Bool false);
    Alcotest.(check string) "wire error kind" "persistence_failed" (string_field "error_kind" json);
    Alcotest.(check bool) "execution effect" true (result.failure_effect_disposition = expected);
    Alcotest.(check string) "wire effect"
      (Tool_result.failure_effect_disposition_to_string expected) (string_field "effect_disposition" json);
    json
  in
  let lock = File_lock_eio.lock_file_path path in
  Unix.mkdir lock 0o700;
  ignore (attempt Tool_result.Proven_pre_effect);
  Alcotest.(check bool) "no file after lock refusal" false (Sys.file_exists path);
  Unix.rmdir lock;
  let refused =
    Source.upsert_file_fact_with_outcome
      ~ordinary_facts:(fun ~keepers_dir:_ -> Unix.mkdir path 0o700; Ok [])
      ~config ~meta ~keepers_dir ~now:1. ~claim:"replace a directory" ~source_path ()
  in
  (match refused with
   | Error (Store_write_failed _, Pre) -> ()
   | _ -> Alcotest.fail "failed rename did not resolve to pre-effect");
  Unix.rmdir path;
  let stop = Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:_ -> raise Exit) in
  let json = Fun.protect ~finally:stop (fun () -> attempt Tool_result.Proven_post_effect) in
  Alcotest.(check int) "confirmed revision" 1 (Yojson.Safe.Util.to_int (json_field "revision" json));
  (match Source.read_for_keepers_dir ~keepers_dir ~keeper_id with
   | Ok (Some row) ->
     Alcotest.(check int) "actual installed revision" 1 row.revision;
     Fs_compat.save_file path (Yojson.Safe.to_string (Source.to_json { row with revision = Int.max_int }))
   | Ok None | Error _ -> Alcotest.fail "missing write after observer failure");
  let before = Fs_compat.load_file path in
  ignore (attempt Tool_result.Proven_pre_effect);
  Alcotest.(check string) "exhaustion cannot change the file" before (Fs_compat.load_file path);
  let evidence =
    fst (Masc.Keeper_tool_memory_validation.memory_write_failure_effect (Source_persistence_failed Unknown))
  in
  Alcotest.(check bool) "an unconfirmed replacement stays unknown" true
    (evidence = Tool_result.Effect_outcome_unknown)
;;

let test_source_tool_preserves_cancellation () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-interruption" in
  let source_path = "report.txt" in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  Fs_compat.save_file (Filename.concat sandbox source_path) "evidence";
  let failure = Fun.Finally_raised (Eio.Cancel.Cancelled Exit) in
  let stop =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name then raise failure)
  in
  Fun.protect ~finally:stop @@ fun () ->
  let args = make_source_args ~title:"Observation" ~content:"file was read" ~source_path in
  Alcotest.check_raises "the tool preserves a wrapped cancellation after save" failure
    (fun () -> ignore (Runtime.keeper_memory_write_with_outcome ~config ~meta ~args));
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match Masc.Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
  | Ok (Some snapshot) -> Alcotest.(check int) "already visible" 1 snapshot.revision
  | Ok None | Error _ -> Alcotest.fail "the source write was not visible"
;;

let test_source_recall_preserves_cancellation () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  let module Source = Masc.Keeper_memory_source_current in
  let module Recall = Masc.Keeper_memory_os_recall in
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-recall-interruption" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let source_path = "report.txt" in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  let host_path = Filename.concat sandbox source_path in
  Fs_compat.save_file host_path "before";
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config
       ~meta
       ~keepers_dir
       ~now:1700000000.0
       ~claim:"file was read"
       ~source_path
       ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Fs_compat.save_file host_path "after";
  let failure = Fun.Finally_raised (Eio.Cancel.Cancelled Exit) in
  let stop =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name
      then raise failure)
  in
  Fun.protect ~finally:stop @@ fun () ->
  Alcotest.check_raises
    "recall revalidation preserves wrapped cancellation after save"
    failure
    (fun () ->
       ignore
         (Recall.render_if_enabled_with_delivered
            ~artifact_reader_available:true
            ~memory_search_available:false
            ~config
            ~meta
            ~keepers_dir
            ~keeper_id:meta.name
            ~now:1700000100.0
            ()));
  let delivered =
    match Source.read_for_recall ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some (snapshot, delivered)) ->
      Alcotest.(check int) "revalidation committed" 2 snapshot.revision;
      Alcotest.(check int) "one invalidation recorded" 1 (List.length snapshot.invalidations);
      delivered
    | Ok None | Error _ -> Alcotest.fail "the revalidated snapshot was not visible"
  in
  let stop_second =
    Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id meta.name
      then raise (Eio.Cancel.Cancelled Not_found))
  in
  Fun.protect ~finally:stop_second @@ fun () ->
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir
       ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered
       ()
   with
   | Ok _ | Error _ ->
     Alcotest.fail "turn settlement retirement must not swallow combined cancellation"
   | exception Eio.Exn.Multiple failures ->
     Alcotest.(check int) "both cancellations preserved" 2 (List.length failures)
   | exception exn ->
     Alcotest.fail ("unexpected exception: " ^ Printexc.to_string exn));
  match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
  | Ok (Some snapshot) ->
    Alcotest.(check int) "retirement committed" 3 snapshot.revision;
    Alcotest.(check int) "invalidation retired" 0 (List.length snapshot.invalidations)
  | Ok None | Error _ -> Alcotest.fail "the retired snapshot was not visible"
;;

let with_molt_observer f =
  let signals = ref [] in
  Render.set_molt_receiver
    (Some
       { unavailable = (fun _ ~keeper_id:_ -> None)
       ; request =
           (fun _ ~keeper_id budget ->
             signals := (keeper_id, budget) :: !signals;
             true)
       });
  Fun.protect
    ~finally:(fun () -> Render.set_molt_receiver None)
    (fun () -> f signals)
;;

let test_ordinary_commit_budget_preserves_store_on_rejection () =
  with_temp_dir @@ fun keepers_dir ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let location : Render.location = { base_path = keepers_dir; keepers_dir } in
  let keeper_id = "ordinary-budget" in
  let initial = [ fact "small current fact" ] in
  let initial_budget =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:0 ~ordinary_facts:initial ~source_lines:[]
  in
  (match initial_budget with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "small initial fact should be within threshold");
  Render.notify_molt_if_recommended ~location ~keeper_id initial_budget;
  replace_current_facts ~keepers_dir ~keeper_id initial;
  Alcotest.(check int) "within-threshold commit emits no molt signal" 0 (List.length !signals);
  let prev_bytes = Render.facts_payload_bytes ~ordinary_facts:initial ~source_lines:[] in
  let proposed = current_facts ~keepers_dir ~keeper_id @ [ fact (String.make 600 'x') ] in
  let outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:prev_bytes ~ordinary_facts:proposed ~source_lines:[]
  in
  (match outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "growth past soft threshold with healthy receiver must recommend molt");
  let snapshot =
    write_current_snapshot
      ~keepers_dir ~keeper_id ~revision:2
      ~now:(Time_compat.now ())
      ~source:{ Current.kind = Current.Librarian; trace_id = "oversize" }
      ~facts:proposed ()
  in
  Render.notify_molt_if_recommended ~location ~keeper_id outcome;
  Alcotest.(check int) "commit succeeds without hard budget refusal" 2 snapshot.revision;
  Alcotest.(check int) "all proposed facts persisted" 2 (List.length snapshot.facts);
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for exact keeper" keeper_id notified_keeper;
     Alcotest.(check bool) "molt reports payload above soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 non-blocking molt signal, got %d" (List.length other))
;;

let test_over_budget_retraction_recovers_incrementally () =
  with_temp_dir @@ fun keepers_dir ->
  with_molt_observer @@ fun signals ->
  let location : Render.location = { base_path = keepers_dir; keepers_dir } in
  let keeper_id = "retraction-budget" in
  let first = fact (String.make 300 'a') in
  let second = fact (String.make 300 'b') in
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "1000" @@ fun () ->
  let seed_facts = [ first; second ] in
  let seed_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:0 ~ordinary_facts:seed_facts ~source_lines:[]
  in
  Render.notify_molt_if_recommended ~location ~keeper_id seed_outcome;
  replace_current_facts ~keepers_dir ~keeper_id seed_facts;
  Alcotest.(check int) "seed within threshold emits no molt" 0 (List.length !signals);
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "200" @@ fun () ->
  let prev_bytes = Render.facts_payload_bytes ~ordinary_facts:seed_facts ~source_lines:[] in
  let after_retract = [ second ] in
  let retract_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:prev_bytes ~ordinary_facts:after_retract ~source_lines:[]
  in
  (match retract_outcome with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "a reducing over-budget retraction was rejected");
  Render.notify_molt_if_recommended ~location ~keeper_id retract_outcome;
  replace_current_facts ~expected_revision:1 ~keepers_dir ~keeper_id after_retract;
  Alcotest.(check int) "shrinking commit emits no new molt signal" 0 (List.length !signals);
  let remaining = current_facts ~keepers_dir ~keeper_id in
  Alcotest.(check int) "one fact remains" 1 (List.length remaining);
  let remaining_bytes = Render.facts_payload_bytes ~ordinary_facts:remaining ~source_lines:[] in
  Alcotest.(check bool) "remaining fact is still over the reduced threshold" true
    (remaining_bytes > 200);
  Alcotest.(check bool) "the second fact remains" true
    (String.equal (List.hd remaining).claim second.claim);
  (* Growth past threshold commits cleanly and notifies the Librarian to molt. *)
  let grown = remaining @ [ fact "new fact" ] in
  let grow_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:remaining_bytes ~ordinary_facts:grown ~source_lines:[]
  in
  (match grow_outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "growth should commit and signal molt");
  replace_current_facts ~expected_revision:2 ~keepers_dir ~keeper_id grown;
  Render.notify_molt_if_recommended ~location ~keeper_id grow_outcome;
  Alcotest.(check int) "growth commit succeeded" 2
    (List.length (current_facts ~keepers_dir ~keeper_id));
  Alcotest.(check int) "growth past threshold fired molt signal" 1 (List.length !signals);
  let grown_bytes = Render.facts_payload_bytes ~ordinary_facts:grown ~source_lines:[] in
  let recovered = List.filter (fun (f : Masc.Keeper_memory_os_types.fact) -> not (String.equal f.claim second.claim)) grown in
  let recover_outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id ~previous_bytes:grown_bytes ~ordinary_facts:recovered ~source_lines:[]
  in
  (match recover_outcome with
   | Render.Within_threshold _ -> ()
   | Render.Molt_recommended _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "final recovery retraction was rejected");
  replace_current_facts ~expected_revision:3 ~keepers_dir ~keeper_id recovered;
  Alcotest.(check int) "one remaining fact after retracting second" 1
    (List.length (current_facts ~keepers_dir ~keeper_id))
;;

let test_source_commit_budget_counts_ordinary_facts () =
  with_temp_dir @@ fun base_path ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-aggregate-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    [ fact (String.make 180 'o') ];
  Alcotest.(check int) "initial ordinary fact within threshold" 0 (List.length !signals);
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  (match Fs_compat.save_file_atomic
     (Filename.concat sandbox_root source_path) "source value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:(Time_compat.now ())
       ~claim:(String.make 180 's') ~source_path ()
   with
   | Ok snapshot ->
     Alcotest.(check int) "source fact committed without hard refusal" 1
       (List.length snapshot.facts)
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for source keeper" meta.name notified_keeper;
     Alcotest.(check bool) "combined ordinary + source exceeded soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 molt signal on combined source commit, got %d" (List.length other))
;;

let test_ordinary_commit_budget_counts_source_facts () =
  with_temp_dir @@ fun base_path ->
  with_env Env_config.KeeperMemoryOs.facts_max_bytes_env_key "500" @@ fun () ->
  with_molt_observer @@ fun signals ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "ordinary-aggregate-budget" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "source.txt" in
  (match Fs_compat.save_file_atomic
     (Filename.concat sandbox_root source_path) "source value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact
       ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:(Time_compat.now ())
       ~claim:(String.make 180 's') ~source_path ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Alcotest.(check int) "initial source fact within threshold" 0 (List.length !signals);
  let source_lines =
    match Source.read_budget_lines ~keepers_dir ~keeper_id:meta.name with
    | Ok lines -> lines
    | Error detail -> Alcotest.fail detail
  in
  let previous_bytes = Render.facts_payload_bytes ~ordinary_facts:[] ~source_lines in
  let location : Render.location = { base_path = config.base_path; keepers_dir } in
  let ordinary_facts = [ fact (String.make 180 'o') ] in
  let outcome =
    Render.evaluate_facts_budget ~origin:(Source_proposal location)
      ~keeper_id:meta.name ~previous_bytes ~ordinary_facts ~source_lines
  in
  (match outcome with
   | Render.Molt_recommended _ -> ()
   | Render.Within_threshold _ | Render.Backstop_exceeded _ ->
     Alcotest.fail "combined ordinary + source must recommend molt");
  let snapshot =
    write_current_snapshot
      ~keepers_dir ~keeper_id:meta.name ~revision:1
      ~now:(Time_compat.now ())
      ~source:{ Current.kind = Current.Librarian; trace_id = "oversize" }
      ~facts:ordinary_facts ()
  in
  Render.notify_molt_if_recommended ~location ~keeper_id:meta.name outcome;
  Alcotest.(check int) "ordinary fact committed without hard refusal" 1
    (List.length snapshot.facts);
  (match !signals with
   | [ (notified_keeper, budget) ] ->
     Alcotest.(check string) "molt notified for ordinary keeper" meta.name notified_keeper;
     Alcotest.(check bool) "combined ordinary + source exceeded soft threshold" true
       (budget.Render.total_bytes > budget.Render.maximum_bytes)
   | other ->
     Alcotest.failf "expected 1 molt signal on combined ordinary commit, got %d" (List.length other))
;;

let test_source_invalidation_committed_turn_retirement () =
  with_temp_dir @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let module Recall = Masc.Keeper_memory_os_recall in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "invalidation-retirement" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let source_path = "deploy.env" in
  let host_path = Filename.concat sandbox_root source_path in
  let write_file content =
    match Fs_compat.save_file_atomic host_path content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let upsert ~now claim =
    match
      Source.upsert_file_fact
        ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
    with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let read_snapshot () =
    match Source.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snap) -> snap
    | Ok None -> Alcotest.fail "expected source-bound snapshot"
    | Error detail -> Alcotest.fail detail
  in
  let render_demand ~now =
    match
      Recall.render_if_enabled_with_delivered
        ~memory_search_available:true ~artifact_reader_available:false
        ~config ~meta ~keepers_dir ~keeper_id:meta.name ~now ()
    with
    | Some rendered -> rendered
    | None -> Alcotest.fail "expected recall block"
  in
  (* 1. Create a source-bound fact, mutate the file, and invalidate with a
     fractional float timestamp to exercise JSON float round-trip matching. *)
  write_file "env=prod-v1\n";
  upsert ~now:1700000000.125 "Deployment env is prod-v1.";
  write_file "env=prod-v2\n";
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000100.1234567 () with
   | Ok projection ->
     Alcotest.(check int) "revalidation produces one invalidation" 1
       (List.length projection.invalidations)
   | Error detail -> Alcotest.fail detail);
  let snap_before = read_snapshot () in
  Alcotest.(check int) "budget_lines counts the pending invalidation" 1
    (List.length (Source.budget_lines (Some snap_before)));
  (* 2. Demand notice delivers the invalidation once without mutating disk. *)
  let delivered_turn1 = render_demand ~now:1700000200.0 in
  Alcotest.(check bool) "demand notice renders invalidated source_path" true
    (contains ~needle:"1 pending invalidations" delivered_turn1.text
     && contains ~needle:source_path delivered_turn1.text
     && contains ~needle:"reason=source_changed" delivered_turn1.text);
  Alcotest.(check int) "delivered list captures exact invalidation" 1
    (List.length delivered_turn1.delivered_invalidations);
  (* 3. Failed / uncommitted turn retains 100% of invalidations (failure_keeps_evidence). *)
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_not_committed
       ~delivered:delivered_turn1.delivered_invalidations
       ()
   with
   | Ok retired -> Alcotest.(check int) "uncommitted turn retires nothing" 0 retired
   | Error detail -> Alcotest.fail detail);
  let settle invalidations turn_result receipt =
    let settled = Turn_fsm_laws.Finish.settle Fun.id turn_result receipt in
    Masc.Keeper_agent_run_receipt.retire_delivered ~keeper_name:meta.name
      ~turn_result ~settled
      (Some { Masc.Keeper_run_tools_hook_accumulator.keepers_dir; invalidations }) in
  let delivered = delivered_turn1.delivered_invalidations in
  settle delivered (Ok ()) (Error "receipt");
  settle delivered (Error "turn") (Ok ());
  settle delivered (Error "turn") (Error "receipt");
  let snap_after_fail = read_snapshot () in
  Alcotest.(check int) "revision unchanged on uncommitted turn"
    snap_before.revision snap_after_fail.revision;
  Alcotest.(check int) "invalidation retained on uncommitted turn" 1
    (List.length snap_after_fail.invalidations);
  (* 4. Crash between commit and retire self-heals on next committed turn:
     render again -> still delivered -> commit & retire -> 0 rows & shrunk budget. *)
  let delivered_turn2 = render_demand ~now:1700000300.0 in
  Alcotest.(check int) "next turn still receives unretired invalidation" 1
    (List.length delivered_turn2.delivered_invalidations);
  settle delivered_turn2.delivered_invalidations (Ok ()) (Ok ());
  let snap_after_commit = read_snapshot () in
  Alcotest.(check int) "revision bumps once on retirement"
    (snap_before.revision + 1) snap_after_commit.revision;
  Alcotest.(check int) "invalidations cleared after committed turn" 0
    (List.length snap_after_commit.invalidations);
  Alcotest.(check int) "budget_lines shrinks to zero after retirement" 0
    (List.length (Source.budget_lines (Some snap_after_commit)));
  let clean_turn = render_demand ~now:1700000400.0 in
  Alcotest.(check bool) "clean demand notice reports 0 pending invalidations and omits path" true
    (contains ~needle:"0 pending invalidations" clean_turn.text
     && not (contains ~needle:source_path clean_turn.text));
  Alcotest.(check int) "clean turn delivers zero invalidations" 0
    (List.length clean_turn.delivered_invalidations);
  (* Repeat retirement of already-retired rows is a no-op with no revision bump. *)
  (match
     Source.retire_delivered_invalidations
       ~keepers_dir ~keeper_id:meta.name
       ~delivered:delivered_turn2.delivered_invalidations
       ()
   with
   | Ok retired -> Alcotest.(check int) "repeat retirement is a no-op" 0 retired
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check int) "repeat retirement does not bump revision"
    snap_after_commit.revision (read_snapshot ()).revision;
  (* 5. Concurrent newer invalidation for the EXACT same source_path survives
     retirement of an earlier delivered invalidation. *)
  write_file "env=prod-v3\n";
  upsert ~now:1700000500.0 "Deployment env is prod-v3.";
  write_file "env=prod-v4\n";
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000600.25 () with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  let earlier_delivered = (render_demand ~now:1700000650.0).delivered_invalidations in
  Alcotest.(check int) "earlier invalidation delivered" 1 (List.length earlier_delivered);
  (* Concurrently re-bind and then remove the source file, producing a newer invalidation. *)
  upsert ~now:1700000700.0 "Deployment env is prod-v4.";
  Sys.remove host_path;
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1700000800.75 () with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  let snap_with_newer = read_snapshot () in
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered:earlier_delivered
       ()
   with
   | Ok retired ->
     Alcotest.(check int) "stale delivered invalidation cannot retire newer invalidation" 0 retired
   | Error detail -> Alcotest.fail detail);
  let snap_after_stale_retire = read_snapshot () in
  Alcotest.(check int) "newer invalidation keeps revision untouched"
    snap_with_newer.revision snap_after_stale_retire.revision;
  (match snap_after_stale_retire.invalidations with
   | [ (inv : Source.invalidation) ] ->
     Alcotest.(check string) "same source_path survives" source_path inv.source_path;
     Alcotest.(check bool) "newer reason survives" true (inv.reason = Source.Source_unavailable)
   | _ -> Alcotest.fail "expected newer invalidation to survive");
  (* Rebinding the same file can produce the same path, reason and
     timestamp. A late successful turn may only retire its own notice. *)
  let repeated = 1700000900.125 in
  let lose_source version =
    write_file version;
    upsert ~now:repeated "Rebind this file.";
    Sys.remove host_path;
    match Source.revalidate ~config ~meta ~keepers_dir ~now:repeated () with
    | Ok _ -> ()
    | Error reason -> Alcotest.fail reason in
  lose_source "first\n";
  let original = read_snapshot () in
  let stale = (render_demand ~now:repeated).delivered_invalidations in
  Alcotest.(check int) "first notice was delivered" 1 (List.length stale);
  lose_source "second\n";
  let replacement = read_snapshot () in
  Alcotest.(check bool) "the notice fields alone cannot identify the write" true
    (original.invalidations = replacement.invalidations);
  Alcotest.(check bool) "rebinding published another revision" true
    (original.revision < replacement.revision);
  settle stale (Ok ()) (Ok ());
  let after = read_snapshot () in
  Alcotest.(check int) "a stale success cannot retire the replacement"
    replacement.revision after.revision;
  Alcotest.(check int) "one replacement still pending" 1 (List.length after.invalidations);
  (* A second store can have identical bytes and revision. Change the
     directory binding between rendering and retirement. *)
  let alias = Filename.concat base_path "source-alias" in
  let clone = Filename.concat base_path "source-clone" in
  Fs_compat.mkdir_p clone;
  let clone_path = Source.path_for_keepers_dir ~keepers_dir:clone ~keeper_id:meta.name in
  let clone_bytes = Yojson.Safe.to_string (Source.to_json after) in
  Fs_compat.save_file clone_path clone_bytes;
  Unix.symlink keepers_dir alias;
  let latest =
    match Recall.render_if_enabled_with_delivered
      ~memory_search_available:false ~artifact_reader_available:true ~config ~meta
      ~keepers_dir:alias ~keeper_id:meta.name ~now:repeated () with
    | Some rendered -> rendered.delivered_invalidations
    | None -> Alcotest.fail "expected revalidated recall"
  in
  Alcotest.(check int) "revalidated recall issues a receipt" 1 (List.length latest);
  Unix.unlink alias;
  Unix.symlink clone alias;
  (match Source.retire_delivered_invalidations ~keepers_dir:alias ~keeper_id:meta.name
           ~delivered:latest () with
   | Ok removed -> Alcotest.(check int) "a different store retires nothing" 0 removed
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check string) "the other store is untouched" clone_bytes (Fs_compat.load_file clone_path);
  Unix.unlink alias;
  (* An unrelated save postpones retirement until the next delivery. *)
  let other_path = "other.txt" in
  Fs_compat.save_file (Filename.concat sandbox_root other_path) "still here";
  (match Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
           ~config ~meta ~keepers_dir ~now:repeated ~claim:"An unrelated claim."
           ~source_path:other_path () with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  let changed = read_snapshot () in
  settle latest (Ok ()) (Ok ());
  Alcotest.(check int) "unrelated save also invalidates delivery"
    changed.revision (read_snapshot ()).revision;
  let fresh = (render_demand ~now:repeated).delivered_invalidations in
  Alcotest.(check int) "pending notice is delivered again" 1 (List.length fresh);
  settle fresh (Ok ()) (Ok ());
  let retired = read_snapshot () in
  Alcotest.(check int) "fresh success retires the replacement" 0 (List.length retired.invalidations);
  Alcotest.(check int) "unrelated fact preserved" 1 (List.length retired.facts);
  (* 6. Filesystem / lock exceptions during post-commit retirement are caught
     as Error rather than aborting an already-committed turn. *)
  let not_a_dir = Filename.concat base_path "not-a-directory" in
  Fs_compat.save_file not_a_dir "blocker";
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir:not_a_dir ~keeper_id:meta.name
       ~settlement:Recall.Turn_committed
       ~delivered:earlier_delivered
       ()
   with
   | Error detail ->
     Alcotest.(check bool) "caught error is non-empty" true (String.trim detail <> "")
   | Ok _ -> Alcotest.fail "non-directory keepers_dir must fail with Error");
  (* 7. Revalidation rejects out-of-range RFC 3339 timestamps before touching the store. *)
  (match Source.revalidate ~config ~meta ~keepers_dir ~now:1e18 () with
   | Error detail ->
     Alcotest.(check bool) "out-of-range revalidate error is non-empty" true
       (String.trim detail <> "")
   | Ok _ -> Alcotest.fail "out-of-range revalidate timestamp must fail with Error")
;;

let () =
  Alcotest.run
    "keeper_memory_write"
    [ ( "commit notification"
      , [ tool_case "source writes and invalidations notify after locks" `Quick test_source_snapshot_commit_notifications
        ; tool_case "source revision at capacity" `Quick test_source_revision_boundary
        ; tool_case "source persistence effect by phase" `Quick test_source_tool_persistence_evidence
        ; tool_case "source tool preserves cancellation" `Quick test_source_tool_preserves_cancellation
        ; tool_case "source recall preserves cancellation" `Quick test_source_recall_preserves_cancellation ] )
    ; ( "repeat guard answer"
      , [ tool_case
            "a rewrite receipt has the same answer"
            `Quick
            test_a_rewrite_receipt_has_the_same_answer
        ] )
    ; ( "ordinary write"
      , [ tool_case
            "an ordinary write lands in current Memory"
            `Quick
            test_an_ordinary_write_lands_in_current_memory
        ] )
    ; ( "validation"
      , [ tool_case "typed validation failures" `Quick test_validation_taxonomy
        ; tool_case
            "a refused derivation names the field and what it takes"
            `Quick
            test_a_refused_derivation_names_the_field_and_what_it_takes
        ; tool_case
            "board reference validation"
            `Quick
            test_board_reference_validation
        ; tool_case
            "typed retract validation failures"
            `Quick
            test_retract_validation_taxonomy
        ; tool_case
            "runtime validation is proven pre-effect"
            `Quick
            test_invalid_write_is_proven_pre_effect
        ; tool_case
            "valid input composes the stored body"
            `Quick
            test_valid_body_composition
        ; tool_case
            "unsupported derived write is proven pre-effect"
            `Quick
            test_unsupported_derived_write_is_proven_pre_effect
        ] )
    ; ( "persistence"
      , [ tool_case
            "ordinary commit budget preserves snapshot and journal"
            `Quick
            test_ordinary_commit_budget_preserves_store_on_rejection
        ; tool_case
            "over-budget retractions recover incrementally"
            `Quick
            test_over_budget_retraction_recovers_incrementally
        ; tool_case
            "source commit budget counts ordinary facts"
            `Quick
            test_source_commit_budget_counts_ordinary_facts
        ; tool_case
            "ordinary commit budget counts source facts"
            `Quick
            test_ordinary_commit_budget_counts_source_facts
        ; tool_case
            "write comes back through recall"
            `Quick
            test_write_comes_back_through_recall
        ; tool_case
            "derived write uses exact premise receipt"
            `Quick
            test_derived_write_uses_exact_premise_receipt
        ; tool_case
            "retract cascades and journals durable reason"
            `Quick
            test_retract_cascades_through_public_tool_and_journals_reason
        ; tool_case
            "recall snapshots survive GC until history retention releases them"
            `Quick
            test_recall_artifacts_follow_history_retention
        ; tool_case "superseded recall pins keep history then permit collection" `Quick
            test_superseded_recall_pin_releases_only_after_history_retention
        ; tool_case "late recall retirement preserves same-hash publication" `Quick
            test_late_pin_retirement_preserves_new_same_artifact_publication
        ; tool_case "demand recall avoids bulk artifact and source work" `Quick
            test_demand_recall_does_not_materialize_or_verify_all_memory
        ; tool_case "same-count replacement updates notice and selective recall" `Quick
            test_same_count_replacement_updates_notice_and_demand_search
        ; tool_case "source search validates query candidates only" `Quick
            test_search_revalidates_query_sources_only
        ; tool_case "equal file contents have distinct searchable source identities" `Quick
            test_search_preserves_file_identity_when_contents_match
        ; tool_case "file claim is conditional on the observed whole-file digest" `Quick
            test_source_write_checks_observed_bytes_before_commit
        ; tool_case "exact source locators find only their verified file claims" `Quick
            test_source_locator_finds_claim_and_revalidates_only_named_files
        ; tool_case "search retains only this lookup's source invalidations" `Quick
            test_search_retains_only_this_lookup_invalidations
        ; tool_case "selected source replacement is not verified by an old query" `Quick
            test_selected_source_rebound_digest_stays_unverified
        ; tool_case
            "source change discards stale claim until recreation"
            `Quick
            test_source_bound_write_discards_stale_claim_and_recreates
        ; tool_case
            "committed turn retires delivered source invalidations"
            `Quick
            test_source_invalidation_committed_turn_retirement
        ; tool_case
            "source write has no recall size gate"
            `Quick
            test_source_bound_write_is_not_gated_by_recall_size
        ; tool_case
            "source rewrite renews the claim timestamp"
            `Quick
            test_source_bound_rewrite_renews_first_seen
        ; tool_case
            "invalidation rendering only shrinks payload"
            `Quick
            test_invalidation_rendering_is_monotone
        ; tool_case
            "tools isolate config BasePath from ambient decoy"
            `Quick
            test_tools_isolate_workspace_base_path_from_ambient_decoy
        ; tool_case
            "history search preserves distinct message endings"
            `Quick
            test_history_search_preserves_distinct_message_endings
        ; tool_case
            "history search deduplicates identical messages"
            `Quick
            test_history_search_deduplicates_identical_messages
        ; tool_case
            "history and all search exclude runtime context from checkpoint and disk"
            `Quick
            test_history_search_excludes_runtime_context
        ; tool_case "history search reaches retained current messages" `Quick
            (check_retained_history_match ~checkpoint_texts:[]
               ~current_texts:("Migration prerequisite: amber database" :: history_search_noise 75))
        ; tool_case "history search includes the newest current message" `Quick
            (check_retained_history_match ~checkpoint_texts:[]
               ~current_texts:(history_search_noise 50 @ [ "Migration prerequisite: amber database" ]))
        ; tool_case "history search reaches all working-context messages" `Quick
            (check_retained_history_match ~current_texts:[]
               ~checkpoint_texts:("Migration prerequisite: amber database" :: history_search_noise 100))
        ; tool_case
            "history complete query outranks retained fragments"
            `Quick
            test_history_complete_query_outranks_retained_fragments
        ; tool_case "current search pages every matching fact and refuses stale cursors" `Quick
            test_current_search_pages_all_matching_memory
        ; tool_case "search preserves the ordinary fact version each call observed" `Quick
            test_search_versions_the_ordinary_fact_observed_by_each_call
        ; tool_case "automatic recall versions only the ordinary facts that fit" `Quick
            test_automatic_recall_versions_only_the_ordinary_facts_that_fit
        ; tool_case "history search limits distinct matches" `Quick
            test_history_search_limits_distinct_matches
        ; tool_case "history search orders selected messages" `Quick
            test_history_search_order
        ; tool_case "history search goes on before the messages the turn read" `Quick
            test_history_search_goes_on_before_the_messages_the_turn_read
        ; tool_case "history search says who said it" `Quick
            test_history_search_says_who_said_it
        ; tool_case "history search lists the other side first" `Quick
            test_history_search_lists_the_other_side_first
        ; tool_case "history search stays in the running conversation" `Quick
            test_history_search_stays_in_the_running_conversation
        ; tool_case "history search reports malformed rows" `Quick
            (test_history_search_reports_read_errors ~malformed:true)
        ; tool_case "history search reports unreadable files" `Quick
            (test_history_search_reports_read_errors ~malformed:false)
        ; tool_case "search ranks supplied facts when its derived cache cannot open" `Quick
            test_search_uses_snapshot_when_ranking_cache_is_unavailable
        ; tool_case "unavailable ranking preserves partial matches without declaring absence" `Quick
            test_failed_memory_ranking_reports_partial_results
        ; tool_case "partial current ranking pages all its matches" `Quick test_partial_ranking_current_cursor
        ; tool_case "one unavailable left rank keeps all partial" `Quick test_only_dropped_ranking_failure_keeps_all_partial
        ; tool_case "short acronym search keeps Korean suffixes and excludes word interiors" `Quick
            test_short_acronym_search_does_not_select_word_interiors
        ; tool_case "search preserves old timestamps and identity" `Quick test_legacy_memory_time
        ; tool_case
            "search keeps exact matches in store order"
            `Quick
            test_search_keeps_exact_matches_in_store_order
        ; tool_case
            "search records a retrieval per ordinary match"
            `Quick
            test_search_records_a_retrieval_per_ordinary_match
        ; tool_case
            "search records a retrieval of a fact that left"
            `Quick
            test_search_records_a_retrieval_of_a_fact_that_left
        ; tool_case
            "retract records removal and survives re-adding the claim"
            `Quick
            test_retract_records_a_retraction
        ; tool_case
            "alternating write and retract receipts carry the id history"
            `Quick
            test_alternating_write_and_retract_receipts_carry_the_id_history
        ; tool_case
            "folded history marks every count as a lower bound"
            `Quick
            test_of_history_marks_folded_history_as_lower_bounds
        ; tool_case
            "source parser accepts every supported value"
            `Quick
            test_source_parser_accepts_every_supported_value
        ; tool_case
            "source parser rejects unknown value"
            `Quick
            test_source_parser_rejects_unknown_value
        ; tool_case
            "source parser rejects removed memory alias"
            `Quick
            test_source_parser_rejects_removed_memory_alias
        ; tool_case
            "source parser rejects a non-string rendering"
            `Quick
            test_source_parser_rejects_json_rendering_of_a_non_string
        ] )
    ; ( "failure class"
      , [ tool_case
            "corrupt snapshot is a dependency failure"
            `Quick
            test_corrupt_snapshot_is_a_dependency_failure
        ; tool_case
            "a query of several words is answered"
            `Quick
            test_a_query_of_several_words_is_answered
        ; tool_case
            "all ranks complete queries across stores"
            `Quick
            test_all_ranks_complete_queries_before_fragments_across_stores
        ; tool_case "whole-query answers need no ranking index" `Quick
            test_exact_memory_answers_do_not_build_a_ranking_index
        ; tool_case
            "fragment matching contract is explicit"
            `Quick
            test_fragment_contract_is_whitespace_split_substring_matching
        ; tool_case
            "an unreadable memory log leaves all its current facts"
            `Quick
            test_an_unreadable_memory_log_leaves_all_its_current_facts
        ; tool_case
            "uncertain mutation and durable journal receipts"
            `Quick
            test_unconfirmed_mutation_receipts
        ; tool_case
            "a durable journal receipt survives snapshot publication failure"
            `Quick
            test_pending_snapshot
        ; tool_case
            "unwritable store is a dependency failure"
            `Quick
            test_unwritable_store_is_a_dependency_failure
        ; tool_case
            "a commit that omits the claim is after the effect"
            `Quick
            test_a_commit_that_omits_the_claim_is_after_the_effect
        ; tool_case
            "input and state failures keep their own classes"
            `Quick
            test_input_and_state_failures_keep_their_own_classes
        ; tool_case
            "unreadable source path is the caller's to fix"
            `Quick
            test_unreadable_source_path_is_the_callers_to_fix
        ; tool_case
            "endpoint source read reports absence by exit status"
            `Quick
            test_endpoint_source_read_reports_by_exit_status
        ; tool_case
            "an unreadable source keeps its fact, marked unverified"
            `Quick
            test_unreadable_source_keeps_its_fact_marked_unverified
        ; tool_case
            "one unreadable source does not stop the pass"
            `Quick
            test_one_unreadable_source_does_not_stop_the_pass
        ; tool_case
            "endpoint source outcome separates the endpoint from the file"
            `Quick
            test_endpoint_source_outcome_separates_endpoint_from_file
        ] )
    ]
;;
