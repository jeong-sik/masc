module F = Keeper_fork
module D = Keeper_fork_dialogue
module L = Keeper_fork_laws
module S = Keeper_fork_store
module R = Keeper_fork_runner
module Keeper_chat_operation_store = Keeper_chat_operation_store
module Op = Keeper_chat_operation
module Id = Op.Operation_id

open Result.Syntax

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
type decision = Queue of Id.t | Existing of Op.t | Start of offer | Reuse of receipt | Journal_fault of string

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

let invalid detail = Keeper_chat_operation_store.Invalid_input detail

(* Prior Slack releases only used the timestamp. An older receipt may
   belong to a different channel with the very same timestamp. Never
   reuse that operation or infer its channel from its id. *)
type slack = {team:string option; channel:string; message:string}
type alias = Direct | Scoped of Id.t * slack | Without_team of slack

let slack source =
  match Keeper_chat_operation_payload.source_of_json source with
  | Error _ -> None
  | Ok s ->
    match s.continuation_channel,s.external_message_id with
    | Keeper_continuation_channel.Slack {team_id;channel_id;_},Some message ->
      Some {team=team_id;channel=channel_id;message}
    | Slack _,_ | (Discord _ | Imessage _ | Telegram _ | Dashboard _ | Keeper _ | Gate _ | Unrouted _),_ ->
      None
;;

let original ~source ~operation_id =
  let key = Id.to_string operation_id in
  match slack source with
  | None -> Ok (operation_id, Direct)
  | Some ({team=None;message;_} as coordinates) ->
    let alias = if String.equal key (D.legacy_slack_operation ~message)
      then Without_team coordinates else Direct in
    Ok (operation_id,alias)
  | Some ({team=Some team;channel;message} as coordinates) ->
    let canonical = D.slack_operation ~team ~channel ~message in
    let legacy = D.legacy_slack_operation ~message in
    if String.equal key canonical || String.equal key legacy then
      let* scoped = Id.of_string canonical |> Result.map_error invalid in
      let* alias = Id.of_string legacy |> Result.map_error invalid in
      Ok (scoped,Scoped (alias,coordinates))
    else Ok (operation_id,Direct)
;;

let inspect_alias store = function
  | Direct -> Ok (L.Absent_alias,None)
  | Scoped (id,key) ->
    let* old = Keeper_chat_operation_store.get store id in
    let evidence = match old with
      | None -> L.Absent_alias
      | Some op ->
        match slack op.source with
        | Some prior when prior=key -> L.Same_event
        | Some prior when prior.message=key.message &&
            (prior.channel<>key.channel || Option.is_some prior.team) -> L.Separate_channel
        | None | Some _ -> L.Unknown_alias in
    Ok (evidence,old)
  | Without_team key ->
    (* Only this unresolved legacy case cannot use a scoped index. *)
    let* prefix = Id.of_string D.slack_prefix |> Result.map_error invalid in
    let counted ~source =
      match slack source with
      | Some prior -> prior.message=key.message && prior.channel=key.channel && Option.is_some prior.team
      | None -> false in
    let* found = Keeper_chat_operation_store.operations_beginning_with store ~prefix ~counted in
    match found with
    | No_counted_operation -> Ok (L.Absent_alias,None)
    | One_counted_operation _ | Several_counted_operations -> Ok (L.Unknown_alias,None)
;;

let previous_turn store ~scoped ~alias ~digest =
  let* exact = Keeper_chat_operation_store.get store scoped in
  let* evidence,older = inspect_alias store alias in
  let identity = L.original_turn (Option.is_some exact) evidence in
  let turn = match identity with
    | Scoped_turn -> exact
    | Legacy_turn -> older
    | Identity_conflict | No_turn -> None in
  let matches = Option.exists (fun (op:Op.t) -> String.equal digest op.admission_digest) turn in
  Ok (L.turn_record identity matches,turn)
;;

let record ~base_path ~keeper ~operation ~alias =
  let installed = Option.map R.store (Keeper_fork_installation.find ~base_path) in
  let directory = Common.masc_dir_from_base_path ~base_path in
  let* ambiguous = match alias with
    | Without_team {channel;message;_} -> S.ambiguous_slack installed ~directory ~keeper ~channel ~message
    | Direct | Scoped _ -> Ok false in
  if ambiguous then Error S.Input_conflict
  else S.dialogue_record installed ~directory ~keeper ~operation
;;

let decide ~keeper ~busy ~offer ~operation_id ~digest ~ordinary ~(turn:Op.t option) ~(fork:S.row option) store =
  let operation = Id.to_string operation_id in
  let conflict () = Error (Keeper_chat_operation_store.Idempotency_conflict operation_id) in
  let matches observed = if String.equal digest observed then L.Matching else L.Conflict in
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
  let returned = Option.exists (fun (row:S.row) -> L.handed_back row.phase) fork in
  match L.native_route ordinary channel returned (Option.is_some offer) busy pending with
  | Queue_turn -> Ok (Queue operation_id)
  | Start_dialogue ->
    (match offer with Some o -> Ok (Start o) | None -> conflict ())
  | Reuse_turn ->
    (match turn with Some op -> Ok (Existing op) | None -> conflict ())
  | Reuse_dialogue ->
    (match fork with Some row -> Ok (Reuse (receipt ~existing:true row)) | None -> conflict ())
  | Refuse_operation -> conflict ()
;;

let choose ~base_path ~keeper ~busy ~offer ~operation_id ~source ~input store =
  let* scoped,alias = original ~operation_id ~source in
  let* digest = Op.admission_digest ~source ~input |> Result.map_error invalid in
  let* ordinary,turn = previous_turn store ~scoped ~alias ~digest in
  match record ~base_path ~keeper ~operation:(Id.to_string scoped) ~alias with
  | Error Input_conflict -> Error (Keeper_chat_operation_store.Idempotency_conflict operation_id)
  | Error ((Unavailable _ | Corrupt _ | Stale_revision | Receipt_mismatch
            | Invalid _ | Invalid_transition) as error) -> Ok (Journal_fault (S.describe error))
  | Ok fork -> decide ~keeper ~busy ~offer ~operation_id:scoped ~digest ~ordinary ~turn ~fork store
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
    | Error (S.Invalid detail) -> Error (invalid detail)
    | Error Input_conflict ->
      let* id = Id.of_string (D.operation offer.dialogue.address) |> Result.map_error invalid in
      Error (Keeper_chat_operation_store.Idempotency_conflict id)
    | Error ((Unavailable _ | Corrupt _ | Stale_revision | Receipt_mismatch
              | Invalid_transition) as error) ->
      Error (Keeper_chat_operation_store.Store_unavailable (S.describe error))
;;

let submit ~base_path ~meta offer =
  match commit ~base_path ~meta offer with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception exn ->
    Log.Keeper.warn ~keeper_name:offer.snapshot.keeper "channel admission raised: %s" (Printexc.to_string exn);
    Error (Keeper_chat_operation_store.Store_unavailable "could not confirm channel admission")
;;
