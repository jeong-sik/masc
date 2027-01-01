module Commits = Keeper_memory_commit_notifications
module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request
module Ids = Set_util.StringSet
module By_id = Set_util.StringMap
module Stores = Map.Make (struct
    type t = string * Commits.store
    let compare = Stdlib.compare
  end)

type dependencies = { ids : Ids.t; previous : Ids.t }
let no_dependencies = { ids = Ids.empty; previous = Ids.empty }

type inputs =
  { subjects : dependencies Stores.t
  ; neighbors : dependencies Stores.t
  ; conflicts : dependencies Stores.t
  }
let none = { subjects = Stores.empty; neighbors = Stores.empty; conflicts = Stores.empty }

let include_fact inputs ~uses_history = function
  | Ledger.Source_bound { keeper_id; _ } ->
    Stores.add (keeper_id, Commits.Source_bound) no_dependencies inputs
  | Ordinary { keeper_id; claim_sha256 } ->
    let id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
    let add prior =
      let { ids; previous } = Option.value prior ~default:no_dependencies in
      let previous = if uses_history then Ids.add id previous else previous in
      Some { ids = Ids.add id ids; previous }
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

(* Follow only the origins the projected ledger used. Two branches can
   end at the same current fact while only one explains a previous claim.
   An intermediate replacement on that branch still matters. *)
type paths = { destination : string By_id.t; intact : Ids.t }
let no_paths = { destination = By_id.empty; intact = Ids.empty }

let add_paths ~successors ~target claims paths =
  let rec follow index seen id =
    if String.equal id target || By_id.find_opt id index = Some target then
      Some (Ids.fold (fun source map -> By_id.add source target map) seen index)
    else if Ids.mem id seen || By_id.mem id index then None
    else match By_id.find_opt id successors with
      | None -> None
      | Some next -> follow index (Ids.add id seen) next
  in
  let add index origin = Option.bind index (fun map -> follow map Ids.empty origin) in
  let protect index (claim : Ledger.previous_claim) =
    match claim.origins with
    | [] -> None
    | origins -> List.fold_left add index origins
  in
  match List.fold_left protect (Some paths.destination) claims with
  | None -> paths
  | Some destination -> { destination; intact = Ids.add target paths.intact }
;;

let interrupt paths affected =
  let intact = List.fold_left (fun intact id ->
    let intact = Ids.remove id intact in
    match By_id.find_opt id paths.destination with
    | None -> intact
    | Some target -> Ids.remove target intact) paths.intact affected in
  { paths with intact }
;;

type interruption =
  | Read_unverified
  | Notice_without_proof
  | Disconnected_notices
  | Read_outside_chain
  | Predecessor_mismatch

type continuity =
  | Broken of interruption
  | Tracked of { image : Commits.snapshot; remaining : Ids.t; history_stable : bool; paths : paths option }

(* A notification can precede or follow the read of this particular
   Keeper. Only the initial read needs this order. No queue or model
   wait keeps the stream, nor can a later proof repair a gap. *)
type stream = Gap of interruption | Writes of Commits.rewrite * Commits.rewrite list
type captured = continuity Stores.t
type t = Collecting of stream Stores.t | Installed of captured
let empty = Collecting Stores.empty

(* Bound each Keeper's set by the original authorized read. A long
   queue wait can only shrink it, even if the writer never stops. *)
let capture ~bases (read : Ledger.reconciliation) =
  let include_current stores (source : Ledger.pending_fact) =
    match source.fact with
    | Source_bound _ -> stores
    | Ordinary { keeper_id; claim_sha256 } ->
      match By_id.find_opt keeper_id bases with
      | None -> stores
      | Some (basis : Workspace_memory_context.ordinary_basis) ->
        let id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
        let add prior =
          let _, remaining, paths = Option.value prior ~default:(basis.image, Ids.empty, None) in
          let paths = Option.map (fun successors ->
            let paths = Option.value paths ~default:no_paths in
            match Ledger.Fact_map.find_opt source.fact read.previous_claims with
            | None | Some [] -> paths
            | Some claims -> add_paths ~successors ~target:id claims paths) basis.successors in
          Some (basis.image, Ids.add id remaining, paths)
        in
        Stores.update (keeper_id, Commits.Ordinary) add stores
  in
  List.fold_left include_current Stores.empty read.current_facts
  |> Stores.map (fun (image, remaining, paths) ->
    Tracked { image; remaining; history_stable = true; paths })
;;

let advance read (step : Commits.rewrite) =
  match read with
  | Tracked { image; remaining; history_stable; paths } when step.before = image ->
    let remaining = List.fold_left (Fun.flip Ids.remove) remaining step.affected in
    (* With only a snapshot, even a touch must recheck every dependency
       against the current IDs. There is no proof for historical links. *)
    let paths = Option.map (fun paths -> interrupt paths step.affected) paths in
    let history_stable = history_stable && Option.is_some paths && List.is_empty step.affected in
    Tracked { image = step.after; remaining; history_stable; paths }
  | Tracked _ -> Broken Predecessor_mismatch
  | Broken _ -> read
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
        | [] -> Broken Read_outside_chain
        | earlier :: rest -> find (step :: suffix) earlier rest
    in
    find [] last earlier
  | Some (Broken _ as read), _ -> read
  | (None | Some (Tracked _)), Gap why -> Broken why
  | None, Writes _ -> Broken Read_unverified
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
      | Some (Gap _ as gap), _ -> gap
      | Some (Writes _), Some _ -> Gap Disconnected_notices
      | (None | Some (Writes _)), None -> Gap Notice_without_proof
    in
    Collecting (update append streams)
  | Installed stores ->
    let apply prior step =
      match prior, step with
      | Some (Broken _ as read), _ -> read
      | Some (Tracked _ as read), Some step -> advance read step
      | (None | Some (Tracked _)), None -> Broken Notice_without_proof
      | None, Some _ -> Broken Read_unverified
    in
    Installed (update apply stores)
;;

let search_image read (fact : Ledger.fact_ref) =
  match read, fact with
  | Collecting _, _ | Installed _, Source_bound _ -> None
  | Installed stores, Ordinary { keeper_id; claim_sha256 } ->
    match Stores.find_opt (keeper_id, Commits.Ordinary) stores with
    | Some (Tracked { image; remaining; paths = Some _; _ }) ->
      let id = Keeper_memory_os_types.ordinary_memory_id_of_digest claim_sha256 in
      if Ids.mem id remaining then Some image else None
    | None | Some (Broken _ | Tracked { paths = None; _ }) -> None
;;

type loss =
  | Subject_affected
  | Neighbor_affected
  | Conflict_unconfirmed
  | Previous_claims_unconfirmed
  | Continuity_unconfirmed of interruption
  | Source_bound_committed

type losses = loss * loss list
module Loss = Set.Make (struct type t = loss let compare = Stdlib.compare end)

(* This is the admission decision itself. A later observation cannot
   explain a retired request. Keep all failed roles at this check. *)
let losses read inputs =
  let lookup key = match read with
    | Collecting _ -> Some (Broken Read_unverified)
    | Installed stores -> Stores.find_opt key stores
  in
  let check role dependencies lost =
    Stores.fold (fun ((_, store) as key) required lost ->
      match lookup key with
      | None | Some (Tracked { history_stable = true; _ }) -> lost
      | Some (Broken why) ->
        let reason = match store with
          | Commits.Ordinary -> Continuity_unconfirmed why
          | Source_bound -> Source_bound_committed
        in
        Loss.add reason lost
      | Some (Tracked { remaining; history_stable = false; paths; _ }) ->
        (* A conflict member kept only by an earlier departure also
           lacks a current id. Its conflict needs the original history. *)
        let intact = match paths with None -> Ids.empty | Some paths -> paths.intact in
        let lost = if Ids.subset required.previous intact then lost
          else Loss.add Previous_claims_unconfirmed lost in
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
