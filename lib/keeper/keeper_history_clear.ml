module Store = Keeper_checkpoint_store
open Result.Syntax

type authority = { trace_id : Keeper_id.Trace_id.t; observed : Keeper_checkpoint_ref.t option; session_dir : string }
type canonical = Present of Store.exact_checkpoint_snapshot | Absent | Superseded | Undecodable
type retained_input =
  | Unobserved
  | Owned_current of Agent_core.Checkpoint.t
  | Owned_superseded
(* Frozen bytes, rather than a checkpoint with a mutable Context, carry intent. *)
type action = Payload of { source : Keeper_checkpoint_ref.t option; bytes : string;
                          remove_undecodable : bool; cleared_message_count : int;
                          kept_message_count : int; allow_turn_reset : bool }
            | No_payload of canonical
type plan = { authority : authority; session_dir : string; action : action }
type head_change = Empties_history | Removes_undecodable_head
type history =
  | Emptied of { cleared_message_count : int; kept_message_count : int; checkpoint_found : bool }
  | Removed of { checkpoint_path : string; undecodable : Store.checkpoint_load_error }
type receipt =
  { authority : authority
  ; checkpoint : Keeper_checkpoint_ref.t option
  ; allow_turn_reset : bool
  ; history : history
  ; nothing_left : bool
  }
type error =
  | Invalid_clear of string
  | Canonical_unreadable of Store.checkpoint_ref_load_error
  | Retained_unavailable of Store.checkpoint_cas_error
  | Installation_unconfirmed of Store.checkpoint_installation
  | Removal_unconfirmed of Store.undecodable_removal_error

let authorize ~session_root ~trace_id ~observed =
  {trace_id;observed;session_dir=Filename.concat session_root (Keeper_id.Trace_id.to_string trace_id)}
let trace_id (authority : authority) = authority.trace_id
let predecessor (authority : authority) = authority.observed
let belongs_to receipt authority = receipt.authority == authority
let checkpoint receipt = receipt.checkpoint
let allows_turn_reset receipt = receipt.allow_turn_reset
let history receipt = receipt.history
let nothing_left receipt = receipt.nothing_left
let error_to_string = function
  | Invalid_clear detail -> detail
  | Canonical_unreadable error -> Store.checkpoint_ref_load_error_to_string error
  | Retained_unavailable _ -> "the exact owned input payload is unavailable; preserve and reconcile its evidence"
  | Installation_unconfirmed _ -> "history checkpoint installation or retention was not durably confirmed; preserve its evidence"
  | Removal_unconfirmed error -> Store.undecodable_removal_error_to_string error

let canonical ~session_dir ~session_id =
  match Store.load_agent_core_exact_snapshot ~session_dir ~session_id with
  | Ok snapshot -> Ok (Present snapshot)
  | Error Store.Ref_not_found -> Ok Absent
  | Error (Store.Ref_read_failed (Store.Superseded_version _)) -> Ok Superseded
  | Error (Store.Ref_read_failed (Store.Parse_error _ | Store.Store_error _)) -> Ok Undecodable
  | Error (Store.Ref_read_failed (Store.Objects_invalid
      ( Agent_core.Checkpoint_objects.Head_invalid _ | Checkpoint_invalid _ | Object_missing _
      | Object_digest_mismatch _ | Bundle_invalid _ | Turn_mismatch _ | Message_invalid _
      | Segment_invalid _ | Header_object_invalid _ ))) ->
    Ok Undecodable
  | Error (Store.Ref_read_failed (Store.Not_found | Store.Newer_version _
      | Store.Io_error _ | Store.Read_failed _ | Store.Agent_core_error _
      | Store.Objects_invalid (Agent_core.Checkpoint_objects.Object_unreadable _))
      | Store.Ref_identity_invalid _ | Store.Ref_session_mismatch _
      | Store.Ref_lock_failed _ as error) -> Error (Canonical_unreadable error)

let decode bytes = Agent_core.Checkpoint.of_string bytes
  |> Result.map_error (fun error -> Invalid_clear (Agent_core.Error.to_string error))
(* A private copy: a snapshot's Context is a mutable table. *)
let snapshot_checkpoint snapshot =
  let checkpoint = Store.exact_snapshot_checkpoint snapshot in
  Ok { checkpoint with Agent_core.Checkpoint.context = Agent_core.Context.copy checkpoint.context }
let nonwaiting checkpoint = match checkpoint.Agent_core.Checkpoint.pending_input with
  | None -> Ok ()
  | Some _ -> Error (Invalid_clear "history clear cannot discard a pending input request; resolve it first")
let kept_messages ~preserve_system messages =
  Keeper_turn_log_laws.preserve_system preserve_system
    (fun (message : Agent_core.Types.message) ->
       match message.role with System -> true | User | Assistant | Tool -> false)
    messages

let json checkpoint = Agent_core.Checkpoint.to_json_result checkpoint
  |> Result.map_error (fun error -> Invalid_clear (Agent_core.Error.to_string error))
let boundary context = Keeper_repetition_judged.read_opt context
  |> Result.map_error (fun error -> Invalid_clear (Keeper_repetition_judged.error_to_string error))
(* A same-turn canonical may predate input consumption, or follow a partial
   clear. Ordinals alone establish neither relationship. Accept an exact
   nonhistory body or the existing, precisely validated repetition reset. *)
let without_derived_count checkpoint =
  let context = Agent_core.Context.copy checkpoint.Agent_core.Checkpoint.context in
  let* () = match Agent_core.Context.get_scoped context Session "message_count" with
    | None -> Ok ()
    | Some value ->
      if Yojson.Safe.equal value (`Int (List.length checkpoint.messages)) then Ok ()
      else Error (Invalid_clear "checkpoint session message_count disagrees with its history; reconcile before clearing") in
  Agent_core.Context.delete_scoped context Session "message_count";
  Ok {checkpoint with context}
let same_turn_body ~input ~current =
  (* Loading a Keeper working context derives this field even when the exact
     persisted canonical did not contain it. It is history metadata only when
     its value agrees with that checkpoint's own messages. *)
  let* input = without_derived_count input in
  let* current = without_derived_count current in
  let* input_boundary = boundary input.Agent_core.Checkpoint.context in
  let* current_boundary = boundary current.Agent_core.Checkpoint.context in
  let context = Agent_core.Context.copy current.context in
  let* () = match input_boundary,current_boundary with
    | Some previous,Some {Keeper_repetition_judged.history_generation=Rewritten _;history_pairs=0;ledger_frontier}
        when Keeper_tool_call_index.equal_frontiers previous.ledger_frontier ledger_frontier ->
      Keeper_repetition_judged.record context previous; Ok ()
    | Some _,Some {Keeper_repetition_judged.history_generation=(Initial | Rewritten _);_}
    | (Some _ | None),None | None,Some _ -> Ok () in
  let* expected = json {input with messages=[]} in
  let* actual = json {current with messages=[];created_at=input.created_at;context} in
  if Yojson.Safe.equal expected actual then Ok () else
    Error (Invalid_clear "same-turn canonical and owned input disagree outside history; reconcile their exact state before clearing")
let baseline ~input ~current =
  if input.Agent_core.Checkpoint.turn_count > current.Agent_core.Checkpoint.turn_count then Ok input
  else
    let* () = if input.turn_count=current.turn_count then same_turn_body ~input ~current else Ok () in
    if List_util.is_prefix ~equal:( = ) input.messages current.messages
       || current.messages=kept_messages ~preserve_system:true input.messages
       || current.messages=[]
    then Ok current
    else Error (Invalid_clear "canonical history has no proven relationship to its owned input; reconcile before clearing")

let prepare ~(authority:authority) ~session_dir ~preserve_system =
  let* () = if session_dir=authority.session_dir then Ok () else
    Error (Invalid_clear "history clear path differs from the original Owner workspace") in
  let session_id = Keeper_id.Trace_id.to_string authority.trace_id in
  let* canonical = canonical ~session_dir ~session_id in
  let* retained = match authority.observed with
    | None -> Ok Unobserved
    | Some reference ->
      if not (Keeper_id.Trace_id.equal reference.trace_id authority.trace_id)
      then Error (Invalid_clear "history clear predecessor belongs to another trace") else
      let* snapshot = Store.load_retained_snapshot ~session_dir ~reference
        |> Result.map_error (fun error -> Retained_unavailable error) in
      match snapshot with
      | Store.Retained_current snapshot ->
        let* checkpoint = snapshot_checkpoint snapshot in
        let* () = nonwaiting checkpoint in
        Ok (Owned_current checkpoint)
      | Store.Retained_superseded { pending_input = Some _; _ } ->
        Error (Invalid_clear "history clear cannot discard a pending input request; resolve it first")
      | Store.Retained_superseded { pending_input = None; _ } ->
        Ok Owned_superseded in
  let* source,base,remove_undecodable,allow_turn_reset = match canonical,retained with
    | Present snapshot,(Owned_current _ | Owned_superseded | Unobserved) ->
      let* current = snapshot_checkpoint snapshot in
      let* () = nonwaiting current in
      let* base, allow_turn_reset = match retained with
        | Owned_current input ->
          let* base = baseline ~input ~current in
          Ok (base, false)
        | Owned_superseded -> Ok (current, true)
        | Unobserved -> Ok (current, false) in
      Ok (Some (Store.exact_snapshot_reference snapshot),Some base,false,allow_turn_reset)
    | (Absent | Undecodable),Owned_current input -> Ok (None,Some input,canonical=Undecodable,false)
    | Superseded,Owned_current _ -> Error (Invalid_clear
        "an owned input cannot be reconciled with a superseded canonical format by history clear")
    | (Absent | Superseded | Undecodable),(Owned_superseded | Unobserved) ->
      Ok (None,None,false,false) in
  match base with
  | None -> Ok {authority;session_dir;action=No_payload canonical}
  | Some original ->
    let messages = kept_messages ~preserve_system original.Agent_core.Checkpoint.messages in
    let* context = Keeper_repetition_judged.reset_history original.context
      |> Result.map_error (fun error -> Invalid_clear (Keeper_repetition_judged.error_to_string error)) in
    Agent_core.Context.set_scoped context Session "message_count" (`Int (List.length messages));
    let candidate = {original with messages;context} in
    let* _snapshot = Store.exact_snapshot_of_value ~expected_session_id:authority.trace_id candidate
      |> Result.map_error (fun error -> Canonical_unreadable error) in
    let* bytes = Agent_core.Checkpoint.to_json_result candidate
      |> Result.map Yojson.Safe.to_string
      |> Result.map_error (fun error -> Invalid_clear (Agent_core.Error.to_string error)) in
    Ok {authority;session_dir;action=Payload {source;
      bytes;remove_undecodable;
      cleared_message_count=List.length original.messages - List.length messages;
      kept_message_count=List.length messages;
      allow_turn_reset}}

(* What the planned change does to the head. *)
let head_change (plan : plan) =
  match plan.action with
  (* An undecodable head is removed, and the retained input put in or not. *)
  | Payload { source = None; remove_undecodable = true; _ } | No_payload Undecodable ->
    Removes_undecodable_head
  (* The reset starts at zero. Turn_continues can reuse a matching
     prefix of closed bundles and leaves the rest of the selection open. *)
  | Payload { source = Some (_ : Keeper_checkpoint_ref.t); _ }
  (* No head: the retained input goes in, or nothing changes. *)
  | Payload { source = None; remove_undecodable = false; _ }
  | No_payload (Absent | Superseded | Present (_ : Store.exact_checkpoint_snapshot)) ->
    Empties_history

let remove_undecodable ~session_dir ~session_id =
  match Store.remove_undecodable_canonical ~session_dir ~session_id with
  | Ok (Store.Removed {undecodable}) -> Ok (Some undecodable)
  | Ok Store.Canonical_absent -> Ok None
  | Ok Store.Canonical_loadable -> Error (Invalid_clear
      "canonical history changed into a loadable checkpoint before removal")
  | Error error -> Error (Removal_unconfirmed error)
let confirmed outcome = Store.require_confirmed_installation outcome
  |> Result.map_error (fun outcome -> Installation_unconfirmed outcome)

(* A kept System message can hold retained tool results and summaries. *)
let leaves_nothing = function
  | Emptied {kept_message_count;cleared_message_count=(_ : int);checkpoint_found=(_ : bool)} ->
    kept_message_count = 0
  | Removed {checkpoint_path=(_ : string);undecodable=(_ : Store.checkpoint_load_error)} -> true

let execute plan =
  let {authority;session_dir;action} = plan in
  let receipt ~checkpoint ~allow_turn_reset history =
    Ok {authority;checkpoint;allow_turn_reset;history;nothing_left=leaves_nothing history} in
  let session_id = Keeper_id.Trace_id.to_string authority.trace_id in
  match action with
  | Payload {source;bytes;remove_undecodable=remove;cleared_message_count;kept_message_count;allow_turn_reset} ->
    let* frozen = decode bytes in
    let* snapshot = Store.exact_snapshot_of_value ~expected_session_id:authority.trace_id frozen
      |> Result.map_error (fun error -> Canonical_unreadable error) in
    let* _retained = confirmed (Store.retain_exact_snapshot ~session_dir snapshot) in
    let* () = if remove then Result.map ignore (remove_undecodable ~session_dir ~session_id) else Ok () in
    let* candidate = decode bytes in
    let boundary = Agent_core.Checkpoint_objects.Turn_continues in
    let* checkpoint = confirmed (match source with
      | Some expected_source_ref ->
        Store.save_agent_core_if_source ~session_dir ~expected_source_ref ~boundary candidate
      | None -> Store.save_agent_core_if_absent ~session_dir ~boundary candidate) in
    if not (Keeper_checkpoint_ref.equal checkpoint (Store.exact_snapshot_reference snapshot))
    then Error (Invalid_clear "installed history differs from its retained clear payload") else
    receipt ~checkpoint:(Some checkpoint) ~allow_turn_reset
      (Emptied {cleared_message_count;kept_message_count;checkpoint_found=true})
  | No_payload Undecodable ->
    let* removed = remove_undecodable ~session_dir ~session_id in
    let history = match removed with
      | Some undecodable -> Removed {checkpoint_path=Store.agent_core_checkpoint_path ~session_dir ~session_id;undecodable}
      | None -> Emptied {cleared_message_count=0;kept_message_count=0;checkpoint_found=false} in
    receipt ~checkpoint:authority.observed ~allow_turn_reset:false history
  | No_payload (Absent | Superseded) ->
    let* current = canonical ~session_dir ~session_id in
    (match current with
     | Absent | Superseded ->
       receipt ~checkpoint:authority.observed ~allow_turn_reset:false
         (Emptied {cleared_message_count=0;kept_message_count=0;checkpoint_found=false})
     | Present _ | Undecodable -> Error (Invalid_clear "canonical history appeared before the no-payload clear"))
  | No_payload (Present _) -> Error (Invalid_clear "a decoded history requires a retained clear payload")
