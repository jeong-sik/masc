(** Authenticated envelopes entering the real Gate, Owner and journal.
    No model, external delivery or connector credentials. *)
open Masc
open Keeper_fork_lab
module S = Keeper_fork_store
module Owner = Keeper_owner_registry
module Id = Keeper_chat_operation.Operation_id

let check label = Alcotest.(check bool) label true
let require_db r = require (Result.map_error S.describe r)
let field name (r:Gate_protocol.message_request) = List.assoc name r.metadata
let source = field "status_source"
let message = "When is the show?"

let ordinary_request ~base_path ~source ~message operation_id =
  Owner.submit_operation ~base_path ~keeper_name:keeper ~operation_id ~source
    ~input:(Keeper_fork_channel.input ~message)
;;

let conflict operation_id = function
  | Error (Owner.Command_rejected (Operation_rejected (Idempotency_conflict other))) ->
    check "the conflict belongs to this request" (Id.equal operation_id other)
  | Error why -> Alcotest.fail (Owner.command_error_to_string why)
  | Ok _ -> Alcotest.fail "a second producer claimed the operation"
;;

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
  (* Even an exact copy of the connector's input cannot turn a fork into
     an ordinary operation or let a generic caller acknowledge its receipt. *)
  let row = require_db (S.get lab.database ~keeper ~id:original) |> Option.get in
  let source = match row.input.source with
    | Dialogue d -> d.source
    | Thought _ | Panel _ | Panel_delivery _ -> Alcotest.fail "expected a dialogue" in
  let id = require (Id.of_string (D.operation first)) in
  conflict id (ordinary_request ~base_path ~source ~message id);
  conflict id (ordinary_request ~base_path ~source ~message:"another request" id);
  check "the connector can still recover it" (fork (submit first)=original);
  settle lab ~confirmed:true;
  let confirmed = submit first in
  check "confirmed delivery" (confirmed.status=Done && fork confirmed=original);
  settle lab ~confirmed:false;
  let uncertain = submit second in
  check "uncertain delivery has a confirmed admission and never reports Done"
    (uncertain.status=Accepted && field "delivery_state" uncertain="delivery_unconfirmed")
;;

let hand_back_owner () =
  with_runtime ~port:1 @@ fun ~sw:_ lab _ ->
  let base_path = lab.base_path in
  let address = address (D.Discord {parent=None;binding=Exact}) "30" in
  let send () = submit lab ~address ~content:message |> request in
  let seed = require (Id.of_string "another-turn") in
  ignore (ordinary_request ~base_path ~source:(`Assoc []) ~message seed
          |> Result.map_error Owner.command_error_to_string |> require);
  Eio.Switch.run (fun sw ->
    parked ~sw lab;
    check "the connector got a fork" (source (send ()) = "keeper_fork"));
  let row = require_db (S.claim ~uid:(Keeper_id.Uid.to_string lab.uid) lab.database
      ~keeper ~trace ~now:(Unix.gettimeofday ())) |> Option.get in
  let original = match row.input.source with
    | Dialogue d -> d.source
    | Thought _ | Panel _ | Panel_delivery _ -> Alcotest.fail "expected a dialogue" in
  ignore (require_db (S.change lab.database ~now:(Unix.gettimeofday ()) row
                        (Refused "needs an ordinary turn")));
  let operation_id = require (Id.of_string (D.operation address)) in
  let copy () = ordinary_request ~base_path ~source:original ~message operation_id in
  conflict operation_id (copy ());
  check "the native hand-back owns the turn" (source (send ()) = "keeper_chat_operation");
  let replay = copy () |> Result.map_error Owner.command_error_to_string |> require in
  check "once handed back there is a single ordinary receipt" replay.existing
;;

let ordinary_identity () =
  with_runtime ~port:1 @@ fun ~sw:_ lab _ ->
  let base_path = lab.base_path in
  let deliver = ordinary_request ~base_path ~source:(`Assoc ["source",`String "operator"]) in
  let accepted id =
    deliver ~message id |> Result.map_error Owner.command_error_to_string |> require in
  let ids = List.map (fun key -> require (Id.of_string key))
      ["task-call"; D.discord_operation ~message:"unused";
       D.slack_operation ~team:"team" ~channel:"room" ~message:"42.0"] in
  let first = List.map (fun id ->
    let result = accepted id in
    check "ordinary first admission" (not result.existing);
    id,result.operation.sequence) ids in
  (* The fork journal exists but cannot establish absence. A previously
     committed ordinary receipt is still readable without that journal. *)
  let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) S.database_filename in
  let mode = (Unix.stat path).st_perm in
  let fresh = require (Id.of_string "new-operation") in
  Fun.protect ~finally:(fun () -> Unix.chmod path mode) (fun () ->
    Unix.chmod path 0o640;
    List.iter (fun (id,sequence) ->
      let replay = accepted id in
      check "same ordinary receipt" (replay.existing && replay.operation.sequence = sequence);
      conflict id (deliver ~message:"changed" id)) first;
    match deliver ~message fresh with
    | Error (Owner.Command_rejected (Store_fenced _) as why) ->
      let module Public = Keeper_chat_public_error in
      let kind = Public.of_command_error why in
      check "the client may retry this unaccepted request without guessing the cause"
        (kind = Public.Store_fenced && Public.pre_acceptance kind = Public.Not_accepted)
    | Error why -> Alcotest.fail (Owner.command_error_to_string why)
    | Ok _ -> Alcotest.fail "a new claim requires both records");
  check "no hidden write while fenced" (not (accepted fresh).existing)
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
    Alcotest.test_case "ordinary identity across journal failure" `Quick ordinary_identity;
    Alcotest.test_case "only a connector can hand its fork back" `Quick hand_back_owner;
    Alcotest.test_case "a turn without a channel forks" `Quick a_turn_without_a_channel_forks]]
;;
