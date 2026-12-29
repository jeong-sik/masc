module Fields = Json_decode_fields
module World = World_memory_types
module View = World_memory_view
module Diff = Memory_diff_projection
module Changes = World_memory_changes
module Numbers = Map.Make (Int)
module Positions = Set.Make (Int)
module Facts = Set_util.StringMap
module Ids = Set_util.StringSet

open Result.Syntax

type reference = Change of int | Current of string * int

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

type item =
  { state : string
  ; title : string
  ; detail : string
  ; context : context option
  ; at_ms : int option
  ; actor : string option
  ; supporters : string list
  ; sequence : int option
  ; version : (string * int) option
  ; links : link list
  ; missing_relation : bool
  }

type t = item Numbers.t
type error = Invalid | Changed | Unavailable
type coverage = Catalog | Used of int list

(* [None] watches the entire scene. A selector's choice can narrow the
   content to check, never the read permissions or the initial counts. *)
let watched positions n =
  match positions with None -> true | Some set -> Positions.mem n set
;;

let find items n = Numbers.find_opt n items
let missing_relation = Numbers.exists (fun _ item -> item.missing_relation)

let can_compare items ~earlier ~later =
  match find items earlier, find items later with
  | Some { sequence = Some a; version = Some (first, rev_a); _ },
    Some { sequence = Some b; version = Some (second, rev_b); _ } ->
    String.equal first second && a < b && rev_a < rev_b
  | _ -> false
;;

let dated seq at state title detail =
  { state; title; detail; context = None; sequence = Some seq
  ; at_ms = Option.map (fun time -> int_of_float (time *. 1000.)) at
  ; actor = None; version = None; supporters = []; links = []; missing_relation = false }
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
    let item = dated change.seq change.recorded_at
        (Diff.claim_change_kind_name change.kind) title change.summary in
    { item with context; version = Some (change.fact_id, change.revision); actor = Some change.actor }
  | Diff.World_edge row ->
    (match row.relation with
     | None ->
       let item = dated row.seq row.recorded_at "edge_added" "관계 추가"
           "관계를 기록한 당시 두 문장을 확인할 수 없습니다." in
       { item with missing_relation = true }
     | Some rel ->
       let title, context = match rel.edge.kind with
         | Contradicts -> rel.from_claim, Opposing rel.to_claim
         | Supersedes | Refines -> rel.from_claim, Previous rel.to_claim
       in
       let reason = if rel.replaces_retired then "" else rel.edge.reason in
       let item = dated row.seq row.recorded_at (World.edge_kind_to_string rel.edge.kind) title reason in
       { item with context = Some context })
  | Diff.World_index row ->
    dated row.seq row.recorded_at "index_upserted" "색인 갱신" "색인이 갱신됐습니다."
;;

let history ~reads_keeper ~base_path wanted =
  let* snapshot = Changes.read_balance_snapshot ~reads_keeper ~base_path
    |> Result.map_error (fun _ -> Unavailable) in
  let include_event items ((event : World.change_event), visible) =
    match Numbers.find_opt event.seq wanted with
    | None -> items
    | Some position ->
      (match Diff.world_change event visible with
       | None -> items
       | Some change -> Numbers.add position (history_item change) items)
  in
  let items = List.fold_left include_event Numbers.empty snapshot.changes in
  if Numbers.cardinal items = Numbers.cardinal wanted then Ok items else Error Changed
;;

(* Adding a contradiction does not increment either fact's revision.
   Check membership against the same authorized snapshot as the text.
   A pinned question must not grow to include unrelated facts. *)
let covers_view ~positions ~focus ~wanted ~items ~facts ~edges =
  match Option.bind focus (find items) with
  | Some { version = Some (id, _); _ } ->
    let adjacent ids (edge : World.world_edge) =
      if String.equal edge.from_fact_id id then Ids.add edge.to_fact_id ids
      else if String.equal edge.to_fact_id id then Ids.add edge.from_fact_id ids
      else ids
    in
    let needed = List.fold_left adjacent (Ids.singleton id) edges in
    Ids.cardinal needed = Facts.cardinal wanted && Ids.for_all (fun id -> Facts.mem id wanted) needed
  | Some { version = None; _ } | None ->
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

let current ~reads_keeper ~base_path ~positions ~focus wanted =
  let* view = View.read ~reads_keeper ~base_path |> Result.map_error (fun _ -> Unavailable) in
  match view with
  | View.Missing -> Error Changed
  | Available { facts; edges; _ } ->
    let add items (fact : World.world_fact) =
      match Facts.find_opt fact.fact_id wanted with
      | Some (n, revision) when revision = fact.revision || not (watched positions n) ->
        let item =
          { state = World.lifecycle_to_string fact.lifecycle; title = fact.claim
          ; detail = Keeper_memory_os_types.category_to_string fact.category; context = None
          ; at_ms = None; actor = None; supporters = View.supporting_keepers fact
          ; sequence = None; version = Some (fact.fact_id, revision); links = []; missing_relation = false }
        in
        Numbers.add n item items
      | Some _ | None -> items
    in
    let items = List.fold_left add Numbers.empty facts in
    if Numbers.cardinal items <> Facts.cardinal wanted
       || not (covers_view ~positions ~focus ~wanted ~items ~facts ~edges)
    then Error Changed
    else (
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
      Ok (List.fold_left connect items edges))
;;

let resolve ~base_path ~reads_keeper ~focus ~positions references =
  let rec collect changes facts = function
    | [] ->
      (match Numbers.is_empty changes, Facts.is_empty facts with
       | true, true -> Ok Numbers.empty
       | false, true -> history ~reads_keeper ~base_path changes
       | true, false -> current ~reads_keeper ~base_path ~positions ~focus facts
       | false, false -> Error Invalid)
    | (n, Change seq) :: rest ->
      if Numbers.mem seq changes then Error Invalid
      else collect (Numbers.add seq n changes) facts rest
    | (n, Current (id, revision)) :: rest ->
      if Facts.mem id facts then Error Invalid
      else collect changes (Facts.add id (n, revision) facts) rest
  in
  collect Numbers.empty Facts.empty references
;;

let read ~base_path ~reads_keeper ~focus references =
  resolve ~base_path ~reads_keeper ~focus ~positions:None references
;;

let recheck ~base_path ~reads_keeper ~focus references previous coverage =
  let positions = match coverage, focus with
    | Catalog, _ | Used _, Some _ -> None
    | Used ns, None -> Some (Positions.of_list ns)
  in
  let* items = resolve ~base_path ~reads_keeper ~focus ~positions references in
  let agrees n before =
    match find items n with
    | None -> false
    | Some after when watched positions n -> before = after
    | Some after ->
      String.equal before.state after.state && before.missing_relation = after.missing_relation
  in
  if Numbers.for_all agrees previous then Ok () else Error Changed
;;
