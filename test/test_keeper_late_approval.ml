open Alcotest

module Gate = Masc.Keeper_tool_approval_gate
module Registry = Masc.Keeper_tool_approval_registry
module Late = Masc.Keeper_late_approval
module Events = Masc.Keeper_chat_events

let keeper = "keeper.one"
let workspace = "/tmp/test-workspace"
let invocation ~tool_use_id =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id ~turn:1
    ~schedule:
      { Agent_core.Tool_contract.planned_index = 0
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Serial
      }
    ~completion:Agent_core.Tool_contract.Continue_after_success

let request ~tool_call_id ~tool_name ~input =
  { Agent_core.Hooks.prompt =
      { question = "Run it?"; because = "policy: needs an operator's eye" }
  ; invocation = invocation ~tool_use_id:tool_call_id
  ; tool_name
  ; input
  }

let approval_to_string : Agent_core.Hooks.tool_approval -> string = function
  | Agent_core.Hooks.Approved -> "approved"
  | Agent_core.Hooks.Denied -> "denied"
  | Agent_core.Hooks.Timed_out -> "timed_out"

let approval = testable (Fmt.of_to_string approval_to_string) ( = )

let remember_outcome_to_string : Late.remember_outcome -> string = function
  | Late.Remembered { tool_name } -> "remembered:" ^ tool_name
  | Late.No_matching_ask -> "no-matching-ask"
  | Late.Reviewer_unauthorized -> "reviewer-unauthorized"
  | Late.Review_pending -> "review-pending"

let remember_outcome =
  testable (Fmt.of_to_string remember_outcome_to_string) ( = )

(* The gate and the store the way the server wires them: per-test instances,
   a timeout short enough that "nobody answered" is the outcome of every
   wait. *)
let with_gate f =
  Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let registry = Registry.create () in
      let late = Late.create () in
      let events = Events.create () in
      let gate =
        Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~redact_text:Fun.id ~registry ~late_approvals:late
          ~publish:(Events.publish events)
          ~clock ~base_path:workspace ~keeper_name:keeper ~timeout_sec:(fun () -> Some 0.05)
      in
      f ~clock ~late ~events ~gate)

(* The durability harness (design D2): a store bound to a journal in a
   fresh temp directory, so a test can drop the store and re-bind a new one
   the way a restart does. [bind] is the boot path: synchronous restore
   from the journal before anything consults the store. *)
let with_journal (f :
    clock:'a -> journal:'b -> make:(unit -> Late.t) ->
    remove:(unit -> unit) -> base_path:string -> unit) =
  Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let dir =
        Filename.concat
          (Filename.get_temp_dir_name ())
          (Printf.sprintf "masc-late-approval-%d" (Unix.getpid ()))
      in
      if Sys.file_exists dir then
        Array.iter
          (fun name -> Sys.remove (Filename.concat dir name))
          (Sys.readdir dir)
      else Unix.mkdir dir 0o755;
      let journal = Masc.Keeper_gate_path.late_approval_log ~base_path:dir in
      let remove () =
        (* The log path nests under <dir>/.masc/gate/, so the cleanup
           removes whatever accumulated there recursively, not only the
           top level. *)
        if Sys.file_exists dir then Fs_compat.remove_tree dir
      in
      Fun.protect
        (fun () ->
          let make () =
            let store = Late.create () in
            Late.bind_to_journal ~base_path:dir store;
            store
          in
          f ~clock ~journal ~make ~remove ~base_path:dir)
        ~finally:remove)

(* Drain what the stream holds without blocking on an empty one. *)
let rec drain events acc =
  match Events.take_nonblocking events with
  | None -> List.rev acc
  | Some event -> drain events (event :: acc)

let event_labels events =
  let requested = Hashtbl.create 4 in
  drain events []
  |> List.filter_map (function
       | Events.Tool_approval_requested { tool_call_id; approval_id; question; because; _ } ->
           check bool "the gate publishes an approval identity" true (approval_id <> "");
           Hashtbl.replace requested tool_call_id approval_id;
           Some
             (Printf.sprintf "requested(%s,%s,%s)" tool_call_id question because)
       | Events.Tool_approval_settled { tool_call_id; approval_id; outcome } ->
           check (option string) "the answer names the published approval"
             (Some approval_id) (Hashtbl.find_opt requested tool_call_id);
           Some
             (Printf.sprintf
                "settled(%s,%s)"
                tool_call_id
                (Events.approval_settlement_to_string outcome))
       | _ -> None)

let edit_input file = `Assoc [ "file_path", `String file ]

(* A gated call nobody answers: the wait times out, the turn is over, and the
   ask's description is what a late answer will be attributed to. *)
let time_out gate ~events ~tool_call_id ~tool_name ~input =
  let answer = gate.Gate.tool_approval (request ~tool_call_id ~tool_name ~input) in
  check approval "the ask times out" Agent_core.Hooks.Timed_out answer;
  let published = drain events [] in
  let requested = List.filter_map (function
    | Events.Tool_approval_requested { tool_call_id = id; approval_id; _ }
      when id = tool_call_id -> Some approval_id
    | _ -> None) published in
  match requested with
  | [approval_id] ->
      check bool "the timed-out gate published its identity" true (approval_id <> "");
      let settled = List.filter_map (function
        | Events.Tool_approval_settled { tool_call_id = id; approval_id; outcome }
          when id = tool_call_id ->
          Some (approval_id, Events.approval_settlement_to_string outcome)
        | _ -> None) published in
      check (list (pair string string)) "timeout closes the same published approval"
        [approval_id, "timed_out"] settled;
      approval_id
  | _ -> fail "expected one published approval for the actual gate timeout"

(* ── remembering a late answer ────────────────────────────────────── *)

let test_an_answer_after_the_timeout_is_remembered () =
  with_gate (fun ~clock:_ ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:(edit_input "lib/a.ml") in
      (* What handle_keeper_tool_approval does when settle says the wait is
         gone. *)
      check remember_outcome
        "the late answer descends from an ask that really timed out here"
        (Late.Remembered { tool_name = "Edit" })
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ()))

let test_an_answer_that_names_no_ask_is_dropped () =
  with_gate (fun ~clock:_ ~late ~events:_ ~gate:_ ->
      let approval_id = Random_id.uuid_v7 () in
      check remember_outcome
        "an answer that cannot be attributed to an ask is not kept"
        Late.No_matching_ask
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-never-held" ~actor:"mode-operator"
           Registry.Approve ()))

let with_slack_owner f =
  let module F = Masc_test_rbac_fixture in
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  F.with_fixture ~operator_keepers:[keeper; "keeper.two"] @@ fun owner ->
  let team = "T0TEAM" and user = "U0OWNER" and app_id = "A0KEEPER" in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "U0BOT"; bot_app_id = app_id; team_id = team
    ; bot_name = None; team_name = None }
  in
  Slack_apps.upsert_keeper_app ~keeper_name:keeper (Slack_apps.Starting { bot_token = "xoxb-fixture" });
  ignore (Result.get_ok (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some app_id)));
  ignore (F.register_slack_owner owner ~keeper ~owner:owner.admin_user_id ~team ~user ~app_id);
  let registration = Authz_record.Hash.to_hex (F.slack_owner_link owner ~keeper) in
  f ~bot ~registration ~reviewer:(Outside_text_laws.Slack_account (Some team, user))

let test_unverified_late_review_cannot_claim_the_question () =
  with_journal @@ fun ~clock:_ ~journal ~make ~remove:_ ~base_path ->
  with_slack_owner @@ fun ~bot ~registration ~reviewer ->
  let guest = String.make 64 'c' and scope = `String "external task" in
  let tool_name = "Edit" and args = edit_input "lib/a.ml" in
  let approval_id = "late-guest" and tool_call_id = "physical" in
  Late.note_timed_out (make ()) ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
    ~tool_name ~args ~scope ~slack_registration:guest ~slack_owner_registration:registration ();
  let after_restart = make () and claims = ref 0 in
  let claim () = incr claims; true in
  let answer ?reviewer decision =
    Late.remember_late after_restart ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
      ~claim ?reviewer ~actor:"authenticated" decision ()
  in
  let before = In_channel.with_open_bin journal In_channel.input_all in
  check bool "the owner's registration stays private" false
    (String_util.contains_substring before registration);
  check bool "the guest's registration stays private" false
    (String_util.contains_substring before guest);
  check remember_outcome "an actor label is not a reviewer" Late.Reviewer_unauthorized
    (answer Registry.Deny);
  let other = Outside_text_laws.Slack_account (Some bot.team_id, "UOTHER") in
  List.iter (fun decision ->
    check remember_outcome "another reviewer cannot consume a late answer"
      Late.Reviewer_unauthorized (answer ~reviewer:other decision))
    [ Registry.Approve; Registry.Deny ];
  Slack_apps.upsert_keeper_app ~keeper_name:keeper
    (Slack_apps.Starting { bot_token = "xoxb-fixture" });
  check remember_outcome "verification holds the same question" Late.Review_pending
    (answer ~reviewer Registry.Approve);
  check int "no claim before authority" 0 !claims;
  check string "no early journal mutation" before
    (In_channel.with_open_bin journal In_channel.input_all);
  ignore (Result.get_ok
    (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some bot.bot_app_id)));
  check remember_outcome "the original reviewer still owns the decision"
    (Late.Remembered { tool_name }) (answer ~reviewer Registry.Deny);
  check remember_outcome "the same question cannot be claimed again" Late.No_matching_ask
    (answer ~reviewer Registry.Approve);
  check int "one physical claim" 1 !claims;
  let retry = make () in
  let take slack_registration =
    Late.take_reviewed retry ~base_path ~keeper_name:keeper ~tool_name ~args
      ~scope ~slack_registration ()
  in
  check bool "the owner cannot consume the guest's retry" true (take registration = None);
  check bool "only the original retry receives the owner's answer" true
    (take guest = Some (Registry.Deny, Some reviewer));
  check bool "the decision is spent" true (take guest = None)
;;

let test_late_claim_rechecks_the_same_ask () =
  with_journal @@ fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path ->
  let store = make () and args = edit_input "lib/b.ml" and tool_name = "Edit" in
  let approval_id = "late-race" and tool_call_id = "held" in
  Late.note_timed_out store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
    ~tool_name ~args ();
  let answer ~claim decision =
    Late.remember_late store ~claim ~base_path ~keeper_name:keeper ~tool_call_id
      ~approval_id ~actor:"operator" decision ()
  in
  let race () =
    check remember_outcome "the competing reviewer wins" (Late.Remembered { tool_name })
      (answer ~claim:(fun () -> true) Registry.Deny);
    true
  in
  check remember_outcome "a displaced answer cannot erase the winner" Late.No_matching_ask
    (answer ~claim:race Registry.Approve);
  check bool "only the winner is restored" true
    (Late.take (make ()) ~base_path ~keeper_name:keeper ~tool_name ~args () = Some Registry.Deny)
;;

let test_a_superseded_wait_cannot_be_answered_during_claim () =
  with_journal @@ fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path ->
  let store = make () and tool_name = "Edit" in
  let tool_call_id = "same-call" and approval_id = "same-question" in
  let first = edit_input "lib/a.ml" and second = edit_input "lib/b.ml" in
  let note args =
    Late.note_timed_out store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
      ~tool_name ~args ()
  in
  let answer store claim decision =
    Late.remember_late store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
      ~claim ~actor:"operator" decision ()
  in
  note first;
  check remember_outcome "the old wait is no longer current" Late.No_matching_ask
    (answer store (fun () -> note second; true) Registry.Approve);
  check remember_outcome "the replacement survives restart" (Late.Remembered { tool_name })
    (answer (make ()) (fun () -> true) Registry.Deny);
  let take args =
    Late.take (make ()) ~base_path ~keeper_name:keeper ~tool_name ~args ()
  in
  check bool "nothing was approved" true (take first = None);
  check bool "only the new wait was answered" true (take second = Some Registry.Deny)
;;

let test_restored_slack_answers_must_close_their_question () =
  with_journal @@ fun ~clock:_ ~journal ~make ~remove:_ ~base_path ->
  with_slack_owner @@ fun ~bot:_ ~registration ~reviewer ->
  let store = make () and tool_name = "Edit" and args = edit_input "lib/a.ml" in
  let tool_call_id = "call" and approval_id = Random_id.uuid_v7 () in
  let scope = `String "conversation" in
  let take store =
    Late.take_reviewed store ~base_path ~keeper_name:keeper ~tool_name ~args ~scope
      ~slack_registration:registration ()
  in
  Late.note_timed_out store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
    ~tool_name ~args ~scope ~slack_registration:registration ~slack_owner_registration:registration ();
  check remember_outcome "an authorized late answer" (Late.Remembered { tool_name })
    (Late.remember_late store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
       ~reviewer ~actor:"operator" Registry.Approve ());
  check bool "original approval is delivered once" true
    (take (make ()) = Some (Registry.Approve, Some reviewer));
  let read () = In_channel.with_open_bin journal In_channel.input_all in
  let rows =
    read () |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
    |> List.map (fun line -> Yojson.Safe.from_string line)
  in
  let note, fields, consume, spent =
    match rows with
    | note :: `Assoc fields :: (consume :: _ as spent) -> note, fields, consume, spent
    | _ -> fail "the store did not record a timed-out question, answer and consume"
  in
  let answer = `Assoc fields in
  let replace k value = `Assoc ((k, `String value) :: List.remove_assoc k fields) in
  let write rows =
    Out_channel.with_open_bin journal (fun out ->
      List.iter (fun row -> output_string out (Yojson.Safe.to_string row ^ "\n")) rows)
  in
  let exercise label rows =
    write rows;
    let bytes = read () in
    let recovered = make () in
    check bool (label ^ " is a damaged current-schema journal") true
      (match Late.journal_error recovered with
       | Some (Late.Corrupt_journal _) -> true
       | Some (Late.Journal_unavailable _) | None -> false);
    check remember_outcome "the unusable history cannot accept a new answer"
      Late.No_matching_ask
      (Late.remember_late recovered ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
         ~reviewer ~actor:"operator" Registry.Approve ());
    check bool "no remembered action" true (take recovered = None);
    check bool "the failure is visible to the operator" true
      (Result.is_error (Late.uncertain_attempts recovered ~base_path));
    check string "restore and retry preserve the evidence" bytes (read ())
  in
  exercise "answer without the timeout" [ answer ];
  exercise "answer before the timeout" [ answer; note ];
  let without_window = List.remove_assoc "window_sec" (Yojson.Safe.Util.to_assoc note) in
  exercise "an unanswered question needs its recorded duration" [ `Assoc without_window ];
  exercise "a reply cannot supply the missing lifetime" [ `Assoc without_window; answer ];
  let with_schema schema fields =
    `Assoc (("schema", `String schema) :: List.remove_assoc "schema" fields)
  in
  exercise "a receipt with the permission tag cannot authorize a retry"
    [ note; answer; with_schema "masc.late_approval.v4" (Yojson.Safe.Util.to_assoc consume) ];
  (* Retired permissions cannot stand in for either half of a current
     decision, even if every field other than the format matches. *)
  let prior_question = with_schema "masc.late_approval.v3" without_window
  and prior_answer = with_schema "masc.late_approval.v3" fields in
  List.iter (fun permissions ->
    write permissions;
    let original = read () in
    let restored = make () in
    check bool "a previous permission cannot fence the workspace" true
      (Late.journal_error restored = None);
    check int "the omitted rows are reported" (List.length permissions)
      (Late.journal_skipped restored);
    check remember_outcome "a previous question cannot accept an answer" Late.No_matching_ask
      (Late.remember_late restored ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
         ~reviewer ~actor:"operator" Registry.Approve ());
    check bool "no retry without the recorded lifetime" true (take restored = None);
    check string "the original rows remain" original (read ()))
    [ [prior_question]; [prior_answer]; [prior_question; prior_answer] ];
  exercise "an earlier question cannot establish the lifetime of a current answer"
    [ prior_question; answer ];
  write [note; prior_answer];
  let current = make () in
  check bool "an earlier answer grants no retry" true (take current = None);
  check remember_outcome "the current question is still open" (Late.Remembered { tool_name })
    (Late.remember_late current ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
       ~reviewer ~actor:"operator" Registry.Approve ());
  check bool "only the new answer survives restart and grants one retry" true
    (take (make ()) = Some (Registry.Approve, Some reviewer) && take (make ()) = None);
  write [prior_question; prior_answer; consume];
  let restored = make () in
  let consume_id = Yojson.Safe.Util.(consume |> member "consume_id" |> to_string) in
  check bool "the uncertain execution cannot grant a retry" true (take restored = None);
  check (list string) "the execution remains visible after retiring the approval"
    [consume_id]
    (Late.uncertain_attempts restored ~base_path |> Result.get_ok
     |> List.map (fun (attempt : Late.uncertain_attempt) -> attempt.consume_id));
  check bool "an operator can acknowledge the exact execution" true
    (Late.ack_uncertain restored ~base_path ~keeper_name:keeper ~consume_id () = Late.Acked);
  check bool "the acknowledgement survives restart" true
    (Late.uncertain_attempts (make ()) ~base_path = Ok []);
  write ([prior_question; prior_answer] @ spent @ [note; answer]);
  let mixed = make () in
  check bool "delivered receipts stay closed" true (Late.uncertain_attempts mixed ~base_path = Ok []);
  check bool "the new approval still belongs to this reviewer" true
    (take mixed = Some (Registry.Approve, Some reviewer) && take (make ()) = None);
  let invalid_window value =
    exercise "invalid window cannot authorize a retry"
      [ `Assoc (("window_sec", value) :: without_window); answer ]
  in
  List.iter invalid_window [`Float (-1.); `Int 0; `String "1"; `Null];
  let change_time offset =
    let at = Yojson.Safe.Util.to_number (List.assoc "at" fields) in
    let noted = Yojson.Safe.Util.to_assoc note in
    `Assoc (("at", `Float (at +. offset)) :: List.remove_assoc "at" noted)
  in
  let check_interval label shifted =
    let set field value row =
      `Assoc ((field, `String value) :: List.remove_assoc field (Yojson.Safe.Util.to_assoc row))
    in
    let pair id =
      List.map (set "approval_id" id) [note; answer]
    in
    (* One consume lost its delivery. A second answer still stands for the
       same retry key. A different tool has its own pending approval. *)
    write (pair "spent" @ [consume; `Assoc ["schema", `String "masc.late_approval.v2"]]
           @ pair "superseded" @ List.map (set "tool" "Read") (pair "unrelated")
           @ [shifted; answer]);
    let before = read () in
    let since_seq = (Log.Ring.bounds ()).total - 1 in
    let restored = make () in
    check bool (label ^ " leaves the journal usable") true (Late.journal_error restored = None);
    let reported =
      Log.Ring.recent ~since_seq ()
      |> List.filter_map (fun (entry : Log.Ring.entry) ->
        match entry.details with
        | `Assoc ["late_approval_journal_line", `Int n] when n > 0 ->
          List.nth_opt (String.split_on_char '\n' before) (n - 1)
          |> Option.map (fun line -> Yojson.Safe.from_string line)
        | _ -> None)
    in
    check bool "the warning locates the exact answer among unrelated and skipped rows" true
      (reported = [answer]);
    check bool "neither the old nor the untimely answer applies" true (take restored = None);
    check remember_outcome "the question remains closed" Late.No_matching_ask
      (Late.remember_late restored ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
         ~reviewer ~actor:"operator" Registry.Approve ());
    check string "the original history is preserved" before (read ());
    check bool "an independent question can still authorize one retry" true
      (Late.take_reviewed restored ~base_path ~keeper_name:keeper ~tool_name:"Read" ~args ~scope
         ~slack_registration:registration () = Some (Registry.Approve, Some reviewer));
    let again = make () in
    check bool "still superseded on a second restore" true (take again = None);
    check int "the uncertain attempt is still visible" 1 (Late.journal_uncertain again)
  in
  check_interval "answer predating its question" (change_time 1.);
  check_interval "new answer to an expired question"
    (change_time (-. Late.configured_window_sec () -. 1.));
  exercise "answer after consumption" ([ note; answer ] @ spent @ [ answer ]);
  exercise "Slack answer without a reviewer" [ note; `Assoc (List.remove_assoc "reviewer" fields) ];
  List.iter (fun (key, value) -> exercise key [ note; replace key value ])
    [ "base_path", "/other"; "keeper", "desk"; "tool_call_id", "other-call"
    ; "approval_id", "other-ask"; "scope", "plain"; "tool", "Read"
    ; "fingerprint", "another-input" ]
;;

let test_slack_answer_requires_the_original_registration_after_restart () =
  with_journal @@ fun ~clock ~journal ~make ~remove:_ ~base_path ->
  let events = Events.create () and input = edit_input "lib/a.ml" in
  with_slack_owner @@ fun ~bot:_ ~registration:original ~reviewer ->
  let replacement = String.make 64 'b' in
  let gate store origin =
    Gate.create ~occurrence_for:(Fun.const None) ~origin ~registry:(Registry.create ()) ~late_approvals:store
      ~redact_text:Fun.id ~publish:(Events.publish events)
      ~clock ~base_path ~keeper_name:keeper ~timeout_sec:(fun () -> Some 0.01)
  in
  let slack registration = Gate.Slack { registration; authorize = (fun () -> true) } in
  let first = make () in
  let approval_id = time_out (gate first (slack (Some original)))
      ~events ~tool_call_id:"old" ~tool_name:"Edit" ~input in
  check remember_outcome "remember the late Slack click"
    (Late.Remembered { tool_name = "Edit" })
    (Late.remember_late first ~base_path ~keeper_name:keeper ~tool_call_id:"old"
       ~approval_id ~reviewer ~actor:"slack:U0OWNER" Registry.Approve ());
  check bool "the journal carries no raw registration" false
    (String_util.contains_substring (In_channel.with_open_bin journal In_channel.input_all) original);
  let restored = make () in
  let retry id origin =
    (gate restored origin).tool_approval (request ~tool_call_id:id ~tool_name:"Edit" ~input)
  in
  let ordinary_id =
    time_out (gate restored Gate.Non_slack) ~events ~tool_call_id:"ordinary"
      ~tool_name:"Edit" ~input
  in
  check remember_outcome "an ordinary approval remains independent"
    (Late.Remembered {tool_name = "Edit"})
    (Late.remember_late restored ~base_path ~keeper_name:keeper ~tool_call_id:"ordinary"
       ~approval_id:ordinary_id ~actor:"mode-operator" Registry.Deny ());
  check approval "another registration asks for itself" Agent_core.Hooks.Timed_out
    (retry "other" (slack (Some replacement)));
  check approval "a legacy Slack source cannot claim the answer" Agent_core.Hooks.Denied
    (retry "legacy" (slack None));
  check approval "revocation blocks the original registration" Agent_core.Hooks.Denied
    (retry "revoked" (Gate.Slack {registration = Some original; authorize = (fun () -> false)}));
  check approval "only the original authorized call spends the answer" Agent_core.Hooks.Approved
    (retry "authorized" (slack (Some original)));
  check approval "the ordinary call still receives its own answer" Agent_core.Hooks.Denied
    (retry "independent" Gate.Non_slack);
  check bool "the spent decision cannot be restored" true
    (Late.take (make ()) ~base_path ~keeper_name:keeper ~tool_name:"Edit"
       ~args:input ~slack_registration:original () = None)

let test_v4_structured_scope_and_slack_owner_contract () =
  (* Scope isolation rides the structured v4 [scope] field rather than free-form
     actor prefixes, and v4 [note_timed_out] rows enforce mandatory paired
     [slack_owner_fingerprint] presence by scope. *)
  with_journal @@ fun ~clock:_ ~journal ~make ~remove:_ ~base_path ->
  with_slack_owner @@ fun ~bot:_ ~registration ~reviewer ->
  let first = make () and tool_name = "Edit" and args = edit_input "lib/a.ml" in
  let approval_id = "structured-slack" and tool_call_id = "old" in
  Late.note_timed_out first ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
    ~tool_name ~args ~slack_registration:registration
    ~slack_owner_registration:registration ();
  check remember_outcome "Slack ask remembered with registered reviewer"
    (Late.Remembered { tool_name })
    (Late.remember_late first ~base_path ~keeper_name:keeper ~tool_call_id
       ~approval_id ~reviewer ~actor:"operator-without-slack-prefix" Registry.Approve ());
  let restored = make () in
  check bool "ordinary call cannot consume a Slack-scoped answer even with non-slack actor"
    true
    (Late.take restored ~base_path ~keeper_name:keeper ~tool_name ~args () = None);
  check bool "matching Slack scope consumes the answer"
    true
    (Late.take restored ~base_path ~keeper_name:keeper ~tool_name ~args
       ~slack_registration:registration () = Some Registry.Approve);
  (* Corrupt v4 rows: Slack ask missing slack_owner_fingerprint, plain ask with
     unexpected slack_owner_fingerprint, and unknown scope must each fence restore. *)
  List.iter
    (fun (label, row) ->
       Out_channel.with_open_bin journal (fun out ->
         output_string out (Yojson.Safe.to_string row ^ "\n"));
       let fenced = make () in
       check bool (label ^ " fences restore as Corrupt_journal") true
         (match Late.journal_error fenced with
          | Some (Late.Corrupt_journal _) -> true
          | Some (Late.Journal_unavailable _) | None -> false))
    [ ( "v4 slack note_timed_out missing slack_owner_fingerprint"
      , `Assoc
          [ "schema", `String "masc.late_approval.v4"
          ; "op", `String "note_timed_out"
          ; "base_path", `String workspace
          ; "keeper", `String keeper
          ; "tool_call_id", `String "c1"
          ; "approval_id", `String "a1"
          ; "window_sec", `Float 1.
          ; "tool", `String "Edit"
          ; "scope", `String "slack"
          ; "fingerprint", `String "abcd"
          ; "at", `Float (Unix.gettimeofday ())
          ] )
    ; ( "v4 plain note_timed_out with unexpected slack_owner_fingerprint"
      , `Assoc
          [ "schema", `String "masc.late_approval.v4"
          ; "op", `String "note_timed_out"
          ; "base_path", `String workspace
          ; "keeper", `String keeper
          ; "tool_call_id", `String "c2"
          ; "approval_id", `String "a2"
          ; "window_sec", `Float 1.
          ; "tool", `String "Edit"
          ; "scope", `String "plain"
          ; "fingerprint", `String "abcd"
          ; "slack_owner_fingerprint", `String "owner-digest"
          ; "at", `Float (Unix.gettimeofday ())
          ] )
    ; ( "v3 row with unknown scope"
      , `Assoc
          [ "schema", `String "masc.late_approval.v3"
          ; "op", `String "consume"
          ; "consume_id", `String "c3"
          ; "base_path", `String workspace
          ; "keeper", `String keeper
          ; "tool", `String "Edit"
          ; "scope", `String "bogus_scope"
          ; "fingerprint", `String "abcd"
          ; "at", `Float (Unix.gettimeofday ())
          ] )
    ]

let test_spent_decision ~phase ~answer () =
  with_journal @@ fun ~clock ~journal:_ ~make ~remove:_ ~base_path ->
  with_slack_owner @@ fun ~bot:_ ~registration ~reviewer ->
  let module A = Masc.External_activity in
  let late = make () and registry = Registry.create () and events = Events.create () in
  let approval_id = Random_id.uuid_v7 () and tool_name = "Edit" in
  let args = edit_input "lib/a.ml" in
  Late.note_timed_out late ~base_path ~keeper_name:keeper ~tool_call_id:"old"
    ~approval_id ~tool_name ~args ~slack_registration:registration
    ~slack_owner_registration:registration ();
  check remember_outcome "remember the original answer" (Late.Remembered { tool_name })
    (Late.remember_late late ~base_path ~keeper_name:keeper ~tool_call_id:"old"
       ~approval_id ~reviewer ~actor:"slack:U0OWNER" answer ());
  (* Invalidate exactly after durable consumption, regardless of how many
     permission checks the gate performs before it. *)
  let before = Late.journal_stats late in
  check bool "the decision is journaled" true (Option.is_some before);
  let waiting, wake = Eio.Promise.create () in
  let authorize () =
    if Late.journal_stats late = before then true
    else begin
      (match phase with
       | `Cancel | `Timeout ->
         Slack_apps.upsert_keeper_app ~keeper_name:keeper
           (Slack_apps.Starting { bot_token = "xoxb-fixture" });
         if not (Eio.Promise.is_resolved waiting) then Eio.Promise.resolve wake ()
       | `Changed -> ());
      false
    end
  in
  let origin = Gate.Slack { registration = Some registration; authorize } in
  let gate = Gate.create ~occurrence_for:(Fun.const None) ~origin ~registry ~late_approvals:late ~redact_text:Fun.id
      ~publish:(Events.publish events) ~clock ~base_path ~keeper_name:keeper
      ~timeout_sec:(fun () -> Some 0.05) in
  let run () = gate.tool_approval (request ~tool_call_id:"retry" ~tool_name ~input:args) in
  (match phase with
   | `Changed -> check approval "changed authority" Agent_core.Hooks.Denied (run ())
   | `Timeout -> check approval "verification timed out" Agent_core.Hooks.Timed_out (run ())
   | `Cancel ->
     let cancelled = ref false in
     Eio.Fiber.first
       (fun () ->
         match run () with
         | _ -> fail "expected cancellation during verification"
         | exception (Eio.Cancel.Cancelled _ as exn) ->
           cancelled := true;
           raise exn)
       (fun () -> Eio.Promise.await waiting);
     check bool "the gate propagated cancellation" true !cancelled);
  check (list string) "no question or unmatched settlement on the live stream" []
    (event_labels events);
  check int "no pending card" 0 (List.length (Registry.pending registry));
  check bool "a restart cannot reissue the spent approval" true
    (Late.take (make ()) ~base_path ~keeper_name:keeper ~tool_name ~args
       ~slack_registration:registration () = None);
  let open Yojson.Safe.Util in
  let history name =
    let readers = [Option.get (A.keeper name)] in
    Result.get_ok (A.settlements ~base_path ~readers ~before:None)
    |> member "entries" |> to_list
  in
  check int "another Keeper sees no decisions" 0 (List.length (history "keeper.two"));
  let rows = history keeper in
  check (list string) "the owner can see why the retry stopped" ["remembered_withheld"]
    (List.map (fun row -> row |> member "outcome" |> to_string) rows);
  check bool "the retry has its own identity" true
    (List.for_all (fun row -> row |> member "approval_id" |> to_string <> approval_id) rows)

let test_slack_permission_changes_during_approval () =
  let module A = Masc.External_activity in
  let tool_name = "Edit" and input = edit_input "lib/a.ml" in
  let run source change =
    with_journal @@ fun ~clock ~journal:_ ~make ~remove:_ ~base_path ->
    with_slack_owner @@ fun ~bot:_ ~registration ~reviewer ->
    let allowed = ref true and registry = Registry.create () and late = make () in
    let checking, wake = Eio.Promise.create () in
    let authorize () =
      if !allowed then true
      else if change = `Fail then raise Exit
      else if change = `Cancel then begin
        Eio.Promise.resolve wake ();
        Eio.Fiber.await_cancel ()
      end
      else false
    in
    let origin = Gate.Slack {registration = Some registration; authorize} in
    if source = Events.Stored_answer then begin
      let approval_id = Random_id.uuid_v7 () in
      Late.note_timed_out late ~base_path ~keeper_name:keeper
        ~tool_call_id:"old" ~approval_id ~tool_name ~args:input
        ~slack_registration:registration ~slack_owner_registration:registration ();
      check remember_outcome "the owner records the original decision"
        (Late.Remembered {tool_name})
        (Late.remember_late late ~base_path ~keeper_name:keeper
          ~tool_call_id:"old" ~approval_id ~reviewer ~actor:"slack:U0OWNER" Registry.Approve ())
    end;
    let opened = ref None and seen = ref [] in
    let publish = function
      | Events.Tool_approval_requested { approval_id; tool_call_id; _ } ->
        opened := Some approval_id;
        if source = Events.Live_answer then
          check bool "the live waiter was settled" true
            (Registry.settle registry ~base_path ~keeper_name:keeper
              ~reviewer ~tool_call_id ~approval_id Registry.Approve);
        if change = `Before then allowed := false
      | Events.Tool_approval_settled { approval_id; outcome; _ } ->
        seen := (approval_id, outcome) :: !seen;
        if outcome = Events.approved source then begin
          allowed := false;
          if change = `Timeout then
            Slack_apps.upsert_keeper_app ~keeper_name:keeper
              (Slack_apps.Starting { bot_token = "xoxb-fixture" })
        end
      | _ -> ()
    in
    let gate = Gate.create ~occurrence_for:(Fun.const None) ~origin ~registry ~late_approvals:late ~redact_text:Fun.id ~publish
        ~clock ~base_path ~keeper_name:keeper ~timeout_sec:(fun () -> Some 0.05) in
    let call () = gate.tool_approval (request ~tool_call_id:"retry" ~tool_name ~input) in
    let reason =
      match change with
      | `Timeout ->
        check approval "the permission check expired" Agent_core.Hooks.Timed_out (call ());
        Events.Recheck_timed_out
      | `Fail ->
        check_raises "verification failure propagates" Exit (fun () -> ignore (call ()));
        Events.Recheck_failed
      | `Cancel ->
        let cancelled = ref false in
        Eio.Fiber.first
          (fun () ->
            match call () with
            | _ -> fail "verification was not cancelled"
            | exception (Eio.Cancel.Cancelled _ as exn) -> cancelled := true; raise exn)
          (fun () -> Eio.Promise.await checking);
        check bool "cancellation propagates even after approval" true !cancelled;
        Events.Recheck_cancelled
      | `Before | `After ->
        check approval "a revoked approval cannot reach the tool" Agent_core.Hooks.Denied (call ());
        Events.Recheck_denied
    in
    let id = Option.get !opened and stop = Events.Stopped_after_approval (source, reason) in
    let prior = if change = `Before then [] else [id, Events.approved source] in
    check bool "stop refines only the same approval, without another question" true
      (!seen = (id, stop) :: prior && Registry.pending registry = []);
    check bool "the revoked decision is never reinserted" true
      (Late.take (make ()) ~base_path ~keeper_name:keeper ~tool_name
         ~args:input ~slack_registration:registration () = None);
    let open Yojson.Safe.Util in
    let readers = [Option.get (A.keeper keeper)] in
    let rows = Result.get_ok (A.settlements ~base_path ~readers ~before:None) |> member "entries" |> to_list in
    check (list (pair string string)) "history shows one stopped decision for this request"
      [id, Events.approval_settlement_to_string stop]
      (List.map (fun row -> row |> member "approval_id" |> to_string, row |> member "outcome" |> to_string) rows)
  in
  run Events.Stored_answer `Before;
  List.iter (fun source -> List.iter (run source) [`After; `Timeout; `Fail; `Cancel])
    [Events.Live_answer; Events.Stored_answer]

let test_an_ask_that_timed_out_long_ago_cannot_be_answered () =
  with_gate (fun ~clock:_ ~late ~events:_ ~gate:_ ->
      let approval_id = Random_id.uuid_v7 () in
      Late.note_timed_out late ~approval_id ~now:1000.0 ~base_path:workspace
        ~keeper_name:keeper ~tool_call_id:"call-old" ~tool_name:"Edit"
        ~args:(edit_input "lib/a.ml") ();
      check remember_outcome
        "an ask older than the operator's moment is reaped before it can be \
         answered"
        Late.No_matching_ask
        (Late.remember_late late ~approval_id ~now:(1000.0 +. Late.configured_window_sec () +. 1.0)
           ~base_path:workspace ~keeper_name:keeper ~tool_call_id:"call-old"
           ~actor:"mode-operator" Registry.Approve ()))

(* ── settling the retried call ────────────────────────────────────── *)

let test_the_identical_retried_call_is_settled_once () =
  with_gate (fun ~clock:_ ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:(edit_input "lib/a.ml") in
      ignore
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      ignore (drain events []);
      (* The retry carries a fresh call id; identity is the call itself. *)
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "the retry is settled by the remembered answer"
        Agent_core.Hooks.Approved retry;
      check (list string)
        "the stream shows the question was raised and settled from memory"
        [ "requested(call-2,Run it?,policy: needs an operator's eye)"
        ; "settled(call-2,remembered_approve)" ]
        (event_labels events);
      let again =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-3" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "one use consumes it; the next identical call asks again"
        Agent_core.Hooks.Timed_out again)

let test_a_remembered_denial_refuses_the_identical_retry () =
  with_gate (fun ~clock:_ ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:(edit_input "lib/a.ml") in
      ignore
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Deny ());
      ignore (drain events []);
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "a remembered refusal spares asking the same no twice"
        Agent_core.Hooks.Denied retry;
      check (list string) "the refusal is on the stream as remembered"
        [ "requested(call-2,Run it?,policy: needs an operator's eye)"
        ; "settled(call-2,remembered_deny)" ]
        (event_labels events))

let test_a_call_with_different_arguments_is_asked_about () =
  with_gate (fun ~clock:_ ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:(edit_input "lib/a.ml") in
      ignore
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      let other =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/b.ml"))
      in
      check approval
        "different arguments are a different call; the memory does not reach it"
        Agent_core.Hooks.Timed_out other)

let test_the_same_arguments_in_another_order_are_the_same_call () =
  (* The retried call's arguments are model-regenerated JSON, so identity
     rides the canonical fingerprint rather than byte equality. *)
  with_gate (fun ~clock:_ ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:
          (`Assoc
             [ "file_path", `String "lib/a.ml"; "old_string", `String "x" ]) in
      ignore
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:
               (`Assoc
                  [ "old_string", `String "x"; "file_path", `String "lib/a.ml" ]))
      in
      check approval "reordered keys are the same call"
        Agent_core.Hooks.Approved retry)

let test_a_remembered_answer_does_not_cross_keepers () =
  with_gate (fun ~clock ~late ~events ~gate ->
      let approval_id = time_out gate ~events ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~input:(edit_input "lib/a.ml") in
      ignore
        (Late.remember_late late ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      (* Same store, another keeper's gate: the identity carries the keeper
         name, so the identical call from somebody else is asked about. *)
      let other_gate =
        Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~redact_text:Fun.id ~registry:(Registry.create ()) ~late_approvals:late
          ~publish:(Events.publish (Events.create ()))
          ~clock ~base_path:workspace ~keeper_name:"keeper.two" ~timeout_sec:(fun () -> Some 0.05)
      in
      let answer =
        other_gate.Gate.tool_approval
          (request ~tool_call_id:"call-1" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "another keeper's identical call is not covered"
        Agent_core.Hooks.Timed_out answer;
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "the keeper the answer was given to still holds it"
        Agent_core.Hooks.Approved retry)

(* ── staleness ────────────────────────────────────────────────────── *)

let test_deadline_is_captured_at_timeout () =
  with_journal @@ fun ~clock:_ ~journal:_ ~make:_ ~remove:_ ~base_path ->
  let tool_name = "Edit" and args = edit_input "lib/a.ml" in
  let tool_call_id = "one-call" and approval_id = "one-question" in
  let configured = ref 0. in
  let recover now =
    let store = Late.create ~read_window_sec:(fun () -> !configured) () in
    Late.bind_to_journal ~base_path ~now store;
    check bool "window restored without a journal error" true (Late.journal_error store = None);
    store
  in
  let note store id =
    Late.note_timed_out store ~base_path ~keeper_name:keeper ~tool_call_id
      ~approval_id:id ~tool_name ~args ~now:10. ()
  and deadline store id =
    Late.pending_deadline store ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id:id
  and answer store now id =
    Late.remember_late store ~base_path ~keeper_name:keeper ~tool_call_id
      ~approval_id:id ~actor:"operator" Registry.Approve ~now ()
  and take store now =
    Late.take store ~base_path ~keeper_name:keeper ~tool_name ~args ~now ()
  in
  let store = recover 10. in
  note store "disabled";
  check remember_outcome "zero disables even an immediate answer" Late.No_matching_ask
    (answer store 10. "disabled");
  configured := 0.375;
  note store approval_id;
  configured := 60.;
  let closes_at = 10.375 in
  check (option (float 0.)) "a live prompt reads the original deadline" (Some closes_at)
    (deadline store approval_id);
  check (option (float 0.)) "a different call cannot borrow the deadline" None
    (Late.pending_deadline store ~base_path ~keeper_name:keeper ~tool_call_id:"other" ~approval_id);
  check remember_outcome "restart cannot revive a disabled wait" Late.No_matching_ask
    (answer (recover 10.) 10. "disabled");
  check remember_outcome "a longer override cannot revive an expired question" Late.No_matching_ask
    (answer (recover 10.) (Float.succ closes_at) approval_id);
  configured := 0.;
  let restarted = recover closes_at in
  check remember_outcome "the existing question keeps its interval" (Late.Remembered { tool_name })
    (answer restarted closes_at approval_id);
  check (option (float 0.)) "answer retires the prompt" None (deadline restarted approval_id);
  let last_retry = 10.75 in
  configured := 60.;
  let too_late = Float.succ last_retry in
  check bool "a longer override cannot revive a stored answer" true
    (take (recover too_late) too_late = None);
  check bool "retry interval uses the duration copied from the question" true
    (take (recover last_retry) last_retry = Some Registry.Approve);
  check bool "the retry is still single use" true (take (recover last_retry) last_retry = None)
;;

let test_each_lifetime_starts_when_its_record_is_made () =
  with_journal @@ fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path ->
  let tool_name = "Edit" and args = edit_input "lib/a.ml" in
  let tool_call_id = "call" and approval_id = "question" in
  let noted = 1. in
  let answered = noted +. Late.configured_window_sec () in
  let last_retry = answered +. Late.configured_window_sec () in
  let store = make () in
  Late.note_timed_out store ~now:noted ~base_path ~keeper_name:keeper
    ~tool_call_id ~approval_id ~tool_name ~args ();
  let claimed = ref false in
  let answer now =
    Late.remember_late store ~now ~base_path ~keeper_name:keeper ~tool_call_id ~approval_id
      ~actor:"operator" ~claim:(fun () -> claimed := true; true) Registry.Approve ()
  in
  check remember_outcome "an earlier click cannot claim the question" Late.No_matching_ask
    (answer (Float.pred noted));
  check bool "the button has not been retired" false !claimed;
  check remember_outcome "the last instant of the question is included" (Late.Remembered { tool_name })
    (answer answered);
  let recover now =
    let recovered = Late.create () in
    Late.bind_to_journal ~now ~base_path recovered;
    check bool "a timely answer is valid history" true (Late.journal_error recovered = None);
    recovered
  in
  let take store now =
    Late.take store ~now ~base_path ~keeper_name:keeper ~tool_name ~args ()
  in
  let early = Float.pred answered in
  let restarted = recover early in
  check bool "an earlier retry cannot spend the answer" true (take restarted early = None);
  let after = Float.succ last_retry in
  check bool "the next instant is too late after restart" true (take (recover after) after = None);
  check bool "the last instant can still consume the saved answer" true
    (take restarted last_retry = Some Registry.Approve);
  check bool "recovery cannot spend the same decision again" true
    (take (recover last_retry) last_retry = None)
;;

(* Age the question together with the answer. Backdating just the answer
   would now test a clock rollback instead of staleness at the retry. *)
let remembered_edit_at late now =
  let approval_id = Random_id.uuid_v7 () in
  let tool_call_id = "call-1" and tool_name = "Edit" in
  Late.note_timed_out late ~now ~approval_id ~base_path:workspace ~keeper_name:keeper
    ~tool_call_id ~tool_name ~args:(edit_input "lib/a.ml") ();
  check remember_outcome "the question was answered" (Late.Remembered { tool_name })
    (Late.remember_late late ~approval_id ~now ~base_path:workspace ~keeper_name:keeper
       ~tool_call_id ~actor:"mode-operator" Registry.Approve ())
;;

let test_a_fresh_remembered_answer_applies () =
  (* The settle-once test above is this with the store's own clock; here the
     remembered entry's age is pinned explicitly just under the bound. *)
  with_gate (fun ~clock ~late ~events:_ ~gate ->
      remembered_edit_at late (Eio.Time.now clock -. 1.0);
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "a second-old answer is still the operator's moment"
        Agent_core.Hooks.Approved retry)

let test_a_remembered_answer_past_its_moment_is_asked_about_again () =
  with_gate (fun ~clock ~late ~events ~gate ->
      (* The answer arrived, but longer ago than one operator moment spans:
         by the time the identical call returns it is a new occurrence, not
         the retry the operator answered. *)
      remembered_edit_at late (Eio.Time.now clock -. Late.configured_window_sec () -. 1.0);
      let retry =
        gate.Gate.tool_approval
          (request ~tool_call_id:"call-2" ~tool_name:"Edit"
             ~input:(edit_input "lib/a.ml"))
      in
      check approval "a stale memory is no memory; the call is asked about"
        Agent_core.Hooks.Timed_out retry;
      check (list string) "and the stream shows a fresh ask, not a memory"
        [ "requested(call-2,Run it?,policy: needs an operator's eye)"
        ; "settled(call-2,timed_out)" ]
        (event_labels events))

(* ── durability across a restart (design D2) ─────────────────────── *)

let test_a_remembered_answer_survives_a_restart_and_settles_the_retry () =
  with_journal (fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path:_ ->
      let approval_id = Random_id.uuid_v7 () in
      (* First life: the ask times out and the operator answers late; both
         rows are durable before the process "dies". *)
      let first = make () in
      Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~args:(edit_input "lib/a.ml") ();
      check remember_outcome
        "the late answer stands only when its journal row does"
        (Late.Remembered { tool_name = "Edit" })
        (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      (* Restart: a fresh store, nothing in memory, bound from the journal
         the way boot binds it. *)
      let second = make () in
      check bool "a fresh store holds no memory of its own"
        (Late.take second ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "other-file.ml") ()
        = None)
        true;
      (* The identical retry after the restart is settled by the restored
         answer, and only once. *)
      check bool "the restored answer settles the retried call"
        (Late.take second ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = Some Registry.Approve)
        true;
      let consumed =
        Late.take second ~base_path:workspace ~keeper_name:keeper
          ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
      in
      check bool "one use consumes it across the restart too"
        (consumed = None)
        true)

let test_a_workspace_cannot_consume_another_workspaces_answer () =
  with_journal (fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path:_ ->
      let approval_id = Random_id.uuid_v7 () in
      let first = make () in
      Late.note_timed_out first ~approval_id ~base_path:"/ws/a" ~keeper_name:keeper
        ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~args:(edit_input "lib/a.ml") ();
      check remember_outcome
        "the answer is attributed to the workspace that asked"
        (Late.Remembered { tool_name = "Edit" })
        (Late.remember_late first ~approval_id ~base_path:"/ws/a" ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator-a"
           Registry.Approve ());
      (* Same journal root, another workspace: the identity carries the
         workspace, so the identical call from there is asked about. *)
      let second = make () in
      check bool
        "another workspace's identical call is not covered by the answer"
        (Late.take second ~base_path:"/ws/b" ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = None)
        true;
      check bool "the asking workspace still holds it"
        (Late.take second ~base_path:"/ws/a" ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = Some Registry.Approve)
        true)

let test_a_consumed_answer_is_never_reoffered_after_a_restart () =
  with_journal (fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path:_ ->
      let approval_id = Random_id.uuid_v7 () in
      let first = make () in
      Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~args:(edit_input "lib/a.ml") ();
      ignore
        (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      (* The retry consumes it in the first life, deliver row included. *)
      check bool "the first life's retry is settled"
        (Late.take first ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = Some Registry.Approve)
        true;
      (* The restart replays the journal: the consume row already spent
         the answer, so the same decision is not handed out twice. *)
      let second = make () in
      check bool
        "a consumed answer is not reoffered after a restart"
        (Late.take second ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = None)
        true;
      check bool "a delivered consume leaves no uncertain window"
        (Late.journal_uncertain second = 0)
        true)

let test_a_consume_without_deliver_reads_as_uncertain () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
      let approval_id = Random_id.uuid_v7 () in
      let first = make () in
      Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"call-1" ~tool_name:"Edit"
        ~args:(edit_input "lib/a.ml") ();
      ignore
        (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
           ~tool_call_id:"call-1" ~actor:"mode-operator"
           Registry.Approve ());
      check bool "the first life's retry is settled"
        (Late.take first ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = Some Registry.Approve)
        true;
      (* Simulate the crash window by hand: the process died between the
         consume append and the deliver append, so the journal holds a
         consume row with no closing deliver row. The row carries the
         identity the ack will name (the same fingerprint [take] wrote in
         the first life). *)
      let oc = open_out_gen [ Open_append ] 0o644 journal in
      output_string oc
        (Yojson.Safe.to_string
           (`Assoc
             [ ("schema", `String "masc.late_approval.v3")
             ; ("consume_id", `String "fixture-interrupted-consume")
             ; ("op", `String "consume")
             ; ("base_path", `String workspace)
             ; ("keeper", `String keeper)
             ; ("tool", `String "Edit")
             ; ("scope", `String "plain")
             ; ( "fingerprint"
               , `String
                   (Masc.Keeper_approval_request_fingerprint.request_fingerprint
                      (edit_input "lib/a.ml")) )
             ; ("at", `Float (Unix.gettimeofday ()))
             ])
        ^ "\n");
      close_out oc;
      let second = make () in
      check bool "consume rows need no approval identity" true
        (Late.journal_error second = None);
      check bool
        "the consume whose deliver never landed is the uncertain count"
        (Late.journal_uncertain second = 1)
        true;
      (* The D4 ack: the operator has seen the outcome-unknown warning. The
         ack drops the count, stands in the journal across a restart, and
         never turns into a re-offered decision. *)
      check bool
        "an ack names an existing uncertain tail"
        (Late.ack_uncertain second ~base_path:workspace ~keeper_name:keeper ~consume_id:"fixture-interrupted-consume" ()
        = Late.Acked)
        true;
      check bool "the acked tail leaves the uncertain count"
        (Late.journal_uncertain second = 0)
        true;
      (* The restart replays the ack row: the tail stays acknowledged, and
         the ack never restores a remembered answer to re-authorize the
         call (an ack is not a rearm). *)
      let third = make () in
      check bool "an ack survives the restart"
        (Late.journal_uncertain third = 0)
        true;
      check bool
        "an ack never re-authorizes the call"
        (Late.take third ~base_path:workspace ~keeper_name:keeper
           ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ()
        = None)
        true;
      check bool
        "acking a tail that stands nowhere is refused"
        (Late.ack_uncertain third ~base_path:workspace ~keeper_name:keeper ~consume_id:"fixture-interrupted-consume" ()
        = Late.Not_uncertain)
        true)

let test_scoped_reviewer_survives_a_restart () =
  with_journal (fun ~clock:_ ~journal:_ ~make ~remove:_ ~base_path:_ ->
    let store = make () and approval_id = Random_id.uuid_v7 () in
    let scope = `String "session-a" and args = edit_input "lib/a.ml" in
    let reviewer = Outside_text_laws.Slack_account (Some "T1", "U1") in
    Late.note_timed_out store ~scope ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"call" ~tool_name:"Edit" ~args ();
    ignore (Late.remember_late store ~reviewer ~actor:"user" ~approval_id
      ~base_path:workspace ~keeper_name:keeper ~tool_call_id:"call" Registry.Approve ());
    let take ?scope store =
      Late.take_reviewed store ?scope ~base_path:workspace ~keeper_name:keeper
        ~tool_name:"Edit" ~args ()
    in
    let restored = make () in
    check bool "cannot become an ordinary grant" true (take restored = None);
    check bool "cannot apply to a changed session" true
      (take restored ~scope:(`String "session-b") = None);
    check bool "the reviewer survives" true
      (take restored ~scope = Some (Registry.Approve, Some reviewer));
    check bool "spent once across restarts" true (take (make ()) ~scope = None))

let test_later_delivery_preserves_earlier_attempt () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let store = make () in
    let args = edit_input "lib/a.ml" in
    let now = Unix.gettimeofday () -. Late.configured_window_sec () -. 100. in
    let consume call_id =
      let approval_id = Random_id.uuid_v7 () in
      Late.note_timed_out store ~approval_id ~now ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:call_id ~tool_name:"Edit" ~args ();
      ignore (Late.remember_late store ~approval_id ~now ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:call_id ~actor:"operator" Registry.Approve ());
      check bool "actual consume still returns decision" true
        (Late.take store ~now ~base_path:workspace ~keeper_name:keeper ~tool_name:"Edit" ~args () = Some Registry.Approve) in
    (* The interrupted-attempt shape is planted in the journal itself, the
       way the crash leaves it: a consume row whose closing deliver row
       never landed. The store keeps no test-only fail seam (the
       task-1665 review removed [For_testing.fail_next_deliver]); a real
       append failure would fence the store, so the file is the seam. *)
    let plant_consume_only_tail consume_id =
      let oc = open_out_gen [ Open_append ] 0o644 journal in
      output_string oc
        (Yojson.Safe.to_string
           (`Assoc
             [ ("schema", `String "masc.late_approval.v3")
             ; ("consume_id", `String consume_id)
             ; ("op", `String "consume")
             ; ("base_path", `String workspace)
             ; ("keeper", `String keeper)
             ; ("tool", `String "Edit")
             ; ("scope", `String "plain")
             ; ( "fingerprint"
               , `String
                   (Masc.Keeper_approval_request_fingerprint.request_fingerprint
                      args) )
             ; ("at", `Float now)
             ])
        ^ "\n");
      close_out oc
    in
    consume "first";
    plant_consume_only_tail "fixture-interrupted-first";
    let first = "fixture-interrupted-first" in
    consume "second";
    let restarted = make () in
    let restored = Result.get_ok (Late.uncertain_attempts restarted ~base_path:workspace) in
    check int "later success leaves only the interrupted first tail" 1 (List.length restored);
    check string "same first attempt remains" first (List.hd restored).consume_id;
    consume "third";
    plant_consume_only_tail "fixture-interrupted-third";
    let restarted = make () in
    check int "both failed attempts remain" 2 (Late.journal_uncertain restarted);
    check bool "wrong workspace cannot ack attempt" true
      (Late.ack_uncertain restarted ~base_path:"/other" ~keeper_name:keeper
        ~consume_id:first () = Late.Not_uncertain);
    check bool "ack exactly first attempt" true
      (Late.ack_uncertain restarted ~base_path:workspace ~keeper_name:keeper
        ~consume_id:first () = Late.Acked);
    check int "ack leaves other attempt" 1 (Late.journal_uncertain restarted);
    let final = make () in
    check int "exact ack survives restart" 1 (Late.journal_uncertain final);
    check bool "ack never reauthorizes" true
      (Late.take final ~base_path:workspace ~keeper_name:keeper ~tool_name:"Edit" ~args () = None))

let test_malformed_consume_cannot_restore_approval () =
  List.iter (fun missing ->
    with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
      let approval_id = Random_id.uuid_v7 () in
      let first = make () in
      let args = edit_input "lib/a.ml" in
      Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"malformed" ~tool_name:"Edit" ~args ();
      ignore (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"malformed" ~actor:"operator" Registry.Approve ());
      let fields =
        [ "schema", `String "masc.late_approval.v3"; "op", `String "consume";
          "consume_id", `String "malformed-consume";
          "base_path", `String workspace; "keeper", `String keeper;
          "tool", `String "Edit"; "scope", `String "plain";
          "fingerprint", `String (Masc.Keeper_approval_request_fingerprint.request_fingerprint args);
          "at", `Float (Unix.gettimeofday ()) ]
        |> List.filter (fun (name, _) -> name <> missing)
      in
      let out = open_out_gen [Open_append] 0o600 journal in
      output_string out (Yojson.Safe.to_string (`Assoc fields) ^ "\n");
      close_out out;
      let second = make () in
      check bool ("missing " ^ missing ^ " is corrupt") true
        (match Late.journal_error second with Some (Late.Corrupt_journal _) -> true | _ -> false);
      check bool "earlier remembered answer cannot be resurrected" true
        (Late.take second ~base_path:workspace ~keeper_name:keeper ~tool_name:"Edit" ~args () = None);
      check bool "operator listing fails explicitly" true
        (Result.is_error (Late.uncertain_attempts second ~base_path:workspace))))
    ["base_path"; "keeper"; "tool"; "scope"; "fingerprint"; "at"]

let test_pre_id_schema_rows_are_skipped_not_fatal () =
  (* A row from before the schema tag existed names no current identity, so it
     cannot settle or fence anything: restore skips it, reports it, and the
     store keeps working. *)
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let approval_id = Random_id.uuid_v7 () in
    Fs_compat.mkdir_p (Filename.dirname journal);
    Out_channel.with_open_bin journal (fun out ->
      output_string out "{\"op\":\"consume\",\"at\":0}\n");
    let store = make () in
    check bool "an old-schema row is not an explicit fault" true
      (Late.journal_error store = None);
    check int "the unreadable row is reported" 1 (Late.journal_skipped store);
    Late.note_timed_out store ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"new" ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ();
    check bool "a new late answer still stands" true
      (Late.remember_late store ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"new" ~actor:"operator" Registry.Approve ()
       = Late.Remembered { tool_name = "Edit" });
    check bool "the old row names nothing ackable" true
      (Late.ack_uncertain store ~base_path:workspace ~keeper_name:keeper
        ~consume_id:"unknown" () = Late.Not_uncertain);
    check bool "the operator read is not fenced" true
      (Result.is_ok (Late.uncertain_attempts store ~base_path:workspace)))

let test_one_foreign_row_among_valid_rows_does_not_fence_restore () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let approval_id = Random_id.uuid_v7 () in
    let first = make () in
    let args = edit_input "lib/a.ml" in
    Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"call-1" ~tool_name:"Edit" ~args ();
    ignore
      (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"call-1" ~actor:"operator" Registry.Approve ());
    (* A future schema's row lands after the valid history, the way a
       downgrade or a stray write leaves it. *)
    let oc = open_out_gen [Open_append] 0o644 journal in
    output_string oc
      (Yojson.Safe.to_string
         (`Assoc
           [ ("schema", `String "masc.late_approval.unrecognized")
           ; ("op", `String "remember_late") ])
      ^ "\n");
    close_out oc;
    let second = make () in
    check bool "restore succeeds past the foreign row" true
      (Late.journal_error second = None);
    check int "the foreign row is counted" 1 (Late.journal_skipped second);
    check bool "the remembered answer still settles the retry" true
      (Late.take second ~base_path:workspace ~keeper_name:keeper
        ~tool_name:"Edit" ~args () = Some Registry.Approve);
    check bool "one use still consumes it" true
      (Late.take second ~base_path:workspace ~keeper_name:keeper
        ~tool_name:"Edit" ~args () = None);
    (* Rebinding replays the same journal: the count is per restore, and a
       still-skipped foreign row proves the file kept it. *)
    let third = make () in
    check int "the count is per restore, not cumulative" 1
      (Late.journal_skipped third);
    check bool "the store stays unfenced" true
      (Late.journal_error third = None))

let test_unreadable_row_shapes_are_all_counted () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let approval_id = Random_id.uuid_v7 () in
    let first = make () in
    let args = edit_input "lib/a.ml" in
    Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"call-1" ~tool_name:"Edit" ~args ();
    ignore
      (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"call-1" ~actor:"operator" Registry.Approve ());
    let oc = open_out_gen [Open_append] 0o644 journal in
    output_string oc "this is not json at all\n";
    output_string oc "[1,2,3]\n";
    output_string oc "{\"schema\":\"masc.late_approval.v1\"}\n";
    output_string oc "{\"schema\":\"masc.late_approval.v2\",\"op\":\"remember_late\"}\n";
    close_out oc;
    let second = make () in
    check int "every unreadable shape is counted" 4
      (Late.journal_skipped second);
    check bool "the restore itself stays clean" true
      (Late.journal_error second = None);
    check bool "the valid history still settles the retry" true
      (Late.take second ~base_path:workspace ~keeper_name:keeper
        ~tool_name:"Edit" ~args () = Some Registry.Approve))

let test_replay_skip_summary_distinguishes_retired_and_malformed () =
  let skip_logs ~since_seq =
    Log.Ring.recent ~since_seq ()
    |> List.filter_map (fun (entry : Log.Ring.entry) ->
         if
           String.equal entry.module_name "Keeper"
           && String.starts_with ~prefix:"late_approval_journal: skipped " entry.message
         then Some (Log.level_to_string entry.level, entry.message)
         else None)
  in
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let approval_id = Random_id.uuid_v7 () in
    let first = make () in
    let args = edit_input "lib/a.ml" in
    Late.note_timed_out first ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"call-1" ~tool_name:"Edit" ~args ();
    ignore
      (Late.remember_late first ~approval_id ~base_path:workspace ~keeper_name:keeper
         ~tool_call_id:"call-1" ~actor:"operator" Registry.Approve ());
    (* Clean journal emits no skip summary log. *)
    let since_clean = (Log.Ring.bounds ()).total - 1 in
    let clean = make () in
    check int "clean journal skips nothing" 0 (Late.journal_skipped clean);
    check (list (pair string string)) "clean replay emits no skip summary"
      [] (skip_logs ~since_seq:since_clean);
    (* Retired-schema rows emit a single INFO summary instead of per-row WARNs. *)
    let oc = open_out_gen [ Open_append ] 0o644 journal in
    Fun.protect
      ~finally:(fun () -> close_out oc)
      (fun () ->
         output_string oc "{\"schema\":\"masc.late_approval.v2\",\"op\":\"note_timed_out\"}\n";
         output_string oc "{\"schema\":\"masc.late_approval.v2\",\"op\":\"remember_late\"}\n";
         output_string oc "{\"schema\":\"masc.late_approval.v2\",\"op\":\"consume\"}\n";
         output_string oc "{\"schema\":\"masc.late_approval.v1\"}\n";
         output_string oc "{\"schema\":\"masc.late_approval.v3\",\"op\":\"note_timed_out\"}\n";
         output_string oc "{\"op\":\"consume\",\"at\":0}\n");
    let since_retired = (Log.Ring.bounds ()).total - 1 in
    let retired = make () in
    check bool "retired-only replay stays clean" true (Late.journal_error retired = None);
    check int "all six retired rows are counted" 6 (Late.journal_skipped retired);
    check (list (pair string string)) "retired-only replay emits one INFO summary"
      [ "INFO", "late_approval_journal: skipped 6 retired-schema, 0 malformed" ]
      (skip_logs ~since_seq:since_retired);
    (* Adding malformed rows escalates the single summary log to WARN. *)
    let oc = open_out_gen [ Open_append ] 0o644 journal in
    Fun.protect
      ~finally:(fun () -> close_out oc)
      (fun () ->
         output_string oc "this is not json at all\n";
         output_string oc "[1,2,3]\n";
         output_string oc "{\"schema\":\"masc.late_approval.unrecognized\",\"op\":\"remember_late\"}\n");
    let since_mixed = (Log.Ring.bounds ()).total - 1 in
    let mixed = make () in
    check bool "mixed replay stays unfenced" true (Late.journal_error mixed = None);
    check int "retired and malformed rows are both counted" 9 (Late.journal_skipped mixed);
    check (list (pair string string)) "mixed replay emits one WARN summary"
      [ "WARN", "late_approval_journal: skipped 6 retired-schema, 3 malformed" ]
      (skip_logs ~since_seq:since_mixed))

let test_unavailable_journal_exits_through_explicit_restore () =
  with_journal (fun ~clock:_ ~journal ~make ~remove ~base_path:dir ->
    let approval_id = Random_id.uuid_v7 () in
    ignore remove;
    let store = make () in
    Late.note_timed_out store ~approval_id ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"before" ~tool_name:"Edit" ~args:(edit_input "lib/a.ml") ();
    (* Fence the store the way an unconfirmed append failure leaves it:
       make the journal path unwritable-as-a-file (a directory sits where
       the file should be), so the next append gets no commit receipt. *)
    Unix.rename journal (journal ^ ".bak");
    Unix.mkdir journal 0o700;
    Late.note_timed_out store ~approval_id:(Random_id.uuid_v7 ()) ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"during" ~tool_name:"Edit" ~args:(edit_input "lib/b.ml") ();
    check bool "an append without a commit receipt fences the store" true
      (match Late.journal_error store with
       | Some (Late.Journal_unavailable _) -> true
       | _ -> false);
    (* Storage becomes available again — the real operator precondition
       for this fence is that the medium or mount came back. *)
    Unix.rmdir journal;
    Unix.rename (journal ^ ".bak") journal;
    Late.restore ~base_path:dir store;
    check bool "restore lifts the unavailable fence" true
      (Late.journal_error store = None);
    check bool "the repaired store answers reads again" true
      (Result.is_ok (Late.uncertain_attempts store ~base_path:workspace)))

let test_corrupt_journal_survives_restart_until_operator_moves_it_aside () =
  with_journal (fun ~clock:_ ~journal ~make ~remove ~base_path:dir ->
    ignore remove;
    Fs_compat.mkdir_p (Filename.dirname journal);
    Out_channel.with_open_bin journal (fun out ->
      output_string out "{\"schema\":\"masc.late_approval.v3\",\"op\":\"consume\"}\n");
    (* Restart: the corrupt row fences the fresh store too. *)
    let fenced = make () in
    check bool "corruption survives the restart" true
      (match Late.journal_error fenced with
       | Some (Late.Corrupt_journal _) -> true
       | _ -> false);
    (* Restore alone must NOT lift this fence: the library never skips or
       rewrites rows. *)
    Late.restore ~base_path:dir fenced;
    check bool "restore keeps the corrupt fence" true
      (match Late.journal_error fenced with
       | Some (Late.Corrupt_journal _) -> true
       | _ -> false);
    (* The documented operator repair: move the journal aside. The corrupt
       row's evidence is preserved in the moved file; the fence lifts on
       the next explicit restore, and the store keeps answering. *)
    Sys.rename journal (journal ^ ".corrupt");
    Late.restore ~base_path:dir fenced;
    check bool "moving the corrupt journal aside lifts the fence" true
      (Late.journal_error fenced = None);
    check bool "the repaired store writes again" true
      (Result.is_ok (Late.uncertain_attempts fenced ~base_path:workspace)))

let test_recycled_call_id_keeps_each_expired_approval_after_restart () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let approval_a = Random_id.uuid_v7 () in
    let approval_b = Random_id.uuid_v7 () in
    let args_a = edit_input "lib/a.ml" in
    let args_b = edit_input "lib/b.ml" in
    let first = make () in
    Late.note_timed_out first ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"recycled" ~approval_id:approval_a ~tool_name:"Edit" ~args:args_a ();
    Late.note_timed_out first ~base_path:workspace ~keeper_name:keeper
      ~tool_call_id:"recycled" ~approval_id:approval_b ~tool_name:"Edit" ~args:args_b ();
    let read_bytes () = In_channel.with_open_bin journal In_channel.input_all in
    let second = make () in
    check bool "both expired identities restore cleanly" true
      (Late.journal_error second = None);
    let before_unknown = read_bytes () in
    List.iter (fun decision ->
      check remember_outcome "an unknown identity cannot answer either ask" Late.No_matching_ask
        (Late.remember_late second ~base_path:workspace ~keeper_name:keeper
          ~tool_call_id:"recycled" ~approval_id:(Random_id.uuid_v7 ())
          ~actor:"operator" decision ())) [Registry.Approve; Registry.Deny];
    check string "unknown answers append no journal evidence" before_unknown (read_bytes ());
    check remember_outcome "A answers only the original A arguments"
      (Late.Remembered {tool_name = "Edit"})
      (Late.remember_late second ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"recycled" ~approval_id:approval_a ~actor:"operator"
        Registry.Approve ());
    let third = make () in
    check bool "remembering A replays without removing B" true
      (Late.journal_error third = None);
    let before_stale = read_bytes () in
    check remember_outcome "A cannot be answered twice" Late.No_matching_ask
      (Late.remember_late third ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"recycled" ~approval_id:approval_a ~actor:"operator"
        Registry.Deny ());
    check string "a stale answer appends nothing" before_stale (read_bytes ());
    check remember_outcome "B is still answerable after A and a restart"
      (Late.Remembered {tool_name = "Edit"})
      (Late.remember_late third ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"recycled" ~approval_id:approval_b ~actor:"operator"
        Registry.Deny ());
    let fourth = make () in
    check bool "different arguments cannot consume either decision" true
      (Late.take fourth ~base_path:workspace ~keeper_name:keeper
        ~tool_name:"Edit" ~args:(edit_input "lib/other.ml") () = None);
    List.iter (fun (args, expected) ->
      check bool "the original arguments receive their own decision" true
        (Late.take fourth ~base_path:workspace ~keeper_name:keeper
          ~tool_name:"Edit" ~args () = Some expected);
      check bool "each approval is consumed once" true
        (Late.take fourth ~base_path:workspace ~keeper_name:keeper
          ~tool_name:"Edit" ~args () = None))
      [args_a, Registry.Approve; args_b, Registry.Deny];
    let final = make () in
    List.iter (fun args ->
      check bool "a restart cannot reoffer a consumed answer" true
        (Late.take final ~base_path:workspace ~keeper_name:keeper
          ~tool_name:"Edit" ~args () = None)) [args_a; args_b])

let test_v4_ask_rows_require_approval_id_and_preserve_corrupt_bytes () =
  List.iter (fun op ->
    with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:dir ->
      let approval_id = Random_id.uuid_v7 () in
      let args = edit_input "lib/a.ml" in
      let first = make () in
      Late.note_timed_out first ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"original" ~approval_id ~tool_name:"Edit" ~args ();
      check remember_outcome "the valid seed is remembered"
        (Late.Remembered {tool_name = "Edit"})
        (Late.remember_late first ~base_path:workspace ~keeper_name:keeper
          ~tool_call_id:"original" ~approval_id ~actor:"operator" Registry.Approve ());
      let read_bytes () = In_channel.with_open_bin journal In_channel.input_all in
      let fields = read_bytes () |> String.split_on_char '\n'
        |> List.filter (fun line -> line <> "")
        |> List.map Yojson.Safe.from_string
        |> List.find_map (function
             | `Assoc fields when List.assoc_opt "op" fields = Some (`String op) -> Some fields
             | _ -> None)
        |> Option.get in
      check bool "the seed has the required identity before removal" true
        (List.assoc_opt "approval_id" fields = Some (`String approval_id));
      Out_channel.with_open_gen [Open_append; Open_binary] 0o600 journal (fun out ->
        output_string out (Yojson.Safe.to_string
          (`Assoc (List.remove_assoc "approval_id" fields)) ^ "\n"));
      let corrupt_bytes = read_bytes () in
      let fenced = make () in
      let assert_corrupt () =
        check bool (op ^ " without approval_id is a corrupt v4 row") true
          (match Late.journal_error fenced with Some (Late.Corrupt_journal _) -> true | _ -> false) in
      assert_corrupt ();
      check bool "restore does not treat the v4 row as a skipped schema" true
        (Late.journal_skipped fenced = 0);
      check bool "the earlier valid answer cannot escape the fence" true
        (Late.take fenced ~base_path:workspace ~keeper_name:keeper ~tool_name:"Edit" ~args () = None);
      let blocked_id = Random_id.uuid_v7 () in
      Late.note_timed_out fenced ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"blocked" ~approval_id:blocked_id ~tool_name:"Edit" ~args ();
      check remember_outcome "a corrupt journal refuses mutation" Late.No_matching_ask
        (Late.remember_late fenced ~base_path:workspace ~keeper_name:keeper
          ~tool_call_id:"blocked" ~approval_id:blocked_id ~actor:"operator" Registry.Deny ());
      check bool "operator reads expose the fault" true
        (Result.is_error (Late.uncertain_attempts fenced ~base_path:workspace));
      Late.restore ~base_path:dir fenced;
      assert_corrupt ();
      check string "restore, mutation and take preserve the raw corrupt evidence"
        corrupt_bytes (read_bytes ()))) ["note_timed_out"; "remember_late"]

let test_consume_only_v3_row_needs_no_approval_id () =
  with_journal (fun ~clock:_ ~journal ~make ~remove:_ ~base_path:_ ->
    let args = edit_input "lib/a.ml" in
    Fs_compat.mkdir_p (Filename.dirname journal);
    let row = `Assoc
      ["schema", `String "masc.late_approval.v3"; "op", `String "consume";
       "consume_id", `String "consume-without-approval";
       "base_path", `String workspace; "keeper", `String keeper;
       "tool", `String "Edit"; "scope", `String "plain";
       "fingerprint", `String (Masc.Keeper_approval_request_fingerprint.request_fingerprint args);
       "at", `Float (Unix.gettimeofday ())] in
    Out_channel.with_open_bin journal (fun out ->
      output_string out (Yojson.Safe.to_string row ^ "\n"));
    let restored = make () in
    check bool "a consume-only v3 journal restores cleanly" true
      (Late.journal_error restored = None);
    let attempts = Result.get_ok (Late.uncertain_attempts restored ~base_path:workspace) in
    check (list string) "the consume identity retains uncertainty"
      ["consume-without-approval"]
      (List.map (fun (a : Late.uncertain_attempt) -> a.consume_id) attempts);
    check bool "uncertainty is no approval" true
      (Late.take restored ~base_path:workspace ~keeper_name:keeper ~tool_name:"Edit" ~args () = None);
    check bool "the original consume can still be acknowledged" true
      (Late.ack_uncertain restored ~base_path:workspace ~keeper_name:keeper
        ~consume_id:"consume-without-approval" () = Late.Acked);
    let restarted = make () in
    check bool "the ack still restores without approval_id" true
      (Late.journal_error restarted = None);
    check int "the acknowledgement closes the exact uncertainty" 0
      (Late.journal_uncertain restarted))

let test_failed_remembered_publication_leaves_the_decision_spent () =
  List.iter (fun decision ->
    with_journal (fun ~clock ~journal ~make ~remove:_ ~base_path:_ ->
      let exception Publication_failed in
      let first = make () in
      let args = edit_input "lib/publication.ml" in
      let approval_id = Random_id.uuid_v7 () in
      Late.note_timed_out first ~base_path:workspace ~keeper_name:keeper
        ~tool_call_id:"original" ~approval_id ~tool_name:"Edit" ~args ();
      check remember_outcome "the original answer is remembered"
        (Late.Remembered {tool_name = "Edit"})
        (Late.remember_late first ~base_path:workspace ~keeper_name:keeper
          ~tool_call_id:"original" ~approval_id ~actor:"operator" decision ());
      let registry = Registry.create () in
      let attempted = Events.create () in
      let held_during_publication = ref [] in
      let gate = Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry ~late_approvals:first ~redact_text:Fun.id
        ~publish:(fun event ->
          Events.publish attempted event;
          held_during_publication :=
            List.length (Registry.pending registry) :: !held_during_publication;
          raise Publication_failed)
        ~clock ~base_path:workspace ~keeper_name:keeper ~timeout_sec:(fun () -> Some 0.05) in
      let failed =
        try
          ignore (gate.Gate.tool_approval
            (request ~tool_call_id:"remembered-retry" ~tool_name:"Edit" ~input:args));
          false
        with Publication_failed -> true in
      check bool "the publication failure is observable" true failed;
      check (list int) "a remembered decision publishes without any live waiter" [0; 0]
        !held_during_publication;
      (* The question may reach a reader before its publication raises, so the
         gate closes that same approval with settled(failed) instead of
         leaving the prompt open. The question itself is not retried. *)
      check (list string) "the question is attempted once, then settled as failed"
        ["requested(remembered-retry,Run it?,policy: needs an operator's eye)";
         "settled(remembered-retry,failed)"] (event_labels attempted);
      let restored = make () in
      check bool "the consumed decision restores cleanly" true (Late.journal_error restored = None);
      check int "a committed Deliver intent leaves no consume-only uncertainty" 0
        (Late.journal_uncertain restored);
      let ops = In_channel.with_open_bin journal In_channel.input_all
        |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
        |> List.map (fun line -> Yojson.Safe.Util.(Yojson.Safe.from_string line |> member "op" |> to_string)) in
      check (list string) "publication failure neither reinserts nor acknowledges the decision"
        ["note_timed_out"; "remember_late"; "consume"; "deliver"] ops;
      let events = Events.create () in
      let retry_gate = Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~registry ~late_approvals:restored ~redact_text:Fun.id
        ~publish:(Events.publish events) ~clock ~base_path:workspace ~keeper_name:keeper
        ~timeout_sec:(fun () -> Some 0.05) in
      let retry = retry_gate.Gate.tool_approval
        (request ~tool_call_id:"after-publication-failure" ~tool_name:"Edit" ~input:args) in
      check approval "a restart cannot reoffer the spent approval or denial"
        Agent_core.Hooks.Timed_out retry;
      check (list string) "the retry asks again rather than claiming remembered settlement"
        ["requested(after-publication-failure,Run it?,policy: needs an operator's eye)";
         "settled(after-publication-failure,timed_out)"] (event_labels events)))
    [Registry.Approve; Registry.Deny]

let () =
  run "keeper_late_approval"
    [ ( "remembering a late answer"
      , [ test_case "bind scoped answers to the authenticated reviewer" `Quick
            test_scoped_reviewer_survives_a_restart
        ; test_case "only the original owner can claim a late guest decision" `Quick
            test_unverified_late_review_cannot_claim_the_question
        ; test_case "a claim can yield without overwriting a competing decision" `Quick
            test_late_claim_rechecks_the_same_ask
        ; test_case "a replacement while claiming leaves the new wait alone" `Quick
            test_a_superseded_wait_cannot_be_answered_during_claim
        ; test_case "a restored Slack decision must close its own open question" `Quick
            test_restored_slack_answers_must_close_their_question
        ; test_case "late Slack decisions stay with their original registration across restart" `Quick
            test_slack_answer_requires_the_original_registration_after_restart
        ; test_case "v4 structured scope and Slack owner contract" `Quick
            test_v4_structured_scope_and_slack_owner_contract
        ; test_case "a spent decision with a changed route stays visible to its owner" `Quick
            (test_spent_decision ~phase:`Changed ~answer:Registry.Approve)
        ; test_case "a spent denial cannot cross a changed route" `Quick
            (test_spent_decision ~phase:`Changed ~answer:Registry.Deny)
        ; test_case "the owner sees why a consumed approval timed out" `Quick
            (test_spent_decision ~phase:`Timeout ~answer:Registry.Approve)
        ; test_case "cancelling app verification records the spent approval" `Quick
            (test_spent_decision ~phase:`Cancel ~answer:Registry.Approve)
        ; test_case "Slack permission is checked through approval publication" `Quick
            test_slack_permission_changes_during_approval
        ; test_case "later delivery and ack settle only their exact attempt" `Quick
            test_later_delivery_preserves_earlier_attempt
        ; test_case "malformed v3 consume cannot resurrect approval" `Quick
            test_malformed_consume_cannot_restore_approval
        ; test_case "v4 ask rows require approval ID and preserve corrupt bytes" `Quick
            test_v4_ask_rows_require_approval_id_and_preserve_corrupt_bytes
        ; test_case "consume-only v3 rows need no approval ID" `Quick
            test_consume_only_v3_row_needs_no_approval_id
        ; test_case "pre-ID schema rows are skipped, not fatal" `Quick
            test_pre_id_schema_rows_are_skipped_not_fatal
        ; test_case "one foreign row among valid rows does not fence restore"
            `Quick test_one_foreign_row_among_valid_rows_does_not_fence_restore
        ; test_case "unreadable row shapes are all counted" `Quick
            test_unreadable_row_shapes_are_all_counted
        ; test_case "replay skip summary distinguishes retired schema from malformed" `Quick
            test_replay_skip_summary_distinguishes_retired_and_malformed
        ; test_case
            "an unavailable journal exits through the explicit restore"
            `Quick test_unavailable_journal_exits_through_explicit_restore
        ; test_case
            "a corrupt journal survives restart until the operator moves it \
             aside"
            `Quick
            test_corrupt_journal_survives_restart_until_operator_moves_it_aside
        ; test_case "an answer after the timeout is remembered" `Quick
            test_an_answer_after_the_timeout_is_remembered
        ; test_case "an answer that names no ask is dropped" `Quick
            test_an_answer_that_names_no_ask_is_dropped
        ; test_case "an ask that timed out long ago cannot be answered" `Quick
            test_an_ask_that_timed_out_long_ago_cannot_be_answered
        ] )
    ; ( "settling the retried call"
      , [ test_case "the identical retried call is settled once" `Quick
            test_the_identical_retried_call_is_settled_once
        ; test_case "a remembered denial refuses the identical retry" `Quick
            test_a_remembered_denial_refuses_the_identical_retry
        ; test_case "a call with different arguments is asked about" `Quick
            test_a_call_with_different_arguments_is_asked_about
        ; test_case "the same arguments in another order are the same call"
            `Quick test_the_same_arguments_in_another_order_are_the_same_call
        ; test_case "a remembered answer does not cross keepers" `Quick
            test_a_remembered_answer_does_not_cross_keepers
        ] )
    ; ( "staleness"
      , [ test_case "the question and the answer have separate inclusive lifetimes" `Quick
            test_each_lifetime_starts_when_its_record_is_made
        ; test_case "a fresh remembered answer applies" `Quick
            test_a_fresh_remembered_answer_applies
        ; test_case "a change of policy cannot change an issued deadline" `Quick
            test_deadline_is_captured_at_timeout
        ; test_case "a remembered answer past its moment is asked about again"
            `Quick test_a_remembered_answer_past_its_moment_is_asked_about_again
        ] )
    ; ( "durability across a restart"
      , [ test_case "recycled call IDs preserve each expired approval across restart" `Quick
            test_recycled_call_id_keeps_each_expired_approval_after_restart
        ; test_case
            "a remembered answer survives a restart and settles the retry"
            `Quick
            test_a_remembered_answer_survives_a_restart_and_settles_the_retry
        ; test_case "a workspace cannot consume another workspace's answer"
            `Quick test_a_workspace_cannot_consume_another_workspaces_answer
        ; test_case "a consumed answer is never reoffered after a restart"
            `Quick test_a_consumed_answer_is_never_reoffered_after_a_restart
        ; test_case "a consume without deliver reads as uncertain" `Quick
            test_a_consume_without_deliver_reads_as_uncertain
        ; test_case "a failed remembered publication leaves the decision spent" `Quick
            test_failed_remembered_publication_leaves_the_decision_spent
        ] )
    ]
