module Revision = Revision
module Action = Shared_types.Task_action
include Patchbay_causes

let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0

module Flaw_progress = struct
  type t = First | Shrunk | Not_shrinking

  let to_string = function
    | First -> "first" | Shrunk -> "shrunk" | Not_shrinking -> "not_shrinking"

  let all = [ First; Shrunk; Not_shrinking ]
  let of_string raw = List.find_opt (fun p -> String.equal (to_string p) raw) all
  let to_yojson p = `String (to_string p)

  let of_yojson = function
    | `String raw ->
        Option.to_result ~none:("unknown flaw progress: " ^ raw) (of_string raw)
    | _ -> Error "flaw progress is not a string"

  let pp fmt p = Format.pp_print_string fmt (to_string p)
end

type work =
  | Submitted | Completed | Claimed | Started | Cancelled | Released
  | Created | Approved of string | Rejected of string
  | Rejected_with_flaws of { producer : string; progress : Flaw_progress.t }
  [@@deriving yojson, show]
let move : Action.t -> work = function
  | Submit_for_verification -> Submitted | Done_action -> Completed
  | Claim -> Claimed | Start -> Started | Cancel -> Cancelled | Release -> Released
let action : work -> Action.t option = function
  | Submitted -> Some Submit_for_verification | Completed -> Some Done_action
  | Claimed -> Some Claim | Started -> Some Start | Cancelled -> Some Cancel | Released -> Some Release
  | Created | Approved _ | Rejected _ | Rejected_with_flaws _ -> None
let is_progress = function
  | Submitted | Completed -> true
  | Claimed | Started | Cancelled | Released | Created | Approved _ | Rejected _
  | Rejected_with_flaws _ -> false

type links = Known of string list | Awaiting_index [@@deriving show]
let links_to_yojson = function
  | Known ids -> `List (List.map (fun id -> `String id) ids)
  | Awaiting_index -> `Null

let links_of_yojson = function
  | `Null -> Ok Awaiting_index
  | `List raw ->
      let rec parse acc = function
        | [] -> Ok (Known (List.rev acc))
        | `String id :: rest when text id -> parse (id :: acc) rest
        | _ :: _ -> Error "invalid Task Goal identity" in
      parse [] raw
  | _ -> Error "invalid Task Goal links"

type verification_history = { recorded_at : float; entry : Yojson.Safe.t }
[@@deriving yojson, show]

type intent = {
  event_id : string; observed_at : float; task_id : string; work : work;
  actor : string option; owner : string option; goal_ids : links;
  revision_digest : string;
  submission_verification_id : string option [@default None];
  verification_history : verification_history option [@default None];
  canonical_details : string option [@default None];
  causes : causal_root list; turn_ref : string option;
} [@@deriving yojson, show]

let verification_id (input : intent) =
  match input.work with
  | Submitted -> input.submission_verification_id
  | Approved _ | Rejected _ | Rejected_with_flaws _ -> Some input.event_id
  | Completed | Claimed | Started | Cancelled | Released | Created -> None

let history_matches input history =
  let expected =
    match input.work with
    | Submitted -> Some ("task_transition", "task")
    | Approved _ | Rejected _ | Rejected_with_flaws _ ->
        Some ("task_completion_verdict", "task_id")
    | Completed | Claimed | Started | Cancelled | Released | Created -> None
  in
  Float.is_finite history.recorded_at &&
  match verification_id input, expected, history.entry with
  | Some id, Some (event_type, task_key), `Assoc fields ->
      List.assoc_opt "verification_id" fields = Some (`String id)
      && List.assoc_opt task_key fields = Some (`String input.task_id)
      && List.assoc_opt "type" fields = Some (`String event_type)
  | _ -> false
(* The key a rejection that named flaws writes its progress under, in the
   source the outbox row is checked against. *)
let flaw_progress_key = "flaw_progress"

type evidence = { occurrence : string; task : string; work : work;
                  revision : string; details : string }

type rejection = { rejected_task : string; verification_id : string; reason : string }

(* The public routing fields and private source are committed together.
   Creation has one optional Goal and no assignee. The verdict authority
   acts on the producer's work, so the two identities need separate checks. *)
let matches_routing (input:intent) fields =
  let field key = List.assoc_opt key fields in
  match input.work with
  | Created ->
      let creator_matches = match field "created_by" with
        | Some `Null -> input.actor = None
        | Some (`String name) -> input.actor = (if text name then Some name else None)
        | None | Some _ -> false in
      let goal_matches = match field "goal_id", input.goal_ids with
        | Some `Null, Known [] -> true
        | Some (`String id), Known [goal] -> String.equal id goal
        | _, (Known _ | Awaiting_index) -> false in
      input.owner = None && creator_matches && goal_matches
  | Approved producer | Rejected producer | Rejected_with_flaws { producer; progress = _ } ->
      input.owner = Some producer &&
      (match input.actor with
       | Some actor -> field "authority_actor" = Some (`String actor)
       | None -> false)
  | Submitted | Completed | Claimed | Started | Cancelled | Released -> true

let check_evidence ~input (row : evidence) =
  let open Result.Syntax in
  match Yojson.Safe.from_string row.details with
  | `Assoc fields as details ->
      let get name = List.assoc_opt name fields in
      let status name = match get name with Some (`String s) -> text s | _ -> false in
      let field name value = get name = Some (`String value) in
      let string_field name = match get name with Some (`String _) -> true | _ -> false in
      let trimmed name = match get name with
        | Some (`String s) -> s <> "" && String.equal s (String.trim s)
        | _ -> false in
      let closed ?optional required =
        Json_decode_fields.object_members ~context:"Task evidence" ~required ?optional fields in
      let verdict ?(notes = []) required =
        closed ~optional:("evaluator_runtime" :: "evidence_reads" :: notes)
          ("task_id" :: "producer" :: "authority_kind" :: "authority_actor" :: "verification_id"
           :: "verdict" :: required) in
      (* Creation writes nullable identities explicitly. The verdict writer
         omits optional fields and keeps the evaluator's JSON evidence opaque. *)
      let* () = match row.work with
        | Created ->
            closed ["task_id"; "title"; "priority"; "created_by"; "goal_id"; "predecessor_task_id"]
        | Approved _ -> verdict ~notes:["notes"] []
        | Rejected _ -> verdict ["reason"]
        | Rejected_with_flaws _ -> verdict ["reason"; flaw_progress_key]
        | Submitted | Completed | Claimed | Started | Cancelled | Released ->
            if unique (List.map fst fields) then Ok ()
            else Error "Task evidence names a field more than once" in
      let creation () =
        field "task_id" row.task && string_field "title"
        && (match get "priority" with Some (`Int _) -> true | _ -> false)
        && (get "created_by" = Some `Null || string_field "created_by")
        && List.for_all (fun key -> get key = Some `Null || trimmed key)
             ["goal_id"; "predecessor_task_id"]
        && Revision.task_created_revision_digest ~task_id:row.task = row.revision in
      let decision producer verdict =
        text producer && field "task_id" row.task && field "producer" producer
        && field "verification_id" row.occurrence && field "verdict" verdict
        && row.revision = row.occurrence && status "authority_actor"
        && (match get "authority_kind" with
            | Some (`String kind) -> Option.is_some (Shared_types.Completion_authority_kind.of_string kind)
            | _ -> false)
        && (get "evaluator_runtime" = None || string_field "evaluator_runtime") in
      let rejection =
        match row.work with
        | Rejected _ | Rejected_with_flaws _ ->
            (match get "reason" with
             | Some (`String reason) when text reason ->
                 Some { rejected_task = row.task; verification_id = row.occurrence; reason }
             | Some _ | None -> None)
        | Submitted | Completed | Claimed | Started | Cancelled | Released
        | Created | Approved _ -> None
      in
      let matches = match row.work with
        | Created -> creation ()
        | Approved producer -> decision producer "approved" &&
            (get "notes" = None || trimmed "notes")
        | Rejected producer -> decision producer "rejected" && Option.is_some rejection
        | Rejected_with_flaws { producer; progress } ->
            decision producer "rejected" && Option.is_some rejection
            && field flaw_progress_key (Flaw_progress.to_string progress)
        | Submitted | Completed | Claimed | Started | Cancelled | Released ->
            status "from_status" && status "to_status"
            && Yojson.Safe.to_string (Revision.canonicalize_json_for_digest details) = row.details
            && Option.fold ~none:false ~some:(fun a ->
                Revision.task_transition_revision_digest ~task_id:row.task
                  ~action_tag:(Action.to_string a) ~details = row.revision) (action row.work) in
      if text row.occurrence && text row.task && matches
         && matches_routing input fields
      then Ok (row, rejection) else Error "Task evidence does not match its committed source"
  | _ -> Error "Task evidence requires an object"
  | exception Yojson.Json_error detail -> Error detail

let checked_source (input : intent) = match input.canonical_details with
  | None when is_progress input.work -> Ok None
  | None -> Error "committed Task source has no private record"
  | Some details ->
      check_evidence ~input {occurrence=input.event_id; task=input.task_id; work=input.work;
                      revision=input.revision_digest; details} |> Result.map Option.some

let evidence input = Result.map (Option.map fst) (checked_source input)

type committed = { sequence : int; input : intent; changed : bool } [@@deriving yojson, show]

let rejection (row : committed) =
  match row.input.work with
  | Rejected _ | Rejected_with_flaws _ ->
      Result.map (fun source -> Option.bind source snd) (checked_source row.input)
  | Submitted | Completed | Claimed | Started | Cancelled | Released
  | Created | Approved _ -> Ok None

type latest = { keeper : string; task : string; digest : string } [@@deriving yojson, show]
type t = { latest : latest list; pending : committed list } [@@deriving yojson, show]
let empty = { latest = []; pending = [] }
let record ~sequence input state =
  (* An ACK removes the head row and advances the backlog revision by one,
     so next revision + pending count never decreases. Existing rows are
     ordered, so also advance past their last sequence. *)
  let sequence = List.fold_left (fun next (prior:committed) ->
    let bound = max next prior.sequence in
    if bound = max_int then invalid_arg "committed Task source sequence exhausted"
    else bound + 1) sequence state.pending in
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
let awaiting ~task_id row =
  row.input.goal_ids = Awaiting_index && String.equal task_id row.input.task_id

let has_pending_links state ~task_id = List.exists (awaiting ~task_id) state.pending

let freeze_pending_links state ~lookup =
  let changed, pending = List.fold_left_map (fun changed row ->
    match row.input.goal_ids with
    | Known _ -> changed, row
    | Awaiting_index ->
        match lookup ~task_id:row.input.task_id with
        | None -> changed, row
        | Some goal_ids -> true, {row with input={row.input with goal_ids=Known goal_ids}})
      false state.pending in
  if changed then Some {state with pending} else None

let resolve_links state ~task_id ~goal_ids =
  let lookup ~task_id:id = if String.equal task_id id then Some goal_ids else None in
  Option.value ~default:state (freeze_pending_links state ~lookup)

let head state = List.nth_opt state.pending 0
let pending state = state.pending

let acknowledge row state =
  if List.mem row state.pending then
    { state with pending = List.filter (fun pending -> pending <> row) state.pending }
  else state

let public_to_yojson state =
  let pending = List.filter_map (fun row ->
      if is_progress row.input.work then
        Some {row with input={row.input with canonical_details=None; verification_history=None}}
      else None) state.pending in
  let projection = {state with pending} in
  if projection=empty then None else Some (to_yojson projection)

let decode = of_yojson
let of_yojson json =
  let valid_input row =
    let i = row.input in
    row.sequence > 0 && Result.is_ok (evidence i)
    && text i.event_id && text i.task_id && text i.revision_digest
    && (match i.submission_verification_id with
        | None -> true
        | Some id -> i.work = Submitted && text id && String.equal id (String.trim id))
    && Option.fold ~none:true ~some:(history_matches i) i.verification_history
    && Float.is_finite i.observed_at && Option.fold ~none:true ~some:text i.actor
    && Option.fold ~none:true ~some:text i.owner && Option.fold ~none:true ~some:text i.turn_ref
    && (match i.goal_ids with
        | Known ids -> List.for_all text ids && unique ids
        | Awaiting_index -> i.work <> Created)
    && List.for_all valid_root i.causes && unique i.causes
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
