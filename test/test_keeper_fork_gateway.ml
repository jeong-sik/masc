(** Authenticated envelopes entering the real Gate, Owner and journal.
    No model, external delivery or connector credentials. *)
open Masc
open Keeper_fork_lab
module S = Keeper_fork_store

let check label = Alcotest.(check bool) label true
let require_db r = require (Result.map_error S.describe r)
let field name (r:Gate_protocol.message_request) = List.assoc name r.metadata
let source = field "status_source"
let message = "When is the show?"

let parked ~sw lab =
  let hooks : Keeper_fork_runner.hooks =
    { now=Unix.gettimeofday; io={run=(fun f -> f ())}; slots=(fun ~keeper:_ -> 0)
    ; active_owner=(fun ~keeper:_ -> None)
    ; capture=(fun _ -> Alcotest.fail "unexpected radio event")
    ; panel=(fun ~owner:_ ~same_station:_ _ -> Alcotest.fail "unexpected panel")
    ; prepare=(fun ~owner:_ _ -> Alcotest.fail "paused computation")
    ; deliver=(fun _ ~receipt:_ -> Alcotest.fail "paused delivery")
    ; observe=(fun _ -> None); error=(fun ~keeper:_ detail -> Alcotest.fail detail) } in
  ignore (Keeper_fork_workspace.start ~sw ~base_path:lab.base_path ~prepare:(fun () -> Ok lab.database)
    hooks |> require)
;;

let without_team lab ~channel_id ~message =
  let thread_ts = Some message and user_id="789" in
  let continuation_channel = require (Channel.slack ~team_id:None ~channel_id ~thread_ts
      ~user_id ~sender_team_id:None) in
  let delivery : Gate_keeper_backend.connector_delivery =
    { continuation_channel; fork_candidate=None; workspace_id=None; attachments=[]
    ; surface=Surface_ref.Slack {team_id=None;channel_id;channel_name=None;thread_ts}
    ; conversation_id=Some (Keeper_fork_channel.slack_conversation_id ~channel_id)
    ; external_message_id=Some message } in
  Gate_keeper_backend.accept_connector ~delivery ~clock:(Option.get (Eio_context.get_clock_opt ()))
    ~config:lab.config ~channel:"slack" ~channel_user_id:user_id ~channel_user_name:"Host"
    ~channel_workspace_id:"" ~keeper_name:keeper ~idempotency_key:(D.legacy_slack_operation ~message)
    ~metadata:[] ~content:"When is the show?"
;;

let refuse = function
  | Gate_protocol.Keeper_error_result _ -> true
  | Reply _ | Unavailable_result -> false
;;

let settle lab ~confirmed =
  let db = lab.database and now = Unix.gettimeofday in
  let current = require_db (S.claim ~uid:(Keeper_id.Uid.to_string lab.uid) db
    ~keeper ~trace ~slots:2 ~now:(now ())) |> Option.get in
  let answer = "synthetic answer" in
  let draft : Keeper_fork.draft =
    {text=answer;runtime=route;input_tokens=None;output_tokens=None} in
  let sending = require_db (S.change db ~now:(now ()) current (Begin_effect (draft, Authorized))) in
  let action = match current.input.source with
    | Dialogue d when confirmed -> S.Applied (require (D.receipt d ~answer ~posted:"202"))
    | Dialogue _ -> S.Outcome_unknown "provider never answered"
    | _ -> Alcotest.fail "expected a channel" in
  ignore (require_db (S.change db ~now:(now ()) sending action))
;;

let ingress () =
  with_runtime ~port:1 @@ fun ~sw ~base_path _ ->
  let lab = install ~sw ~base_path ~slots:2 in
  let ready = require (Keeper_fork_access.capture ~base_path ~keeper) in
  check "the operator route is assigned" (ready.route=route);
  let slack root = D.Slack {root;sender_team=Some "123";app=Shared} in
  let discord = D.Discord {parent=None;binding=Exact} in
  let first = address (slack "1.0") "1.0" in
  let second = address discord "111" in
  let id = D.legacy_slack_operation ~message:first.message in
  let submit ?operation ?metadata ?eligible address =
    submit ?operation ?metadata ?eligible lab ~address ~content:message |> request in
  let fork request = check "journal-backed receipt" (source request="keeper_fork");
    field "fork_id" request in
  let ordinary request = check "ordinary receipt" (source request="keeper_chat_operation");
    field "operation_id" request in
  let original = Eio.Switch.run @@ fun sw ->
    parked ~sw lab;
    let alone = address ~channel:"654" (slack "9.0") "9.0" in
    check "an idle Keeper answers itself" (ordinary (submit alone)=D.operation alone);
    let generic = Gate_keeper_backend.dispatch ~clock:(Option.get (Eio_context.get_clock_opt ()))
      ~config:lab.config ~channel:"web" ~channel_user_id:"789" ~channel_user_name:"Host"
      ~channel_workspace_id:"123" ~keeper_name:keeper ~idempotency_key:"discord-msg-900"
      ~metadata:["fork_id","invented";"status_source","keeper_fork";"delivery_state","delivered"]
      ~content:message |> request in
    check "generic HTTP metadata cannot mint a fork receipt"
      (ordinary generic="discord-msg-900" && not (List.mem_assoc "fork_id" generic.metadata)
        && not (List.mem_assoc "delivery_state" generic.metadata)
        && List.filter (fun (key,_) -> key="status_source") generic.metadata=
           ["status_source","keeper_chat_operation"]);
    let early = submit ~operation:id first in
    let original = fork early in
    check "wire key remains the original Slack id" (early.request_id=id && early.status=Queued);
    let repeated = submit first in
    check "canonical retry acknowledges the current key and the original fork"
      (repeated.request_id=D.operation first && fork repeated=original);
    check "loss of team identity cannot create another turn for a fork"
      (refuse (without_team lab ~channel_id:first.channel ~message:first.message));
    let other = submit second in
    check "Discord owns a separate fork" (fork other <> original);
    let pending = require_db (S.pending_for lab.database ~keeper) in
    check "effective persona without the private task or basis"
      (List.length pending=2 && List.for_all (fun (r:S.row) ->
        r.input.task=None && r.input.basis=None && r.input.persona=ready.meta.instructions) pending);
    let not_enrolled = address ~channel:"999" discord "113" in
    check "unlisted destination retains ordinary routing"
      (ordinary (submit not_enrolled)=D.operation not_enrolled);
    let scene = address (slack "2.0") "2.0" in
    ignore (ordinary (submit ~metadata:["viewing_context","private scene"] scene));
    let manual = address (slack "3.0") "3.0" in
    ignore (ordinary (submit ~eligible:false manual));
    ignore (ordinary (submit manual));
    enroll lab 0;
    check "pause retains accepted items" (fork (submit first)=original);
    let late = address (slack "4.0") "4.0" in
    ignore (ordinary (submit ~operation:(D.legacy_slack_operation ~message:"4.0") late));
    enroll lab 2;
    let migrated = submit late in
    check "new native intake stores a scoped id even for a legacy wire key"
      (migrated.request_id=D.operation late && ordinary migrated=D.operation late);
    check "loss of team identity also cannot bypass a scoped ordinary turn"
      (refuse (without_team lab ~channel_id:late.channel ~message:late.message));
    let sibling = address ~channel:"654" (slack "4.0") "4.0" in
    let old = D.legacy_slack_operation ~message:"4.0" in
    let independent = submit ~operation:old ~eligible:false sibling in
    check "same timestamp in two channels still creates two distinct ordinary turns"
      (independent.request_id=old && ordinary independent=D.operation sibling &&
       ordinary (submit sibling)<>ordinary migrated);
    ignore (ordinary (request (without_team lab ~channel_id:"111" ~message:"5.0")));
    original in
  check "recovery without the scheduler" (fork (submit ~eligible:false first)=original);
  settle lab ~confirmed:true;
  let confirmed = submit first in
  check "confirmed delivery" (confirmed.status=Done && fork confirmed=original);
  settle lab ~confirmed:false;
  let uncertain = submit second in
  check "uncertain delivery has a confirmed admission and never reports Done"
    (uncertain.status=Accepted && field "delivery_state" uncertain="delivery_unconfirmed")
;;

let () =
  Alcotest.run "channel admission" ["gate",[
    Alcotest.test_case "operator enrollment, routing and durable acknowledgements" `Quick ingress]]
;;
