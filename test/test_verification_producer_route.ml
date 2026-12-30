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
  ignore (Masc_test_deps.add_task config ~title:"report" ~priority:1 ~description:"");
  ignore (require (W.claim_task_r config ~agent_name:producer ~task_id ()));
  f config
;;

(* A request holds a text itself, and has a picture as a file beside it. *)
let text_file = "report.txt"
let binary_file = "report.png"

let write_host ?(producer=owner) (config : W.config) =
  let base_path = config.base_path in
  let path = Store.producer_host_root ~base_path ~producer in
  Fs_compat.mkdir_p path;
  List.iter (fun file -> Fs_compat.save_file (Filename.concat path file) "host bytes")
    [text_file; binary_file]
;;

(* [while_read] runs after the evidence is read and before the submission is
   decided again. What it raises is a reading that failed. *)
let submit ?(producer=owner) ?(file=text_file) ?expected_version ?(while_read=ignore)
    config artifacts =
  let prepared = ref None in
  let prepare_verification_request ~task_id ~assignee ~verification_id ~claim =
    check string "prepared producer" producer assignee;
    prepared := Some verification_id;
    let read = Masc.Verification_protocol.prepare_submit_request
      ~config ~task_id ~assignee ~verification_id ~claim in
    while_read ();
    read in
  let result = W.transition_task_r config ~agent_name:producer ~task_id
    ~action:D.Submit_for_verification ~notes:"result" ?expected_version
    ~handoff_context:{ summary = "report"; reason = None; next_step = None;
      failure_mode = None; evidence_refs = (if artifacts then ["artifact:" ^ file] else []);
      updated_at = None; updated_by = Some producer }
    ~prepare_verification_request () in
  match !prepared with
  | Some id -> id, result
  | None -> ignore (require result); fail "submission did not prepare evidence"
;;

let inspect ?(producer=owner) (config : W.config) request_id =
  Store.inspect_submitted_evidence_for_authority ~base_path:config.base_path
    ~request_id ~task_id ~task_worker:producer ~authority:(D.Human_operator {operator_id="judge"})

let no_request ?producer config id =
  match inspect ?producer config id with
  | Store.Evidence_unavailable {reason = Store.Request_not_found; _} -> ()
  | _ -> fail "a refused submission persisted a request"
;;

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
  no_request ~producer config id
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
  | Error reason -> fail (Masc.Keeper_sandbox_remote_lane.unavailable_text reason)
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
    (Review.task_review_question_binding review) (Review.task_review_question_binding restored);
  check bool "new attempt has its own authority" false
    (String.equal (Review.task_review_authority_binding review)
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
  let read = match Keeper_id.Keeper_name.of_string owner with
    | Ok producer ->
      Store.producer_host_reader
        (Store.bind_producer_host ~base_path ~producer Store.Docker_mount)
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

(* The requests that have a file stored beside them. *)
let filed (config : W.config) =
  let dir = Filename.concat (Common.masc_dir_from_base_path ~base_path:config.base_path)
      Store.evidence_body_directory in
  if Sys.file_exists dir then Array.to_list (Sys.readdir dir) else []
;;

let with_hook hook value f =
  let previous = Atomic.exchange hook value in
  Fun.protect ~finally:(fun () -> Atomic.set hook previous) f
;;

let with_deletion f =
  with_hook Workspace_hooks.verification_delete_request_fn
    (fun config ~verification_id ->
      Masc.Verification_protocol.delete_verification_request ~config ~verification_id) f
;;

let invalid_state = function
  | D.Task (D.Task_error.InvalidState _) -> ()
  | error -> fail (D.masc_error_to_string error)
;;

let overtaken = function
  | D.Task (D.Task_error.TransitionRejected {reason = Overtaken; _}) -> ()
  | error -> fail (D.masc_error_to_string error)
;;

let failed = function
  | D.System (D.System_error.IoError _) -> ()
  | error -> fail (D.masc_error_to_string error)
;;

let another_task_moves = with_task (fun config ->
  write_host config;
  ignore (Masc_test_deps.add_task config ~title:"other" ~priority:1 ~description:"");
  let expected_version = (W.read_backlog config).version in
  let while_read () =
    ignore (require (W.claim_task_r config ~agent_name:"second" ~task_id:"task-002" ())) in
  let id, accepted = submit ~expected_version ~while_read config true in
  ignore (require accepted);
  check_host config id)
;;

let submitted_task_moves = with_task (fun config ->
  write_host config;
  let expected_version = (W.read_backlog config).version in
  let while_read () =
    ignore (require (W.transition_task_r config ~agent_name:owner ~task_id ~action:D.Start ())) in
  let id, refused = submit ~expected_version ~while_read config true in
  (match refused with
   | Error (D.Task (D.Task_error.BacklogVersionConflict {expected; _})) ->
     check int "the version that was asked for" expected_version expected
   | Error error -> fail (D.masc_error_to_string error)
   | Ok _ -> fail "a submission passed over a change of its own Task");
  no_request config id)
;;

let submitted_again_while_read = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  let newer = ref None in
  let older, refused =
    submit ~file:binary_file config true
      ~while_read:(fun () -> newer := Some (submit config true)) in
  (match refused with
   | Error error -> overtaken error
   | Ok _ -> fail "an older submission replaced the one accepted while it was read");
  no_request config older;
  check (list string) "its file is gone" [] (filed config);
  match !newer with
  | Some (id, accepted) -> ignore (require accepted); check_host config id
  | None -> fail "nothing was submitted while the evidence was read")
;;

(* A verdict comes while a submission is read: on the request it would replace,
   or on one that was accepted meanwhile. The Task is in progress again, as it
   was before that request. Its producer has not heard the verdict, so what was
   read before it does not retire it. *)
let rejected_while_read ~pending = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  ignore (require (W.transition_task_r config ~agent_name:owner ~task_id ~action:D.Start ()));
  let submitted () =
    let id, accepted = submit config true in
    ignore (require accepted);
    id in
  let earlier = if pending then Some (submitted ()) else None in
  let judged = ref [] in
  let while_read () =
    let verification_id = match earlier with Some id -> id | None -> submitted () in
    judged := [verification_id];
    ignore (require (W.commit_verdict_r config ~task_id ~verification_id
      ~authority:(D.Human_operator {operator_id="judge"})
      ~verdict:(D.Verdict_rejected {reason="the figure is missing"; flaws=None}) ())) in
  let id, refused = submit ~while_read config true in
  (match refused with
   | Error error -> overtaken error
   | Ok _ -> fail "a submission passed over a verdict given while it was read");
  no_request config id;
  check (list string) "the rejection still waits for its producer" !judged
    (List.map (fun (r : D.pending_completion_rejection) -> r.verification_id)
       (W.read_backlog config).pending_completion_rejections))
;;

(* Use the same owner, text and rejection twice. A handoff timestamp
   cannot distinguish two verdicts in one clock tick. *)
let repeated_rejection_while_read = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  let reject () =
    let verification_id, accepted = submit config true in
    ignore (require accepted);
    ignore (require (W.commit_verdict_r config ~task_id ~verification_id
      ~authority:(D.Human_operator {operator_id="judge"})
      ~verdict:(D.Verdict_rejected {reason="the figure is missing"; flaws=None}) ()));
    verification_id in
  ignore (reject ());
  let first = List.hd (W.read_backlog config).tasks in
  let current = ref None in
  let while_read () =
    current := Some (reject ());
    let fresh = W.read_backlog config in
    let task = List.hd fresh.tasks in
    check bool "the same producer is back in progress" true
      (D.equal_task_status first.task_status task.task_status);
    (* A run crossing a second boundary must exercise the same case. *)
    Workspace_backlog.write_backlog config
      {fresh with tasks = [{task with handoff_context=first.handoff_context}]} in
  let old, refused = submit ~while_read config true in
  (match refused with
   | Error error -> overtaken error
   | Ok _ -> fail "old evidence answered a later rejection with the same text");
  no_request config old;
  let acknowledge () =
    let module O = Workspace_task_rejection_outbox in
    match (W.read_backlog config).pending_completion_rejections with
    | [item] ->
      (match O.acknowledge config ~item ~delivery:O.Queued with
       | Ok O.Acknowledged -> ()
       | Ok O.Already_retired | Error _ -> fail "the intervening rejection was lost")
    | _ -> fail "expected the current rejection" in
  let id, accepted = submit ~while_read:acknowledge config true in
  ignore (require accepted);
  match Masc.Task.History.read ~verification_id:id config ~task_id with
  | Ok {changes=[submission]; unreadable_rows=0} ->
    check (option string) "confirming delivery keeps the rejection's identity" !current
      Yojson.Safe.Util.(member "follows_rejected_verification_id" submission |> to_string_option)
  | Ok _ | Error _ -> fail "missing correction in Task history")
;;

let reject config =
  write_host config;
  let verification_id, accepted = submit config true in
  ignore (require accepted);
  ignore (require (W.commit_verdict_r config ~task_id ~verification_id
    ~authority:(D.Human_operator {operator_id="judge"})
    ~verdict:(D.Verdict_rejected {reason="update the figures"; flaws=None}) ()));
  match (W.read_backlog config).pending_completion_rejections with
  | [item] -> check string "rejected version" verification_id item.verification_id; item
  | _ -> fail "missing rejection before release"
;;

let history config id limit =
  let args = `Assoc ["task_id", `String task_id; "verification_id", `String id; "limit", `Int limit] in
  match Masc.Task.Tool.dispatch_for_keeper
      ~read_review:Masc.Verifier_review_publication.read_confirmed ~created_by:"reader"
      { config; agent_name="reader"; sw=None } ~name:"masc_task_history" ~args with
  | Some result when Tool_result.is_success result -> Tool_result.data result
  | Some result -> fail (Tool_result.message result)
  | None -> fail "missing history tool"
;;

let check_version config id state =
  let open Yojson.Safe.Util in
  let info = history config id 0 |> member "verification" in
  let field name = member name info |> to_string in
  check (triple string string string) "exact decision" (task_id,id,state)
    (field "task_id",field "verification_id",field "state");
  fun key -> member key info |> to_string_option
;;

let recover config =
  ignore (require (W.recover_owned_task_to_todo_r config ~operator_actor:"operator"
    ~expected_assignee:owner ~task_id ~expected_version:(W.read_backlog config).version
    ~reason:"handoff" ()))
;;

type release_path = Voluntary | Operator | Unroutable

let release_rejected config item = function
  | Voluntary ->
    ignore (require (W.transition_task_r config ~agent_name:owner ~task_id ~action:D.Release ()))
  | Operator -> recover config
  | Unroutable ->
    (match require (W.release_unroutable_rejected_task_r config ~item
        ~still_unroutable:(fun () -> Ok true) ()) with
     | W.Released _ -> ()
     | W.Producer_became_routable | W.Producer_route_unread _ | W.Rejection_superseded ->
       fail "unroutable release refused")
;;

let released_after_rejection path = with_task (fun config -> with_deletion @@ fun () ->
  let module O = Workspace_task_rejection_outbox in
  let item = reject config in
  let first = item.verification_id in
  (match path with
   | Voluntary | Unroutable -> ()
   | Operator ->
     match O.acknowledge config ~item ~delivery:O.Queued with
     | Ok O.Acknowledged -> ()
     | Ok O.Already_retired | Error _ -> fail "missing delivery before recovery");
  release_rejected config item path;
  let producer, auto_start = match path with
    | Voluntary ->
      ignore (require (W.claim_task_r config ~agent_name:"middle" ~task_id ()));
      ignore (require (W.transition_task_r config ~agent_name:"middle" ~task_id ~action:D.Release ()));
      owner, true
    | Operator -> "successor", false
    | Unroutable -> "successor", true
  in
  let config = W.default_config config.base_path in
  let task () = List.hd (W.read_backlog config).tasks in
  check (option string) "released ID persists" (Some first)
    (task ()).released_rejection_verification_id;
  ignore (require (W.claim_task_r config ~agent_name:producer ~task_id ~auto_start ()));
  check bool "the old delivery has no authority after reclaim" true
    (O.is_retired config ~item);
  (match require (W.release_unroutable_rejected_task_r config ~item
       ~still_unroutable:(fun () -> fail "obsolete route was checked") ()) with
   | W.Rejection_superseded -> ()
   | W.Released _ | W.Producer_became_routable | W.Producer_route_unread _ ->
     fail "an old rejection released the new owner");
  write_host ~producer config;
  let next, accepted = submit ~producer config true in
  ignore (require accepted);
  check (option string) "only the submission now owns the link" None
    (task ()).released_rejection_verification_id;
  ignore (require (W.commit_verdict_r config ~task_id ~verification_id:next
    ~authority:(D.Human_operator {operator_id="judge"}) ~verdict:D.Verdict_approved ()));
  let previous = check_version config next "approved" in
  check (option string) "correction to rejection" (Some first)
    (previous "follows_rejected_verification_id");
  check (option string) "no pending replacement" None (previous "supersedes_verification_id");
  check (option string) "rejection to correction" (Some next)
    (check_version config first "rejected" "followed_by_verification_id");
  let original =
    let open Yojson.Safe.Util in
    let verdict = history config first 1 |> member "changes" |> index 0 in
    (member "verification_id" verdict |> to_string, member "reason" verdict |> to_string)
  in
  check (pair string string) "the reader can recover the original reason"
    (first, item.reason) original;
  Printf.printf "released rejection: %s -> %s, two-way link, reason verified, delivery retired\n%!"
    (match path with Voluntary -> "manual twice" | Operator -> "operator" | Unroutable -> "unroutable")
    (if auto_start then "in progress" else "claimed"))
;;

(* The producer, rejection and status can all look identical after recovery.
   The already captured evidence predates the change in responsibility. *)
let recovered_while_read = with_task (fun config -> with_deletion @@ fun () ->
  let race item path =
    let before = List.hd (W.read_backlog config).tasks in
    let while_read () =
      release_rejected config item path;
      ignore (require (W.claim_task_r config ~agent_name:owner ~task_id ~auto_start:true ()));
      let fresh = W.read_backlog config in
      let task = List.hd fresh.tasks in
      (* Hold the other observations fixed to isolate the release itself. *)
      Workspace_backlog.write_backlog config
        {fresh with tasks=[{task with task_status=before.task_status;
                                      handoff_context=before.handoff_context}]} in
    let stale, refused = submit ~while_read config true in
    (match refused with Error error -> overtaken error | Ok _ -> fail "accepted stale evidence");
    no_request config stale;
    let next = reject config in
    check (option string) "a failed submit did not consume the link" (Some item.verification_id)
      (check_version config next.verification_id "rejected" "follows_rejected_verification_id");
    next
  in
  let next = List.fold_left race (reject config) [Operator; Voluntary; Unroutable] in
  recover config;
  ignore (require (W.claim_task_r config ~agent_name:owner ~task_id ()));
  check (option string) "the newer rejection replaces the earlier ID" (Some next.verification_id)
    (List.hd (W.read_backlog config).tasks).released_rejection_verification_id;
  ignore (require (W.transition_task_r config ~agent_name:owner ~task_id ~action:D.Cancel
    ~reason:"withdrawn" ()));
  check (option string) "cancel leaves no pending link" None
    (List.hd (W.read_backlog config).tasks).released_rejection_verification_id;
  check (option string) "cancel cannot create a successor" None
    (check_version config next.verification_id "rejected" "followed_by_verification_id"))
;;

(* A refused submission takes back the file that was stored for it. *)
let leaves_nothing ?(while_read=ignore) reason config = with_deletion @@ fun () ->
  write_host config;
  let stored = ref [] in
  let id, refused = submit ~file:binary_file config true
      ~while_read:(fun () -> stored := filed config; while_read config) in
  check (list string) "the file was stored" [id] !stored;
  (match refused with
   | Error error -> reason error
   | Ok _ -> fail "the submission was accepted");
  no_request config id;
  check (list string) "nothing stays stored" [] (filed config)
;;

let cancelled_while_read = with_task (leaves_nothing invalid_state ~while_read:(fun config ->
  ignore (require (W.cancel_task_as_operator_r config ~operator_id:"operator" ~task_id
    ~reason:"wrong scope" ()))))
;;

let reading_fails = with_task (leaves_nothing failed ~while_read:(fun _ ->
  failwith "the producer's machine went away"))
;;

let commit_not_reached = with_task (fun config ->
  let staged = ref false in
  with_hook Workspace_hooks.prepare_patchbay_task_source_fn
    (fun _ _ -> staged := true; failwith "staging")
    (fun () -> leaves_nothing failed config);
  check bool "the request was written and its commit staged" true !staged)
;;

(* The observer hears of the move once it is committed. The Task awaits its
   request then, whatever the observer raises. *)
let commit_reached = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  Workspace_backlog.install_committed_observer (fun ~base_path:_ -> failwith "observer");
  let id, reported = Fun.protect
    ~finally:(fun () ->
      Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
    (fun () -> submit ~file:binary_file config true) in
  (match reported with
   | Error error -> failed error
   | Ok _ -> fail "the observer's failure was not reported");
  (match W.get_tasks_raw config with
   | [{D.task_status = D.AwaitingVerification {verification_id; _}; _}] ->
     check string "the Task awaits this request" id verification_id
   | _ -> fail "the move was not committed");
  check (list string) "its file stays" [id] (filed config))
;;

(* The request that a refused submission would have replaced keeps its file. *)
let refused_beside_an_open_request = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  let earlier, accepted = submit ~file:binary_file config true in
  ignore (require accepted);
  let later, refused = submit ~file:binary_file config true
      ~while_read:(fun () -> failwith "the producer's machine went away") in
  (match refused with
   | Error error -> failed error
   | Ok _ -> fail "the submission was accepted");
  no_request config later;
  check (list string) "the open request keeps its file" [earlier] (filed config))
;;

let replaced_with_its_files = with_task (fun config -> with_deletion @@ fun () ->
  write_host config;
  let submitted () =
    let id, accepted = submit ~file:binary_file config true in
    ignore (require accepted);
    check (list string) "files of the one open request" [id] (filed config) in
  submitted ();
  submitted ())
;;

let () = run "verification_producer_route" [
    "while the evidence is read", [
      test_case "another Task moves" `Quick another_task_moves;
      test_case "the submitted Task moves" `Quick submitted_task_moves;
      test_case "the Task is submitted again" `Quick submitted_again_while_read;
      test_case "the pending request is rejected" `Quick (rejected_while_read ~pending:true);
      test_case "a newer request is rejected" `Quick (rejected_while_read ~pending:false);
      test_case "a new rejection has identical text" `Quick repeated_rejection_while_read;
      test_case "three release paths interrupt evidence capture" `Quick recovered_while_read;
      test_case "the submitted Task is cancelled" `Quick cancelled_while_read;
      test_case "the reading fails" `Quick reading_fails
    ];
    "what is stored", [
      test_case "goes when the commit is not reached" `Quick commit_not_reached;
      test_case "stays once the Task awaits it" `Quick commit_reached;
      test_case "stays when a later submission is refused" `Quick refused_beside_an_open_request;
      test_case "goes with a replaced request" `Quick replaced_with_its_files
    ];
    "rejection across release", [
      test_case "owner returns after two releases" `Quick (released_after_rejection Voluntary);
      test_case "operator recovers delivered work for a new owner" `Quick (released_after_rejection Operator);
      test_case "unroutable producer hands off to a new owner" `Quick (released_after_rejection Unroutable)
    ];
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
      test_case "a name in capitals can share a folder" `Quick (alias "Omega");
      test_case "canonical underscore name" `Quick canonical_worker;
      test_case "another file claims a missing Keeper" `Quick (keeper_conflict false);
      test_case "another file claims a current Keeper" `Quick (keeper_conflict true);
      test_case "declaration change cannot redirect a reader" `Quick pinned;
      test_case "endpoint reader checks producer before I/O" `Quick foreign_endpoint;
      test_case "new live access cannot expand a retained review" `Quick review_recovery;
      test_case "failed replacement retains the old request" `Quick resubmit
    ]
  ]
