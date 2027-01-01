module F = Keeper_fork
module D = Keeper_fork_dialogue
module L = Keeper_fork_laws
module S = Keeper_fork_store
module R = Keeper_fork_runner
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
type decision = Queue | Existing of Op.t | Start of offer | Reuse of receipt | Journal_fault of string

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

let matches ~digest observed = if String.equal digest observed then L.Matching else L.Conflict

type request = Turn_only | Native of offer option

type observation =
  | Prior_turn of Op.t * string
  | No_prior_turn of Id.t * S.row option
  | Unreadable of string
  | Observed of
      { operation_id : Id.t; digest : string; turn : Op.t option; fork : S.row option
      ; offer : offer option; busy : bool; pending : bool }

let observe_both ~base_path ~keeper ~busy ~request ~operation_id ~digest ~turn store =
  let installed = Option.map R.store (Keeper_fork_installation.find ~base_path) in
  let directory = Common.masc_dir_from_base_path ~base_path in
  let operation = Id.to_string operation_id in
  let conflict = Keeper_chat_operation_store.Idempotency_conflict operation_id in
  match S.dialogue_record installed ~directory ~keeper ~operation, request with
  | Error Input_conflict, _ -> Error conflict
  | Error ((Unavailable _ | Corrupt _ | Stale_revision | Receipt_mismatch
            | Invalid _ | Invalid_transition) as error), _ -> Ok (Unreadable (S.describe error))
  | Ok fork, Turn_only -> Ok (No_prior_turn (operation_id,fork))
  | Ok fork, Native offer ->
    let+ pending = match offer,turn,fork with
      | Some o,None,None ->
        if String.equal keeper o.snapshot.keeper && String.equal digest o.dialogue.digest
           && String.equal operation (D.operation o.dialogue.address)
        then Keeper_fork_order.pending_turn store o.dialogue.address
        else Error conflict
      | None,_,_ | Some _,Some _,_ | Some _,None,Some _ -> Ok false in
    Observed {operation_id; digest; turn; fork; offer; busy; pending}
;;

let observe ~base_path ~keeper ~busy ~request ~operation_id ~source ~input store =
  let* digest = Op.admission_digest ~source ~input |> Result.map_error invalid in
  let* turn = Keeper_chat_operation_store.get store operation_id in
  match request,turn with
  | Turn_only,Some op ->
    (* Reading back a committed turn creates no work and needs no fork
       authority, even if the supervisor is down. *)
    Ok (Prior_turn (op,digest))
  | Turn_only,None | Native _,_ ->
    observe_both ~base_path ~keeper ~busy ~request ~operation_id ~digest ~turn store
;;

let decide_both ~operation_id ~digest ~(turn:Op.t option) ~(fork:S.row option) ~offer ~busy ~pending =
  let conflict () = Error (Keeper_chat_operation_store.Idempotency_conflict operation_id) in
  let ordinary = match turn with
    | None -> L.Unseen
    | Some op -> matches ~digest op.admission_digest in
  let channel = match fork with
    | None -> L.Unseen
    | Some {input={source=Dialogue d;_};_} -> matches ~digest d.digest
    | Some {input={source=(Thought _ | Panel_delivery _ | Panel _);_};_} -> L.Conflict in
  let returned = Option.exists (fun (row:S.row) -> L.handed_back row.phase) fork in
  match L.native_route ordinary channel returned (Option.is_some offer) busy pending with
  | Queue_turn -> Ok Queue
  | Start_dialogue ->
    (match offer with Some o -> Ok (Start o) | None -> conflict ())
  | Reuse_turn ->
    (match turn with Some op -> Ok (Existing op) | None -> conflict ())
  | Reuse_dialogue ->
    (match fork with Some row -> Ok (Reuse (receipt ~existing:true row)) | None -> conflict ())
  | Refuse_operation -> conflict ()
;;

let decide = function
  | Prior_turn (op,digest) ->
    if String.equal op.admission_digest digest then Ok (Existing op)
    else Error (Keeper_chat_operation_store.Idempotency_conflict op.operation_id)
  | No_prior_turn (_,None) -> Ok Queue
  | No_prior_turn (id,Some _) ->
    (* Only the connector can hand a failed fork back to ordinary chat.
       A copy of its input is not the return of that message. *)
    Error (Keeper_chat_operation_store.Idempotency_conflict id)
  | Unreadable detail -> Ok (Journal_fault detail)
  | Observed {operation_id; digest; turn; fork; offer; busy; pending} ->
    decide_both ~operation_id ~digest ~turn ~fork ~offer ~busy ~pending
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
