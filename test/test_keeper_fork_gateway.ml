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
    { now=Unix.gettimeofday; io={run=(fun f -> f ())}
    ; active_owner=(fun ~keeper:_ -> None)
    ; capture=(fun _ -> Alcotest.fail "unexpected radio event")
    ; panel=(fun ~owner:_ ~same_station:_ _ -> Alcotest.fail "unexpected panel")
    ; prepare=(fun ~owner:_ _ -> Alcotest.fail "paused computation")
    ; deliver=(fun _ ~receipt:_ -> Alcotest.fail "paused delivery")
    ; observe=(fun _ -> None); error=(fun ~keeper:_ detail -> Alcotest.fail detail) } in
  ignore (Keeper_fork_workspace.start ~sw ~base_path:lab.base_path ~prepare:(fun () -> Ok lab.database)
    hooks |> require)
;;

let settle lab ~confirmed =
  let db = lab.database and now = Unix.gettimeofday in
  let current = require_db (S.claim ~uid:(Keeper_id.Uid.to_string lab.uid) db
    ~keeper ~trace ~now:(now ())) |> Option.get in
  let answer = "synthetic answer" in
  let draft : Keeper_fork.draft =
    {text=answer;runtime=runtime_id;input_tokens=None;output_tokens=None} in
  let sending = require_db (S.change db ~now:(now ()) current (Begin_effect (draft, Authorized))) in
  let action = match current.input.source with
    | Dialogue d when confirmed -> S.Applied (require (D.receipt d ~answer ~posted:"202"))
    | Dialogue _ -> S.Outcome_unknown "provider never answered"
    | _ -> Alcotest.fail "expected a channel" in
  ignore (require_db (S.change db ~now:(now ()) sending action))
;;

let ingress () =
  with_runtime ~port:1 @@ fun ~sw:_ lab _ ->
  let base_path = lab.base_path in
  let ready = require (Keeper_fork_access.capture ~base_path ~keeper) in
  check "the operator route is assigned" (ready.route=route);
  let slack root = D.Slack {root;sender_team=Some "123"} in
  let discord = D.Discord {parent=None;binding=Exact} in
  let first = address (slack "1.0") "1.0" in
  let second = address discord "111" in
  let submit ?metadata ?eligible address =
    submit ?metadata ?eligible lab ~address ~content:message |> request in
  let fork request = check "journal-backed receipt" (source request="keeper_fork");
    field "fork_id" request in
  let ordinary request = check "ordinary receipt" (source request="keeper_chat_operation");
    field "operation_id" request in
  let original = Eio.Switch.run @@ fun sw ->
    parked ~sw lab;
    let alone = address ~channel:"654" (slack "9.0") "9.0" in
    check "an idle Keeper answers itself" (ordinary (submit alone)=D.operation alone);
    let plain = address ~channel:"321" discord "900" in
    let claimed = submit ~eligible:false
      ~metadata:["fork_id","invented";"status_source","keeper_fork";"delivery_state","delivered"] plain in
    check "connector metadata cannot mint a fork receipt"
      (ordinary claimed=D.operation plain && not (List.mem_assoc "fork_id" claimed.metadata)
        && not (List.mem_assoc "delivery_state" claimed.metadata)
        && List.filter (fun (key,_) -> key="status_source") claimed.metadata=
           ["status_source","keeper_chat_operation"]);
    let early = submit first in
    let original = fork early in
    check "the request keeps the message's own id"
      (early.request_id=D.operation first && early.status=Queued);
    check "a retry finds the original fork" (fork (submit first)=original);
    let other = submit second in
    check "Discord owns a separate fork" (fork other <> original);
    let pending = require_db (S.pending_for lab.database ~keeper) in
    check "effective persona without the private task or basis"
      (List.length pending=2 && List.for_all (fun (r:S.row) ->
        r.input.task=None && r.input.basis=None && r.input.persona=ready.meta.instructions) pending);
    let elsewhere = address ~channel:"999" discord "113" in
    check "any channel the Keeper answers in can branch"
      (fork (submit elsewhere)<>original);
    let scene = address (slack "2.0") "2.0" in
    ignore (ordinary (submit ~metadata:["viewing_context","private scene"] scene));
    let manual = address (slack "3.0") "3.0" in
    ignore (ordinary (submit ~eligible:false manual));
    ignore (ordinary (submit manual));
    let late = address (slack "4.0") "4.0" in
    let sibling = address ~channel:"654" (slack "4.0") "4.0" in
    check "same timestamp in two channels creates two distinct ordinary turns"
      (ordinary (submit ~eligible:false late)=D.operation late
       && ordinary (submit ~eligible:false sibling)=D.operation sibling
       && D.operation late<>D.operation sibling);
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

(* A turn that answers several conversations, or none, has no channel. It can
   fork like any other, and the result comes back to the Keeper alone. *)
let a_turn_without_a_channel_forks () =
  with_runtime ~port:1 @@ fun ~sw lab _ ->
  parked ~sw lab;
  let meta = (require (Keeper_fork_access.capture ~base_path:lab.base_path ~keeper)).meta in
  let turn = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:3 in
  let result =
    Keeper_fork_tool.handle ~config:lab.config ~meta ~source_context:None
      ~continuation_channel:None ~tool_use_id:(Some "call-1") ~turn_ref:(Some turn)
      ~trace_id:None ~name:"keeper_fork"
      ~args:(`Assoc ["subject", `String "the next show"; "context", `String "the running order"]) in
  if result.disposition <> Tool_result.Completed () then Alcotest.fail result.raw_output;
  match require_db (S.pending_for lab.database ~keeper) with
  | [{S.input={source=Thought {channel=None;_};_};_}] -> ()
  | _ -> Alcotest.fail "the fork was not stored as the Keeper's own work"
;;

let () =
  Alcotest.run "channel admission" ["gate",[
    Alcotest.test_case "routing and durable acknowledgements" `Quick ingress;
    Alcotest.test_case "a turn without a channel forks" `Quick a_turn_without_a_channel_forks]]
;;
