module Commits = Keeper_memory_commit_notifications
module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request
module Ids = Set_util.StringSet
module Stores = Map.Make (struct
    type t = string * Commits.store
    let compare = Stdlib.compare
  end)

type dependencies = { ids : Ids.t; uses_history : bool }
type inputs = dependencies Stores.t
let none = Stores.empty

let include_fact inputs ~uses_history = function
  | Ledger.Source_bound { keeper_id; _ } ->
    Stores.add (keeper_id, Commits.Source_bound) { ids = Ids.empty; uses_history = false } inputs
  | Ordinary { keeper_id; claim_sha256 } ->
    let id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
    let add = function
      | None -> Some { ids = Ids.singleton id; uses_history }
      | Some prior -> Some { ids = Ids.add id prior.ids; uses_history = uses_history || prior.uses_history }
    in
    Stores.update (keeper_id, Commits.Ordinary) add inputs
;;

let include_source inputs (source : Ledger.pending_fact) =
  include_fact inputs ~uses_history:false source.fact
;;

(* Losing an unquoted member can dissolve a quoted conflict. Follow
   ledger identities, including support kept outside current Memory. *)
let include_conflicts ledger conflicts inputs =
  let shown = Ids.of_list (List.map snd conflicts) in
  List.fold_left (fun inputs (fact, disposition) ->
    match disposition with
    | Ledger.Conflict_member id when Ids.mem id shown -> include_fact inputs ~uses_history:false fact
    | Conflict_member _ | Claim_member _ | Excluded _ -> inputs)
    inputs (Ledger.dispositions ledger)
;;

let required ~ledger (batch : Request.batch) =
  let inputs = List.fold_left (fun inputs (row : Request.row) ->
    let uses_history = not (List.is_empty row.previous_claims) in
    let inputs = include_fact inputs ~uses_history row.fact.fact in
    List.fold_left include_source inputs row.neighbors) none batch.rows
  in
  match Request.conflict_ids batch with
  | [] -> inputs
  | conflicts -> include_conflicts ledger conflicts inputs
;;

type continuity =
  | Broken
  | Tracked of { image : Commits.snapshot; remaining : Ids.t; history_stable : bool }

type t = continuity Stores.t
let empty = Stores.empty

(* Bound each Keeper's set by the original authorized read. A long
   queue wait can only shrink it, even if the writer never stops. *)
let capture ~bases (read : Ledger.reconciliation) =
  let inputs = List.fold_left include_source none read.current_facts in
  Stores.filter_map (fun (keeper, store) dependencies ->
    match store with
    | Commits.Source_bound -> None
    | Ordinary ->
      Option.map (fun image -> Tracked { image; remaining = dependencies.ids; history_stable = true })
        (Set_util.StringMap.find_opt keeper bases)) inputs
;;

let install ~during_read captured =
  Stores.union (fun _ _ _ -> Some Broken) during_read captured
;;

let observe (event : Commits.event) (rewrite : Commits.rewrite option) read =
  let advance = function
    | Some (Tracked { image; remaining; history_stable }) ->
      (match rewrite with
       | Some { before; after; affected } when before = image ->
         let remaining = List.fold_left (Fun.flip Ids.remove) remaining affected in
         (* Restoring an earlier version can change which previous
            claims reach a row without removing the row itself. *)
         let history_stable = history_stable && List.is_empty affected in
         Some (Tracked { image = after; remaining; history_stable })
       | None | Some _ -> Some Broken)
    | Some Broken | None -> Some Broken
  in
  Stores.update (event.keeper_id, event.store) advance read
;;

let current read inputs =
  Stores.for_all (fun key required ->
    match Stores.find_opt key read with
    | None -> true (* No proof at capture and no subsequent commit. *)
    | Some Broken -> false
    | Some (Tracked { history_stable = true; _ }) -> true
    | Some (Tracked { remaining; history_stable = false; _ }) ->
      (* Only a current fact can survive by identity alone. A member
         held by a past departure needs the original history too. *)
      not required.uses_history
      && Ids.for_all (fun id -> Ids.mem id remaining) required.ids) inputs
;;
