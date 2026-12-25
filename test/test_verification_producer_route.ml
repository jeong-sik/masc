(** A producer's host directory can contain an old copy even when its
    authoritative tree lives elsewhere. Exercise the submit transaction,
    including non-artifact and replacement requests. *)
open Alcotest
module W = Masc.Workspace
module D = Masc_domain
module Store = Workspace_verification_store
module Meta = Masc.Keeper_meta_store
module Profile = Masc.Keeper_types_profile

let () = Mirage_crypto_rng_unix.use_default ()
let owner = "omega"
let task_id = "task-001"
let stored config = Profile.keeper_meta_path config owner

let declare (config : W.config) name =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path
    "[keeper]\ninstructions = \"producer\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
;;

let snapshot config name =
  declare config name;
  match Result.bind
      (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name]))
      (Meta.replace_snapshot config) with
  | Ok _ -> ()
  | Error reason -> fail reason
;;

let malformed config = Fs_compat.save_file (stored config) "{"
let outdated config = Fs_compat.save_file (stored config) "[]"
let other config =
  snapshot config "other";
  Fs_compat.save_file (stored config)
    (In_channel.with_open_bin (Profile.keeper_meta_path config "other") In_channel.input_all)
;;

let declared_endpoint (config : W.config) =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path owner in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path
    "[keeper]\ninstructions = \"producer\"\nsandbox_profile = \"microvm\"\nmicrovm_backend = \"microsandbox\"\nsandbox_image = \"base\"\n"
;;

let require = function Ok x -> x | Error e -> fail (D.masc_error_to_string e)

let with_task ?(producer=owner) f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "producer-route" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = W.default_config base_path in
  ignore (W.init config ~agent_name:(Some producer));
  ignore (W.add_task config ~title:"report" ~priority:1 ~description:"");
  ignore (require (W.claim_task_r config ~agent_name:producer ~task_id ()));
  f config
;;

let write_host ?(producer=owner) (config : W.config) =
  let base_path = config.base_path in
  let path = Store.producer_host_root ~base_path ~producer in
  Fs_compat.mkdir_p path;
  Fs_compat.save_file (Filename.concat path "report.txt") "host bytes"
;;

let submit ?(producer=owner) config artifacts =
  let prepared = ref None in
  let prepare_verification_request ~task ~assignee ~verification_id ~claim =
    check string "prepared producer" producer assignee;
    prepared := Some verification_id;
    Masc.Verification_protocol.create_submit_request
      ~config ~task ~assignee ~verification_id ~claim in
  let result = W.transition_task_r config ~agent_name:producer ~task_id
    ~action:D.Submit_for_verification ~notes:"result"
    ~handoff_context:{ summary = "report"; reason = None; next_step = None;
      failure_mode = None; evidence_refs = (if artifacts then ["artifact:report.txt"] else []);
      updated_at = None; updated_by = Some producer }
    ~prepare_verification_request () in
  match !prepared with
  | Some id -> id, result
  | None -> ignore (require result); fail "submission did not prepare evidence"
;;

let inspect ?(producer=owner) (config : W.config) request_id =
  Store.inspect_submitted_evidence_for_authority ~base_path:config.base_path
    ~request_id ~task_id ~task_worker:producer ~authority:(D.Human_operator {operator_id="judge"})

let refuse ?(producer=owner) config =
  let before = W.read_backlog config in
  let id, result = submit ~producer config true in
  (match result with
   | Error _ -> ()
   | Ok _ ->
     match inspect ~producer config id with
     | Store.Evidence_available {items; _} ->
       failf "accepted unresolved producer evidence %s"
         (Yojson.Safe.to_string (`List (List.map Store.submitted_evidence_item_to_yojson items)))
     | _ -> fail "accepted an unresolved producer");
  check bool "no status change" true (before = W.read_backlog config);
  match inspect ~producer config id with
  | Store.Evidence_unavailable {reason = Store.Request_not_found; _} -> ()
  | _ -> fail "a refused submission persisted a request"
;;

let unresolved prepare = with_task (fun config ->
  prepare config;
  write_host config;
  refuse config;
  let _, note = submit config false in
  ignore (require note))
;;

let check_host ?(producer=owner) config id =
  match inspect ~producer config id with
  | Store.Evidence_available {items; _} ->
    check bool "expected producer bytes" true
      (List.exists (function Store.Evidence_artifact {content; _} ->
         String.equal content "host bytes" | _ -> false) items)
  | _ -> fail "host evidence unavailable"
;;

let host setup = with_task (fun config ->
  setup config;
  write_host config;
  let id, accepted = submit config true in
  ignore (require accepted);
  check_host config id)
;;

let also_claimed ?(current=false) config =
  if current then snapshot config owner;
  let path = Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.W.base_path "second" in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path
    "[keeper]\nname = \"omega\"\ninstructions = \"test\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
;;

let no_live_tree config producer =
  check bool "review cannot reopen an unresolved tree" true
    (Result.is_error (Masc.Verification_authority_tools.create
       ~config ~producer ~submitted_evidence:[]))
;;

module Review = Masc.Verification_authority_tools
module Judge = Masc.Task.Anti_rationalization

let note_review ~producer config request_id =
  let evidence_access = inspect ~producer config request_id in
  match Review.create_task_review ~config ~verification_id:request_id ~task_id
      ~producer ~evidence_access with
  | Ok review -> review
  | Error reason -> fail reason
;;

let assert_recorded review =
  check bool "no live file grant" true
    (Review.task_review_root review = Judge.Producer_evidence_only);
  (match Review.validate_task_review review with
   | Ok () -> () | Error detail -> fail detail);
  let lookup = Review.task_review_lookup review in
  let names = List.map (fun (s : D.tool_schema) -> s.name) lookup.schemas in
  List.iter (fun name ->
    check bool name false (List.mem name names);
    let result = lookup.dispatch ~name ~args:(`Assoc ["file_path", `String "report.txt"]) in
    check bool "cannot dispatch a file tool" false (Tool_result.is_success result))
    ["tool_read_file"; "tool_search_files"];
  List.iter (fun name -> check bool name true (List.mem name names))
    ["masc_web_fetch"; "keeper_artifact_read"; "masc_board_post_get"]
;;

let review_recovery = with_task (fun config ->
  outdated config;
  let id, note = submit config false in
  ignore (require note);
  let review = note_review ~producer:owner config id in
  assert_recorded review;
  let items = [Store.Evidence_note "a"; Store.Evidence_invalid_reference] in
  let request : Store.request_header = {id;task_id;worker=owner;created_at=1.} in
  List.iter (fun (task_id,items) ->
    let evidence_access = Store.Evidence_available { request; items } in
    check bool "limited grant requires a matching non-file record" true
      (Result.is_error (Review.create_task_review ~config ~verification_id:id ~task_id
         ~producer:owner ~evidence_access)))
    [task_id,items; task_id,[]; "another", [Store.Evidence_note "a"];
     task_id,[Store.Evidence_artifact {reference="artifact:report.txt";content="x";bytes=1}]];
  snapshot config owner;
  let restored = note_review ~producer:owner config id in
  check string "same frozen submission"
    (Agent_core_sha256.to_hex (Review.task_review_question_binding review))
    (Agent_core_sha256.to_hex (Review.task_review_question_binding restored));
  check bool "new attempt has its own authority" false
    (Agent_core_sha256.equal (Review.task_review_authority_binding review)
       (Review.task_review_authority_binding restored));
  let live = Review.task_review_lookup restored in
  check bool "new attempt can read" true
    (List.exists (fun (s : D.tool_schema) -> String.equal s.name "tool_read_file") live.schemas);
  assert_recorded review)
;;

let alias producer = with_task ~producer (fun config ->
  write_host ~producer config;
  refuse ~producer config;
  let id, note = submit ~producer config false in
  ignore (require note);
  assert_recorded (note_review ~producer config id);
  no_live_tree config producer)
;;

let keeper_conflict current = with_task (fun config ->
  also_claimed ~current config;
  write_host config;
  refuse config;
  no_live_tree config owner)
;;

let canonical_worker =
  let producer = "team_a" in
  with_task ~producer (fun config ->
    write_host ~producer config;
    let id, accepted = submit ~producer config true in
    ignore (require accepted);
    check_host ~producer config id)
;;

let pinned = with_task (fun config ->
  declare config owner;
  write_host config;
  let base_path = config.W.base_path in
  let read = match Store.bind_producer_host ~base_path ~producer:owner Store.Docker_mount with
    | Ok host -> Store.producer_host_reader host
    | Error e -> fail e in
  declared_endpoint config;
  let decoy = Store.producer_host_root ~base_path ~producer:owner in
  Fs_compat.mkdir_p decoy;
  Fs_compat.save_file (Filename.concat decoy "report.txt") "bundle";
  (match read ~worker:owner ~relative:"report.txt" with
   | Ok (Store.Text_payload {content; _}) -> check string "frozen mount" "host bytes" content
   | _ -> fail "lost selected mount");
  List.iter (fun (worker,relative) ->
    match read ~worker ~relative with
    | Error Store.Evidence_outside_worker_playground -> ()
    | _ -> fail "read escaped its producer")
    ["other", "report.txt"; owner, "../report.txt"])
;;

let foreign_endpoint = with_task (fun config ->
  let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String owner]) with
    | Ok m -> {m with sandbox_profile = Profile.Remote_ssh}
    | Error e -> fail e in
  match Masc.Keeper_tool_task_runtime.evidence_artifact_reader ~config ~meta () with
  | None -> fail "no endpoint reader"
  | Some read ->
    match read ~worker:"other" ~relative:"report.txt" with
    | Error Store.Evidence_outside_worker_playground -> ()
    | _ -> fail "resolved another worker through the endpoint")
;;

let resubmit = with_task (fun config ->
  snapshot config owner;
  write_host config;
  let id, accepted = submit config true in
  ignore (require accepted);
  outdated config;
  refuse config;
  check_host config id)
;;

let () = run "verification_producer_route" [
    "submit", [
      test_case "malformed metadata" `Quick (unresolved malformed);
      test_case "undecodable metadata" `Quick (unresolved outdated);
      test_case "foreign metadata" `Quick (unresolved other);
      test_case "endpoint without a snapshot" `Quick (unresolved declared_endpoint);
      test_case "non-Keeper" `Quick (host ignore);
      test_case "Docker" `Quick (host (fun c -> snapshot c owner));
      test_case "unmaterialized shared mount" `Quick (host (fun c -> declare c owner));
      test_case "distinct names cannot share a bundle" `Quick (alias "team:a");
      test_case "shared tree parent is reserved" `Quick (alias "docker");
      test_case "shared tree parent case folded" `Quick (alias "Docker");
      test_case "canonical underscore name" `Quick canonical_worker;
      test_case "another file claims a missing Keeper" `Quick (keeper_conflict false);
      test_case "another file claims a current Keeper" `Quick (keeper_conflict true);
      test_case "declaration change cannot redirect a reader" `Quick pinned;
      test_case "endpoint reader checks producer before I/O" `Quick foreign_endpoint;
      test_case "new live access cannot expand a retained review" `Quick review_recovery;
      test_case "failed replacement retains the old request" `Quick resubmit
    ]
  ]
