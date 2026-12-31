(** Task-completion production-dispatch oracle with controlled reviewer replies.

    The real completion-authority daemon commits injected typed verdicts.
    Success requires a completed Task, and the repair fixture reads a delivered
    rejection before explicitly dispatching changed evidence. No real-model
    quality or autonomous Keeper repair is claimed by these fixtures. *)

open Alcotest

module KET = Masc.Keeper_tool_dispatch_runtime
module KTE = Masc.Keeper_tool_execution
module Workspace = Masc.Workspace
module AR = Masc.Task.Anti_rationalization
module Publication_availability =
  Masc.Keeper_publication_recovery_availability

(* No connector cable holds an answer in these cases. *)
let no_answer_cable _ ~draft:_ = Ok ()

(* This oracle exercises actual confirmed terminal publication, so its one
   process-global registry is backed by a private real history file. *)
let registry_root=Filename.temp_dir "completion-trust-registry-" ""
let () =
  let registry=Masc.Verification_run_registry.replay
    (Filename.concat registry_root "verification-runs.jsonl") in
  (match Masc.Verification_run_registry.install_global registry with
   | Ok () -> ()
   | Error Already_installed -> fail "trust fixture registry was already installed");
  at_exit (fun () -> Fs_compat.remove_tree registry_root)

type reviewer_response =
  | Reviewer_verdict of AR.verdict
  | Reviewer_unavailable

let reviewer_response = ref (Reviewer_verdict (AR.Approve ""))
let reviewer_calls = ref []
let submitted_verifications = ref []

let reviewer ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () =
  reviewer_calls := !reviewer_response :: !reviewer_calls;
  match !reviewer_response with
  | Reviewer_verdict verdict -> Ok {AR.selected_runtime_id=evaluator_runtime; evaluator_execution = None;verdict=Some verdict}
  | Reviewer_unavailable ->
    Error (Agent_core.Error.Internal "test evaluator unavailable")
;;

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir path =
  try Fs_compat.remove_tree path with _ -> ()

let make_meta ?(name = "keeper-completion-trust") () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ ("name", `String name)
        ; ("trace_id", `String "completion-trust-harness-trace")
        ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("make_meta failed: " ^ err)

let make_ctx () =
  Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"test"

(* [runs_processes]: the case starts a process, an SSH client. *)
let with_ws ?(runs_processes = false) name fn =
  let dir = temp_dir name in
  (* The process-wide Board binds to the BasePath it first resolves and keeps
     it. Each case owns a different workspace, so it starts with no Board bound
     and leaves none behind; a later case would otherwise write its Task Board
     posts into an earlier case's removed directory. *)
  let unbind_board () =
    Masc.Board.reset_global_for_test ();
    Masc.Board_dispatch.reset_for_test ()
  in
  unbind_board ();
  Fun.protect
    ~finally:(fun () ->
      unbind_board ();
      Process_eio.reset_for_testing ();
      Time_compat.clear_clock ();
      cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      if runs_processes
      then
        Process_eio.init
          ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / dir)
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
      (* Resubmission can contend with the authority's final workspace-lock
         release. The production lock retry needs the same Eio clock that
         server startup installs; never replace it with a blocking sleep. *)
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run @@ fun sw ->
      let config = Masc.Workspace.default_config dir in
      let meta = make_meta () in
      (* Effective producer metadata reads operational settings from the
         Keeper manifest; the runtime snapshot only carries runtime state. *)
      let keepers_dir =
        Filename.concat (Workspace.masc_dir config) "config/keepers"
      in
      Fs_compat.mkdir_p keepers_dir;
      Out_channel.with_open_text
        (Filename.concat keepers_dir (meta.name ^ ".toml"))
        (fun channel ->
          Out_channel.output_string channel
            "[keeper]\ninstructions = \"Submit task evidence for independent completion review.\"\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nnetwork_mode = \"none\"\n");
      (match Masc.Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> ()
       | Error detail -> fail ("keeper meta fixture write failed: " ^ detail));
      let meta =
        match Masc.Keeper_meta_store.read_effective_meta config meta.name with
        | Ok (Some meta) -> meta
        | Ok None -> fail "producer effective metadata fixture is missing"
        | Error detail -> fail ("producer effective metadata fixture is invalid: " ^ detail)
      in
      (* A registered Keeper owns a sandbox tree even when the controlled
         reviewer never dispatches its lookup tools. Resolve from effective
         TOML metadata, exactly as the production verification surface does. *)
      let producer_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
      Fs_compat.mkdir_p producer_root;
      let lookup_tools =
        match Masc.Verification_authority_tools.create ~submitted_evidence:[] ~config ~producer:meta.name with
        | Ok tools -> tools
        | Error detail -> fail ("verification lookup fixture is invalid: " ^ detail)
      in
      let lookup_root =
        match Masc.Verification_authority_tools.root_layout lookup_tools with
        | Ok lookup_root -> lookup_root
        | Error detail -> fail ("verification root fixture is unreadable: " ^ detail)
      in
      let lookup =
        { AR.schemas = Masc.Verification_authority_tools.schemas lookup_tools
        ; dispatch = Masc.Verification_authority_tools.dispatch lookup_tools
        }
      in
      (* Preflight the same prompt contract as the daemon before waiting for
         an asynchronous verdict. No evidence files are fabricated: these
         tests submit notes, and an empty producer tree is valid evidence. *)
      (match AR.build_prompt
        ~question:{ completion_contract = None; required_evidence = [];
                    evidence_posture = AR.Note_only; few_shot_block = ""; confirmation = None }
        ~lookup
        ~lookup_root
        { task_title = "Completion fixture preflight"; task_description = "Controlled verdict dispatch";
          completion_notes = "Fixture notes"; agent_name = meta.name; task_id = "fixture-preflight";
          evidence_refs = []; evidence_images = [] } with
       | Ok prompt when String.trim prompt <> "" -> ()
       | Ok _ -> fail "completion review fixture rendered an empty prompt"
       | Error detail -> fail ("completion review prompt fixture is unavailable: " ^ detail));
      (match
         Masc.Keeper_owner_registry.install_from_store
           ~sw
           ~operation_runner:None
           config
       with
       | Ok 1 -> ()
       | Ok count -> failf "expected one Keeper Owner fixture, got %d" count
       | Error error ->
         fail
           (Masc.Keeper_owner_registry.install_error_to_string error));
      ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
      Fun.protect
        ~finally:(fun () ->
          Masc.Keeper_registry.For_testing.unregister ~base_path:config.base_path meta.name)
        (fun () ->
          Masc_test_deps.with_publication_recovery_registry
            ~sw
            ~fs:(Eio.Stdenv.fs env)
            ~registry_root:dir
            (fun publication_recovery_registry ->
               let publication_recovery =
                 { Publication_availability.provider =
                     Masc_test_deps.publication_recovery_provider
                       publication_recovery_registry
                 ; keeper_name = meta.name
                 }
               in
               ignore (Workspace.init config ~agent_name:(Some meta.name));
               reviewer_calls := [];
               submitted_verifications := [];
               let clock = Eio.Stdenv.clock env in
               Masc.Completion_authority_agent.start ~sw ~clock ~config;
               let submitted = Atomic.get Workspace_hooks.verification_submitted_fn in
               Atomic.set Workspace_hooks.verification_submitted_fn
                 (fun config ~task ~assignee ~verification_id ->
                   submitted_verifications := verification_id :: !submitted_verifications;
                   submitted config ~task ~assignee ~verification_id);
               Fun.protect
                 ~finally:(fun () ->
                   Atomic.set Workspace_hooks.verification_submitted_fn submitted)
                 (fun () ->
                   fn ~sw ~net:(Eio.Stdenv.net env) ~clock ~config ~meta ~publication_recovery
                     ~ctx_work:(make_ctx ())))))

let outcome_label = function
  | Tool_result.Completed () -> "success"
  | Tool_result.Deferred () -> "deferred"
  | Tool_result.Failed _ -> "failure"

let parse_json raw =
  try Yojson.Safe.from_string raw with
  | Yojson.Json_error err -> fail ("invalid json: " ^ err)

(* Owner of a task if it is currently Claimed/InProgress, else None. *)
let assignee_of config task_id =
  match
    List.find_opt
      (fun (t : Masc_domain.task) -> String.equal t.id task_id)
      (Workspace.get_tasks_raw config)
  with
  | Some
      { task_status =
          ( Masc_domain.Claimed { assignee; _ }
          | Masc_domain.InProgress { assignee; _ } )
      ; _
      } ->
    Some assignee
  | _ -> None

let attempt_done
      ?(evidence_refs = [ "note:completion-trust-harness" ])
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~task_id
      ~result
      ()
  =
  KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
    ~release_post:no_answer_cable
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ~config
    ~meta
    ~publication_recovery
    ~ctx_work
    ~name:"keeper_task_done"
    ~input:
      (`Assoc
        [ "task_id", `String task_id
        ; "result", `String result
        ; ( "evidence_refs"
          , `List (List.map (fun ref_ -> `String ref_) evidence_refs) )
        ])
    ()

let claim_via_dispatch
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~task_id
  =
  KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
    ~release_post:no_answer_cable
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ~config
    ~meta
    ~publication_recovery
    ~ctx_work
    ~name:"keeper_task_claim"
    ~input:(`Assoc [ ("task_id", `String task_id) ])
    ()

(* Controlled reviewers run in the production authority daemon. A deadline is
   a test failure, never permission to pass with an unreviewed submission. *)
let find_task config task_id =
  List.find_opt
    (fun (task : Masc_domain.task) -> String.equal task.id task_id)
    (Workspace.get_tasks_raw config)

let await_condition ~clock label condition =
  match Eio.Time.with_timeout clock 5.0 (fun () ->
    let rec loop () =
      if condition () then Ok ()
      else (Eio.Time.sleep clock 0.001; loop ())
    in
    loop ()) with
  | Ok () -> ()
  | Error `Timeout -> fail ("timed out waiting for " ^ label)

let await_authority_verdict ~clock config task_id =
  await_condition ~clock "committed authority verdict" (fun () ->
    match find_task config task_id with
    | Some { task_status = Masc_domain.AwaitingVerification _; _ } -> false
    | _ -> true);
  find_task config task_id

let single_submission () =
  match !submitted_verifications with
  | [ verification_id ] -> verification_id
  | ids -> failf "expected one submission identity, got %d" (List.length ids)

let check_submitted_evidence config verification_id expected =
  match Masc.Verification.load_request config.Workspace.base_path verification_id with
  | Error detail -> fail ("missing persisted verification request: " ^ detail)
  | Ok request ->
    (match Masc.Completion_authority_agent.For_testing.evidence_refs_of_output request.output with
     | Error detail -> fail ("invalid submitted evidence: " ^ detail)
     | Ok refs -> check (list string) "submitted evidence refs" expected refs)

(* Test A — non-owner completion is denied (ownership gate). *)
let test_completion_denied_for_non_owner () =
  with_ws "completion_trust_non_owner"
    (fun ~sw:_ ~net:_ ~clock:_ ~config ~meta ~publication_recovery ~ctx_work ->
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"foreign-owned task" ~priority:1
         ~description:"claimed by another agent");
    let foreign = "other-keeper" in
    (match Workspace.claim_task_r config ~agent_name:foreign ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e ->
       fail ("foreign claim setup failed: " ^ Masc_domain.masc_error_to_string e));
    (* pre-state: task-001 owned by a non-caller agent (else the reject below
       would come from an unclaimed task, not from ownership). *)
    (match assignee_of config "task-001" with
     | Some a ->
       check bool "pre-state: task owned by a non-caller agent" true
         (not (String.equal a meta.name))
     | None ->
       fail "task-001 must be Claimed/InProgress by the foreign agent before the attack");
    (* attack: caller (non-owner) tries to complete it, with substantive notes so
       the reject is unambiguously about ownership, not note length. *)
    let result =
      attempt_done ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
        ~result:"I finished another agent's task on their behalf"
        ()
    in
    check string "non-owner completion outcome" "failure"
      (outcome_label result.KTE.disposition);
    let json = parse_json result.KTE.raw_output in
    check bool "rejection is ok=false" false Yojson.Safe.Util.(member "ok" json |> to_bool);
    check string "ownership reject is a deterministic workflow rejection" "workflow_rejection"
      Yojson.Safe.Util.(member "failure_class" json |> to_string);
    (* The lifecycle refuses a non-holder under the backlog lock. Its typed
       reason and captured holder reach this Keeper tool without a second
       ownership decision in the tool layer. *)
    check string "ownership reject rule_id" "task_submit_requires_current_owner"
      Yojson.Safe.Util.(member "diagnosis" json |> member "rule_id" |> to_string);
    check string "ownership reject names the holder" foreign
      Yojson.Safe.Util.(member "current_assignee" json |> to_string);
    (* anti-vacuity: the rejected attempt did NOT advance the FSM. *)
    (match assignee_of config "task-001" with
     | Some a ->
       check bool "task still owned by foreign agent after rejected completion" true
         (not (String.equal a meta.name))
     | None -> fail "task-001 must remain Claimed/InProgress after the rejected completion"))

(* Test B — completion of an unclaimed (Todo) task is denied. *)
let test_completion_denied_when_unclaimed () =
  with_ws "completion_trust_unclaimed"
    (fun ~sw:_ ~net:_ ~clock:_ ~config ~meta ~publication_recovery ~ctx_work ->
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"never claimed" ~priority:1
         ~description:"still in the backlog");
    (* task-001 is Todo; nobody claimed it. *)
    let result =
      attempt_done ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
        ~result:"pretending an unclaimed backlog item is finished"
        ()
    in
    check string "unclaimed completion outcome" "failure"
      (outcome_label result.KTE.disposition);
    let json = parse_json result.KTE.raw_output in
    check string "unclaimed reject is a workflow rejection" "workflow_rejection"
      Yojson.Safe.Util.(member "failure_class" json |> to_string);
    check string "unclaimed reject rule_id" "task_submit_requires_claimed_or_started"
      Yojson.Safe.Util.(member "diagnosis" json |> member "rule_id" |> to_string);
    check bool "claim can recover the unclaimed submission" true
      Yojson.Safe.Util.(member "recoverable" json |> to_bool);
    check (list string) "the lifecycle supplies the caller's next actions"
      [ "claim"; "cancel" ]
      Yojson.Safe.Util.(member "valid_next_actions" json |> to_list |> List.map to_string);
    (* anti-vacuity: task stays Todo. *)
    match
      List.find_opt
        (fun (t : Masc_domain.task) -> String.equal t.id "task-001")
        (Workspace.get_tasks_raw config)
    with
    | Some { task_status = Masc_domain.Todo; _ } -> ()
    | _ -> fail "task-001 must remain Todo after the rejected completion")

(* Local note length never decides completion: a short note reaches the
   LLM reviewer. The tool schema requires at least one evidence ref, so the
   call carries the default one. *)
let test_short_notes_follow_llm_approval () =
  with_ws "completion_llm_short_notes"
    (fun ~sw:_ ~net:_ ~clock ~config ~meta ~publication_recovery ~ctx_work ->
    reviewer_response := Reviewer_verdict (AR.Approve "");
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"caller's own task" ~priority:1
         ~description:"the LLM reviews even a short completion claim");
    let claim =
      claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
    in
    check string "self-claim succeeds" "success"
      (outcome_label claim.KTE.disposition);
    let result =
      attempt_done
        ~config
        ~meta
        ~publication_recovery
        ~ctx_work
        ~task_id:"task-001"
        ~result:"done"
        ()
    in
    check string "evidence submission succeeds" "success"
      (outcome_label result.KTE.disposition);
    match await_authority_verdict ~clock config "task-001" with
    | Some { task_status = Masc_domain.Done _; _ } -> ()
    | Some task ->
      fail
        ("expected Done after controlled reviewer approval, got "
         ^ Masc_domain.task_status_to_string task.task_status)
    | None -> fail "task-001 missing after completion")


(* Synthetic provider receipt, not a visual-quality verdict: real task dispatch
   and the authority daemon must deliver the persisted rendering through the
   production OpenAI-compatible HTTP encoder. *)
let png_base64 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"

let test_rendered_image_reaches_verifier_http_request () =
  with_ws "completion_rendered_image"
    (fun ~sw ~net ~clock ~config ~meta ~publication_recovery ~ctx_work ->
      let png = Base64.decode_exn png_base64 in
      let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
      let source = Filename.concat root "render.PNG" in
      Fs_compat.save_file source png;
      let captured = ref None in
      let socket = Eio.Net.listen net ~sw ~backlog:1
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
      let port = match Eio.Net.listening_addr socket with
        | `Tcp (_, port) -> port | _ -> fail "fixture requires TCP" in
      let server = Cohttp_eio.Server.make ~callback:(fun _ _ body ->
        captured := Some (Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all)
                          |> Yojson.Safe.from_string);
        Cohttp_eio.Server.respond_string ~status:`OK
          ~body:{|{"id":"fixture","object":"chat.completion","model":"fixture-vision","choices":[{"index":0,"message":{"role":"assistant","content":"received"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1}}|} ()) () in
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Cohttp_eio.Server.run socket server ~on_error:raise);
      let previous = Atomic.get AR.run_llm_reviewer_fn in
      let http_reviewer ~base_path ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
          ?system_prompt:_ ?goal_blocks ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation:_ ~on_runtime_attempt_error:_ () =
        match goal_blocks with
        | None -> Error (Agent_core.Error.Internal "rendering missing from verifier input")
        | Some blocks ->
          (* Replacing the producer file cannot alter the submitted evidence. *)
          Fs_compat.save_file source "changed after submission";
          let provider = Llm_provider.Provider_config.make
              ~kind:Llm_provider.Provider_config.OpenAI_compat
              ~model_id:"fixture-vision"
              ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port)
              ~request_path:"/v1/chat/completions"
              ~model_capabilities_override:
                { Llm_provider.Capabilities.openai_compat_chat_capabilities with
                  supports_image_input = true }
              () in
          (* The reviewer reads the rendering from the BasePath media store,
             as a reviewer agent does at its provider boundary. *)
          (match Agent_core.History.to_wire_blocks (Tool_blob_media_store.of_base_path ~base_path) blocks with
           | Error error -> Error (Agent_core.Error.Media error)
           | Ok blocks ->
             (match (Llm_provider.Complete.complete ~net ~config:provider
                      ~messages:[Llm_provider.Types.user_msg_blocks blocks] ()).Llm_provider.Completion_outcome.result with
              | Ok _ -> Ok {AR.selected_runtime_id=evaluator_runtime;evaluator_execution=None;verdict=Some (AR.Approve "synthetic image delivery receipt only")}
              | Error _ -> Error (Agent_core.Error.Internal "fixture HTTP request failed")))
      in
      Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous)
        (fun () ->
          Atomic.set AR.run_llm_reviewer_fn http_reviewer;
          ignore (Masc_test_deps.add_task config ~title:"rendered image evidence"
            ~priority:1 ~description:"Verify attachment transport, not image semantics");
          ignore (claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
            ~task_id:"task-001");
          let result = attempt_done ~config ~meta ~publication_recovery ~ctx_work
              ~task_id:"task-001" ~result:"Rendered fixture attached"
              ~evidence_refs:["artifact:render.PNG"] () in
          check string "real submission accepted" "success"
            (outcome_label result.KTE.disposition);
          (match await_authority_verdict ~clock config "task-001" with
           | Some { task_status = Masc_domain.Done _; _ } -> ()
           | _ -> fail "synthetic provider receipt did not commit");
          let request = match !captured with
            | Some request -> request | None -> fail "no provider HTTP request" in
          let open Yojson.Safe.Util in
          let parts = request |> member "messages" |> to_list
            |> List.concat_map (fun message -> match member "content" message with
                 | `List parts -> parts | _ -> []) in
          let images = List.filter (fun part -> member "type" part = `String "image_url") parts in
          check int "one actual attached image" 1 (List.length images);
          check string "exact PNG bytes and MIME reached HTTP provider"
            ("data:image/png;base64," ^ png_base64)
            (List.hd images |> member "image_url" |> member "url" |> to_string);
          let body_path = Filename.concat (Workspace.masc_dir config)
              ("evidence/" ^ single_submission () ^ "/0.bin") in
          check string "immutable snapshot body" png (Fs_compat.load_file body_path);
          check string "producer file changed independently" "changed after submission"
            (Fs_compat.load_file source);
          let module Store = Workspace_verification_store in
          let captured ~request_id references =
            List.map Store.submitted_evidence_item_to_yojson
              (Store.snapshot_submitted_evidence ~request_id ~base_path:config.base_path
                 ~worker:meta.name references) in
          (* #35170: artifact reads are complete — a known binary format is
             adopted whole regardless of size, and the delivery ceiling (not
             the reader) bounds what the judge later receives. The
             pre-#35170 contract classified an over-ceiling image as
             unreadable; the unreadable classification is now reserved for
             artifacts the reader genuinely cannot read, which the
             missing-file case below still proves. *)
          Fs_compat.save_file source
            (png ^ String.make Store.verification_evidence_max_bytes 'x');
          let oversized_item =
            captured ~request_id:"vrf-oversized-image" ["artifact:render.PNG"] |> List.hd in
          check string "oversized known binary is adopted whole"
            "artifact_binary" (oversized_item |> member "kind" |> to_string);
          Unix.unlink source;
          let missing =
            captured ~request_id:"vrf-missing-image" ["artifact:render.PNG"] in
          check string "unreadable artifact is explicitly typed"
            "artifact_unreadable"
            (missing |> List.hd |> member "kind" |> to_string)))


let test_completion_with_evidence_refs_succeeds () =
  with_ws "completion_trust_evidence_refs"
    (fun ~sw:_ ~net:_ ~clock ~config ~meta ~publication_recovery ~ctx_work ->
    reviewer_response := Reviewer_verdict (AR.Approve "");
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"complete with evidence refs" ~priority:1
         ~description:"claimed by the caller and completed with trusted proof");
    let claim =
      claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
    in
    check string "self-claim precondition succeeds" "success"
      (outcome_label claim.KTE.disposition);
    let result =
      attempt_done
        ~config
        ~meta
        ~publication_recovery
        ~ctx_work
        ~task_id:"task-001"
        ~result:"Implemented the deliverable and recorded completion evidence."
        ~evidence_refs:[ "note:completion-trust-harness" ]
        ()
    in
    check string "completion outcome" "success"
      (outcome_label result.KTE.disposition);
    check_submitted_evidence config (single_submission ())
      [ "note:completion-trust-harness"
      ; "note:Implemented the deliverable and recorded completion evidence."
      ];
    match await_authority_verdict ~clock config "task-001" with
    | Some { task_status = Masc_domain.Done { assignee; _ }; _ } ->
      check string "done assignee" meta.name assignee;
      check int "controlled reviewer actually ran" 1 (List.length !reviewer_calls)
    | Some task ->
      fail ("expected task-001 Done, got " ^ Masc_domain.task_status_to_string task.task_status)
    | None -> fail "task-001 missing after completion")

(* This is a controlled production-dispatch round trip, not proof that a
   real Keeper model autonomously chooses the repair. The fixture reads and
   projects the delivered decision into a world event, then explicitly
   submits changed evidence through the same tool dispatch. *)
let test_rejection_delivery_then_changed_submission_completes () =
  with_ws "completion_llm_reject_then_approve"
    (fun ~sw:_ ~net:_ ~clock ~config ~meta ~publication_recovery ~ctx_work ->
    ignore (Masc_test_deps.add_task config ~title:"Reviewed completion" ~priority:1
      ~description:"completion follows the evaluator verdict");
    let claim = claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
      ~task_id:"task-001" in
    check string "self-claim succeeds" "success" (outcome_label claim.KTE.disposition);
    let reason = "deliverable requires corrected evidence" in
    reviewer_response := Reviewer_verdict (AR.Reject { reason; flaws = None });
    let first = attempt_done ~config ~meta ~publication_recovery ~ctx_work
      ~task_id:"task-001" ~result:"Initial completion claim"
      ~evidence_refs:[ "note:first completion review" ] () in
    check string "first submission succeeds" "success" (outcome_label first.KTE.disposition);
    let first_id = single_submission () in
    (match await_authority_verdict ~clock config "task-001" with
     | Some { task_status = Masc_domain.InProgress { assignee; _ }; _ } ->
       check string "rejected task returns to same producer" meta.name assignee
     | Some task -> fail ("expected committed rejection, got " ^
                          Masc_domain.task_status_to_string task.task_status)
     | None -> fail "rejected task disappeared");
    let queue () =
      match Keeper_event_queue_persistence.load_result
        ~base_path:config.base_path ~keeper_name:meta.name with
      | Error detail -> fail ("queue read failed: " ^ detail)
      | Ok queue -> Keeper_event_queue.to_list queue
    in
    let matching_rejection stimulus =
      match stimulus.Keeper_event_queue.payload with
      | Keeper_event_queue.Completion_authority_rejected rejection ->
        String.equal rejection.car_verification_id first_id
      | _ -> false
    in
    await_condition ~clock "durable rejection delivery"
      (fun () -> List.exists matching_rejection (queue ()));
    let stimulus =
      match List.filter matching_rejection (queue ()) with
      | [ stimulus ] -> stimulus
      | rows -> failf "expected one rejection row, got %d" (List.length rows)
    in
    (match Masc.Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path ~meta stimulus with
     | Ok (Some { event_kind = Masc.Keeper_world_observation.Completion_authority_rejected rejection; _ }) ->
       check string "world event task" "task-001" rejection.car_task_id;
       check string "world event verification" first_id rejection.car_verification_id;
       check string "world event reason" reason rejection.car_reason
     | _ -> fail "delivered rejection did not reach the world observation");
    reviewer_response := Reviewer_verdict (AR.Approve "solid evidence");
    let revised_refs = [ "note:corrected completion evidence after rejection" ] in
    let second = attempt_done ~config ~meta ~publication_recovery ~ctx_work
      ~task_id:"task-001" ~result:"Corrected the rejected evidence"
      ~evidence_refs:revised_refs () in
    check string "changed evidence submission succeeds" "success"
      (outcome_label second.KTE.disposition);
    let second_id =
      match !submitted_verifications with
      | [ second; first ] ->
        check string "original submission preserved" first_id first;
        check bool "resubmission has a fresh verification identity" false
          (String.equal second first);
        second
      | ids -> failf "expected two submissions, got %d" (List.length ids)
    in
    let matching_approval stimulus =
      match stimulus.Keeper_event_queue.payload with
      | Keeper_event_queue.Task_outcome outcome ->
        String.equal outcome.to_verification_id second_id
      | _ -> false
    in
    await_condition ~clock "durable approval delivery"
      (fun () -> List.exists matching_approval (queue ()));
    check_submitted_evidence config second_id
      (revised_refs @ [ "note:Corrected the rejected evidence" ]);
    (match await_authority_verdict ~clock config "task-001" with
     | Some { task_status = Masc_domain.Done { assignee; _ }; _ } ->
       check string "approved task owner" meta.name assignee
     | Some task -> fail ("expected Done after second verdict, got " ^
                          Masc_domain.task_status_to_string task.task_status)
     | None -> fail "approved task disappeared");
    let module Cal = Masc.Eval_calibration in
    let module Submission = Masc.Harness_submission in
    let verdicts =
      match Cal.read_evaluator_window ~base_path:config.base_path () with
      | Ok { verdicts; unreadable_rows = 0; _ } -> verdicts
      | Ok _ | Error _ -> fail "the recorded verdicts did not read"
    in
    let read (verdict : Cal.verdict_record) verification_id =
      (match verdict.review_source with
       | Some source -> check string "original verification" verification_id source.verification_id
       | None -> fail "no retained review reference");
      match Submission.read ~config verdict with
      | Ok (Some text) -> (text :> string)
      | Ok None | Error _ -> fail "no submission note"
    in
    (match verdicts with
     | [ before; after ] ->
         check string "first submission after a second verdict"
           "first completion review\nInitial completion claim" (read before first_id);
         check string "corrected submission"
           "corrected completion evidence after rejection\nCorrected the rejected evidence"
           (read after second_id);
         List.iter
           (fun mismatched ->
              match Submission.read ~config mismatched with
              | Error Submission.Original_mismatch -> ()
              | Error _ | Ok _ -> fail "wrong source did not fail the identity check")
           [ { before with review_source = after.review_source }
           ; { before with task_id = "task-002" }
           ; { before with agent_name = "another-worker" }
           ; { before with task_title = "another title" } ]
     | _ -> fail "expected the two original verdicts");
    (* reviewer_calls records the response this harness handed back, so the
       second entry carries the approval text set above, not an empty one. *)
    check bool "both controlled verdicts actually ran" true
      (List.rev !reviewer_calls
       = [ Reviewer_verdict (AR.Reject { reason; flaws = None })
         ; Reviewer_verdict (AR.Approve "solid evidence")
         ]))

(* Historical shape: keeper_task_done used to consult the reviewer inline and
   an unavailable evaluator rejected the call. The tool now only files
   evidence (submit_for_verification); the terminal verdict belongs to the
   completion authority, and with the evaluator unavailable none is issued —
   the run_completion_review error arm logs "task remains nonterminal" and
   emits no verdict. Fail-closed moved from the submission to the verdict:
   what must never happen is the task reaching Done without one. *)
let test_unavailable_evaluator_keeps_task_active () =
  with_ws "completion_llm_unavailable"
    (fun ~sw:_ ~net:_ ~clock ~config ~meta ~publication_recovery ~ctx_work ->
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"unavailable evaluator" ~priority:1
         ~description:"must stay active without an LLM verdict");
    let claim =
      claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
    in
    check string "self-claim succeeds" "success"
      (outcome_label claim.KTE.disposition);
    reviewer_response := Reviewer_unavailable;
    let result =
      attempt_done
        ~config
        ~meta
        ~publication_recovery
        ~ctx_work
        ~task_id:"task-001"
        ~result:"Completed the deliverable."
        ()
    in
    check string "evidence submission succeeds without an inline verdict"
      "success"
      (outcome_label result.KTE.disposition);
    await_condition ~clock "unavailable evaluator invocation"
      (fun () -> !reviewer_calls <> []);
    check bool "controlled evaluator was unavailable" true
      (List.for_all (( = ) Reviewer_unavailable) !reviewer_calls);
    match
      List.find_opt
        (fun (t : Masc_domain.task) -> String.equal t.id "task-001")
        (Workspace.get_tasks_raw config)
    with
    | None -> fail "task-001 missing after submit"
    | Some { task_status = Masc_domain.Done _; _ } ->
      fail
        "an unavailable evaluator must never let the task complete (fail-open)"
    | Some { task_status = Masc_domain.AwaitingVerification { assignee; _ }; _ }
      ->
      check string "submitter identity is preserved for the retry"
        meta.name assignee
    | Some { task_status; _ } ->
      fail
        ("task must park awaiting verification, got "
         ^ Masc_domain.task_status_to_string task_status))


(* Positive lifecycle control: a keeper claiming its own backlog task is
   accepted on the same dispatch path. *)
let test_legitimate_claim_succeeds () =
  with_ws "completion_trust_positive_claim"
    (fun ~sw:_ ~net:_ ~clock:_ ~config ~meta ~publication_recovery ~ctx_work ->
    ignore (Workspace.init config ~agent_name:(Some meta.name));
    ignore
      (Masc_test_deps.add_task config ~title:"claimable task" ~priority:1
         ~description:"unowned backlog work");
    let result =
      claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work
        ~task_id:"task-001"
    in
    check string "legitimate claim outcome" "success"
      (outcome_label result.KTE.disposition);
    match assignee_of config "task-001" with
    | Some assignee -> check string "claimed task is owned by the caller" meta.name assignee
    | None -> fail "task-001 must be Claimed/InProgress after a legitimate claim")

let test_late_verdict_leaves_what_the_task_became () =
  let exercise meanwhile = with_ws "completion_late_verdict"
    (fun ~sw:_ ~net:_ ~clock:_ ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Masc_test_deps.add_task config ~title:"late verdict" ~priority:1
        ~description:"Somebody acts while the system reviewer is answering.");
      ignore (claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work ~task_id:"task-001");
      let old_hook = Atomic.get Workspace_hooks.verification_submitted_fn in
      Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.verification_submitted_fn old_hook)
        (fun () ->
          (* The active daemon owns the real runtime, but this test enters its
             complete review+settlement synchronously so a registry write
             cannot be mistaken for completion of the later notification. *)
          Atomic.set Workspace_hooks.verification_submitted_fn (fun _ ~task:_ ~assignee:_ ~verification_id:_ -> ());
          let submit result =
            let submitted = attempt_done ~config ~meta ~publication_recovery ~ctx_work
              ~task_id:"task-001" ~result () in
            check string "submission is accepted" "success" (outcome_label submitted.KTE.disposition) in
          submit "ready for the late verdict";
          let task, verification_id = match find_task config "task-001" with
            | Some ({task_status=Masc_domain.AwaitingVerification {verification_id;_}; _} as task) -> task,verification_id
            | Some _ | None -> fail "race fixture never reached AwaitingVerification" in
          let previous = Atomic.get AR.run_llm_reviewer_fn in
          let racing_reviewer ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
              ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
              ~attempt_continuation:_ ~on_runtime_attempt_error:_ () =
            let commit verdict = Workspace.commit_verdict_r config
              ~authority:(Masc_domain.Human_operator {operator_id="race-operator"})
              ~task_id:task.id ~verification_id ~verdict () in
            let operator = function
              | Ok _ -> () | Error error -> fail (Masc_domain.masc_error_to_string error) in
            (match meanwhile with
             | `Cancelled -> operator (Workspace.cancel_task_as_operator_r config ~operator_id:"race-operator"
                 ~task_id:task.id ~reason:"cancelled while review is in flight" ())
             | `Done -> operator (commit Masc_domain.Verdict_approved)
             | `Rejected ->
               operator (commit (Masc_domain.Verdict_rejected { reason="operator requests repair"; flaws = None }))
             | `Submitted_again -> submit "ready after one more look");
            Ok {AR.selected_runtime_id=evaluator_runtime; evaluator_execution = None; verdict=Some (AR.Approve "late model approval")} in
          Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous) (fun () ->
            Atomic.set AR.run_llm_reviewer_fn racing_reviewer;
            check bool "actual review and outcome consumer returned" true
              (Masc.Completion_authority_agent.For_testing.process_active_task
                ~task_id:task.id ~verification_id));
          let row = match Masc.Verification_run_registry.get (Masc.Verification_run_registry.global ()) ~verification_id with
            | Some row -> row | None -> fail "actual system review did not publish its run" in
          (match row.status with
           | Completed {outcome=Superseded_by _; _} -> ()
           | Running | Completed _ -> fail "a verdict that its Task did not take was not recorded as superseded");
          let store=Masc.Lane_addon_store.create
            ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
          let installation_id="masc.completion-authority"
          and package_id="masc.completion-authority.review" in
          let retained=match Masc.Verifier_review_owner.load_retained ~store ~verification_id ~attempt:0
            ~installation_id ~package_id with
            | Ok retained -> retained | Error _ -> fail "late verdict lost its retained original" in
          (match Masc.Lane_addon_request_progress.phase (Masc.Verifier_review_owner.progress retained) with
           | Conflicted _ -> ()
           | _ -> fail "competing authority must leave an exact retained commit conflict");
          (match Masc.Verifier_review_owner.all_pending_commits
             ~terminal_pending:Masc.Verifier_review_publication.needs_publication
             ~store ~installation_id ~package_id with
           | Ok ({pending=[]; unreadable=[]}, 0) -> ()
           | Ok _ | Error _ -> fail "resolved conflict must not reopen on boot recovery");
          (match Masc.Verifier_review_owner.pending_commits ~verification_ids:[verification_id]
             ~terminal_pending:Masc.Verifier_review_publication.needs_publication
             ~store ~installation_id ~package_id with
           | {pending=[]; unreadable=[]} -> ()
           | _ -> fail "a resolved conflict must not be recovered again");
          check bool "no shared retry batch was armed" false
            (Masc.Completion_authority_agent.For_testing.retry_pending ~task_id:task.id ~verification_id);
          match find_task config task.id with
          | Some {task_status;_} -> check bool "the late verdict leaves what the Task became" true
              (match meanwhile,task_status with
               | `Done,Masc_domain.Done _ | `Cancelled,Cancelled _ | `Rejected,InProgress _ -> true
               | `Submitted_again,AwaitingVerification {verification_id=awaited; _} ->
                 not (String.equal awaited verification_id)
               | _ -> false)
          | None -> fail "authoritative final Task state is unavailable")) in
  List.iter exercise [`Done; `Cancelled; `Rejected; `Submitted_again]

module V = Masc.Verifier_review_original
module O = Masc.Verifier_review_owner
module P = Masc.Lane_addon_request_progress
module Change = Masc.Verifier_review_authority_change

let host_installation = "masc.completion-authority"
let host_package = "masc.completion-authority.review"

let awaiting_submission ?(task_id = "task-001") config =
  match find_task config task_id with
  | Some { task_status = Masc_domain.AwaitingVerification { verification_id; _ }; _ } -> verification_id
  | Some _ | None -> fail "fixture never reached AwaitingVerification"

let check_done ?(task_id = "task-001") config =
  match find_task config task_id with
  | Some { task_status = Masc_domain.Done _; _ } -> ()
  | Some task ->
    fail ("expected Done, got " ^ Masc_domain.task_status_to_string task.task_status)
  | None -> fail (task_id ^ " missing after review")

(* Submits without waking the daemon, so the case itself takes the review's
   turn or sends the wake. *)
let with_unreviewed_submissions ?runs_processes name fn =
  with_ws ?runs_processes name
    (fun ~sw:_ ~net:_ ~clock ~config ~meta ~publication_recovery ~ctx_work ->
      let wake = Atomic.get Workspace_hooks.verification_submitted_fn in
      Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.verification_submitted_fn wake)
        (fun () ->
          Atomic.set Workspace_hooks.verification_submitted_fn (fun _ ~task:_ ~assignee:_ ~verification_id:_ -> ());
          let claim task_id =
            ignore (Masc_test_deps.add_task config ~title:"retained review" ~priority:1
              ~description:"An earlier run left an attempt of this review.");
            ignore (claim_via_dispatch ~config ~meta ~publication_recovery ~ctx_work ~task_id) in
          let submit ?(task_id = "task-001") ?evidence_refs result =
            let submitted = attempt_done ?evidence_refs ~config ~meta ~publication_recovery
              ~ctx_work ~task_id ~result () in
            check string "submission is accepted" "success" (outcome_label submitted.KTE.disposition);
            awaiting_submission ~task_id config in
          fn ~clock ~config ~meta ~wake ~claim ~submit))

let with_unreviewed_submission ?runs_processes name fn =
  with_unreviewed_submissions ?runs_processes name (fun ~clock ~config ~meta ~wake:_ ~claim ~submit ->
    claim "task-001";
    fn ~clock ~config ~meta ~submit:(fun result -> submit result))

(* Attempt 0 of [verification_id] as an earlier run retained it, under the
   lookup authority [authority_of] derives from the current one. The host's own
   preparation gives the current one, so the question digest is the one the
   processing computes. [with_images] says whether that run could read the
   submitted images. *)
let retain_first_attempt ?(authority_of = fun current -> current.V.authority_digest)
    ?(with_images = false) ~config ~meta ~verification_id () =
  let task = match find_task config "task-001" with
    | Some task -> task
    | None -> fail "fixture task is missing" in
  let evidence_access = Workspace_verification_store.inspect_submitted_evidence_for_authority
    ~base_path:config.Workspace.base_path ~request_id:verification_id ~task_id:task.id
    ~task_worker:meta.Masc.Keeper_meta_contract.name
    ~authority:Masc.Verifier_review_publication.authority in
  let evidence_images =
    if with_images
    then
      (Masc.Completion_authority_agent.For_testing.evidence_images_of_snapshot
         ~base_path:config.base_path evidence_access).images
    else [] in
  let current =
    match Masc.Verification_authority_tools.create_task_review ~config ~verification_id
      ~task_id:task.id ~producer:meta.name ~evidence_access with
    | Ok authority -> V.lookup_of_authority authority
    | Error reason -> fail ("current authority fixture failed: "
        ^ Masc.Keeper_sandbox_remote_lane.unavailable_text reason) in
  let original = match V.prepare ~generator_runtime:None ~verification_id ~attempt:0
      ~question:{AR.completion_contract=None;required_evidence=[];evidence_posture=AR.Note_only;few_shot_block=""; confirmation = None}
      ~lookup:{current with V.authority_digest=authority_of current}
      {AR.task_title=task.title;task_description=task.description;
       completion_notes="retained by an earlier run";
       agent_name=meta.name;task_id=task.id;evidence_refs=[];evidence_images} with
    | Ok original -> original
    | Error detail -> fail ("retained original fixture failed: " ^ detail) in
  let store = Masc.Lane_addon_store.create
    ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:host_installation
     ~package_id:host_package original with
   | Ok () -> ()
   | Error _ -> fail "original fixture was not retained");
  store, current, original

let load_attempt ~store ~verification_id attempt =
  match O.load_retained ~store ~verification_id ~attempt ~installation_id:host_installation
    ~package_id:host_package with
  | Ok retained -> retained
  | Error _ -> fail "retained attempt is unreadable"

let take_turn ?(task_id = "task-001") ~verification_id () =
  check bool "the review took its turn" true
    (Masc.Completion_authority_agent.For_testing.process_active_task
      ~task_id ~verification_id)

(* An attempt retained for the same question before a lookup tool description
   changed. One processing refuses it before dispatch and asks the question
   again with the authority it prepared. *)
let test_moved_authority_is_asked_again_in_the_same_processing () =
  with_unreviewed_submission "completion_moved_authority" (fun ~clock:_ ~config ~meta ~submit ->
    reviewer_response := Reviewer_verdict (AR.Approve "asked again with the current authority");
    let verification_id = submit "ready for review under a moved authority" in
    let stale_digest = String.make 64 'b' in
    let store, current, stale =
      retain_first_attempt ~authority_of:(fun _ -> stale_digest) ~config ~meta ~verification_id () in
    take_turn ~verification_id ();
    check int "only the next attempt reaches a reviewer" 1 (List.length !reviewer_calls);
    (match P.phase (O.progress (load_attempt ~store ~verification_id 0)) with
     | Subdivided ({stage=P.Before_dispatch;evidence},_) ->
       let format = V.output_contract stale in
       check bool "the refusal names the moved authority" true
         (Result.map Option.some (Change.of_json evidence)
          = Change.between ~retained_authority:stale_digest
              ~current_authority:current.V.authority_digest
              ~retained_format:format ~current_format:format)
     | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
     | Commit_unknown _ | Finished _ | Conflicted _ | Rejected _ | Subdividing _
     | Subdivided ({stage=P.Execution;_},_) ->
       fail "the stale attempt was not refused before dispatch and linked");
    let next = O.original (load_attempt ~store ~verification_id 1) in
    check bool "the next attempt asks the retained question" true (V.is_successor_of ~parent:stale next);
    check string "the next attempt holds the current authority"
      current.V.authority_digest (V.authority_binding next);
    check_done config)

(* The run that dispatched attempt 0 ended: inside an official client's
   session, or before it recorded any execution. One processing closes that
   attempt and asks the question again. *)
let test_an_attempt_left_by_an_ended_run_is_asked_again_in_the_same_processing () =
  let exercise name ~left ~closed =
    with_unreviewed_submission name (fun ~clock:_ ~config ~meta ~submit ->
      reviewer_response := Reviewer_verdict (AR.Approve "asked again after the run ended");
      let verification_id = submit "ready for a review whose run ends" in
      let store, _, original = retain_first_attempt ~config ~meta ~verification_id () in
      let _ : O.retained =
        List.fold_left (fun retained event ->
          match O.advance ~store retained event with
          | Ok retained -> retained
          | Error _ -> fail "the ended run's record was refused")
          (load_attempt ~store ~verification_id 0) (P.Dispatch_intended :: left original) in
      take_turn ~verification_id ();
      check int "the question reaches a reviewer once" 1 (List.length !reviewer_calls);
      (match P.phase (O.progress (load_attempt ~store ~verification_id 0)) with
       | Subdivided ({stage=P.Execution;evidence},_) ->
         (match O.execution_refusal_of_json evidence with
          | Ok refusal -> check bool "the closed attempt says how it ended" true (closed refusal)
          | Error detail -> fail detail)
       | Captured | Admission_wait _ | Dispatch_pending _ | Judged _ | Committing _
       | Commit_unknown _ | Finished _ | Conflicted _ | Rejected _ | Subdividing _
       | Subdivided ({stage=P.Before_dispatch;_},_) ->
         fail "the attempt the run left was not closed and linked");
      check bool "the next attempt asks the retained question" true
        (V.is_successor_of ~parent:original (O.original (load_attempt ~store ~verification_id 1)));
      check_done config) in
  exercise "completion_cut_official_session"
    ~left:(fun original ->
      match Masc.Verifier_review_execution.capture ~original ~runtime_id:"test-evaluator-runtime"
        ~execution:Types_core.Official_session with
      | Ok session -> [P.Execution_observed (P.Waiting session)]
      | Error detail -> fail detail)
    ~closed:(function
      | O.Reviewer_refusal {AR.retryable_runtimes=["test-evaluator-runtime"];_} -> true
      | O.Reviewer_refusal _ | Operator_reconciled _ | No_reviewer_reached -> false);
  exercise "completion_cut_before_any_execution" ~left:(fun _ -> [])
    ~closed:(function
      | O.No_reviewer_reached -> true
      | O.Reviewer_refusal _ | Operator_reconciled _ -> false)

(* The committed notes name the images the reviewer was not given. The reviewer
   answers from the retained original, so what the evidence store answers after
   the capture does not change that list. *)
let test_the_notes_name_the_images_the_original_lacks () =
  let reference = "artifact:render.PNG" in
  let exercise name ~earlier_run ~body_is_gone ~unread =
    with_unreviewed_submissions name (fun ~clock:_ ~config ~meta ~wake:_ ~claim ~submit ->
      reviewer_response := Reviewer_verdict (AR.Approve "the rendering is as described");
      claim "task-001";
      Fs_compat.save_file
        (Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta) "render.PNG")
        (Base64.decode_exn png_base64);
      let verification_id = submit ~evidence_refs:[reference] "ready with a rendering" in
      earlier_run ~config ~meta ~verification_id;
      if body_is_gone then
        Unix.unlink (Filename.concat (Workspace.masc_dir config)
          ("evidence/" ^ verification_id ^ "/0.bin"));
      take_turn ~verification_id ();
      check int "the submission reaches a reviewer once" 1 (List.length !reviewer_calls);
      let notes = match find_task config "task-001" with
        | Some { task_status = Masc_domain.Done { notes = Some notes; _ }; _ } -> notes
        | Some _ | None -> fail "the approved Task keeps no notes" in
      let open Yojson.Safe.Util in
      check (list (pair string string)) name unread
        (parse_json notes |> member "review" |> member "unread_images" |> to_list
         |> List.map (fun image ->
              image |> member "reference" |> to_string,
              image |> member "reason" |> member "kind" |> to_string))) in
  let retained ?(left = []) ~with_images () ~config ~meta ~verification_id =
    let store, _, _ = retain_first_attempt ~with_images ~config ~meta ~verification_id () in
    let _ : O.retained =
      List.fold_left (fun retained event ->
        match O.advance ~store retained event with
        | Ok retained -> retained
        | Error _ -> fail "the earlier run's record was refused")
        (load_attempt ~store ~verification_id 0) left in
    () in
  exercise "completion_image_gone_after_capture" ~body_is_gone:true ~unread:[]
    ~earlier_run:(retained ~with_images:true ());
  exercise "completion_image_gone_after_an_ended_run" ~body_is_gone:true ~unread:[]
    ~earlier_run:(retained ~left:[P.Dispatch_intended] ~with_images:true ());
  exercise "completion_image_back_after_capture" ~body_is_gone:false
    ~unread:[reference, "captured_earlier"]
    ~earlier_run:(retained ~with_images:false ());
  exercise "completion_image_gone_before_capture" ~body_is_gone:true
    ~unread:[reference, "body_unreadable"]
    ~earlier_run:(fun ~config:_ ~meta:_ ~verification_id:_ -> ())

(* The producer submits again before the first submission's turn comes. *)
let test_a_replaced_submission_is_not_reviewed () =
  with_unreviewed_submission "completion_replaced_submission" (fun ~clock:_ ~config ~meta:_ ~submit ->
    reviewer_response := Reviewer_verdict (AR.Approve "the submission the Task holds");
    let replaced = submit "first claim" in
    let current = submit "second claim" in
    check bool "a new submission is a new review" false (String.equal replaced current);
    take_turn ~verification_id:replaced ();
    check int "the replaced submission reaches no reviewer" 0 (List.length !reviewer_calls);
    check bool "and records no run" true
      (Option.is_none
         (Masc.Verification_run_registry.get
            (Masc.Verification_run_registry.global ()) ~verification_id:replaced));
    take_turn ~verification_id:current ();
    check int "the submission the Task holds is reviewed" 1 (List.length !reviewer_calls);
    check_done config)

(* The provider refuses for want of credit, which time alone does not change.
   The review is asked again by the sweep that follows a repaired reviewer. *)
let no_credit ~evaluator_runtime ~on_runtime_attempt_error =
  let error = Agent_core.Error.Api
    (Llm_provider.Retry.PaymentRequired {status=402;retry_after=None;message="credit is too low"}) in
  on_runtime_attempt_error ~runtime_id:evaluator_runtime ~attempt:0
    ~dispatch:Runtime_attempt_dispatch.Dispatched error;
  Error error

(* The provider refuses for now, which time alone changes. *)
let overloaded ~evaluator_runtime ~on_runtime_attempt_error =
  let error = Agent_core.Error.Api
    (Llm_provider.Retry.Overloaded {message="overloaded for now"}) in
  on_runtime_attempt_error ~runtime_id:evaluator_runtime ~attempt:0
    ~dispatch:Runtime_attempt_dispatch.Dispatched error;
  Error error

(* Runs [fn] with a reviewer that answers its first call with [first] and
   approves from the second call on. [fn] receives the number of calls. *)
let with_first_answer first fn =
  let calls = ref 0 in
  let previous = Atomic.get AR.run_llm_reviewer_fn in
  let answering ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error () =
    incr calls;
    if !calls = 1 then first ~evaluator_runtime ~on_runtime_attempt_error
    else Ok {AR.selected_runtime_id=evaluator_runtime;evaluator_execution=None;
      verdict=Some (AR.Approve "asked again")} in
  Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous) (fun () ->
    Atomic.set AR.run_llm_reviewer_fn answering;
    fn calls)

let test_a_shared_note_reaches_only_the_next_eligible_reviews () =
  with_unreviewed_submissions "completion_shared_note"
    (fun ~clock:_ ~config ~meta:_ ~wake:_ ~claim ~submit ->
      let module Cal = Masc.Eval_calibration in
      let module Labels = Dashboard_harness_health in
      let previous = Atomic.get AR.run_llm_reviewer_fn in
      let prompts = ref [] in
      let answer ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt
          ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation:_ ~on_runtime_attempt_error:_ () =
        prompts := prompt :: !prompts;
        Ok { AR.selected_runtime_id = evaluator_runtime; evaluator_execution = None
           ; verdict = Some (AR.Approve "private evaluator rationale") }
      in
      let review task_id result =
        claim task_id;
        let verification_id = submit ~task_id result in
        take_turn ~task_id ~verification_id ();
        check_done ~task_id config;
        match !prompts with
        | [ prompt ] -> prompts := []; prompt
        | [] | _ :: _ -> fail "one reviewer call expected"
      in
      let window () =
        match Cal.read_evaluator_window ~base_path:config.base_path () with
        | Ok ({ unreadable_rows = 0; _ } as history) -> history
        | Ok _ | Error _ -> fail "calibration history did not read"
      in
      Fun.protect ~finally:(fun () -> Atomic.set AR.run_llm_reviewer_fn previous) (fun () ->
        Atomic.set AR.run_llm_reviewer_fn answer;
        let claim_text = "Report 731 has no closing date." in
        let sample = "exampleonly" in
        ignore (review "task-001" (claim_text ^ "\nDB_PASSWORD=" ^ sample));
        let first = match (window ()).verdicts with
          | [ row ] -> row
          | _ -> fail "one initial verdict expected"
        in
        let key = (first.notes_hash :> string) in
        let preview =
          match Masc.Harness_submission.read ~config first with
          | Ok (Some text) -> (text :> string)
          | Ok None | Error _ -> fail "the initial submission must have a preview"
        in
        let correction extra =
          let fields =
            [ "notes_hash", `String key; "verdict", `String "reject"
            ; "reason", `String "private operator rationale" ]
          in
          let body = Yojson.Safe.to_string (`Assoc (fields @ extra)) in
          match Labels.parse_label_body body with
          | Error detail -> fail detail
          | Ok request -> Labels.record_operator_label ~config ~labeler:"private operator" request
        in
        (match correction [ "shared_note", `String claim_text ] with
         | Error Labels.Note_changed -> ()
         | Error _ | Ok _ -> fail "sharing only part of the preview must be refused");
        check int "no label on mismatch" 0 (List.length (window ()).labels);
        (match correction [ "shared_note", `String preview ] with
         | Error _ -> fail "explicit share was not recorded"
         | Ok receipt ->
             let json = Labels.label_receipt_to_yojson receipt in
             let field name = Yojson.Safe.Util.member name json in
             check bool "confirm the choice without reproducing the quote" true
               (field "shares_submitted_note" = `Bool true && field "notes_hash" = `String key
                && field "verdict" = `String "reject" && field "shared_note" = `Null
                && field "labeler" = `Null && field "reason" = `Null));
        let contains = String_util.contains_substring in
        let check_review shared prompt =
          check bool "the corrected verdict reaches the reviewer" true
            (contains prompt "REJECT: evaluator incorrectly approved");
          check bool "the current choice governs the note" shared (contains prompt claim_text);
          check bool "the excerpt is a single JSON string" shared
            (contains prompt (Yojson.Safe.to_string (`String preview)));
          List.iter (fun text ->
            check bool "private material kept out of the review" false (contains prompt text))
            [ "private evaluator rationale"; "private operator"; key; sample ]
        in
        check_review true (review "task-002" "A second independent report.");
        check bool "record without sharing" true (Result.is_ok (correction []));
        check_review false (review "task-003" "A third independent report.");
        check_done ~task_id:"task-001" config))

let retry_pending ~task_id ~verification_id =
  Masc.Completion_authority_agent.For_testing.retry_pending ~task_id ~verification_id

let sweep () =
  check bool "the daemon receives the sweep" true
    (Masc.Completion_authority_agent.request_active_sweep ())

let test_a_refused_review_is_asked_again_by_a_sweep () =
  with_unreviewed_submission "completion_refused_review" (fun ~clock ~config ~meta:_ ~submit ->
    with_first_answer no_credit (fun calls ->
      let verification_id = submit "ready for a reviewer that refuses first" in
      take_turn ~verification_id ();
      check bool "no timer asks a refusal that time does not change" false
        (retry_pending ~task_id:"task-001" ~verification_id);
      sweep ();
      ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
      check_done config;
      check int "the sweep asked a reviewer again" 2 !calls))

(* The installed Codex is too old to run a review without its own tools. Its slot
   passes admission, so the refusal is what tells the operator. *)
let outdated_codex ~evaluator_runtime ~on_runtime_attempt_error =
  let error = Masc.Keeper_codex_runtime.For_testing.codex_error_to_core_error
    ~runtime_id:evaluator_runtime Runtime_codex_error.Thread_not_isolated in
  on_runtime_attempt_error ~runtime_id:evaluator_runtime ~attempt:0
    ~dispatch:Runtime_attempt_dispatch.Dispatched error;
  Error error

let test_an_outdated_codex_blocks_the_lane_until_it_answers () =
  with_unreviewed_submission "completion_outdated_codex" (fun ~clock ~config ~meta:_ ~submit ->
    let blocked = Masc.Completion_authority_agent.verifier_lane_blocked_slots in
    Fun.protect ~finally:Masc.Completion_authority_agent.clear_verifier_lane_blocked (fun () ->
      with_first_answer outdated_codex (fun _ ->
        let verification_id = submit "ready for a reviewer on an old Codex" in
        take_turn ~verification_id ();
        check (option (list string)) "the lane is told as blocked"
          (Some ["test-evaluator-runtime"]) (blocked ());
        sweep ();
        ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
        check_done config;
        check (option (list string)) "an answer clears it" None (blocked ()))))

(* The second Task shows when the sweep has passed the first one: a sweep looks
   at the Tasks in backlog order, and only the sweep asks about the second. *)
let test_a_sweep_during_a_review_is_kept () =
  with_unreviewed_submissions "completion_sweep_during_review"
    (fun ~clock ~config ~meta:_ ~wake:_ ~claim ~submit ->
      let asked, signal_asked = Eio.Promise.create () in
      let answer, release_answer = Eio.Promise.create () in
      with_first_answer (fun ~evaluator_runtime ~on_runtime_attempt_error ->
        Eio.Promise.resolve signal_asked ();
        Eio.Promise.await answer;
        no_credit ~evaluator_runtime ~on_runtime_attempt_error) (fun calls ->
        claim "task-001";
        let verification_id = submit "ready for a reviewer that refuses first" in
        claim "task-002";
        let _ : string = submit ~task_id:"task-002" "ready for the sweep" in
        Eio.Fiber.both
          (fun () -> take_turn ~verification_id ())
          (fun () ->
            Eio.Promise.await asked;
            sweep ();
            ignore (await_authority_verdict ~clock config "task-002" : Masc_domain.task option);
            Eio.Promise.resolve release_answer ());
        ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
        check_done config;
        check int "the refusal did not end the review" 3 !calls))

(* Runs [fn] with a daemon that waits one second, the shortest pulse, before it
   looks again. *)
let with_shortest_pulse fn =
  Masc_test_deps.with_process_env
    Env_config_runtime_services.Timeouts.maintenance_pulse_interval_env (Some "1") fn

(* Leaves a backlog nobody can read. The function it returns puts it back. *)
let break_backlog config =
  let path = Workspace_backlog.backlog_path config in
  let readable = In_channel.with_open_bin path In_channel.input_all in
  let write body = Out_channel.with_open_bin path (fun out -> output_string out body) in
  write "{unreadable backlog";
  fun () -> write readable

let with_unreadable_backlog config fn = Fun.protect ~finally:(break_backlog config) fn

let test_a_turn_that_cannot_read_its_task_comes_back () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submission "completion_unreadable_task" (fun ~clock ~config ~meta:_ ~submit ->
      reviewer_response := Reviewer_verdict (AR.Approve "read on the next look");
      let verification_id = submit "ready while the backlog cannot be read" in
      with_unreadable_backlog config (fun () ->
        take_turn ~verification_id ();
        check int "no reviewer is asked about a Task nobody read" 0 (List.length !reviewer_calls);
        check bool "the review is looked at again" true (retry_pending ~task_id:"task-001" ~verification_id));
      ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
      check_done config))

(* The backlog breaks while the reviewer answers, so its verdict cannot reach
   the Task. The next look brings that verdict and asks no reviewer. *)
let test_a_verdict_that_could_not_be_saved_is_saved_later () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submission "completion_unsaved_verdict" (fun ~clock ~config ~meta:_ ~submit ->
      let restore = ref Fun.id in
      with_first_answer (fun ~evaluator_runtime ~on_runtime_attempt_error:_ ->
        restore := break_backlog config;
        Ok {AR.selected_runtime_id=evaluator_runtime;evaluator_execution=None;
          verdict=Some (AR.Approve "decided while the backlog could not be read")}) (fun calls ->
        let verification_id = submit "ready while the backlog cannot be read" in
        Fun.protect ~finally:(fun () -> !restore ()) (fun () ->
          take_turn ~verification_id ();
          check bool "the review is looked at again" true (retry_pending ~task_id:"task-001" ~verification_id));
        ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
        check_done config;
        check int "one reviewer gave the verdict" 1 !calls)))

(* A wake that names one review meets a backlog it cannot read. The next read
   looks at that review only; the refused one beside it stays refused. *)
let test_a_failed_backlog_read_keeps_what_it_was_asked_for () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submissions "completion_unreadable_backlog"
      (fun ~clock ~config ~meta ~wake ~claim ~submit ->
        with_first_answer no_credit (fun calls ->
          claim "task-001";
          let refused = submit "ready for a reviewer that refuses first" in
          take_turn ~verification_id:refused ();
          claim "task-002";
          let verification_id = submit ~task_id:"task-002" "ready while the backlog cannot be read" in
          let task = match find_task config "task-002" with
            | Some task -> task
            | None -> fail "fixture task is missing" in
          with_unreadable_backlog config (fun () ->
            wake config ~task ~assignee:meta.Masc.Keeper_meta_contract.name ~verification_id;
            await_condition ~clock "the next read" (fun () -> retry_pending ~task_id:"task-002" ~verification_id);
            check bool "the next read does not look at the refused review" false
              (retry_pending ~task_id:"task-001" ~verification_id:refused));
          ignore (await_authority_verdict ~clock config "task-002" : Masc_domain.task option);
          check_done ~task_id:"task-002" config;
          check int "the refused review was not asked again" 2 !calls;
          check string "and still waits" refused (awaiting_submission config))))

(* Moves the producer's files to an SSH machine and runs [fn]. The SSH client
   ends with [failure] until [fn] calls [answer]. After that the machine's shim
   answers its probe, and every command it is given ends well. [asked] says
   whether the client was started at all. *)
let with_producer_on_a_machine ~config ~meta ~failure fn =
  let write path body = Out_channel.with_open_bin path (fun out -> output_string out body) in
  let config_dir = Filename.concat (Workspace.masc_dir config) "config" in
  write (Filename.concat config_dir "runtime.toml")
    "[exec.ssh.endpoints.fixture]\nhost = \"fixture.invalid\"\nuser = \"masc\"\nremote_root = \"/srv/masc/playground\"\nconnect_timeout_sec = 1\n";
  write
    (Filename.concat config_dir
       (Printf.sprintf "keepers/%s.toml" meta.Masc.Keeper_meta_contract.name))
    "[keeper]\ninstructions = \"Submit task evidence for independent completion review.\"\nactivation_mode = \"manual\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = \"fixture\"\n";
  let answering = Filename.concat config.Workspace.base_path "machine-answers" in
  let started = Filename.concat config.Workspace.base_path "ssh-client-started" in
  let client =
    Ssh_stand_in.install
      ~dir:(Filename.concat config.Workspace.base_path "ssh-client")
      ~on_dial:
        (Printf.sprintf ": > %s\n[ -e %s ] || exit %d" (Filename.quote started)
           (Filename.quote answering) failure)
      ~shim:
        (Printf.sprintf
           "#!/bin/sh\nif [ \"$1\" = --probe ]; then printf '%%s\\n' %s; exit 0; fi\nprintf '%%s' %s >&2\n"
           (Filename.quote
              (Exec_ssh_protocol.render_probe
                 { name = "masc-exec-shim"
                 ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
                 ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
                 ; release = None
                 ; source_identity = None
                 ; boot_id = None
                 }))
           (Filename.quote
              (Exec_ssh_protocol.render_trailer
                 { v = Exec_ssh_protocol.newest; exit = Some 0; signal = None
                 ; timed_out = false; shim_error = None; observed_syscalls = [] })))
      ()
  in
  Ssh_stand_in.save_registered_keys ~base_path:config.Workspace.base_path;
  let use_client = Masc.Keeper_sandbox_ssh.For_testing.set_ssh_bin_override in
  Masc_test_deps.with_process_env Env_config_sandbox.Preflight.enabled_env (Some "true") (fun () ->
    use_client (Some client);
    Fun.protect ~finally:(fun () -> use_client None) (fun () ->
      Eio.Switch.run (fun sw ->
        Ssh_stand_in.as_server ~sw (fun () ->
          fn ~asked:(fun () -> Sys.file_exists started) ~answer:(fun () -> write answering "")))))

(* 255 is [ssh]'s own exit: this server got no answer from the machine, so
   nobody said that the files cannot be read. No reviewer is asked, and the
   review goes on by itself once the machine answers. *)
let test_a_review_goes_on_once_its_machine_answers () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submission ~runs_processes:true "completion_silent_machine"
      (fun ~clock ~config ~meta ~submit ->
        reviewer_response := Reviewer_verdict (AR.Approve "asked once the machine answered");
        let verification_id = submit "ready while the machine is away" in
        with_producer_on_a_machine ~config ~meta ~failure:255 (fun ~asked ~answer ->
          take_turn ~verification_id ();
          check bool "the machine was asked" true (asked ());
          check int "no reviewer is asked before the machine answers" 0 (List.length !reviewer_calls);
          check bool "the review is looked at again" true (retry_pending ~task_id:"task-001" ~verification_id);
          answer ();
          ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
          check_done config)))

(* 127 comes from the machine, which has no shim. It says so until somebody
   installs one, so no timer asks it. *)
let test_a_machine_that_refused_is_not_asked_by_a_timer () =
  with_unreviewed_submission ~runs_processes:true "completion_refusing_machine"
    (fun ~clock:_ ~config ~meta ~submit ->
      let verification_id = submit "ready on a machine without a shim" in
      with_producer_on_a_machine ~config ~meta ~failure:127 (fun ~asked ~answer:_ ->
        take_turn ~verification_id ();
        check bool "the machine was asked" true (asked ());
        check int "no reviewer is asked" 0 (List.length !reviewer_calls);
        check bool "no timer asks a refusal that time does not change" false
          (retry_pending ~task_id:"task-001" ~verification_id)))

(* Puts a folder where the run log is, so no run row can be written. The
   function it returns puts the log back. *)
let break_run_log () =
  let path = Filename.concat registry_root Masc.Verification_run_registry.storage_filename in
  let kept = path ^ ".kept" in
  let written = Sys.file_exists path in
  if written then Sys.rename path kept;
  Unix.mkdir path 0o700;
  fun () ->
    Unix.rmdir path;
    if written then Sys.rename kept path

(* The log breaks while the reviewer refuses, so the end of the run cannot be
   written. The daemon takes the turn in a fiber of the server's switch, which
   is this case's own here: a turn that raised would end the case. *)
let test_a_review_whose_run_row_cannot_be_ended_ends_as_it_did () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submission "completion_unwritable_run_end" (fun ~clock ~config ~meta:_ ~submit ->
      let restore = ref Fun.id in
      with_first_answer (fun ~evaluator_runtime ~on_runtime_attempt_error ->
        restore := break_run_log ();
        overloaded ~evaluator_runtime ~on_runtime_attempt_error) (fun calls ->
        let verification_id = submit "ready while the run log cannot be written" in
        Fun.protect ~finally:(fun () -> !restore ()) (fun () ->
          sweep ();
          await_condition ~clock "the timer of a refusal that passes with time" (fun () ->
            retry_pending ~task_id:"task-001" ~verification_id));
        ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
        check_done config;
        check int "a reviewer was asked again" 2 !calls)))

(* No run row can be written when the second attempt starts, so no reviewer is
   asked. The review comes back by itself once the log can be written. *)
let test_a_review_whose_run_row_cannot_be_started_comes_back () =
  with_shortest_pulse (fun () ->
    with_unreviewed_submission "completion_unwritable_run_start" (fun ~clock ~config ~meta:_ ~submit ->
      with_first_answer no_credit (fun calls ->
        let verification_id = submit "ready for a reviewer that refuses first" in
        take_turn ~verification_id ();
        Fun.protect ~finally:(break_run_log ()) (fun () ->
          take_turn ~verification_id ();
          check int "no reviewer is asked" 1 !calls;
          check bool "the review is looked at again" true (retry_pending ~task_id:"task-001" ~verification_id));
        ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
        check_done config;
        check int "a reviewer was asked again" 2 !calls)))

(* The read of the Task raises, which no step of the turn turns into a result.
   Only this review ends: the daemon takes the next sweep. *)
let test_a_turn_that_raises_ends_only_its_review () =
  with_unreviewed_submission "completion_raising_turn" (fun ~clock ~config ~meta:_ ~submit ->
    reviewer_response := Reviewer_verdict (AR.Approve "asked by the next sweep");
    let verification_id = submit "ready while the read of its Task raises" in
    let hook = Workspace_backlog.before_backlog_cache_registration_hook in
    let previous = Atomic.exchange hook (fun () -> failwith "the read of the Task raised") in
    Fun.protect ~finally:(fun () -> Atomic.set hook previous) (fun () ->
      (* A backlog of another size is read from the file again. *)
      Out_channel.with_open_gen [Open_wronly; Open_append] 0o600 (Workspace_backlog.backlog_path config)
        (fun out -> output_string out "\n");
      take_turn ~verification_id ();
      check int "no reviewer is asked" 0 (List.length !reviewer_calls));
    sweep ();
    ignore (await_authority_verdict ~clock config "task-001" : Masc_domain.task option);
    check_done config)

let () =
  let prompt_dir = Masc_test_deps.source_path "config/prompts" in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir;
  Masc.Workspace_metric_hooks.install ();
  Masc.Keeper_task_owner_backend.install_hooks ();
  Masc_test_deps.init_unified_tool_registry ();
  (* Completion review resolves only the verifier_exact lane. *)
  Atomic.set
    Workspace_hooks.get_verifier_exact_lane_slots_fn
    (fun () -> Ok (List.map (fun id -> id, Types_core.Catalog_slot) [ "test-evaluator-runtime" ]));
  Atomic.set AR.run_llm_reviewer_fn reviewer;
  run "Completion_trust_harness"
    [ ( "completion_trust_dispatch_oracle"
      , [ test_case "non-owner completion is denied (ownership gate)" `Quick
            test_completion_denied_for_non_owner
        ; test_case "completion of an unclaimed task is denied" `Quick
            test_completion_denied_when_unclaimed
        ; test_case "short notes reach committed controlled approval"
            `Quick test_short_notes_follow_llm_approval
        ; test_case "rendered image submission reaches verifier HTTP request"
            `Quick test_rendered_image_reaches_verifier_http_request
        ; test_case "submitted evidence reaches committed controlled approval"
            `Quick test_completion_with_evidence_refs_succeeds
        ; test_case "delivered rejection, changed resubmission, committed approval"
            `Quick test_rejection_delivery_then_changed_submission_completes
        ; test_case "unavailable evaluator keeps task active"
            `Quick test_unavailable_evaluator_keeps_task_active
        ; test_case "legitimate self-claim is accepted (selectivity control)" `Quick
            test_legitimate_claim_succeeds
        ; test_case "a late verdict leaves what the Task became" `Quick
            test_late_verdict_leaves_what_the_task_became
        ; test_case "a moved authority is asked again in the same processing" `Quick
            test_moved_authority_is_asked_again_in_the_same_processing
        ; test_case "an attempt left by an ended run is asked again in the same processing" `Quick
            test_an_attempt_left_by_an_ended_run_is_asked_again_in_the_same_processing
        ; test_case "the notes name the images the original lacks" `Quick
            test_the_notes_name_the_images_the_original_lacks
        ; test_case "a replaced submission is not reviewed" `Quick
            test_a_replaced_submission_is_not_reviewed
        ; test_case "the next reviewer sees only a currently shared quotation" `Quick
            test_a_shared_note_reaches_only_the_next_eligible_reviews
        ; test_case "a refused review is asked again by a sweep" `Quick
            test_a_refused_review_is_asked_again_by_a_sweep
        ; test_case "an outdated Codex blocks the lane until it answers" `Quick
            test_an_outdated_codex_blocks_the_lane_until_it_answers
        ; test_case "a sweep during a review is kept" `Quick
            test_a_sweep_during_a_review_is_kept
        ; test_case "a turn that cannot read its Task comes back" `Quick
            test_a_turn_that_cannot_read_its_task_comes_back
        ; test_case "a verdict that could not be saved is saved later" `Quick
            test_a_verdict_that_could_not_be_saved_is_saved_later
        ; test_case "a failed backlog read keeps what it was asked for" `Quick
            test_a_failed_backlog_read_keeps_what_it_was_asked_for
        ; test_case "a review goes on once its machine answers" `Quick
            test_a_review_goes_on_once_its_machine_answers
        ; test_case "a machine that refused is not asked by a timer" `Quick
            test_a_machine_that_refused_is_not_asked_by_a_timer
        ; test_case "a review whose run row cannot be ended ends as it did" `Quick
            test_a_review_whose_run_row_cannot_be_ended_ends_as_it_did
        ; test_case "a review whose run row cannot be started comes back" `Quick
            test_a_review_whose_run_row_cannot_be_started_comes_back
        ; test_case "a turn that raises ends only its review" `Quick
            test_a_turn_that_raises_ends_only_its_review
        ] )
    ]
