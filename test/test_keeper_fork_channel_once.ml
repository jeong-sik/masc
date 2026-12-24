(** A busy Keeper's Slack thread or Discord channel message, end to end:
    the real Gate, Owner, fork journal and supervisor, the channel's reply,
    and the transcript. The model request and the network step are replaced
    (for Slack the token wait and the request, for Discord the binding check
    and the request), and the send is counted. *)
open Masc
open Keeper_fork_lab
module S = Keeper_fork_store
module Registry = Keeper_owner_registry
module Chat = Keeper_chat_store
module Channel = Server_keeper_fork_channel.For_testing

let check label = Alcotest.(check bool) label true
let field name (r : Gate_protocol.message_request) = List.assoc name r.metadata
let question = "When is the show?"
let decision = Yojson.Safe.to_string (`Assoc ["decision",`String "reply";"text",`String "At eight."])

(* The model request is the only nondeterministic step. The supervisor's
   checks before it still run, through [recheck]. *)
let walk ~before_attempt ~attempted ~requests ~base_path:_ ~recheck (_ : Keeper_fork.input) =
  let ( let* ) = Result.bind in
  let* () = before_attempt ~recheck in
  attempted := true;
  let* () = recheck () in
  incr requests;
  Ok ({text=decision;runtime=runtime_id;input_tokens=None;output_tokens=None} : Keeper_fork.draft)
;;

let panel : Keeper_fork_service.panel =
  { invitation=(fun ~keeper:_ ~event:_ -> Ok None)
  ; capture=(fun _ -> Alcotest.fail "unexpected radio event")
  ; prepare=(fun _ ~compute:_ -> Alcotest.fail "unexpected panel")
  ; observe=(fun _ -> None) }
;;

let rec joined ~clock lab ~id tries =
  match S.get lab.database ~keeper ~id with
  | Ok (Some ({joined=Some _;_} as row)) -> row
  | Ok (Some _ | None) when tries > 0 -> Eio.Time.sleep clock 0.05; joined ~clock lab ~id (tries - 1)
  | Ok (Some _ | None) -> Alcotest.fail "the fork never joined"
  | Error e -> Alcotest.fail (S.describe e)
;;

type scenario =
  | Slack_thread
  | Discord_channel
  | Held_by_the_answer_cable
  | Unlinked_in_queue
  | Unlinked_after_wait
  | New_bot

let route_of scenario root : D.route = match scenario with
  | Slack_thread | Unlinked_in_queue | Unlinked_after_wait | New_bot ->
    Slack {root;sender_team=Some "123"}
  | Discord_channel | Held_by_the_answer_cable -> Discord {parent=None;binding=Exact}
;;

(* Use the real owner and installation checks. The simulated model sees the
   request only after the journal entry has passed its last live check. *)
let with_sender scenario (asked : D.address) run =
  match scenario with
  | Discord_channel | Held_by_the_answer_cable -> run None (fun ~recheck:_ -> Ok ())
  | Slack_thread | Unlinked_in_queue | Unlinked_after_wait | New_bot ->
    let module F = Masc_test_rbac_fixture in
    F.with_fixture ~operator_keepers:[keeper] @@ fun fixture ->
    let owner = fixture.admin_user_id in
    let link = F.register_slack_owner ~app_id:"A1" fixture ~keeper ~owner ~team:asked.workspace ~user:asked.speaker in
    let unlink () = Authz_slack_link.unlink fixture.zone ~person:owner link |> Result.get_ok in
    let previous = Env_config_slack.connector_state () in
    Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
    Env_config_slack.configure_connector Enabled;
    let install_bot bot_user_id =
      let bot : Slack_app.bot_identity =
        { bot_user_id; team_id=asked.workspace; bot_app_id="A1"; bot_name=None; team_name=None } in
      Slack_apps.set_keeper_apps ~folder_problems:[] [keeper, Starting {bot_token="test-token"}];
      Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some bot.bot_app_id)
      |> Result.get_ok
    in
    install_bot asked.receiver;
    let registration = Authz_record.Hash.to_hex (F.slack_owner_link fixture ~keeper) in
    run (Some registration) (fun ~recheck ->
      match scenario with
      | Slack_thread | Discord_channel | Held_by_the_answer_cable -> Ok ()
      | Unlinked_in_queue -> unlink (); Ok ()
      | Unlinked_after_wait -> Result.map unlink (recheck ())
      | New_bot -> install_bot "201"; Ok ())
;;

let once network () =
  with_runtime ~port:1 @@ fun ~sw lab env ->
  let base_path = lab.base_path in
  let sent = ref [] in
  let send (address : D.address) wire = sent := (address, wire) :: !sent; Ok "202" in
  let asked = address (route_of network "1.0") "1.0" in
  with_sender network asked @@ fun registration before_attempt ->
  let attempted = ref false and requests = ref 0 in
  let walk = walk ~before_attempt ~attempted ~requests in
  let release (_ : S.row) _ ~draft:_ = match network with
    | Held_by_the_answer_cable -> Error "its review blocked it"
    | Slack_thread | Discord_channel | Unlinked_in_queue | Unlinked_after_wait | New_bot -> Ok () in
  (* [settled] only puts a reaction on the Slack message. *)
  let channel : Keeper_fork_service.channel =
    {reply=Channel.reply ~base_path ~release ~send; settled=ignore} in
  ignore (Keeper_fork_service.For_testing.start ~walk ~sw ~base_path
            ~instance:(fun () -> Some "lab") ~panel ~channel |> require);
  let submit address = submit ?registration lab ~address ~content:question |> request in
  let busy = address ~channel:"654" (route_of network "9.0") "9.0" in
  check "an ordinary turn keeps the Keeper busy"
    (field "status_source" (submit busy) = "keeper_chat_operation");
  let receipt = submit asked in
  check "the busy Keeper's channel message goes to a fork"
    (field "status_source" receipt = "keeper_fork");
  let id = field "fork_id" receipt in
  let row = joined ~clock:env#clock lab ~id 400 in
  let owner = Registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Registry.lookup_error_to_string |> require in
  check "the model attempt reached the final check" !attempted;
  let left_to_the_keeper () =
    check "the channel never gets a reply" (!sent = []);
    check "the failed fork yields the message to ordinary admission"
      (Keeper_fork.Laws.handed_back row.phase && (Keeper_owner.operation_projection owner).queued_count = 2)
  in
  match network with
  | Unlinked_in_queue | Unlinked_after_wait | New_bot ->
    check "the revoked message never reaches a model" (!requests = 0);
    left_to_the_keeper ()
  | Held_by_the_answer_cable ->
    check "the answer was written once" (!requests = 1);
    left_to_the_keeper ()
  | Slack_thread | Discord_channel ->
    check "one model request" (!requests = 1);
    let _, wire = require (Channel.compose ~base_path ~keeper asked decision) in
    check "one send, to the thread or reply target the message came from" (!sent = [asked, wire]);
    check "the send is confirmed"
      (match Keeper_fork.Laws.settled row.phase with
       | Some (Applied _) -> true
       | Some (Proposed _ | Failed _ | Cancelled | Uncertain _) | None -> false);
    let again = submit asked in
    check "the same message again names the same fork, which is done"
      (field "fork_id" again = id && again.status = Done);
    check "and sends nothing more" (List.length !sent = 1);
    let answers = Chat.load_all_result ~base_dir:base_path ~keeper_name:keeper |> Result.get_ok
      |> List.filter (fun (m : Chat.chat_message) -> m.role = Assistant) in
    check "the transcript holds the answer once"
      (List.map (fun (m : Chat.chat_message) -> m.content) answers = ["At eight."]);
    check "the Keeper's own queue keeps only its ordinary message"
      ((Keeper_owner.operation_projection owner).queued_count = 1)
;;

let () =
  Alcotest.run "channel fork sends once" ["end to end",[
    Alcotest.test_case "a Slack thread message" `Quick (once Slack_thread);
    Alcotest.test_case "owner unlinked in the queue" `Quick (once Unlinked_in_queue);
    Alcotest.test_case "owner unlinked after the first check" `Quick (once Unlinked_after_wait);
    Alcotest.test_case "a different bot replaced the recipient" `Quick (once New_bot);
    Alcotest.test_case "a Discord channel message" `Quick (once Discord_channel);
    Alcotest.test_case "an answer its cable holds" `Quick (once Held_by_the_answer_cable)]]
;;
