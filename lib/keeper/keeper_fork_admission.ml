module F = Keeper_fork
module D = Keeper_fork_dialogue
module L = Keeper_fork_laws
module S = Keeper_fork_store
module R = Keeper_fork_runner
module Chat = Keeper_chat_operation_store
module Op = Keeper_chat_operation
module Id = Op.Operation_id

let ( let* ) = Result.bind

type offer =
  { runner:R.t; current:unit -> bool; snapshot:F.input; dialogue:D.t }

let offer ~runner ~current ~(meta:Keeper_meta_contract.keeper_meta) ~route ~address ~source ~message =
  let* uid = Option.to_result ~none:"a channel fork needs a Keeper identity" meta.keeper_id in
  let* dialogue = Keeper_fork_channel.make ~keeper:meta.name ~address ~uid ~source ~message in
  let snapshot : F.input =
    { keeper=meta.name; trace=Keeper_id.Trace_id.to_string meta.runtime.trace_id
    ; parent=D.audience dialogue; task=None; basis=None; route; persona=meta.instructions
    ; subject="Reply to the current channel message"; context=message; source=Dialogue dialogue } in
  Ok {runner;current;snapshot;dialogue}
;;

type state = Queued | Running | Delivered | Failed | Cancelled | Unconfirmed
type receipt = { id:string; state:state; existing:bool }
type decision = Queue | Existing of Op.t | Start of offer | Reuse of receipt

let receipt ~existing (row:S.row) =
  let state = match row.phase with
    | Awaiting_snapshot | Waiting -> Queued
    | Running | Stopping | Dispatching _ -> Running
    | Ready result | Joined result ->
      match result with
      | Applied _ -> Delivered
      | Cancelled -> Cancelled
      | Failed _ | Proposed _ -> Failed
      | Uncertain _ -> Unconfirmed in
  {id=row.id;state;existing}
;;

let invalid detail = Chat.Invalid_input detail

let record ~base_path ~keeper ~operation =
  let installed = Option.map R.store (Keeper_fork_installation.find ~base_path) in
  let directory = Common.masc_dir_from_base_path ~base_path in
  S.dialogue_record installed ~directory ~keeper ~operation
  |> Result.map_error (fun error -> invalid (S.describe error))
;;

(* Prior Slack releases only used the timestamp. An older receipt may
   belong to a different channel with the very same timestamp. Never
   reuse that operation or infer its channel from its id. *)
let slack source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> None
  | Ok s ->
    match s.continuation_channel,s.external_message_id with
    | Keeper_continuation_channel.Slack {team_id=Some team;channel_id;_},Some message ->
      Some (team,channel_id,message)
    | Slack _,_ | (Discord _ | Imessage _ | Telegram _ | Dashboard _ | Keeper _ | Gate _ | Unrouted _),_ ->
      None
;;

let previous_turn store ~source ~operation_id =
  let* exact = Chat.get store operation_id in
  match slack source with
  | Some ((team,channel,message) as key)
    when String.equal (Id.to_string operation_id) (D.slack_operation ~team ~channel ~message) ->
    let* alias = Id.of_string (D.legacy_slack_operation ~message) |> Result.map_error invalid in
    let* earlier = Chat.get store alias in
    (match earlier with
     | None -> Ok exact
     | Some old ->
       match slack old.source with
       | Some other when other <> key -> Ok exact
       | Some _ when Option.is_none exact -> Ok earlier
       | None | Some _ -> Error (Chat.Idempotency_conflict operation_id))
  | None | Some _ -> Ok exact
;;

let guard_ordinary ~base_path ~keeper ~operation_id ~source =
  let operation = Id.to_string operation_id in
  if not (D.is_channel_operation operation) then Ok ()
  else
    let operation = match slack source with
      | Some (team,channel,message) when String.equal operation (D.legacy_slack_operation ~message) ->
        D.slack_operation ~team ~channel ~message
      | None | Some _ -> operation in
    let* row = record ~base_path ~keeper ~operation in
    match row with
    | None -> Ok ()
    | Some _ -> Error (Chat.Idempotency_conflict operation_id)
;;

let choose ~base_path ~keeper ~offer ~operation_id ~source ~input store =
  let operation = Id.to_string operation_id in
  let conflict () = Error (Chat.Idempotency_conflict operation_id) in
  let* digest = Op.admission_digest ~source ~input |> Result.map_error invalid in
  let* turn = previous_turn store ~source ~operation_id in
  let* fork = record ~base_path ~keeper ~operation in
  let matches observed = if String.equal digest observed then L.Matching else L.Conflict in
  let ordinary = match turn with None -> L.Unseen | Some op -> matches op.admission_digest in
  let channel = match fork with
    | None -> L.Unseen
    | Some {input={source=Dialogue d;_};_} -> matches d.digest
    | Some {input={source=(Thought _ | Panel_delivery _ | Panel _);_};_} -> L.Conflict in
  let* pending = match offer,turn,fork with
    | Some o,None,None ->
      if String.equal keeper o.snapshot.keeper && String.equal digest o.dialogue.digest
         && String.equal operation (D.operation o.dialogue.address)
      then Keeper_fork_order.pending_turn store o.dialogue.address
      else conflict ()
    | None,_,_ | Some _,Some _,_ | Some _,None,Some _ -> Ok false in
  match L.native_route ordinary channel (Option.is_some offer) pending with
  | Queue_turn -> Ok Queue
  | Start_dialogue ->
    (match offer with Some o -> Ok (Start o) | None -> conflict ())
  | Reuse_turn ->
    (match turn with Some op -> Ok (Existing op) | None -> conflict ())
  | Reuse_dialogue ->
    (match fork with Some row -> Ok (Reuse (receipt ~existing:true row)) | None -> conflict ())
  | Refuse_operation -> conflict ()
;;

let commit ~base_path ~meta offer =
  let same (m:Keeper_meta_contract.keeper_meta) =
    (* The profile may override the raw Owner instructions. The executor
       compares effective instructions again before using the model. *)
    String.equal m.name offer.snapshot.keeper &&
    F.owned ~trace:(Keeper_id.Trace_id.to_string m.runtime.trace_id)
      ~uid:(Option.map Keeper_id.Uid.to_string m.keeper_id) offer.snapshot in
  if not (Option.exists same meta && offer.current () &&
          Option.exists ((==) offer.runner) (Keeper_fork_installation.find ~base_path))
  then Error (invalid "channel owner changed before admission")
  else
    match R.submit offer.runner offer.snapshot with
    | Ok (Created row) -> Ok (receipt ~existing:false row)
    | Ok (Existing row) -> Ok (receipt ~existing:true row)
    | Error error -> Error (invalid (S.describe error))
;;

let submit ~base_path ~meta offer =
  match commit ~base_path ~meta offer with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception exn ->
    Log.Keeper.warn ~keeper_name:offer.snapshot.keeper "channel admission raised: %s" (Printexc.to_string exn);
    Error (invalid "could not confirm channel admission")
;;
