(** A busy Keeper's Slack thread or Discord channel message, end to end:
    the real Gate, Owner, fork journal and supervisor, the channel's reply,
    and the transcript. The model request and the network step are replaced
    (for Slack the token wait and the request, for Discord the binding check
    and the request), and the send is counted. *)
open Masc
open Keeper_fork_lab
module S = Keeper_fork_store
module Owner = Keeper_owner
module Registry = Keeper_owner_registry
module Chat = Keeper_chat_store
module Channel = Server_keeper_fork_channel.For_testing

let check label = Alcotest.(check bool) label true
let field name (r : Gate_protocol.message_request) = List.assoc name r.metadata
let question = "When is the show?"
let decision = Yojson.Safe.to_string (`Assoc ["decision",`String "reply";"text",`String "At eight."])

(* The model request is the only nondeterministic step. The supervisor's
   checks before it still run, through [recheck]. *)
let walk ~base_path:_ ~recheck (_ : Keeper_fork.input) =
  Result.map (fun () ->
      ({text=decision;runtime=route;input_tokens=None;output_tokens=None} : Keeper_fork.draft))
    (recheck ())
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

let route_of network root : D.route = match network with
  | `Slack -> Slack {root;sender_team=Some "123";app=Shared}
  | `Discord -> Discord {parent=None;binding=Exact}
;;

let once network () =
  with_runtime ~port:1 @@ fun ~sw ~base_path env ->
  let lab = install ~sw ~base_path ~slots:1 in
  let sent = ref [] in
  let send (address : D.address) wire = sent := (address, wire) :: !sent; Ok "202" in
  (* [settled] only puts a reaction on the Slack message. *)
  let channel : Keeper_fork_service.channel =
    {reply=Channel.reply ~base_path ~send; settled=ignore} in
  ignore (Keeper_fork_service.For_testing.start ~walk ~sw ~base_path
            ~instance:(fun () -> Some "lab") ~panel ~channel |> require);
  let submit address = submit lab ~address ~content:question |> request in
  let busy = address ~channel:"654" (route_of network "9.0") "9.0" in
  check "an ordinary turn keeps the Keeper busy"
    (field "status_source" (submit busy) = "keeper_chat_operation");
  let asked = address (route_of network "1.0") "1.0" in
  let receipt = submit asked in
  check "the busy Keeper's channel message goes to a fork"
    (field "status_source" receipt = "keeper_fork");
  let id = field "fork_id" receipt in
  let row = joined ~clock:env#clock lab ~id 400 in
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
  let owner = Registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Registry.lookup_error_to_string |> require in
  check "the Keeper's own queue keeps only its ordinary message"
    ((Owner.operation_projection owner).queued_count = 1)
;;

let () =
  Alcotest.run "channel fork sends once" ["end to end",[
    Alcotest.test_case "a Slack thread message" `Quick (once `Slack);
    Alcotest.test_case "a Discord channel message" `Quick (once `Discord)]]
;;
