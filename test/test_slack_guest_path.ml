(* The way in for a Slack guest's message and the way out for the answer.
   Messages go through a Keeper's real chat queue and the server's turn runner, on
   a real zone with a verified app, a registered owner and a guest invited by
   code. A turn opens only where an enabled patch carries the message. A
   stand-in drives the reviewer's model. Transport callbacks catch the host's
   notices and the posting tool's texts before Slack and Discord. No
   network. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module Op = Keeper_chat_operation
module Path = Server_connector_path
module Reactions = Server_slack_turn_reactions
module Run = Keeper_patch_walk_run

let keeper_name = "luna"
let team = "T0TEAM1"
let guest = "U0GUEST1"
let direct_message = "D0GUEST"
let thread = "1710000000.000100"

let get = function
  | Ok value -> value
  | Error _ -> fail "a fixture value was refused"
;;

let require to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)
;;

type keeper =
  { config : Workspace.config
  ; fx : F.t
  ; let_in : Authz_types.Slack_guest_grant_id.t  (* The grant of the guest. *)
  ; owner_link : Authz_types.Slack_link_id.t
  ; route : Keeper_continuation_channel.t
  ; notice_authority : (unit -> bool) option ref
  ; told : string list ref  (* What the host posted, newest first. *)
  ; marks : string list ref  (* Each changed reaction, newest first. *)
  ; reactions : Reactions.t
  ; ready : bool ref  (* Whether the Owner may start a turn. *)
  ; real_clock : float Eio.Time.clock_ty Eio.Resource.t
  }

let grant_guest ?(id = "grant-guest") (fx : F.t) =
  let subject =
    Authz_slack_guest_event.By_code
      { owner_link = F.slack_owner_link fx ~keeper:keeper_name
      ; team_id = get (Authz_types.Slack_team_id.of_string team)
      ; slack_user_id = get (Authz_types.Slack_user_id.of_string guest)
      }
  in
  Authz_slack_guest.grant fx.zone ~author:fx.admin_user_id
    ~engine_name:(get (Authz_types.Engine_name.of_string keeper_name))
    ~subject ~draw:(fun () -> id)
  |> require Authz_write.error_to_string
;;

let owner = "U0OWNER"

let registered_route (fx : F.t) ~user_id ~expected =
  let decision, registration =
    Slack_sender_access.decide_with_registration
      (Runtime_account_access.Multi_account_zone fx.zone)
      ~keeper:keeper_name ~sender_team_id:(Some team) ~sender_user_id:user_id
      ~place:(Slack_sender_access.Direct_message (Some team))
  in
  let reference =
    match expected, decision, registration with
    | Some id, Slack_sender_access.Guest { grant = Invitation grant; _ }, Some reference
      when Authz_types.Slack_guest_grant_id.equal id grant -> reference
    | None, Linked_and_allowed person, Some reference
      when Authz_types.User_id.equal fx.admin_user_id person -> reference
    | _ -> fail "expected a current admission for this Slack account"
  in
  let route =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:direct_message
      ~thread_ts:(Some thread) ~user_id
    |> require Fun.id
  in
  Keeper_continuation_channel.with_slack_registration route reference |> require Fun.id
;;

let conversation fx grant_id = registered_route fx ~user_id:guest ~expected:(Some grant_id)

let install (fx : F.t) =
  let app_id = "A0LUNA" in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "U0LUNABOT"; bot_app_id = app_id; team_id = team
    ; bot_name = None; team_name = None }
  in
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token = "xoxb-fixture" });
  get (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id));
  F.register_slack_owner fx ~keeper:keeper_name ~owner:fx.admin_user_id ~team ~user:owner ~app_id
;;

(* One Operator Keeper with one guest, whose Owner runs the server's runner.
   A turn that opens finds no runtime to run on and fails there. *)
let with_keeper f =
  let previous = Env_config_slack.connector_state () in
  let base_path = Filename.temp_dir "connector-path" "" in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous;
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      F.with_fixture ~base_path ~operator_keepers:[ keeper_name ]
      @@ fun fx ->
      let owner_link = install fx in
      let let_in = grant_guest fx in
      let route = conversation fx let_in in
      Eio.Switch.run
      @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      let config = Mcp_server.workspace_config state in
      let (_ : string) = Workspace.init config ~agent_name:None in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "guest-path-trace" ])
        |> require Fun.id
      in
      Keeper_meta_store.replace_snapshot config meta |> require Fun.id;
      let clock = (Eio_mock.Clock.make () :> float Eio.Time.clock_ty Eio.Resource.t) in
      let told = ref [] and marks = ref [] and ready = ref false in
      let notice_authority = ref None in
      let post ~keeper_name ~token:_ ~authorize { Reactions.channel_id; thread_ts; _ } ~text =
        notice_authority := Some authorize;
        told :=
          String.concat " | "
            [ keeper_name; channel_id; Option.value thread_ts ~default:"no thread"; text ]
          :: !told;
        Ok ()
      in
      let react ~token:_ ~authorize (target : Reactions.target) change name =
        if authorize () then (
          let sign =
            match change with
            | Reactions.Put_on -> "+"
            | Reactions.Take_off -> "-"
          in
          marks :=
            String.concat "" [ target.message_ts; " "; sign; Slack_rest_client.reaction_name_to_string name ]
            :: !marks;
          Ok ())
        else Error (Slack_rest_client.Transport Slack_rest_client.Delivery_withdrawn)
      in
      let reactions = Reactions.start_with ~post ~react ~sw ~clock in
      let runner =
        Server_keeper_chat_operation_runner.operation_runner ~state ~clock
          ~turn_reactions:reactions
      in
      let (_ : int) =
        Keeper_owner_registry.install_from_store ~sw
          ~operation_runner:(Some { runner with ready = (fun ~keeper_name:_ -> !ready) })
          config
        |> require Keeper_owner_registry.install_error_to_string
      in
      f
        { config
        ; fx
        ; let_in
        ; owner_link
        ; route
        ; notice_authority
        ; told
        ; marks
        ; reactions
        ; ready
        ; real_clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t)
        })
;;

let start_turns keeper =
  keeper.ready := true;
  Keeper_owner_registry.wake_operation_drain ~base_path:keeper.config.base_path ~keeper_name
  |> require Keeper_owner_registry.command_error_to_string
;;

(* A message, the guest's unless [by] names another account, queued as the
   Slack gateway queues it. Its id is its Slack [ts], so the same [ts] again is
   Slack sending it a second time. True when the queue had it already. *)
let write ?(by = guest) keeper ts text =
  let continuation_channel = keeper.route in
  let source =
    Keeper_chat_operation_payload.source_to_json ~submitted_by:by ~thread_id:keeper_name
      ~continuation_channel
      ~surface:
        (Surface_ref.Slack
           { team_id = Some team; channel_id = direct_message; channel_name = None
           ; thread_ts = Some thread })
      ~channel:"slack" ~channel_user_id:by ~channel_user_name:by ~channel_workspace_id:team
      ~conversation_id:(Some direct_message) ~external_message_id:(Some ts)
      ~workspace_id:(Some team) ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> require Fun.id
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
  in
  let ({ existing; _ } : Keeper_operation_inventory.operation_acceptance) =
    Keeper_owner_registry.submit_operation ~base_path:keeper.config.base_path ~keeper_name
      ~operation_id:(get (Op.Operation_id.of_string ts)) ~source ~input
    |> require Keeper_owner_registry.command_error_to_string
  in
  existing
;;

let send ?by keeper ts text = check bool "a new message" false (write ?by keeper ts text)

let queued_row keeper ts =
  match
    Keeper_owner_registry.exact_operation ~base_path:keeper.config.base_path ~keeper_name
      (get (Op.Operation_id.of_string ts))
    |> require Keeper_owner_registry.command_error_to_string
  with
  | Some operation -> operation
  | None -> fail "no queued message"
;;

(* How the turn of one message ended, once it has. *)
let ending keeper ts =
  let operation_id = get (Op.Operation_id.of_string ts) in
  let rec settled () =
    match
      Keeper_owner_registry.exact_operation ~base_path:keeper.config.base_path ~keeper_name
        operation_id
      |> require Keeper_owner_registry.command_error_to_string
    with
    | None -> failf "message %s is not in the queue" ts
    | Some { state = Op.Queued | Op.Running _; _ } ->
      Eio.Time.sleep keeper.real_clock 0.01;
      settled ()
    | Some { state = Op.Succeeded _; _ } -> "answered"
    | Some { state = Op.Cancelled _; _ } -> "cancelled"
    | Some { state = Op.Failed { failure = { kind; _ }; _ }; _ } ->
      Op.failure_kind_to_string kind
  in
  match Eio.Time.with_timeout keeper.real_clock 20.0 (fun () -> Ok (settled ())) with
  | Ok ended -> ended
  | Error `Timeout -> failf "the turn of message %s did not end" ts
;;

let refused = Op.failure_kind_to_string Op.Invalid_input

(* What the guest was told, oldest first. The fiber that posts it is not the
   one that ends the turn, so it gets a turn to run first. *)
let told keeper =
  Eio.Fiber.yield ();
  List.rev !(keeper.told)
;;

(* The reactions the host changed, oldest first, read as [told] reads. *)
let marked keeper =
  Eio.Fiber.yield ();
  List.rev !(keeper.marks)
;;

(* What a message goes through when its turn starts and ends with no answer. *)
let ran_and_failed ts =
  List.map (fun change -> ts ^ " " ^ change)
    [ "+hourglass_flowing_sand"; "-eyes"; "+x"; "-eyes"; "-hourglass_flowing_sand" ]
;;

let the_notice =
  String.concat " | " [ keeper_name; direct_message; thread; Path.no_connector_path_notice ]
;;

(* What the guest wrote, as the Keeper's conversation holds it. *)
let written keeper =
  Keeper_chat_store.load_all ~base_dir:keeper.config.base_path ~keeper_name
  |> List.filter_map (fun (row : Keeper_chat_store.chat_message) ->
    if Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.User then Some row.content
    else None)
;;

type vouched_by =
  | Operator
  | Owner of string

let patches_dir keeper =
  Filename.concat
    (Config_dir_resolver.config_root_path_for_base_path ~base_path:keeper.config.base_path)
    "patches"
;;

let save_patch keeper ~name ?(enabled = true) ?(message = true) ?(of_keeper = keeper_name)
    ?(by = Operator) ?(reviewed = false) ?(review_instruction = "Judge the answer.")
    ?(message_when = "any") ?(answer_when = "any") ?message_gate ?answer_gate () =
  let gate = Option.fold ~none:"" ~some:(Printf.sprintf "gate = %S") in
  let vouched =
    match by with
    | Operator -> "operator_authority = true"
    | Owner person -> Printf.sprintf "owner = %S" person
  in
  let message_cable =
    Printf.sprintf
      {|[[cables]]
id = "message-to-turn"
from = "keeper:%s.out.connector_message"
to = "keeper:%s.in.connector_turn"
when = %S
%s
|}
      of_keeper of_keeper message_when (gate message_gate)
  in
  let reviewer =
    Printf.sprintf
      {|[[walks]]
id = "check"
keeper = "%s"
tools = []
memory = "none"
instructions = %S
|}
      of_keeper review_instruction
  in
  let dir = patches_dir keeper in
  Fs_compat.mkdir_p dir;
  let toml =
    Printf.sprintf
      {|[patch]
name = "Slack guests"
enabled = %b
%s

%s
%s
[[cables]]
id = "answer-to-reply"
from = "keeper:%s.out.connector_answer"
to = "keeper:%s.in.connector_reply"
review = "%s"
when = %S
%s
|}
      enabled vouched
      (if reviewed then reviewer else "")
      (if message then message_cable else "")
      of_keeper of_keeper
      (if reviewed then "check" else "") answer_when (gate answer_gate)
  in
  match Fs_compat.save_file_atomic (Filename.concat dir (name ^ ".toml")) toml with
  | Ok () -> ()
  | Error detail -> fail ("the patch was not saved: " ^ detail)
;;

let saved_revision keeper id =
  Fs_compat.load_file (Filename.concat (patches_dir keeper) (id ^ ".toml"))
  |> Patchbay_toml.parse_stored ~id |> require Patchbay_toml.parse_error_to_string
  |> Patchbay_toml.revision |> Agent_core_sha256.to_hex
;;

(* The lines of the passage record under one cable of [patch]. *)
let passages ?revisions ?(cable_id = "message-to-turn") keeper patch_id =
  let ({ newest; total } : Patchbay_passage_store.cable_lines) =
    Patchbay_passage_store.cable_lines
      ~masc_root:(Workspace.masc_dir keeper.config)
      ~now:(Unix.gettimeofday ()) ~patch_id ~cable_id ~limit:10
    |> require Fun.id
  in
  check int "every line is read" total (List.length newest);
  Option.iter (fun expected ->
    check (list (option string)) "the configuration at each connector decision"
      (List.map Option.some expected)
      (List.rev_map (fun (line : Patchbay_passage.t) ->
         Option.map Agent_core_sha256.to_hex line.patch_revision) newest)) revisions;
  List.rev_map
    (fun (line : Patchbay_passage.t) ->
      let receiver =
        match line.receiver with
        | Patchbay_passage.Connector_turn { keeper } -> "channel turn of " ^ keeper
        | Patchbay_passage.Connector_reply { keeper } -> "channel reply of " ^ keeper
        | _ -> "another receiver"
      in
      let row =
        match line.outcome with
        | Patchbay_passage.Delivered { row_id = Some row_id } -> row_id
        | Patchbay_passage.Not_delivered reason -> Patchbay_passage.not_delivered_to_string reason
        | Patchbay_passage.Refused { detail = (_ : string) } -> "refused"
        | _ -> "no row"
      in
      String.concat " "
        [ Patchbay_signal.trigger_fact_to_string line.envelope.fact; line.envelope.event_id
        ; "->"; receiver; row ])
    newest
;;

(* ---- through the queue ---- *)

let without_a_path_the_guest_is_told_once () =
  with_keeper (fun keeper ->
    start_turns keeper;
    let ts = "1710000000.000101" in
    send keeper ts "hello";
    check string "the turn does not run" refused (ending keeper ts);
    check (list string) "the guest is told" [ the_notice ] (told keeper);
    check (list string) "the message shows how it ended" (ran_and_failed ts) (marked keeper);
    check (list string) "the conversation does not have the message" [] (written keeper);
    check bool "Slack sends it again: the queue has it" true (write keeper ts "hello");
    check string "it stays as it ended" refused (ending keeper ts);
    check (list string) "the guest is not told again" [ the_notice ] (told keeper);
    check (list string) "nor is the message marked again" (ran_and_failed ts) (marked keeper))
;;

let messages_that_share_a_turn_share_the_notice () =
  with_keeper (fun keeper ->
    let first = "1710000000.000101" and second = "1710000000.000102" in
    send keeper first "hello";
    send keeper second "are you there?";
    start_turns keeper;
    check (pair string string) "neither runs" (refused, refused)
      (let ended = ending keeper first in
       ended, ending keeper second);
    check (list string) "one notice" [ the_notice ] (told keeper))
;;

let with_a_path_the_messages_reach_the_turn () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ();
    let first = "1710000000.000101" and second = "1710000000.000102" in
    send keeper first "hello";
    send keeper second "are you there?";
    start_turns keeper;
    let ended = ending keeper first in
    check string "the admitted turn fails without a runtime"
      (Op.failure_kind_to_string Op.Turn_exception) ended;
    let failed_answer = String.concat " | "
      [ keeper_name; direct_message; thread; Path.answer_not_sent_notice ]
    in
    check (list string) "one fixed notice for the failed turn" [ failed_answer ] (told keeper);
    check bool "the queue recognises the repeated message" true (write keeper first "hello");
    check (list string) "no second notice on redelivery" [ failed_answer ] (told keeper);
    check (list string) "the conversation has both messages" [ "hello"; "are you there?" ]
      (written keeper);
    check (list string) "each message left one line on the cable"
      [ "connector_message " ^ first ^ " -> channel turn of luna " ^ first
      ; "connector_message " ^ second ^ " -> channel turn of luna " ^ second
      ]
      (passages keeper "guests"))
;;

(* The same end for either writer: the reactions do not differ, and only the
   guest is also told in words. *)
let an_owner_and_a_guest_see_the_same_marks () =
  let ts = "1710000000.000101" in
  let turn label ~by ~route ~notices =
    with_keeper (fun keeper ->
      let keeper = { keeper with route = route keeper } in
      send ~by keeper ts "hello";
      let operation = queued_row keeper ts in
      let show ?settled state =
        Reactions.project ?settled keeper.reactions ~keeper_name [ { operation with Op.state } ]
      in
      let failure : Op.failure =
        { kind = Turn_exception; issue = Some (Explain Timeout); detail = "internal"
        ; outcome_ref = None }
      in
      show (Op.Running { started_at = 1. });
      show ~settled:operation.operation_id (Op.Failed { completed_at = 2.; failure });
      check (list string) (label ^ ": what they are told") notices (told keeper);
      check (list string) (label ^ ": what the message shows") (ran_and_failed ts) (marked keeper))
  in
  turn "guest" ~by:guest ~route:(fun keeper -> keeper.route)
    ~notices:
      [ String.concat " | " [ keeper_name; direct_message; thread; Path.answer_not_sent_notice ] ];
  turn "owner" ~by:owner
    ~route:(fun keeper -> registered_route keeper.fx ~user_id:owner ~expected:None)
    ~notices:[]
;;

let revoke keeper =
  Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
  |> require Authz_write.error_to_string
;;

let a_queued_batch_needs_current_admission_and_an_open_gate () =
  let batch change notices =
    with_keeper (fun keeper ->
      save_patch keeper ~name:"guests" ~message_when:"writer:guest" ~message_gate:"true" ();
      let first = "1710000000.000101" and second = "1710000000.000102" in
      send keeper first "hello";
      send keeper second "are you there?";
      change keeper;
      start_turns keeper;
      List.iter (fun ts -> check string "held before the turn" refused (ending keeper ts))
        [ first; second ];
      check (list string) "no input recorded" [] (written keeper);
      check (list string) "only a current guest can receive the notice" notices (told keeper);
      check bool "only a current guest's messages are marked" (notices <> [])
        (marked keeper <> []))
  in
  batch revoke [];
  batch (fun keeper ->
    revoke keeper;
    ignore (grant_guest ~id:"replacement" keeper.fx : Authz_types.Slack_guest_grant_id.t)) [];
  batch (fun keeper -> save_patch keeper ~name:"guests" ~message_gate:"false" ()) [ the_notice ]
;;

(* ---- the decision alone ---- *)

let arrives ?(at = keeper_name) keeper =
  match
    Patchbay_connector_gate.follow_connector_message ~writer:Guest ~config:keeper.config ~keeper_name:at
      ~arrived:[ "message-1" ]
  with
  | Ok () -> "into the turn"
  | Error Patchbay_connector_gate.Connector_path_not_wired -> "no path"
  | Error Connector_path_unread -> "unreadable"
  | Error (Connector_path_off { patch_id }) -> patch_id ^ " is off"
  | Error (Connector_path_not_vouched { patch_id; reason }) ->
    Printf.sprintf "%s is closed: %s" patch_id (Patchbay_passage.not_delivered_to_string reason)
;;

let only_an_enabled_patch_of_the_keeper_is_a_path () =
  with_keeper (fun keeper ->
    check string "no patch" "no path" (arrives keeper);
    save_patch keeper ~name:"off" ~enabled:false ();
    check string "a patch that is off" "off is off" (arrives keeper);
    save_patch keeper ~name:"another" ~of_keeper:"nova" ();
    check string "another Keeper's patch" "off is off" (arrives keeper);
    save_patch keeper ~name:"guests" ();
    check string "its own, turned on" "into the turn" (arrives keeper);
    let original = saved_revision keeper "guests" in
    save_patch keeper ~name:"guests" ~enabled:false ();
    check (list string) "one line, on its own cable"
      [ "connector_message message-1 -> channel turn of luna message-1" ]
      (passages ~revisions:[original] keeper "guests");
    check (list string) "none on the others" [] (passages keeper "another" @ passages keeper "off");
    check string "turned off again" "guests is off" (arrives keeper))
;;

(* A save judged the patch, and whose Keeper it is or who the patch's owner is
   can change after it, so each message asks again. *)
let a_patch_opens_only_the_keepers_it_vouches_for () =
  with_keeper (fun keeper ->
    let person = Authz_types.User_id.to_string in
    let owner = person keeper.fx.worker_user_id and another = person keeper.fx.admin_user_id in
    F.create_person_keeper keeper.fx ~owner:keeper.fx.worker_user_id ~keeper_id:"nova-keeper"
      ~engine_name:"nova";
    let case label ~at ~by want =
      save_patch keeper ~name:"path" ~of_keeper:at ~by ();
      check string label want (arrives ~at keeper)
    in
    case "a person's Keeper, by its owner" ~at:"nova" ~by:(Owner owner) "into the turn";
    case "by another person" ~at:"nova" ~by:(Owner another) "path is closed: owner_mismatch";
    case "by an owner nobody knows" ~at:"nova" ~by:(Owner "nobody")
      "path is closed: patch_owner_inactive";
    case "by the operator" ~at:"nova" ~by:Operator "into the turn";
    case "an operator's Keeper, by a person" ~at:keeper_name ~by:(Owner another)
      "path is closed: operator_patch_required";
    check (list string) "each one left its line, with why it was closed"
      [ "connector_message message-1 -> channel turn of nova message-1"
      ; "connector_message message-1 -> channel turn of nova owner_mismatch"
      ; "connector_message message-1 -> channel turn of nova patch_owner_inactive"
      ; "connector_message message-1 -> channel turn of nova message-1"
      ; "connector_message message-1 -> channel turn of luna operator_patch_required"
      ]
      (passages keeper "path"))
;;

let a_turn_that_goes_on_is_asked_again_and_leaves_no_line () =
  with_keeper (fun keeper ->
    let goes_on () =
      match
        Path.open_turn ~config:keeper.config ~keeper_name ~route:keeper.route
          ~chat_writer:Slack_turn_admission_laws.Guest
          ~pending_continuation:(fun () ->
            Ok (Some Keeper_direct_gate_continuation.Checkpoint_reconciliation))
          []
      with
      | Ok () -> "opens"
      | Error (Path.No_connector_path (_ : string)) -> "no path"
      | Error (Path.Writer_refused _) -> "not admitted"
      | Error (Path.Continuation_unread detail) -> detail
    in
    save_patch keeper ~name:"guests" ();
    check string "the path stands" "opens" (goes_on ());
    check (list string) "its message went through before" [] (passages keeper "guests");
    save_patch keeper ~name:"guests" ~enabled:false ();
    check string "the path was cut while it waited" "no path" (goes_on ()))
;;

let another_writer_s_turn_is_asked_nothing () =
  with_keeper (fun keeper ->
    List.iter
      (fun (who, chat_writer) ->
        check bool who true
          (Result.is_ok
             (Path.open_turn ~config:keeper.config ~keeper_name ~route:keeper.route ~chat_writer
                ~pending_continuation:(fun () -> fail "the turn's wait was read")
                [])))
      [ "a person the Keeper allows", Slack_turn_admission_laws.Allowed keeper.fx.admin_user_id

      ; "links off", Slack_turn_admission_laws.Links_off
      ; "a turn from elsewhere", Slack_turn_admission_laws.Not_slack
      ];
    List.iter (fun (chat_writer, reason) ->
        let result =
          Path.open_turn ~config:keeper.config ~keeper_name ~route:keeper.route
            ~chat_writer ~pending_continuation:(fun () -> fail "refused writer") []
        in
        check bool "refusal before persisting the batch" true
          (result = Error (Path.Writer_refused reason)))
      [ Slack_turn_admission_laws.Refused, Slack_turn_admission_laws.Invocation_not_allowed
      ; Slack_turn_admission_laws.Zone_unreadable, Slack_turn_admission_laws.Authorization_uncertain
      ; Slack_turn_admission_laws.No_environment, Slack_turn_admission_laws.Authorization_uncertain
      ];
    let unread =
      Path.open_turn ~config:keeper.config ~keeper_name ~route:keeper.route
        ~chat_writer:Slack_turn_admission_laws.Guest
        ~pending_continuation:(fun () -> Error "the wait's record is unreadable")
        []
    in
    check bool "a guest whose turn's wait cannot be read" true
      (match unread with
       | Error (Path.Continuation_unread detail) ->
         String.equal detail "the wait's record is unreadable"
       | Ok () | Error (Path.Writer_refused _ | No_connector_path _) -> false))
;;

let discord () =
  Keeper_continuation_channel.discord ~guild_id:(Some "101") ~channel_id:"202"
    ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:"303" ~user_id:"404" ()
  |> require Fun.id
;;

let only_selected_writers_meet_the_gate_when_a_turn_resumes () =
  with_keeper (fun keeper ->
    let resumes ?(meanwhile = fun () -> ()) route chat_writer =
      let read = ref false in
      let pending_continuation () =
        read := true;
        meanwhile ();
        Ok (Some Keeper_direct_gate_continuation.Checkpoint_reconciliation)
      in
      let result =
        Path.open_turn ~config:keeper.config ~keeper_name ~route ~chat_writer
          ~pending_continuation []
      in
      !read, Result.is_ok result
    in
    let slack = keeper.route and discord = discord () in
    let owner = Slack_turn_admission_laws.Allowed keeper.fx.admin_user_id in
    let decision = pair bool bool in
    save_patch keeper ~name:"channel" ~message_when:"writer:guest,linked_person"
      ~message_gate:"false" ();
    check decision "the guest meets the gate" (true, false) (resumes slack Guest);
    check decision "a linked person meets the same gate" (true, false) (resumes slack owner);
    check decision "Discord continues normally" (false, true) (resumes discord Not_slack);
    let wire gate =
      save_patch keeper ~name:"channel" ~message_when:"writer:stranger" ~message_gate:gate ()
    in
    wire "true";
    check decision "the guest needs an explicit match" (true, false) (resumes slack Guest);
    check decision "the owner uses the ordinary path" (false, true) (resumes slack owner);
    check decision "Discord is selected" (true, true) (resumes discord Not_slack);
    check decision "a gate shut during the wait is checked again" (true, false)
      (resumes ~meanwhile:(fun () -> wire "false") discord Not_slack);
    wire "true";
    check decision "a selected writer cannot fall through when the cable changes" (true, false)
      (resumes ~meanwhile:(fun () ->
         save_patch keeper ~name:"channel" ~message_when:"writer:guest" ()) discord Not_slack);
    wire "true";
    check decision "a disabled cable holds the selected turn" (true, false)
      (resumes ~meanwhile:(fun () ->
         save_patch keeper ~name:"channel" ~enabled:false ()) discord Not_slack);
    check (list string) "resuming never records a second arrival" [] (passages keeper "channel"))
;;

(* ---- the answer on its way out ---- *)

let verdict fields = `Assoc (List.map (fun (name, value) -> name, `String value) fields)
let passes = verdict [ "verdict", "pass" ]
let blocks = verdict [ "verdict", "block"; "reason", "secret" ]

(* The server's review, with a reviewer whose model reads what it is given into
   [read] and then sends [judgement] to the verdict tool. *)
let judged_by ?(meanwhile = fun () -> ()) ?(read = ref []) keeper judgement () =
  let review_drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
    meanwhile ();
    match
      List.find_opt
        (fun (tool : Agent_core.Tool.t) ->
          String.equal tool.Agent_core.Tool.schema.name Keeper_patch_walk_verdict.name)
        tools
    with
    | None -> fail "the reviewer was not given the verdict tool"
    | Some tool ->
      ignore (Agent_core.Tool.execute tool judgement : Agent_core.Types.tool_result);
      Ok Keeper_patch_walk_ending.Turn_ended
  in
  Ok
    { Patchbay_walk_host.fork = (fun (_ : unit -> unit) -> fail "an answer waits for its review")
    ; memory = (fun ~keeper:(_ : string) -> fail "this reviewer keeps no memory")
    ; run =
        (fun ~patch_id:_ ~run_id:_ _ ~memory:_ ~reviewer:_ ~event:_ ~record_tool_call:_ ->
          fail "an answer starts no walk")
    ; review_connector_answer =
        (fun ~patch_id ~reviewer ~event ~draft ~record_tool_call ->
          read := (event, draft) :: !read;
          Run.For_testing.review_connector_answer ~review_drive ~reviewer
            ~reviewer_host:(fun () ->
              Run.For_testing.host ~name:keeper_name ~runtime_id:"fixture.runtime" ~persona:""
                ~keeper_always_allow:false)
            ~pool:(Run.For_testing.pool ~max_concurrent:1)
            ~base_path:keeper.config.base_path ~config_dir:None ~patch_id ~event ~draft
            ~record_tool_call)
    }
;;

let nobody_judges () = fail "no walk is named for this answer"

let answer : Keeper_chat_slack_release.reply =
  { stage = Final_answer; text = "Tomorrow at three."; blocks = []; files = []; unavailable_files = 0 }
;;

(* What the adapter is told of [reply], and what the guest is told meanwhile. *)
let asked ?(ground = nobody_judges) ?(chat_writer = Slack_turn_admission_laws.Guest)
    ?(message = "When do we meet?") ?(reply = answer) keeper =
  let told = ref [] in
  let release =
    Path.release_answer ~ground ~config:keeper.config ~keeper_name ~chat_writer
      ~operation_id:"answer-1" ~message ~route:keeper.route
      ~tell:(fun text -> told := text :: !told)
  in
  let decided =
    match release with
    | None -> "not asked"
    | Some release ->
      (match release reply with
       | Ok () -> "goes"
       | Error (_ : string) -> "held")
  in
  decided, List.rev !told
;;

let outcome = pair string (list string)
let held_and_told = "held", [ Path.answer_not_sent_notice ]
let answers_of keeper = passages ~cable_id:"answer-to-reply" keeper

let a_guest_s_answer_goes_by_its_cable () =
  with_keeper (fun keeper ->
    check outcome "no patch" held_and_told (asked keeper);
    save_patch keeper ~name:"guests" ~enabled:false ();
    check outcome "a patch that is off" held_and_told (asked keeper);
    save_patch keeper ~name:"guests" ();
    check outcome "straight to the guest" ("goes", []) (asked keeper);
    let first = saved_revision keeper "guests" in
    List.iter
      (fun (who, chat_writer) ->
        check outcome who ("not asked", []) (asked ~chat_writer keeper))
      [ "a person the Keeper allows", Slack_turn_admission_laws.Allowed keeper.fx.admin_user_id

      ; "links off", Slack_turn_admission_laws.Links_off
      ; "no environment", Slack_turn_admission_laws.No_environment
      ; "a turn from elsewhere", Slack_turn_admission_laws.Not_slack
      ];
    save_patch keeper ~name:"guests"
      ~by:(Owner (Authz_types.User_id.to_string keeper.fx.worker_user_id)) ();
    check outcome "a patch that may not open the Keeper" held_and_told (asked keeper);
    check (list string) "one line for each answer that had a cable"
      [ "connector_answer answer-1 -> channel reply of luna answer-1"
      ; "connector_answer answer-1 -> channel reply of luna operator_patch_required"
      ]
      (passages ~cable_id:"answer-to-reply"
         ~revisions:[ first; saved_revision keeper "guests" ] keeper "guests"))
;;

let a_reviewed_answer_goes_only_when_it_passes () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ~reviewed:true ();
    check outcome "passed" ("goes", []) (asked ~ground:(judged_by keeper passes) keeper);
    check outcome "blocked" held_and_told (asked ~ground:(judged_by keeper blocks) keeper);
    check outcome "no verdict the tool takes" held_and_told
      (asked ~ground:(judged_by keeper (verdict [ "verdict", "maybe" ])) keeper);
    check outcome "no server to review on" held_and_told
      (asked ~ground:(fun () -> Error "no server switch takes work") keeper);
    check (list string) "one line for each"
      [ "connector_answer answer-1 -> channel reply of luna answer-1"
      ; "connector_answer answer-1 -> channel reply of luna refused"
      ; "connector_answer answer-1 -> channel reply of luna refused"
      ; "connector_answer answer-1 -> channel reply of luna refused"
      ]
      (answers_of keeper "guests"))
;;

let accepting_a_message_and_sending_its_answer_are_independent () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"channel" ~message_when:"writer:guest" ~message_gate:"true"
      ~answer_when:"writer:stranger" ~answer_gate:"false" ();
    check string "the guest can submit a request" "into the turn" (arrives keeper);
    check outcome "its answer has no matching cable" held_and_told (asked keeper);
    check (list string) "no draft is attributed to another writer's cable" []
      (answers_of keeper "channel");
    check outcome "an unselected owner has no draft to hold" ("not asked", [])
      (asked ~chat_writer:(Allowed keeper.fx.admin_user_id) keeper);
    save_patch keeper ~name:"channel" ~answer_when:"writer:guest" ~answer_gate:"false"
      ~reviewed:true ();
    check outcome "a closed gate never calls the reviewer" held_and_told (asked keeper))
;;

let revocation_before_review_keeps_the_draft_private () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"channel" ~reviewed:true ();
    let release =
      Path.release_answer ~ground:nobody_judges ~config:keeper.config ~keeper_name
        ~chat_writer:Guest ~operation_id:"answer-2" ~message:"When do we meet?"
        ~route:keeper.route ~tell:(fun _ -> fail "the guest is no longer admitted")
    in
    revoke keeper;
    match release with
    | None -> fail "the channel answer was not held"
    | Some release -> check bool "the reviewer is never asked" true (Result.is_error (release answer)))
;;

let unreadable_wiring_never_selects_the_ordinary_route () =
  with_keeper (fun keeper ->
    let config = keeper.config in
    let folder = patches_dir keeper in
    Fs_compat.mkdir_p folder;
    let file = Filename.concat folder "channel.toml" in
    Fs_compat.save_file_atomic file "[patch" |> require Fun.id;
    let closed route chat_writer =
      match Path.open_turn ~config ~keeper_name ~route ~chat_writer
              ~pending_continuation:(fun () -> fail "a rejected scan needs no checkpoint") [] with
      | Error (Path.No_connector_path _) -> ()
      | Ok () | Error (Path.Writer_refused _ | Path.Continuation_unread _) ->
        fail "an unreadable cable was treated as absent"
    in
    let linked = Slack_turn_admission_laws.Allowed keeper.fx.admin_user_id in
    let room = registered_route keeper.fx ~user_id:owner ~expected:None in
    closed room linked;
    closed (discord ()) Not_slack;
    let draft route chat_writer =
      Keeper_connector_answer.release_draft ~ground:nobody_judges ~config ~keeper_name ~route
        ~chat_writer ~operation_id:"held" ~message:"question"
    in
    let drafts = [ draft room linked; draft (discord ()) Not_slack ] in
    let to_the_guest = draft keeper.route Guest in
    check bool "nor does a tool's text go" true
      (Result.is_error
         (Keeper_connector_answer.release_post ~ground:nobody_judges ~config ~keeper_name
            ~operation_id:"held" ~message:"question" (discord ()) ~draft:answer.text));
    save_patch keeper ~name:"channel" ();
    List.iter (function
      | None -> fail "unreadable wiring allowed a preview"
      | Some release -> check bool "no retroactive release after repair" true
          (Result.is_error (release ~draft:answer.text))) drafts;
    check bool "a guest's answer waits on any wiring and meets the repaired cable" true
      (match to_the_guest with
       | Some release -> Result.is_ok (release ~draft:answer.text)
       | None -> false);
    check bool "the next unguarded reply streams" true
      (Option.is_none (draft (discord ()) Not_slack)))
;;

let discord_review_rechecks_the_selected_writer_gate_and_walk () =
  with_keeper (fun keeper ->
    let wire = save_patch keeper ~name:"channel" ~reviewed:true in
    let request ~ground =
      Keeper_connector_answer.release_draft ~ground ~config:keeper.config ~keeper_name
        ~chat_writer:Not_slack ~operation_id:"discord-1" ~message:"When do we meet?"
        ~route:(discord ())
    in
    wire ~answer_when:"writer:guest,linked_person" ();
    check bool "an unselected Discord author streams normally" true
      (Option.is_none (request ~ground:nobody_judges));
    let change label meanwhile expected =
      wire ~answer_when:"writer:stranger" ~answer_gate:"true" ();
      let read = ref [] in
      let ground = judged_by ~meanwhile ~read keeper passes in
      match request ~ground with
      | None -> fail "the selected draft was not held"
      | Some release ->
        check bool label expected (Result.is_ok (release ~draft:answer.text));
        check (list (pair string string)) "one review of this message and answer"
          [ "When do we meet?", answer.text ] !read
    in
    change "a closed gate" (wire ~answer_gate:"false") false;
    change "an unreadable gate" (wire ~answer_gate:"not(") false;
    change "a new writer selection" (wire ~answer_when:"writer:guest") false;
    change "a different walk under the same ID"
      (wire ~review_instruction:"Check the new policy.") false;
    change "the reviewer was removed" (save_patch keeper ~name:"channel") false;
    change "the patch was turned off" (wire ~enabled:false) false;
    change "the same walk still guards this writer"
      (wire ~answer_when:"writer:guest,stranger" ~answer_gate:"not(false)") true)
;;

(* ---- a text without an adapter ---- *)

(* An observed channel message of the Keeper's owner, as it wakes a turn: the
   route names no workspace of the writer. *)
let overheard (fx : F.t) =
  match registered_route fx ~user_id:owner ~expected:None with
  | Keeper_continuation_channel.Slack { registration = Some registration; _ } ->
    let route =
      Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some team)
        ~channel_id:"C0ROOM1" ~thread_ts:(Some thread) ~user_id:owner
      |> require Fun.id
    in
    Keeper_continuation_channel.with_slack_registration route registration |> require Fun.id
  | _ -> fail "the owner's route has no registration"
;;

(* The posting tool of a turn that no chat adapter answers for, as a woken one
   is. Only the requests to Discord and Slack are replaced. *)
let posted ~ground keeper route =
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String keeper_name; "trace_id", `String "post-trace"
         ; "always_allow", `Bool true ])
    |> require Fun.id
  in
  (* The approved input of a Slack text carries the blocks it is sent as. *)
  let connector, channel_id, blocks =
    match (route : Keeper_continuation_channel.t) with
    | Discord { channel_id; _ } -> "discord", channel_id, None
    | Slack { channel_id; _ } ->
      ( "slack"
      , channel_id
      , Some (Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] answer.text) )
    | _ -> fail "the posting tool has no conversation there"
  in
  let post =
    Keeper_connector_post_replay.connector_post_gate_input ~connector ~channel_id
      ~content:answer.text ~mention_user_ids:[] ?blocks ()
    |> Keeper_connector_post_replay.connector_post_replay_of_gate_input
    |> require Fun.id
  in
  let sent = ref false in
  let result =
    Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
      ~config:keeper.config ~meta ~continuation_channel:route
      ~release_post:
        (Keeper_connector_answer.release_post ~ground ~config:keeper.config ~keeper_name
           ~operation_id:"post-1" ~message:"When do we meet?")
      ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
                      ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
        sent := true;
        Ok "909")
      ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
        sent := true;
        Ok None)
      post
  in
  match result.disposition, !sent with
  | Tool_result.Completed (), true -> "sent"
  | Tool_result.Failed _, false
    when result.failure_effect_disposition = Tool_result.Proven_pre_effect -> "held"
  | _ -> fail result.raw_output
;;

let a_post_waits_for_the_cable_of_the_reply () =
  with_keeper (fun keeper ->
    let linked = registered_route keeper.fx ~user_id:owner ~expected:None in
    let everywhere label want ground =
      List.iter
        (fun (where, route) ->
          check string (where ^ ", " ^ label) want (posted ~ground keeper route))
        [ "a Discord conversation", discord (); "a linked person's", linked
        ; "an observed message's", overheard keeper.fx ]
    in
    let answers = "writer:stranger,linked_person" in
    everywhere "without a cable" "sent" nobody_judges;
    save_patch keeper ~name:"channel" ~answer_when:"writer:guest" ~answer_gate:"false" ();
    everywhere "by a cable for somebody else" "sent" nobody_judges;
    save_patch keeper ~name:"channel" ~answer_when:answers ~answer_gate:"false" ();
    everywhere "by a closed gate" "held" nobody_judges;
    save_patch keeper ~name:"channel" ~answer_when:answers ~reviewed:true ();
    let read = ref [] in
    everywhere "blocked by its reviewer" "held" (judged_by ~read keeper blocks);
    everywhere "passed by its reviewer" "sent" (judged_by ~read keeper passes);
    check int "each text is read once" 6 (List.length !read);
    List.iter
      (fun (event, draft) ->
        check string "beside the request it answers" "When do we meet?" event;
        check bool "and whole" true (Astring.String.is_infix ~affix:answer.text draft))
      !read;
    let disconnect () =
      get
        (Authz_slack_link.unlink keeper.fx.zone ~person:keeper.fx.admin_user_id keeper.owner_link)
    in
    check string "the writer left while the reviewer read" "held"
      (posted ~ground:(judged_by ~meanwhile:disconnect keeper passes) keeper linked))
;;

(* The guest's own cable is open here, and still only the final reply takes
   it. *)
let a_guest_takes_no_post_by_any_cable () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ();
    check bool "an open cable carries the reply alone" true
      (Result.is_error
         (Keeper_connector_answer.release_post ~ground:nobody_judges ~config:keeper.config
            ~keeper_name ~operation_id:"post-1" ~message:"When do we meet?" keeper.route
            ~draft:answer.text));
    check (list string) "so the cable has no line" [] (answers_of keeper "guests"))
;;

(* A partial approval read can return no visible requests and one read
   error. Neither approval_clear nor its negation is then known. *)
let install_damaged_queue ~base_path =
  let module Queue = Keeper_approval_queue in
  let snapshot = Queue.For_testing.durable_snapshot_json ~base_path |> require Fun.id in
  let fields = Yojson.Safe.Util.to_assoc snapshot |> List.remove_assoc "pending" in
  let damaged = `Assoc (("pending", `List [ `String "unreadable request" ]) :: fields) in
  let path = Queue.For_testing.pending_store_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file_atomic path (Yojson.Safe.to_string damaged) |> require Fun.id;
  let _report =
    Queue.install_persistence ~base_path
    |> require Keeper_approval_queue_result.install_error_to_string
  in
  let entries, errors =
    Queue.list_pending_entries_with_read_errors_for_workspace ~base_path
    |> require Keeper_approval_queue_result.storage_error_to_string
  in
  check (pair int int) "one unreadable request" (0, 1) (List.length entries, List.length errors)
;;

let a_damaged_approval_queue_stops_reviewed_replies () =
  with_keeper (fun keeper ->
    let base_path = keeper.config.base_path in
    let meanwhile () = install_damaged_queue ~base_path in
    Fun.protect ~finally:Keeper_approval_queue.For_testing.reset_runtime_state (fun () ->
      save_patch keeper ~name:"channel" ~message_gate:"not(approval_clear)"
        ~answer_gate:"approval_clear" ~reviewed:true ();
      check outcome "an unread gate holds an otherwise approved draft" held_and_told
        (asked ~ground:(judged_by ~meanwhile keeper passes) keeper);
      check string "negation preserves unread" "channel is closed: gate_unread" (arrives keeper);
      check (list string) "the passage records a gate error"
        [ "connector_answer answer-1 -> channel reply of luna gate_unread" ]
        (answers_of keeper "channel")))
;;

(* The uri library raises on this host. The raise ended the review, and the
   answer was not sent. *)
let a_link_that_cannot_be_read_does_not_stop_the_review () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"channel" ~reviewed:true ();
    let read = ref [] in
    let link = "https://99999999999999999999.example.org/plan" in
    check outcome "the answer goes" ("goes", [])
      (asked ~ground:(judged_by ~read keeper passes) ~message:("What is " ^ link ^ " about?")
         ~reply:{ answer with text = "I could not open " ^ link } keeper);
    check (list (pair string string)) "the reviewer reads what stands beside it"
      [ "What is [link] about?", "I could not open [link]" ] !read)
;;

(* The uri library ends this host after its fourth number. *)
let the_reviewer_reads_the_server_a_link_names () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"channel" ~reviewed:true ();
    let read = ref [] in
    let reply : Keeper_chat_slack_release.reply =
      { answer with text = "It is at https://192.0.2.7.example.org/plan?d=agenda" }
    in
    check outcome "the answer goes" ("goes", [])
      (asked ~ground:(judged_by ~read keeper passes) ~reply keeper);
    check (list string) "the reviewer reads the link the guest gets" [ reply.text ]
      (List.map snd !read))
;;

(* What the reviewer is not shown goes to the guest unread. *)
let the_reviewer_reads_all_the_guest_would_be_shown () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ~reviewed:true ();
    let block title =
      Keeper_chat_review.Link
        { destination = Keeper_chat_review.destination "https://example.org/plan"
        ; title; description = None }
    in
    let file : Keeper_chat_slack_release.file =
      { filename = "plan.mp3"
      ; title = Some "the spoken plan"
      ; content_type = "audio/mpeg"
      ; size_bytes = 48213
      ; stand_in = Some (block "what the voice says")
      }
    in
    let read = ref [] in
    let ground = judged_by ~read keeper passes in
    check outcome "with a link and a file" ("goes", [])
      (asked ~ground ~reply:{ answer with blocks = [ block "the link" ]; files = [ file ] } keeper);
    check outcome "files alone" ("goes", [])
      (asked ~ground ~reply:{ answer with text = ""; files = [ file ] } keeper);
    match List.rev !read with
    | [ (event, whole); ((_ : string), alone) ] ->
      check string "it judges the answer to what the guest wrote" "When do we meet?" event;
      List.iter
        (fun (what, draft, shown) ->
          List.iter
            (fun part ->
              check bool (what ^ ": " ^ part) true (Astring.String.is_infix ~affix:part draft))
            shown)
        [ "all of it", whole, [ "Tomorrow at three."; "the link"; "plan.mp3"; "the spoken plan"
                              ; "audio/mpeg"; "48213"; "what the voice says" ]
        ; "the files", alone, [ "plan.mp3"; "what the voice says" ]
        ]
    | [] | [ _ ] | _ :: _ :: _ :: _ -> fail "each answer is reviewed once")
;;

let the_reviewer_never_receives_channel_resources () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"channel" ~reviewed:true ();
    let read = ref [] in
    let ground = judged_by ~read keeper passes in
    (* Nobody decides on what the guest wrote, so a header's whole line goes. *)
    let message =
      "Read <https://example.org/input?sig=secret-input|the agenda> with Bearer abc123def456 today.\n\
       Cookie: first-private then-private last-private"
    in
    let file : Keeper_chat_slack_release.file =
      { filename = "/internal-storage/" ^ String.make 64 'd' ^ ".mp3"
      ; title = Some "Narration"
      ; content_type = "audio/mpeg"
      ; size_bytes = 182
      ; stand_in = Some (Audio { message_text = "Summary /api/v1/voice/audio/private-audio" })
      }
    in
    let reply : Keeper_chat_slack_release.reply =
      { stage = Final_answer
      ; text = "See <https://example.org/result?sig=secret-query|the result>"
      ; blocks =
          [ Image { destination = Keeper_chat_review.destination "attachment://private-source"
                  ; caption = Some "Coverage /api/v1/media/private-image" }
          ; Link { destination = Keeper_chat_review.destination "https://user:pass@example.org/plan?d=agenda"
                 ; title = "Plan"; description = Some "Authorization: Bearer private7header9" } ]
      ; files = [ file ]
      ; unavailable_files = 2
      }
    in
    check outcome "released" ("goes", []) (asked ~ground ~message ~reply keeper);
    match !read with
    | [ (event, draft) ] ->
      check int "each missing file has only an anonymous marker" 2
        (String.split_on_char '\n' draft
         |> List.filter (String.equal {|{"type":"file_unavailable"}|})
         |> List.length);
      check bool "the request label remains" true (Astring.String.is_infix ~affix:"the agenda" event);
      check bool "request destination remains" true
        (Astring.String.is_infix ~affix:"https://example.org/input?sig=[credential]" event);
      List.iter (fun affix -> check bool "visible detail" true (Astring.String.is_infix ~affix draft))
        [ "the result"; "Coverage"; "Plan"; "Narration"; "audio/mpeg"; "182"; "Summary"
        ; "https://example.org/result?sig=[credential]"; "https://example.org/plan?d=agenda" ];
      List.iter
        (fun affix -> check bool "private resource" false (Astring.String.is_infix ~affix (event ^ draft)))
        [ "secret-input"; "abc123def456"; "first-private"; "then-private"; "last-private"; "user:pass"
        ; "secret-query"; "private-audio"; "private-image"; "private-source"; "private7header9"
        ; "internal-storage"; String.make 64 'd' ]
    | _ -> fail "one complete review was expected")
;;

let notice_failures () =
  let count outcome =
    Otel_metric_store_core.metric_value_or_zero
      Otel_transport_metric_names.metric_slack_inbound_dispatch
      ~labels:[ "outcome", Slack_observability.inbound_outcome_label outcome ] ()
  in
  count Slack_observability.Gate_error, count Slack_observability.Reply_send_error
;;

let a_late_notice_belongs_to_the_original_invitation () =
  with_keeper (fun keeper ->
    let queued keeper ts =
      send keeper ts "hello";
      queued_row keeper ts
    in
    let denied, failed_posts = notice_failures () in
    let old = queued keeper "1710000000.000981" in
    let started, start = Eio.Promise.create () and resume, release = Eio.Promise.create () in
    let drained, finish = Eio.Promise.create () and posted = ref [] in
    let post ~keeper_name:_ ~token:_ ~authorize _ ~text =
      check bool "authorized when dispatched" true (authorize ());
      if String.equal text "first" then (
        Eio.Promise.resolve start ();
        Eio.Promise.await resume);
      if String.equal text "failed" then Error (Slack_rest_client.Other "test refusal")
      else (
        posted := text :: !posted;
        if String.equal text "current" then Eio.Promise.resolve finish ();
        Ok ())
    in
    let shown = ref [] in
    let react ~token:_ ~authorize (target : Reactions.target) _ _ =
      check bool "authorized when marked" true (authorize ());
      shown := target.message_ts :: !shown;
      Ok ()
    in
    Eio.Switch.run @@ fun sw ->
    let reactions = Reactions.start_with ~post ~react ~sw ~clock:keeper.real_clock in
    let tell = Reactions.tell reactions ~keeper_name in
    let failed (operation : Op.t) issue =
      let failure : Op.failure =
        { kind = Turn_exception; issue; detail = "internal"; outcome_ref = None }
      in
      let state = Op.Failed { completed_at = 1.; failure } in
      { operation with state }
    in
    let project ?settled operation issue =
      Reactions.project ?settled reactions ~keeper_name [ failed operation issue ]
    in
    let await barrier =
      match Eio.Time.with_timeout keeper.real_clock 20. (fun () -> Ok (Eio.Promise.await barrier)) with
      | Ok () -> ()
      | Error `Timeout -> fail "notice queue did not advance"
    in
    tell old "first";
    await started;
    tell old "old";
    project ~settled:old.operation_id old (Some (Explain Timeout));
    revoke keeper;
    let let_in = grant_guest ~id:"replacement" keeper.fx in
    let fresh = { keeper with let_in; route = conversation keeper.fx let_in } in
    let current = queued fresh "1710000000.000982" in
    project current (Some (Explain Timeout));
    project ~settled:old.operation_id current (Some (Explain Timeout));
    List.iter (project ~settled:current.operation_id current)
      [ None; Some (Explain Interrupted); Some Check_effect; Some Already_done ];
    let claimed = failed current (Some (Explain Timeout)) in
    let settle = Reactions.project ~settled:current.operation_id reactions ~keeper_name in
    (* Only a matching head may report the shared outcome. *)
    settle [ failed old (Some (Explain Timeout)); claimed ];
    tell current "boundary";
    (* A checkpoint and the final turn have the same operation id. A
       refusal of its media does not settle the later attempt. *)
    let checkpoint =
      { answer with stage = Intermediate; text = ""
      ; blocks = [ Link { destination = Keeper_chat_review.destination "https://example.org/plan"
                        ; title = "Private draft"; description = None } ] }
    in
    (match Path.release_answer ~ground:nobody_judges ~config:fresh.config ~keeper_name
       ~route:fresh.route ~chat_writer:Guest ~operation_id:(Op.Operation_id.to_string current.operation_id)
       ~message:"hello" ~tell:(tell current) with
     | None -> fail "a guest checkpoint requires a path"
     | Some release ->
       check bool "held before posting" true (Result.is_error (release checkpoint)));
    let intermediate = Keeper_chat_run_signal.withheld_notice Intermediate in
    check bool "an intermediate refusal does not announce final failure" false
      (String.equal intermediate Path.answer_not_sent_notice);
    settle [ claimed; claimed ];
    tell current "failed";
    tell current "current";
    Eio.Promise.resolve release ();
    await drained;
    check (list string) "only the current settled turn without effects is explained"
      [ "first"; "boundary"; intermediate; Path.answer_not_sent_notice; "current" ] (List.rev !posted);
    check (list string) "no mark on the message of the earlier invitation"
      [ "1710000000.000982" ] (List.sort_uniq String.compare !shown);
    check (pair (float 0.) (float 0.)) "the two withdrawn notices and one failed send"
      (denied +. 2., failed_posts +. 1.) (notice_failures ()))
;;

let a_guest_let_out_meanwhile_gets_nothing () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ~reviewed:true ();
    let let_out () = revoke keeper in
    check outcome "the answer passed, and nobody is there to get it" ("held", [])
      (asked ~ground:(judged_by ~meanwhile:let_out keeper passes) keeper);
    check (list string) "the line says it did not go"
      [ "connector_answer answer-1 -> channel reply of luna refused" ]
      (answers_of keeper "guests"))
;;

let a_new_invitation_cannot_inherit_a_reply_or_notice () =
  with_keeper (fun keeper ->
    start_turns keeper;
    let ts = "1710000000.000101" in
    send keeper ts "before the path";
    check string "no path" refused (ending keeper ts);
    check (list string) "one authorized notice" [ the_notice ] (told keeper);
    let retry =
      match !(keeper.notice_authority) with
      | Some authorize -> authorize
      | None -> fail "notice has no per-attempt check"
    in
    check bool "the original invitation can receive its notice" true (retry ());
    save_patch keeper ~name:"guests" ~reviewed:true ();
    check bool "same grant" true
      (Keeper_continuation_channel.same_route keeper.route (conversation keeper.fx keeper.let_in));
    let replacement = ref None in
    let invite_again () =
      Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
      |> require Authz_write.error_to_string;
      let fresh = grant_guest ~id:"replacement-guest" keeper.fx in
      replacement := Some (conversation keeper.fx fresh)
    in
    check outcome "a second grant cannot accept an earlier review" ("held", [])
      (asked ~ground:(judged_by ~meanwhile:invite_again keeper passes) keeper);
    check bool "no notice retry on the new grant" false (retry ());
    let current = match !replacement with Some route -> route | None -> fail "review did not run" in
    check bool "do not batch old and fresh grants" false
      (Keeper_continuation_channel.same_route keeper.route current);
    let live = Runtime_account_access.Multi_account_zone keeper.fx.zone in
    let permit check route = check live ~keeper:keeper_name ~app_workspace:(Some team) route in
    check bool "new grant may receive its own released answer" true
      (permit Slack_sender_access.may_post_guest_reply current);
    check bool "no pending answer crosses invitations" false
      (permit Slack_sender_access.may_post_guest_reply keeper.route);
    check bool "no owner response" false (permit Slack_sender_access.may_post_reply current);
    check bool "no approval prompt" false (permit Slack_sender_access.may_post_approval current))
;;

(* A record the read-only log does not take stops the log, and the zone answers
   for no one until the process starts again. The superuser writes whatever the
   mode is. A stopped zone cannot vouch for a notice either. *)
let an_answer_is_held_while_the_zone_cannot_be_read () =
  if Unix.geteuid () = 0 then skip ();
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ~reviewed:true ();
    let log = keeper.fx.log_path in
    let stop_the_log () =
      Unix.chmod log 0o400;
      Fun.protect
        ~finally:(fun () -> Unix.chmod log 0o600)
        (fun () ->
          match
            Authz_slack_guest.revoke keeper.fx.zone ~author:keeper.fx.admin_user_id keeper.let_in
          with
          | Ok () -> fail "the read-only log took the revoke"
          | Error (_ : Authz_write.error) -> ())
    in
    check outcome "the answer passed, and who would get it cannot be read" ("held", [])
      (asked ~ground:(judged_by ~meanwhile:stop_the_log keeper passes) keeper);
    check (list string) "the line says it did not go"
      [ "connector_answer answer-1 -> channel reply of luna refused" ]
      (answers_of keeper "guests"))
;;

(* The Patchbay shows why an answer did not go. A zone that could not be read
   is for the operator to mend, and a guest let out is not. *)
let a_zone_that_cannot_be_read_is_not_a_guest_let_out () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"guests" ();
    let held_for access =
      match
        Patchbay_connector_gate.follow_connector_answer ~writer:Guest ~ground:nobody_judges ~config:keeper.config
          ~keeper_name ~operation_id:"answer-1" ~event:"When do we meet?"
          ~draft:"Tomorrow at three." ~access:(fun () -> access)
      with
      | Error (Patchbay_connector_gate.Connector_answer_stays { patch_id; why }) ->
        check string "by its own patch" "guests" patch_id;
        why
      | Error (Patchbay_connector_gate.Connector_answer_path_shut _) | Ok () ->
        fail "the answer was not held at the send"
    in
    check bool "let out" true (held_for Patch_walk_laws.Let_out = Patch_walk_laws.Held_let_out);
    check bool "not read" true
      (held_for Patch_walk_laws.Access_unread = Patch_walk_laws.Held_access_unread))
;;

(* ---- the patch made when a guest is let in ---- *)

let stored keeper =
  let ({ active_patches; refused_patches = _ } : Patchbay_toml.scan_result) =
    Patchbay_toml.scan_dir ~config_root:(Filename.dirname (patches_dir keeper))
  in
  List.map
    (fun (patch : Patchbay_toml.patch_doc) ->
      Printf.sprintf "%s %s, of %s" patch.id
        (if patch.enabled then "on" else "off")
        (match patch.authority with
         | Patchbay_toml.Operator_authority -> "the operator"
         | Owned owner -> Patchbay_toml.Owner.to_string owner
         | Shared -> "nobody"))
    active_patches
;;

let open_path ?(at = keeper_name) keeper ~author =
  match
    Server_slack_guest_patch.open_path ~base_path:keeper.config.base_path ~zone:keeper.fx.zone
      ~author
      (get (Authz_types.Engine_name.of_string at))
  with
  | Ok () -> "open"
  | Error Slack_guest_routes.Not_the_granter -> "not the granter"
  | Error Slack_guest_routes.Patches_refused -> "a patch was refused"
  | Error Slack_guest_routes.Patch_not_saved -> "not saved"
;;

let a_keeper_without_a_path_gets_the_template_s () =
  with_keeper (fun keeper ->
    let admin = keeper.fx.admin_user_id and person = keeper.fx.worker_user_id in
    F.create_person_keeper keeper.fx ~owner:person ~keeper_id:"nova-keeper" ~engine_name:"nova";
    F.create_person_keeper keeper.fx ~owner:person ~keeper_id:"dotted-keeper"
      ~engine_name:"nova.of_two";
    ignore (F.register_slack_owner keeper.fx ~keeper:"nova" ~owner:person ~team
      ~user:"U0NOVA" ~app_id:"A0NOVA");
    ignore (F.register_slack_owner keeper.fx ~keeper:"nova.of_two" ~owner:person ~team
      ~user:"U0DOTTED" ~app_id:"A0DOTTED");
    check string "an operator's Keeper" "open" (open_path keeper ~author:admin);
    check string "takes its guests' messages" "into the turn" (arrives keeper);
    check string "a person's Keeper" "open" (open_path ~at:"nova" keeper ~author:person);
    check string "takes them too" "into the turn" (arrives ~at:"nova" keeper);
    let rules keeper_name =
      match Patchbay_toml.outside_text_rules_for
              ~config_root:(Filename.dirname (patches_dir keeper)) ~keeper_name with
      | Rules_read rows -> rows
      | Rules_unread -> Alcotest.fail "could not read the installed policy"
    in
    let module V = Outside_text_vocabulary in
    (match rules keeper_name with
     | [row] ->
       let names project values = List.map project values |> List.sort String.compare in
       check (list string) "all known channel writers survive a change of standing"
         (names V.standing
            (List.filter (fun writer -> writer <> Outside_text_laws.Unknown) V.channel_writers))
         (names V.standing row.rule_writers);
       check (list string) "ask before acting outside the conversation"
         (names V.effect_name V.outward_effects) (names V.effect_name row.rule_ask)
     | [] | _ :: _ -> Alcotest.fail "expected one rule for the operator Keeper");
    check int "a person cannot install an operator policy" 0 (List.length (rules "nova"));
    let owned = Authz_types.User_id.to_string person in
    let made =
      [ "connector-path-luna on, of the operator"; "connector-path-nova on, of " ^ owned ]
    in
    check (list string) "one patch each, of who saved it" made (stored keeper);
    check (list string) "the next guest makes no other" [ "open"; "open" ]
      [ open_path keeper ~author:admin; open_path ~at:"nova" keeper ~author:person ];
    check (list string) "the same patches" made (stored keeper);
    let module Rows = Masc_test_deps.Audit_rows in
    check (list (pair string string)) "an audit row says who let the first guest in"
      [ Authz_types.User_id.to_string admin, {|{"patch_id":"connector-path-luna"}|}
      ; owned, {|{"patch_id":"connector-path-nova"}|}
      ]
      (Rows.read keeper.config
       |> List.filter (Rows.has_action Audit_log.(Patch Save_patch))
       |> List.map (fun (row : Rows.row) -> row.agent_id, Yojson.Safe.to_string row.details));
    check string "a name no patch id takes" "open"
      (open_path ~at:"nova.of_two" keeper ~author:person);
    check string "takes them as well" "into the turn" (arrives ~at:"nova.of_two" keeper))
;;

let approval_rules_follow_registration_and_enabled_patches () =
  with_keeper (fun keeper ->
    let module Store = Patchbay_patch_store in
    let module T = Patchbay_toml in
    let base_path = keeper.config.base_path and author = keeper.fx.admin_user_id in
    let config_root = Store.config_root_of keeper.config in
    let rules keeper_name =
      match T.outside_text_rules_for ~config_root ~keeper_name with
      | Rules_read rows -> List.length rows
      | Rules_unread -> fail "unreadable approval table"
    in
    let other = "desk" in
    let caller = T.Operator (T.Owner.of_string (Authz_types.User_id.to_string author)) in
    let save ~replaces (doc : T.patch_doc) enabled =
      let toml = T.to_toml_string { doc with enabled } in
      Store.save ~config:keeper.config ~caller ~id:doc.id ~toml ~replaces
    in
    let saved = function
      | Store.Saved patch -> patch
      | _ -> fail "could not save the operator's template"
    in
    let power current enabled =
      save ~replaces:(Store.Revision (Store.revision current)) current enabled |> saved
    in
    let guard =
      let template =
        List.find
          (fun (t : Patchbay_templates.template) -> String.equal t.patch.id "outside-text-guard")
          (Patchbay_templates.shipped ()).templates
      in
      Patchbay_reseat.reseat ~seat:(Patchbay_first_class.Mod_keeper "host")
        ~occupant:(Mod_keeper other) template.patch
      |> require Patchbay_reseat.refusal_to_string
    in
    let meta =
      Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String other ]) |> require Fun.id
    in
    let live () =
      ignore (Keeper_registry.For_testing.register ~base_path other meta);
      check bool "second Keeper is running" true (Keeper_registry.is_running ~base_path other)
    in
    let stop () = Keeper_registry.For_testing.unregister ~base_path other in
    Fun.protect ~finally:stop (fun () ->
      live ();
      (match save ~replaces:Store.Nothing guard true with
       | Store.Save_validation_failure _ -> ()
       | _ -> fail "a running Keeper alone does not establish registration");
      F.register_operator_keeper keeper.fx other;
      ignore (F.register_slack_owner keeper.fx ~keeper:other ~owner:author ~team
        ~user:"U0DESKOWNER" ~app_id:"A0DESK");
      check string "the first Keeper" "open" (open_path keeper ~author);
      check string "the second Keeper" "open" (open_path ~at:other keeper ~author);
      stop ();
      check bool "no live registry entry" false (Keeper_registry.is_registered ~base_path other);
      let guard = save ~replaces:Store.Nothing guard true |> saved in
      check string "approval leaves the route in place" "into the turn" (arrives ~at:other keeper);
      check (pair int int) "rules belong to separate Keepers" (1, 2) (rules keeper_name, rules other);
      let patch =
        List.find (fun (patch : T.patch_doc) -> String.equal patch.id "connector-path-desk")
          (T.scan_dir ~config_root).active_patches
      in
      let off = power patch false in
      check string "another invite cannot enable it" "open" (open_path ~at:other keeper ~author);
      check (pair int int) "standalone approval stays on" (1, 1) (rules keeper_name, rules other);
      check string "the second path stays off" "connector-path-desk is off" (arrives ~at:other keeper);
      ignore (power guard false);
      check (pair int int) "only the first rule applies" (1, 0) (rules keeper_name, rules other);
      ignore (power off true);
      check (pair int int) "registration survives stopping" (1, 1) (rules keeper_name, rules other);
      live ();
      check string "the same path after restart" "into the turn" (arrives ~at:other keeper)))
;;

let read_path_state keeper =
  Server_slack_guest_patch.path_state ~base_path:keeper.config.base_path
    (get (Authz_types.Engine_name.of_string keeper_name))
;;

let path_state keeper =
  match read_path_state keeper with
  | Slack_guest_routes.Path_open _
    -> "open"
  | Path_not_wired -> "not wired"
  | Path_off { patch_id } -> patch_id ^ " is off"
  | Path_writer_filtered { patch_id } -> patch_id ^ " leaves guests out"
  | Path_not_vouched { patch_id } -> patch_id ^ " may not open it"
  | Path_unreadable files ->
    String.concat ", "
      (List.map
         (fun ({ patch; reason } : Slack_guest_routes.refused_file) -> patch ^ ": " ^ reason)
         files)
;;

let disjoint_writers_share_a_keeper () =
  with_keeper (fun keeper ->
    let wire ?(enabled = true) ~guest ~other () =
      save_patch keeper ~name:other ~message_when:"writer:stranger,bot"
        ~answer_when:"writer:stranger" ~message_gate:"false" ~answer_gate:"false" ();
      save_patch keeper ~name:guest ~enabled ~message_when:"writer:guest"
        ~answer_when:"writer:guest,linked_person" ~reviewed:true ()
    in
    let run guest other =
      wire ~guest ~other ();
      check string "the guest card reads the selected path" "open" (path_state keeper);
      check string "only the guest's request gate" "into the turn" (arrives keeper);
      check outcome "its own reviewer" ("goes", []) (asked ~ground:(judged_by keeper passes) keeper);
      let request =
        Keeper_connector_answer.release_draft ~ground:nobody_judges ~config:keeper.config ~keeper_name
          ~chat_writer:Not_slack ~operation_id:"discord-2" ~message:"When do we meet?"
          ~route:(discord ())
      in
      match request with
      | None -> fail "the other writer's closed gate was lost"
      | Some release ->
        check bool "the other writer cannot borrow the guest's review" true
          (Result.is_error (release ~draft:answer.text))
    in
    run "a" "b";
    run "b" "a";
    let ground = judged_by ~meanwhile:(wire ~guest:"a" ~other:"b") keeper passes in
    check outcome "a new path needs its own review" held_and_told (asked ~ground keeper);
    wire ~enabled:false ~guest:"a" ~other:"b" ();
    check string "the card names the disabled path for this writer" "a is off" (path_state keeper);
    check string "no other path takes its place" "a is off" (arrives keeper);
    save_patch keeper ~name:"a" ~message_when:"writer:guest" ~answer_when:"writer:guest" ();
    save_patch keeper ~name:"conflict" ~message_when:"writer:guest" ~answer_when:"writer:guest" ();
    check string "a manual conflict cannot select a winner" "unreadable" (arrives keeper);
    check outcome "an ambiguous answer is withheld" held_and_told (asked keeper))
;;

let the_card_reads_how_the_path_stands () =
  with_keeper (fun keeper ->
    check string "before any code" "not wired" (path_state keeper);
    save_patch keeper ~name:"guests" ();
    check string "wired" "open" (path_state keeper);
    save_patch keeper ~name:"guests" ~enabled:false ();
    check string "turned off" "guests is off" (path_state keeper);
    Out_channel.with_open_bin (Filename.concat (patches_dir keeper) "guests.toml") (fun out ->
      Out_channel.output_string out
        "[patch]\nname = \"guests\"\nenabled = true\n\n[[cables]]\nid = \"a\"\nfrom = \"keeper:luna.out.guest_message\"\nto = \"keeper:luna.in.guest_turn\"\n");
    check string "a file the server cannot read is named" "guests: invalid_schema" (path_state keeper))
;;

(* The calls that wait for a person, or [None] when the rules cannot be read,
   and whether the answers are reviewed. *)
let holds keeper =
  match read_path_state keeper with
  | Slack_guest_routes.Path_open { asks = Asks kinds; reviewed; _ } ->
    Some (List.map Outside_text_vocabulary.effect_name kinds), reviewed
  | Path_open { asks = Asks_unread; reviewed; _ } -> None, reviewed
  | Path_not_wired | Path_off _ | Path_writer_filtered _ | Path_not_vouched _
  | Path_unreadable _ -> fail "the guest path is not open"
;;

let the_card_reads_what_holds_a_guest () =
  with_keeper (fun keeper ->
    let held = check (pair (option (list string)) bool) in
    let rules ?(enabled = true) rows =
      Out_channel.with_open_bin (Filename.concat (patches_dir keeper) "guard.toml") (fun out ->
        Printf.fprintf out
          "[patch]\nname = \"Guard\"\nenabled = %b\noperator_authority = true\n%s" enabled
          (String.concat "" rows))
    in
    let rule ?(of_keeper = keeper_name) writer ask =
      Printf.sprintf "\n[[outside_text]]\nkeeper = %S\nwriters = [%S]\nask = [%S]\n" of_keeper
        writer ask
    in
    save_patch keeper ~name:"guests" ();
    held "nothing waits, and answers go unread" (Some [], false) (holds keeper);
    save_patch keeper ~name:"guests" ~reviewed:true ();
    held "the walk on the answer cable" (Some [], true) (holds keeper);
    save_patch keeper ~name:"guests" ~reviewed:true
      ~message_when:"writer:guest;slack_mention:C0CHAT:U0PARTNER,W0BOT" ();
    (match read_path_state keeper with
     | Slack_guest_routes.Path_open { mention_list = Some { channel_ids; member_ids }; _ } ->
       check (pair (list string) (list string)) "who needs no invitation, and where"
         ([ "C0CHAT" ], [ "U0PARTNER"; "W0BOT" ]) (channel_ids, member_ids)
     | _ -> fail "the patch takes channel mentions");
    let rows =
      [ rule "guest" "hands_off"; rule "bot" "runs_code"; rule ~of_keeper:"desk" "guest" "persists" ]
    in
    rules rows;
    held "only this Keeper's rules that name guests" (Some [ "hands_off" ], true) (holds keeper);
    rules ~enabled:false rows;
    held "a patch that is off holds nothing" (Some [], true) (holds keeper);
    rules [ Printf.sprintf "\n[[outside_text]]\nkeeper = %S\n" keeper_name ];
    held "rules that cannot be read are not an empty list" (None, true) (holds keeper))
;;

let a_path_turned_off_stays_off () =
  with_keeper (fun keeper ->
    let stays label =
      check string label "open" (open_path keeper ~author:keeper.fx.admin_user_id);
      check (list string) "nothing is made beside it" [ "guests off, of the operator" ]
        (stored keeper);
      check string "and it is still off" "guests is off" (arrives keeper)
    in
    save_patch keeper ~name:"guests" ~enabled:false ();
    stays "it is there";
    (* What the screen calls off and what the next guest leaves alone are the
       same patches, down to one that wires the answer only. *)
    save_patch keeper ~name:"guests" ~enabled:false ~message:false ();
    stays "so is one half drawn")
;;

(* Whoever saves patches can save one under the id the path would take. *)
let an_id_another_patch_holds_keeps_nobody_out () =
  with_keeper (fun keeper ->
    save_patch keeper ~name:"connector-path-luna" ~of_keeper:"another" ();
    let held = stored keeper in
    check string "the path takes another id" "open"
      (open_path keeper ~author:keeper.fx.admin_user_id);
    check string "and carries the guests' messages" "into the turn" (arrives keeper);
    check (list string) "the patch that holds the id is as it was" held
      (List.filter (fun patch -> List.mem patch held) (stored keeper)))
;;

let replacing_approval_rules ~broken_cable () =
  with_keeper (fun keeper ->
    let module Store = Patchbay_patch_store in
    let module T = Patchbay_toml in
    let config = keeper.config and id = "approval-edit" in
    let config_root = Store.config_root_of config in
    let path = T.patch_file_path ~config_root ~id in
    let owner id = T.Owner.of_string (Authz_types.User_id.to_string id) in
    let save ?(caller = T.Operator (owner keeper.fx.admin_user_id)) replaces toml =
      Store.save ~config ~caller ~replaces ~id ~toml
    in
    let saved = function
      | Store.Saved doc -> doc
      | _ -> fail "expected a saved patch"
    in
    let header =
      {|[patch]
name = "Review"
operator_authority = true
enabled = true
|}
    in
    let rule =
      Printf.sprintf
        "\n[[outside_text]]\nkeeper = %S\nwriters = [\"guest\"]\nask = [\"hands_off\"]\n"
        keeper_name
    in
    let guarded = header ^ rule in
    let original = saved (save Store.Nothing guarded) in
    let revision = Store.Revision (Store.revision original) in
    if broken_cable then
      Fs_compat.save_file_atomic path (guarded ^ "\n[[cables]]\nfrom = \"no such jack\"\n")
      |> require Fun.id;
    let before = Fs_compat.load_file path in
    let legacy = header ^ "description = \"outside_text = []\"\n# [[outside_text]]\n" in
    let clear = "outside_text = []\n" ^ legacy in
    let omitted replaces =
      let result = save replaces legacy in
      check string "no write when the rule section is missing" before (Fs_compat.load_file path);
      match result with
      | Store.Save_validation_failure _ -> ()
      | _ -> fail "a replacement must account for the existing rules"
    in
    if not broken_cable then omitted revision;
    omitted Store.Whatever_is_stored;
    (match save ~caller:(T.Person (owner keeper.fx.worker_user_id)) Store.Whatever_is_stored clear with
     | Store.Save_authority_denied _ -> ()
     | _ -> fail "only an operator may clear these rules");
    if not broken_cable then
      (match save (Store.Revision (Agent_core_sha256.digest_string "stale")) clear with
       | Store.Save_revision_conflict _ -> ()
       | _ -> fail "explicit removal cannot bypass the stored revision");
    check string "failed writes preserve the file" before (Fs_compat.load_file path);
    let revised = saved (save Store.Whatever_is_stored (legacy ^ rule)) in
    check int "editing keeps the rule" 1 (List.length revised.outside_text);
    let cleared = saved (save (Store.Revision (Store.revision revised)) clear) in
    check int "explicitly cleared" 0 (List.length cleared.outside_text);
    check string "clear is durable" (T.to_toml_string cleared) (Fs_compat.load_file path);
    let ordinary = saved (save (Store.Revision (Store.revision cleared)) legacy) in
    check int "a patch without rules needs no declaration" 0 (List.length ordinary.outside_text))
;;

(* A page that does not know the section writes the patch back without it. *)
let replacing_judges () =
  with_keeper (fun keeper ->
    let module Store = Patchbay_patch_store in
    let config = keeper.config and id = "judged-edit" in
    let path = Patchbay_toml.patch_file_path ~config_root:(Store.config_root_of config) ~id in
    let owner =
      Patchbay_toml.Owner.of_string (Authz_types.User_id.to_string keeper.fx.admin_user_id)
    in
    let save toml =
      Store.save ~config ~caller:(Patchbay_toml.Operator owner)
        ~replaces:Store.Whatever_is_stored ~id ~toml
    in
    let judges toml =
      match save toml with
      | Store.Saved doc -> List.length doc.judges
      | _ -> fail "expected a saved patch"
    in
    let bare = "[patch]\nname = \"Judged\"\noperator_authority = true\n" in
    let judge = "\n[[judges]]\nid = \"check\"\ninstructions = \"Read the call.\"\n" in
    check int "a judge is saved" 1 (judges (bare ^ judge));
    let before = Fs_compat.load_file path in
    (match save bare with
     | Store.Save_validation_failure _ -> ()
     | _ -> fail "a replacement must account for the stored judges");
    check string "and nothing is written" before (Fs_compat.load_file path);
    check int "an edit that names them keeps them" 1 (judges (bare ^ judge));
    check int "an empty section clears them" 0 (judges ("judges = []\n" ^ bare));
    check int "a patch without judges needs no declaration" 0 (judges bare);
    (* What cannot be read hides no judge beside it. *)
    List.iter
      (fun stored ->
        Fs_compat.save_file_atomic path stored |> require Fun.id;
        let without = "outside_text = []\n" ^ bare in
        (match save without with
         | Store.Save_validation_failure _ -> ()
         | _ -> fail "a repair must account for the stored judges");
        check string "and the broken file stays" stored (Fs_compat.load_file path);
        check int "an empty section clears them" 0 (judges ("judges = []\n" ^ without)))
      [ bare ^ judge ^ "\n[[judges]]\nid = \"other\"\ninstruction = \"Read it.\"\n"
      ; "[patch]\nname = 3\n" ^ judge
      ; "this is not a patch\n"
      ])
;;

let a_path_that_cannot_be_made_leaves_nothing () =
  with_keeper (fun keeper ->
    let admin = keeper.fx.admin_user_id in
    F.create_person_keeper keeper.fx ~owner:keeper.fx.worker_user_id ~keeper_id:"nova-keeper"
      ~engine_name:"nova";
    check (list string) "by someone who may not let guests in"
      [ "not the granter"; "not the granter" ]
      [ open_path keeper ~author:keeper.fx.worker_user_id; open_path ~at:"nova" keeper ~author:admin ];
    check (list string) "nothing is made" [] (stored keeper);
    Fs_compat.mkdir_p (patches_dir keeper);
    Fs_compat.save_file_atomic (Filename.concat (patches_dir keeper) "unread.toml") "[patch"
    |> require Fun.id;
    check string "a patch nobody can read may be the path" "a patch was refused"
      (open_path keeper ~author:admin);
    check (list string) "nothing is made then either" [] (stored keeper);
    save_patch keeper ~name:"guests" ();
    check string "a path that stands needs none" "open" (open_path keeper ~author:admin))
;;

let () =
  run "slack_guest_path"
    [ ( "queue"
      , [ test_case "without a path the guest is told once" `Quick
            without_a_path_the_guest_is_told_once
        ; test_case "messages that share a turn share the notice" `Quick
            messages_that_share_a_turn_share_the_notice
        ; test_case "with a path the messages reach the turn" `Quick
            with_a_path_the_messages_reach_the_turn
        ; test_case "an owner and a guest see the same marks" `Quick
            an_owner_and_a_guest_see_the_same_marks
        ; test_case "queued messages need current admission and an open gate" `Quick
            a_queued_batch_needs_current_admission_and_an_open_gate
        ] )
    ; ( "path"
      , [ test_case "only an enabled patch of the Keeper is a path" `Quick
            only_an_enabled_patch_of_the_keeper_is_a_path
        ; test_case "a patch opens only the Keepers it vouches for" `Quick
            a_patch_opens_only_the_keepers_it_vouches_for
        ; test_case "a turn that goes on is asked again and leaves no line" `Quick
            a_turn_that_goes_on_is_asked_again_and_leaves_no_line
        ; test_case "another writer's turn is asked nothing" `Quick
            another_writer_s_turn_is_asked_nothing
        ; test_case "unreadable wiring never selects the ordinary route" `Quick
            unreadable_wiring_never_selects_the_ordinary_route
        ; test_case "only selected writers meet the gate on resume" `Quick
            only_selected_writers_meet_the_gate_when_a_turn_resumes
        ] )
    ; ( "answer"
      , [ test_case "a guest's answer goes by its cable" `Quick a_guest_s_answer_goes_by_its_cable
        ; test_case "a reviewed answer goes only when it passes" `Quick
            a_reviewed_answer_goes_only_when_it_passes
        ; test_case "message and answer selection are independent" `Quick
            accepting_a_message_and_sending_its_answer_are_independent
        ; test_case "a revoked guest's draft stops before review" `Quick
            revocation_before_review_keeps_the_draft_private
        ; test_case "Discord checks the writer, gate and walk again after review" `Quick
            discord_review_rechecks_the_selected_writer_gate_and_walk
        ; test_case "a partial approval read holds a reviewed reply" `Quick
            a_damaged_approval_queue_stops_reviewed_replies
        ; test_case "a link that cannot be read does not stop the review" `Quick
            a_link_that_cannot_be_read_does_not_stop_the_review
        ; test_case "the reviewer reads the server a link names" `Quick
            the_reviewer_reads_the_server_a_link_names
        ; test_case "the reviewer reads all the guest would be shown" `Quick
            the_reviewer_reads_all_the_guest_would_be_shown
        ; test_case "the review keeps link labels and omits channel resources" `Quick
            the_reviewer_never_receives_channel_resources
        ; test_case "a late notice does not follow a new invitation" `Quick
            a_late_notice_belongs_to_the_original_invitation
        ; test_case "a guest let out meanwhile gets nothing" `Quick
            a_guest_let_out_meanwhile_gets_nothing
        ; test_case "re-invitation cannot release the previous reply or retry its notice"
            `Quick a_new_invitation_cannot_inherit_a_reply_or_notice
        ; test_case "no answer or notice while the zone cannot be read"
            `Quick an_answer_is_held_while_the_zone_cannot_be_read
        ; test_case "a zone that cannot be read is not a guest let out" `Quick
            a_zone_that_cannot_be_read_is_not_a_guest_let_out
        ; test_case "a post waits for the cable of the reply" `Quick
            a_post_waits_for_the_cable_of_the_reply
        ; test_case "a guest takes no post by any cable" `Quick a_guest_takes_no_post_by_any_cable
        ] )
    ; ( "patch"
      , [ test_case "a Keeper without a path gets the template's" `Quick
            a_keeper_without_a_path_gets_the_template_s
        ; test_case "a registered Keeper keeps its rule when stopped" `Quick
            approval_rules_follow_registration_and_enabled_patches
        ; test_case "the card reads how the path stands" `Quick the_card_reads_how_the_path_stands
        ; test_case "the card reads what holds a guest" `Quick the_card_reads_what_holds_a_guest
        ; test_case "one Keeper follows disjoint writer paths" `Quick disjoint_writers_share_a_keeper
        ; test_case "a path turned off stays off" `Quick a_path_turned_off_stays_off
        ; test_case "an id another patch holds keeps nobody out" `Quick
            an_id_another_patch_holds_keeps_nobody_out
        ; test_case "a replacement cannot silently drop approval rules" `Quick
            (replacing_approval_rules ~broken_cable:false)
        ; test_case "a broken cable cannot hide approval rules during replacement" `Quick
            (replacing_approval_rules ~broken_cable:true)
        ; test_case "a save does not drop the stored judges" `Quick replacing_judges
        ; test_case "a path that cannot be made leaves nothing" `Quick
            a_path_that_cannot_be_made_leaves_nothing
        ] )
    ]
;;
