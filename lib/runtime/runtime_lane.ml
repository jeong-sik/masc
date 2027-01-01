(** Runtime lane — ordered list of candidate runtime ids for keeper turn routing.

    A lane is an opaque routing label (the lane id) plus an ordered list of
    steps, each the runtime ids that answer with one model.  When a keeper
    assignment resolves to a lane, the keeper turn driver resolves each id to a
    materialized {!Runtime_instance.t} and attempts them sequentially until one
    succeeds or the lane is exhausted.
    Keeping ids here breaks the [Runtime <-> Runtime_lane] module cycle. *)

type order =
  | Fixed
  | Spread_by_keeper
[@@deriving show, eq]

type step =
  { runtime_ids : string list
  ; order : order
  }
[@@deriving show, eq]

type t =
  { id : string
  ; steps : step list
  ; takes_spare : bool
  }

let of_steps ?(takes_spare = true) ~id steps = { id; steps; takes_spare }
let make ?(order = Fixed) ~id runtime_ids = of_steps ~id [ { runtime_ids; order } ]
let id t = t.id
let steps t = t.steps
let takes_spare t = t.takes_spare

let order t =
  let spreads step = equal_order step.order Spread_by_keeper in
  if List.exists spreads t.steps then Spread_by_keeper else Fixed
;;

let filter ~keep t =
  let kept step =
    match List.filter keep step.runtime_ids with
    | [] -> None
    | runtime_ids -> Some { step with runtime_ids }
  in
  { t with steps = List.filter_map kept t.steps }
;;

let ordered_candidates t = List.concat_map (fun step -> step.runtime_ids) t.steps

let rotate_left ~offset items =
  match items with
  | [] | [ _ ] -> items
  | _ :: _ :: _ ->
    let len = List.length items in
    let shift = offset mod len in
    if shift = 0
    then items
    else
      let rec split n acc = function
        | rest when n <= 0 -> rest @ List.rev acc
        | [] -> List.rev acc
        | x :: xs -> split (n - 1) (x :: acc) xs
      in
      split shift [] items
;;

(* Deterministic cyclic starting offset for a Keeper sharing a step of several
   accounts. Uses the 16-bit big-endian prefix of the MD5 digest so placement is
   uniform, stable across restarts and architectures, and invariant to lane
   renames (preserving per-Keeper cache locality). *)
let spread_offset ~keeper_name ~count =
  let digest = Digest.string keeper_name in
  let prefix = (Char.code digest.[0] lsl 8) lor Char.code digest.[1] in
  prefix mod count
;;

let step_ids_for ?keeper_name { runtime_ids; order } =
  match order, keeper_name, runtime_ids with
  | Fixed, (None | Some _), ids | Spread_by_keeper, None, ids -> ids
  | Spread_by_keeper, Some _, ([] | [ _ ] as ids) -> ids
  | Spread_by_keeper, Some name, (_ :: _ :: _ as ids) ->
    let trimmed = String.trim name in
    if String.equal trimmed ""
    then ids
    else
      let offset = spread_offset ~keeper_name:trimmed ~count:(List.length ids) in
      rotate_left ~offset ids
;;

let ordered_candidates_for ?keeper_name t =
  List.concat_map (step_ids_for ?keeper_name) t.steps
;;

type walk =
  { own : string list
  ; spare : string list
  }

let own_walk ?keeper_name lane = { own = ordered_candidates_for ?keeper_name lane; spare = [] }

let with_spare ?keeper_name ~admit lane ~spare =
  if not lane.takes_spare
  then own_walk ?keeper_name lane
  else (
    let own = ordered_candidates_for ?keeper_name lane in
    let spare =
      List.fold_left
        (fun kept runtime_id ->
           if List.exists (String.equal runtime_id) own
              || List.exists (String.equal runtime_id) kept
              || not (admit runtime_id)
           then kept
           else runtime_id :: kept)
        []
        (ordered_candidates_for ?keeper_name spare)
      |> List.rev
    in
    { own; spare })
;;

let in_sequence ~runtime_ids t =
  { t with steps = [ { runtime_ids; order = Fixed } ] }
;;

let walk_ids walk = walk.own @ walk.spare
let is_own walk runtime_id = List.exists (String.equal runtime_id) walk.own

let may_lead_media_walk walk ~ordered runtime_id =
  let rec ahead_of_every_own = function
    | [] -> false
    | head :: rest ->
      if is_own walk head
      then false
      else String.equal head runtime_id || ahead_of_every_own rest
  in
  is_own walk runtime_id || ahead_of_every_own ordered
;;
