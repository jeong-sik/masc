module Ledger = Workspace_memory_ledger

(* The key contains only the kind of assignment and its final stage in this
   batch. No Keeper, source, text or group identifier survives in the count. *)
type action =
  | Created of Ledger.corroboration_stage
  | Joined of Ledger.corroboration_stage
  | New_conflict
  | Joined_conflict
  | Excluded

module Counts = Map.Make (struct
  type t = action
  let compare = Stdlib.compare
end)

type t = int Counts.t
let empty = Counts.empty
let add = Counts.union (fun _ a b -> Some (a + b))
let confirmed counts = Counts.fold (fun _ n total -> total + n) counts 0

let fields action =
  let kind name = "kind", `String name in
  let stage value = "stage", `String (Ledger.corroboration_stage_to_string value) in
  match action with
  | Created value -> [ kind "claim_created"; stage value ]
  | Joined value -> [ kind "claim_joined"; stage value ]
  | New_conflict -> [ kind "conflict_created" ]
  | Joined_conflict -> [ kind "conflict_joined" ]
  | Excluded -> [ kind "fact_excluded" ]
;;

let to_json counts =
  `List (Counts.bindings counts |> List.map (fun (action, n) ->
    `Assoc (fields action @ [ "confirmed", `Int n ])))
;;

(* Interpret each applied assignment once, before writing the log. Use
   precisely the same action for its payload and for the candidate count. *)
let entries changes =
  let emit totals (change : Ledger.applied_assignment) =
    let write action key summary fact payload =
      let totals = Counts.update action
        (function None -> Some 1 | Some n -> Some (n + 1)) totals in
      let payload = fields action @ (("fact", Ledger.fact_ref_to_json fact) :: payload) in
      totals, (key, summary, `Assoc payload)
    in
    let claim action fact (entry : Ledger.claim_provenance) summary extra =
      write action ("claim:" ^ entry.claim_id) summary fact
        (("claim_id", `String entry.claim_id) :: extra)
    in
    let conflict action fact id summary extra =
      write action ("conflict:" ^ id) summary fact (("conflict_id", `String id) :: extra)
    in
    match change with
    | Claim_created (fact, entry) ->
      claim (Created entry.stage) fact entry
        (Printf.sprintf "Created claim %s: %s" entry.claim_id entry.claim)
        [ "claim", `String entry.claim ]
    | Claim_joined (fact, entry) ->
      claim (Joined entry.stage) fact entry (Printf.sprintf "Joined claim %s" entry.claim_id) []
    | Conflict_created { fact; conflict_id; description } ->
      conflict New_conflict fact conflict_id
        (Printf.sprintf "Created conflict %s: %s" conflict_id description)
        [ "description", `String description ]
    | Conflict_joined { fact; conflict_id } ->
      conflict Joined_conflict fact conflict_id (Printf.sprintf "Joined conflict %s" conflict_id) []
    | Fact_excluded { fact; reason } ->
      write Excluded "excluded" (Printf.sprintf "Excluded fact (%s)" reason)
        fact [ "reason", `String reason ]
  in
  List.fold_left_map emit empty changes
;;
