type cable_visit = { patch_id : string; cable_id : string; recipient : string } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]
let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0
let valid_root root =
  text root.root_event_id && text root.revision_digest && unique root.visits
  && List.for_all (fun v -> Result.is_ok (Patchbay_first_class.validate_slug v.patch_id)
                    && text v.cable_id && text v.recipient) root.visits
let roots_to_yojson roots = `List (List.map causal_root_to_yojson roots)
let roots_of_yojson = function
  | `List rows ->
      let rec loop acc = function
        | [] -> if unique acc then Ok (List.rev acc) else Error "duplicate causal root"
        | raw :: rest ->
            (match causal_root_of_yojson raw with
             | Ok root when valid_root root -> loop (root :: acc) rest
             | Ok _ -> Error "invalid cable visit or causal root identity"
             | Error detail -> Error detail) in
      loop [] rows
  | _ -> Error "causal roots must be an array"

type work = Submitted | Completed [@@deriving yojson, show]
type intent = {
  event_id : string; observed_at : float; task_id : string; work : work;
  actor : string option; owner : string option; goal_ids : string list;
  revision_digest : string; causes : causal_root list; turn_ref : string option;
} [@@deriving yojson, show]
type committed = { sequence : int; input : intent; changed : bool } [@@deriving yojson, show]
type latest = { keeper : string; task : string; digest : string } [@@deriving yojson, show]
type t = { latest : latest list; pending : committed list } [@@deriving yojson, show]
let empty = { latest = []; pending = [] }
let record ~sequence input state =
  let latest, changed = match input.actor with
    | None -> state.latest, false
    | Some keeper ->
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

let decode = of_yojson
let of_yojson json =
  let valid_input row =
    let i = row.input in
    row.sequence > 0 && text i.event_id && text i.task_id && text i.revision_digest
    && Float.is_finite i.observed_at && Option.fold ~none:true ~some:text i.actor
    && Option.fold ~none:true ~some:text i.owner && Option.fold ~none:true ~some:text i.turn_ref
    && List.for_all text i.goal_ids && unique i.goal_ids && List.for_all valid_root i.causes && unique i.causes
    && (not row.changed || Option.is_some i.actor) in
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
