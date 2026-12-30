module Commits = Keeper_memory_commit_notifications
module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request
module Ids = Set_util.StringSet
module Stores = Map.Make (struct
    type t = string * Commits.store
    let compare = Stdlib.compare
  end)

type dependencies = { ids : Ids.t; uses_history : bool }
type inputs =
  { subjects : dependencies Stores.t
  ; neighbors : dependencies Stores.t
  ; conflicts : dependencies Stores.t
  }
let none = { subjects = Stores.empty; neighbors = Stores.empty; conflicts = Stores.empty }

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

let include_row inputs (row : Request.row) =
  let uses_history = not (List.is_empty row.previous_claims) in
  { inputs with
    subjects = include_fact inputs.subjects ~uses_history row.fact.fact
  ; neighbors = List.fold_left include_source inputs.neighbors row.neighbors
  }
;;

(* Losing an unquoted member can dissolve a quoted conflict. Follow
   ledger identities, including support kept outside current Memory. *)
let fold_members ~ledger batch add init =
  match Request.conflict_ids batch with
  | [] -> init
  | conflicts ->
    let shown = Ids.of_list (List.map snd conflicts) in
    List.fold_left (fun acc (fact, disposition) ->
      match disposition with
      | Ledger.Conflict_member id when Ids.mem id shown -> add acc id fact
      | Conflict_member _ | Claim_member _ | Excluded _ -> acc)
      init (Ledger.dispositions ledger)
;;

let required ~ledger (batch : Request.batch) =
  let conflicts = fold_members ~ledger batch
      (fun stores _ fact -> include_fact stores ~uses_history:false fact) Stores.empty in
  List.fold_left include_row { none with conflicts } batch.rows
;;

type continuity =
  | Broken
  | Tracked of { image : Commits.snapshot; remaining : Ids.t; history_stable : bool }

(* A notification can precede or follow the read of this particular
   Keeper. Only the initial read needs this order. No queue or model
   wait keeps the stream, nor can a later proof repair a gap. *)
type stream = Gap | Writes of Commits.rewrite * Commits.rewrite list
type captured = continuity Stores.t
type t = Collecting of stream Stores.t | Installed of captured
let empty = Collecting Stores.empty

(* Bound each Keeper's set by the original authorized read. A long
   queue wait can only shrink it, even if the writer never stops. *)
let capture ~bases (read : Ledger.reconciliation) =
  let inputs = List.fold_left include_source Stores.empty read.current_facts in
  Stores.filter_map (fun (keeper, store) dependencies ->
    match store with
    | Commits.Source_bound -> None
    | Ordinary ->
      Option.map (fun image -> Tracked { image; remaining = dependencies.ids; history_stable = true })
        (Set_util.StringMap.find_opt keeper bases)) inputs
;;

let advance read (step : Commits.rewrite) =
  match read with
  | Tracked { image; remaining; history_stable } when step.before = image ->
    let remaining = List.fold_left (Fun.flip Ids.remove) remaining step.affected in
    (* Restoring an earlier version can change which previous
       claims reach a row without removing the row itself. *)
    let history_stable = history_stable && List.is_empty step.affected in
    Tracked { image = step.after; remaining; history_stable }
  | Tracked _ | Broken -> Broken
;;

(* Work backwards to the exact image confirmed by the open writer.
   The prefix is already in the read. Apply only the suffix, in order,
   with the same checks as a notification arriving after installation. *)
let join captured stream =
  match captured, stream with
  | Some (Tracked { image; _ } as read), Writes (last, earlier) ->
    let rec find suffix (step : Commits.rewrite) prior =
      if step.after = image then List.fold_left advance read suffix
      else if step.before = image then List.fold_left advance read (step :: suffix)
      else match prior with
        | [] -> Broken
        | earlier :: rest -> find (step :: suffix) earlier rest
    in
    find [] last earlier
  | None, _ | Some Broken, _ | Some (Tracked _), Gap -> Broken
;;

let install ~during_read captured =
  match during_read with
  | Installed _ -> invalid_arg "curator inputs already installed"
  | Collecting streams ->
    Installed (Stores.fold (fun key stream stores ->
      Stores.update key (fun prior -> Some (join prior stream)) stores) streams captured)
;;

let observe (event : Commits.event) (rewrite : Commits.rewrite option) read =
  let key = event.keeper_id, event.store in
  let update f entries =
    Stores.update key (fun prior -> Some (f prior rewrite)) entries
  in
  match read with
  | Collecting streams ->
    let append prior (step : Commits.rewrite option) =
      match prior, step with
      | None, Some step -> Writes (step, [])
      | Some (Writes (last, earlier)), Some step when last.after = step.before ->
        Writes (step, last :: earlier)
      | Some (Gap | Writes _), _ | None, None -> Gap
    in
    Collecting (update append streams)
  | Installed stores ->
    let apply prior step =
      match prior, step with
      | Some current, Some step -> advance current step
      | None, _ | Some _, None -> Broken
    in
    Installed (update apply stores)
;;

type loss =
  | Subject_affected
  | Neighbor_affected
  | Conflict_unconfirmed
  | Previous_claims_unconfirmed
  | Continuity_unconfirmed
  | Source_bound_committed

type losses = loss * loss list
module Loss = Set.Make (struct type t = loss let compare = Stdlib.compare end)

(* This is the admission decision itself. A later observation cannot
   explain a retired request. Keep all failed roles at this check. *)
let losses read inputs =
  let lookup key = match read with
    | Collecting _ -> Some Broken
    | Installed stores -> Stores.find_opt key stores
  in
  let check role dependencies lost =
    Stores.fold (fun ((_, store) as key) required lost ->
      match lookup key with
      | None | Some (Tracked { history_stable = true; _ }) -> lost
      | Some Broken ->
        let reason = match store with
          | Commits.Ordinary -> Continuity_unconfirmed
          | Source_bound -> Source_bound_committed
        in
        Loss.add reason lost
      | Some (Tracked { remaining; history_stable = false; _ }) ->
        (* A conflict member kept only by an earlier departure also
           lacks a current id. Its conflict needs the original history. *)
        let lost = if required.uses_history then Loss.add Previous_claims_unconfirmed lost else lost in
        if Ids.for_all (fun id -> Ids.mem id remaining) required.ids then lost
        else Loss.add role lost)
      dependencies lost
  in
  match Loss.empty
        |> check Subject_affected inputs.subjects
        |> check Neighbor_affected inputs.neighbors
        |> check Conflict_unconfirmed inputs.conflicts
        |> Loss.elements with
  | [] -> None
  | first :: rest -> Some (first, rest)
;;

(* Only used for scheduling after the whole answer was discarded. Check
   each row separately so a shared Keeper need not mean shared evidence.
   Index the failed conflicts once, including their unquoted members. *)
let affected_subjects read ~ledger (batch : Request.batch) =
  let failed inputs = Option.is_some (losses read inputs) in
  let lost = fold_members ~ledger batch (fun lost id fact ->
    if failed { none with conflicts = include_fact Stores.empty ~uses_history:false fact }
    then Ids.add id lost else lost) Ids.empty in
  let quotes (source : Ledger.pending_fact) =
    match Ledger.disposition ledger source.fact with
    | Some (Ledger.Conflict_member id) -> Ids.mem id lost
    | Some (Claim_member _ | Excluded _) | None -> false
  in
  List.filter_map (fun (row : Request.row) ->
    if failed (include_row none row)
       || (not (Ids.is_empty lost) && (quotes row.fact || List.exists quotes row.neighbors))
    then Some row.fact.fact else None) batch.rows
;;
