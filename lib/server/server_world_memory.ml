module Fields = Json_decode_fields
module World = World_memory_types
module Sources = World_memory_sources
module View = World_memory_view
module Diff = Memory_diff_projection
module Changes = World_memory_changes
module Numbers = Map.Make (Int)
module Positions = Set.Make (Int)
module Facts = Set_util.StringMap
module Ids = Set_util.StringSet

open Result.Syntax

type reference = Change of int | Current of string * int
type target = Scene | Pinned of int | Compare of int * int | Matches of int

let reference json =
  match Fields.member "seq" json with
  | `Int seq when seq > 0 ->
    let+ _ = Fields.object_fields ~context:"memory change" ~required:[ "kind"; "seq" ] json in
    Change seq
  | `Null ->
    let* _ = Fields.object_fields ~context:"current memory"
      ~required:[ "kind"; "fact_id"; "revision" ] json in
    let* id = Fields.required_string_field json "fact_id" in
    let* revision = Fields.required_int_field json "revision" in
    if String.trim id = "" || revision <= 0 then Error "invalid memory version"
    else Ok (Current (id, revision))
  | _ -> Error "invalid memory sequence"
;;

type link = { source : int; target : int; kind : World.edge_kind; edge_seq : int }
type context = Previous of string | Opposing of string

type origin =
  | Current_fact of { id : string; revision : int; alignment : Sources.alignment }
  | Claim_change of { seq : int; id : string; revision : int; current_revision : int option }
  | Other_change of int

type item =
  { state : string
  ; title : string
  ; detail : string
  ; context : context option
  ; at_ms : int option
  ; actor : string option
  ; supporters : string list
  ; origin : origin
  ; links : link list
  ; missing_relation : bool
  }

type period = { from_unix : float; to_unix : float; expected_missing : int option }
type t =
  { items : item Numbers.t
  ; checked_period : (period * int) option
  ; curator : Sources.observation option
  }
type checked_period =
  { bounds : period
  ; missing_evidence : int
  ; first_change_ms : int option
  ; last_change_ms : int option
  }
type error = Invalid | Changed | Unavailable
type coverage = Catalog | Used of int list

let without_period ?curator items = { items; checked_period = None; curator }
let checked_period ledger =
  Option.map (fun (bounds, missing_evidence) ->
    let include_time _ item (first, last) =
      match item.at_ms with
      | None -> first, last
      | Some at ->
        Some (Int.min at (Option.value first ~default:at)),
        Some (Int.max at (Option.value last ~default:at))
    in
    let first_change_ms, last_change_ms = Numbers.fold include_time ledger.items (None, None) in
    { bounds; missing_evidence; first_change_ms; last_change_ms }) ledger.checked_period
;;

(* [None] watches the entire scene. A selector's choice can narrow the
   content to check, never the read permissions or the initial counts. *)
let watched positions n =
  match positions with None -> true | Some set -> Positions.mem n set
;;

let find ledger n = Numbers.find_opt n ledger.items
let observes_curator ledger =
  Numbers.exists (fun _ item ->
    match item.origin with
    | Current_fact _ -> true
    | Claim_change _ | Other_change _ -> false) ledger.items
;;

let missing_relation ledger = Numbers.exists (fun _ item -> item.missing_relation) ledger.items

let can_compare items ~earlier ~later =
  let recorded n =
    match find items n with
    | Some { origin = Claim_change { seq; id; revision; _ }; _ } -> Some (seq, id, revision)
    | Some { origin = (Current_fact _ | Other_change _); _ } | None -> None
  in
  match recorded earlier, recorded later with
  | Some (a, first, rev_a), Some (b, second, rev_b) ->
    String.equal first second && a < b && rev_a < rev_b
  | Some _, None | None, _ -> false
;;

let dated origin at state title detail =
  { state; title; detail; context = None; origin
  ; at_ms = Option.map (fun time -> int_of_float (time *. 1000.)) at
  ; actor = None; supporters = []; links = []; missing_relation = false }
;;

(* Read the same three changes the GraphQL chronology reads. Prose is
   presentation only. A retraction describes the sentence withdrawn. *)
let history_item = function
  | Diff.World_claim change ->
    let title, context =
      match change.kind, change.previous_claim with
      | Retracted, Some before -> before, None
      | Updated, Some before -> change.claim, Some (Previous before)
      | (Added | Updated | Retracted), _ -> change.claim, None
    in
    let current_revision =
      Option.map (fun (current : Diff.world_current_ref) -> current.current_revision) change.current_ref in
    let origin = Claim_change
        { seq = change.seq; id = change.fact_id; revision = change.revision; current_revision } in
    let item = dated origin change.recorded_at
        (Diff.claim_change_kind_name change.kind) title change.summary in
    { item with context; actor = Some change.actor }
  | Diff.World_edge row ->
    (match row.relation with
     | None ->
       let item = dated (Other_change row.seq) row.recorded_at "edge_added" "관계 추가"
           "관계를 기록한 당시 두 문장을 확인할 수 없습니다." in
       { item with missing_relation = true }
     | Some rel ->
       let title, context = match rel.edge.kind with
         | Contradicts -> rel.from_claim, Opposing rel.to_claim
         | Supersedes | Refines -> rel.from_claim, Previous rel.to_claim
       in
       let reason = if rel.replaces_retired then "" else rel.edge.reason in
       let item = dated (Other_change row.seq) row.recorded_at (World.edge_kind_to_string rel.edge.kind) title reason in
       { item with context = Some context })
  | Diff.World_index row ->
    dated (Other_change row.seq) row.recorded_at "index_upserted" "색인 갱신" "색인이 갱신됐습니다."
;;

let history ~reads_keeper ~base_path ~period wanted =
  let* snapshot = Changes.read_balance_snapshot ~reads_keeper ~base_path
    |> Result.map_error (fun _ -> Unavailable) in
  (* The browser must not be able to silently drop a change in the middle
     of a period. Replay the fixed bounds, never slide them to dispatch time. *)
  let rows, checked_period =
    match period with
    | None ->
      Diff.world_changes_by_seq ~selected:(fun seq -> Numbers.mem seq wanted) snapshot, None
    | Some ({ from_unix; to_unix; _ } as bounds) ->
      let changes, missing = Diff.world_changes_in_period ~from_unix ~to_unix snapshot in
      changes, Some (bounds, missing)
  in
  let include_event items change =
    let item = history_item change in
    let position = match item.origin with
      | Claim_change { seq; _ } | Other_change seq -> Numbers.find_opt seq wanted
      | Current_fact _ -> None
    in
    match position with
    | None -> items
    | Some position -> Numbers.add position item items
  in
  let items = List.fold_left include_event Numbers.empty rows in
  let count = Numbers.cardinal wanted in
  let gaps_agree = match checked_period with
    | Some ({ expected_missing = Some expected; _ }, missing) -> expected = missing
    | Some ({ expected_missing = None; _ }, _) | None -> true
  in
  if gaps_agree && List.length rows = count && Numbers.cardinal items = count
  then Ok { items; checked_period; curator = None }
  else Error Changed
;;

(* Adding a contradiction does not increment either fact's revision.
   Check the union of direct neighbours of the original choices only.
   A neighbour of a neighbour cannot expand a question. *)
let neighbourhood ~wanted ~edges roots =
  let adjacent ids (edge : World.world_edge) =
    if Ids.mem edge.from_fact_id roots then Ids.add edge.to_fact_id ids
    else if Ids.mem edge.to_fact_id roots then Ids.add edge.from_fact_id ids
    else ids
  in
  let needed = List.fold_left adjacent roots edges in
  Ids.cardinal needed = Facts.cardinal wanted && Ids.for_all (fun id -> Facts.mem id wanted) needed
;;

let covers_view ~positions ~target ~wanted ~facts ~edges =
  let roots pick = Facts.fold (fun id (n, _) ids ->
    if pick n then Ids.add id ids else ids) wanted Ids.empty in
  match target with
  | Matches count ->
    let chosen = roots (fun n -> n <= count) in
    Ids.cardinal chosen = count && neighbourhood ~wanted ~edges chosen
  | Pinned n when Facts.exists (fun _ (position, _) -> position = n) wanted ->
    neighbourhood ~wanted ~edges (roots (Int.equal n))
  | Pinned _ | Compare _ | Scene ->
    (match positions with
     | None -> List.length facts = Facts.cardinal wanted
     | Some selected ->
       (* A new fact outside the original scene is harmless unless it has
          a direct relation to the material that is about to be used. *)
       List.for_all (fun (edge : World.world_edge) ->
         match Facts.find_opt edge.from_fact_id wanted, Facts.find_opt edge.to_fact_id wanted with
         | Some (n, _), None | None, Some (n, _) -> not (Positions.mem n selected)
         | Some _, Some _ | None, None -> true) edges)
;;

let current ~previous ~reads_keeper ~base_path ~positions ~target wanted =
  let* view = View.read ~reads_keeper ~base_path |> Result.map_error (fun _ -> Unavailable) in
  match view with
  | View.Missing -> Error Changed
  | Available { facts; edges; _ } ->
    let requested items (fact : World.world_fact) =
      match Facts.find_opt fact.fact_id wanted with
      | Some (n, revision) when revision = fact.revision || not (watched positions n) ->
        Numbers.add n fact items
      | Some _ | None -> items
    in
    let requested = List.fold_left requested Numbers.empty facts in
    if Numbers.cardinal requested <> Facts.cardinal wanted
       || not (covers_view ~positions ~target ~wanted ~facts ~edges)
    then Error Changed
    else (
      (* A source classification can change without a World revision. *)
      let selected = Numbers.fold (fun n fact acc ->
        if watched positions n then fact :: acc else acc) requested [] in
      let curator = Sources.reobserve ~previous ~base_path ~reads_keeper selected in
      let item (fact : World.world_fact) =
        let origin = Current_fact
          { id = fact.fact_id; revision = fact.revision
          ; alignment = Sources.observed_alignment curator fact } in
        { state = World.lifecycle_to_string fact.lifecycle; title = fact.claim
        ; detail = Keeper_memory_os_types.category_to_string fact.category; context = None
        ; at_ms = None; actor = None; supporters = View.supporting_keepers fact
        ; origin; links = []; missing_relation = false }
      in
      let items = Numbers.map item requested in
      let connect items (edge : World.world_edge) =
        match Facts.find_opt edge.from_fact_id wanted, Facts.find_opt edge.to_fact_id wanted with
        | Some (source, _), Some (target, _) when source <> target ->
          let link = { source; target; kind = edge.kind; edge_seq = edge.created_seq } in
          let attach = Option.map (fun item -> { item with links = link :: item.links }) in
          items |> Numbers.update source attach |> Numbers.update target attach
        | Some (n, _), None | None, Some (n, _) when edge.kind = Contradicts ->
          (* A neighbour can itself have an objection outside this question.
             Do not reveal its identity or suggest this is the whole record. *)
          Numbers.update n (Option.map (fun item -> { item with missing_relation = true })) items
        | _ -> items
      in
      Ok (without_period ?curator (List.fold_left connect items edges)))
;;

let resolve ~previous ~base_path ~reads_keeper ~target ~positions ~period references =
  let rec collect changes facts = function
    | [] ->
      (match Numbers.is_empty changes, Facts.is_empty facts, period with
       | true, true, None -> Ok (without_period Numbers.empty)
       | _, true, _ ->
         (match target with
          | Matches n when n <> Numbers.cardinal changes -> Error Invalid
          | Matches _ | Scene | Compare _ | Pinned _ -> history ~reads_keeper ~base_path ~period changes)
       | true, false, None -> current ~previous ~reads_keeper ~base_path ~positions ~target facts
       | _, false, _ -> Error Invalid)
    | (n, Change seq) :: rest ->
      if Numbers.mem seq changes then Error Invalid
      else collect (Numbers.add seq n changes) facts rest
    | (n, Current (id, revision)) :: rest ->
      if Facts.mem id facts then Error Invalid
      else collect changes (Facts.add id (n, revision) facts) rest
  in
  collect Numbers.empty Facts.empty references
;;

let read ~base_path ~reads_keeper ~target ~period references =
  if Option.exists (fun p -> target <> Scene || p.to_unix > Time_compat.now ()) period
  then Error Invalid
  else resolve ~previous:None ~base_path ~reads_keeper ~target ~positions:None ~period references
;;

let recheck ~base_path ~reads_keeper ~target references previous coverage =
  let positions = match coverage, target with
    | Catalog, _ | Used _, (Pinned _ | Compare _ | Matches _) -> None
    | Used ns, Scene -> Some (Positions.of_list ns)
  in
  let period = Option.map fst previous.checked_period in
  let* items = resolve ~previous:previous.curator ~base_path ~reads_keeper ~target
      ~positions ~period references in
  let agrees n before =
    match find items n with
    | None -> false
    | Some after when watched positions n -> before = after
    | Some after ->
      String.equal before.state after.state && before.missing_relation = after.missing_relation
  in
  if previous.checked_period = items.checked_period && Numbers.for_all agrees previous.items
  then Ok () else Error Changed
;;
