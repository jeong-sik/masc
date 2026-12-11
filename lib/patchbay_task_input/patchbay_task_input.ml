module Revision = Revision
module Action = Shared_types.Task_action
include Patchbay_causes

let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0

type work = Submitted | Completed | Claimed | Started | Cancelled | Released [@@deriving yojson, show]
let move : Action.t -> work = function
  | Submit_for_verification -> Submitted | Done_action -> Completed
  | Claim -> Claimed | Start -> Started | Cancel -> Cancelled | Release -> Released
let action : work -> Action.t = function
  | Submitted -> Submit_for_verification | Completed -> Done_action
  | Claimed -> Claim | Started -> Start | Cancelled -> Cancel | Released -> Release
let is_progress = function
  | Submitted | Completed -> true
  | Claimed | Started | Cancelled | Released -> false
type intent = {
  event_id : string; observed_at : float; task_id : string; work : work;
  actor : string option; owner : string option; goal_ids : string list;
  revision_digest : string; canonical_details : string option [@default None];
  causes : causal_root list; turn_ref : string option;
} [@@deriving yojson, show]
type evidence = { occurrence : string; task : string; action : Action.t; revision : string; details : string }
  [@@deriving yojson]

let check_evidence (row : evidence) =
  match Yojson.Safe.from_string row.details with
  | `Assoc fields as details ->
      let names = List.map fst fields in
      let status name = match List.assoc_opt name fields with Some (`String s) -> text s | _ -> false in
      if text row.occurrence && text row.task && unique names && status "from_status" && status "to_status"
         && Yojson.Safe.to_string (Revision.canonicalize_json_for_digest details) = row.details
         && Revision.task_transition_revision_digest ~task_id:row.task
              ~action_tag:(Action.to_string row.action) ~details = row.revision
      then Ok row else Error "Task transition evidence does not match its canonical revision"
  | _ -> Error "Task transition evidence requires an object"
  | exception Yojson.Json_error detail -> Error detail

let decode_evidence = evidence_of_yojson
let evidence_of_yojson = function
  | `Assoc fields as raw when List.sort String.compare (List.map fst fields)
                              = ["action"; "details"; "occurrence"; "revision"; "task"] ->
      Result.bind (decode_evidence raw) check_evidence
  | _ -> Error "frozen Task input has unknown, repeated or missing fields"
let capture ~occurrence ~task ~action ~revision ~details =
  let details = Yojson.Safe.to_string (Revision.canonicalize_json_for_digest details) in
  check_evidence {occurrence; task; action; revision; details}

let evidence (input : intent) = match input.canonical_details with
  | None -> Ok None
  | Some details ->
      check_evidence {occurrence=input.event_id; task=input.task_id; action=action input.work;
                        revision=input.revision_digest; details} |> Result.map Option.some

let contents (row : evidence) =
  `Assoc ["task_id", `String row.task; "transition", `String (Action.to_string row.action);
          "details", Yojson.Safe.from_string row.details]

type committed = { sequence : int; input : intent; changed : bool } [@@deriving yojson, show]
type latest = { keeper : string; task : string; digest : string } [@@deriving yojson, show]
type t = { latest : latest list; pending : committed list } [@@deriving yojson, show]
let empty = { latest = []; pending = [] }
let record ~sequence input state =
  let sequence = List.fold_left (fun next (prior:committed) ->
    if prior.sequence < next then next else
    if prior.sequence = max_int then invalid_arg "committed Task source sequence exhausted"
    else prior.sequence + 1) sequence state.pending in
  let latest, changed = match input.actor, is_progress input.work with
    | None, _ | Some _, false -> state.latest, false
    | Some keeper, true ->
        let matches r = String.equal r.keeper keeper && String.equal r.task input.task_id in
        (match List.find_opt matches state.latest with
         | Some r when String.equal r.digest input.revision_digest -> state.latest, false
         | None | Some _ ->
             { keeper; task = input.task_id; digest = input.revision_digest } ::
             List.filter (fun r -> not (matches r)) state.latest, true) in
  let row = { sequence; input; changed } in
  { latest; pending = state.pending @ [row] }, row
let head state = List.nth_opt state.pending 0
let acknowledge row state = match state.pending with
  | first :: pending when first = row -> { state with pending }
  | [] | _ :: _ -> state

let public_to_yojson state =
  let pending = List.filter_map (fun row ->
      if is_progress row.input.work then Some {row with input={row.input with canonical_details=None}}
      else None) state.pending in
  let projection = {state with pending} in
  if projection=empty then None else Some (to_yojson projection)

let decode = of_yojson
let of_yojson json =
  let valid_input row =
    let i = row.input in
    row.sequence > 0 && (Option.is_some i.canonical_details || is_progress i.work)
    && Result.is_ok (evidence i) && text i.event_id && text i.task_id && text i.revision_digest
    && Float.is_finite i.observed_at && Option.fold ~none:true ~some:text i.actor
    && Option.fold ~none:true ~some:text i.owner && Option.fold ~none:true ~some:text i.turn_ref
    && List.for_all text i.goal_ids && unique i.goal_ids && List.for_all valid_root i.causes && unique i.causes
    && (not row.changed || (Option.is_some i.actor && is_progress i.work)) in
  match decode json with
  | Error _ as err -> err
  | Ok state ->
      let seqs = List.map (fun r -> r.sequence) state.pending in
      if not (List.for_all valid_input state.pending && seqs = List.sort_uniq Int.compare seqs)
      then Error "invalid or unordered committed Patchbay Task source"
      else if not (List.for_all (fun r -> text r.keeper && text r.task && text r.digest) state.latest
                   && unique (List.map (fun r -> r.keeper, r.task) state.latest))
      then Error "invalid or duplicate keeper/task revision"
      else Ok state
