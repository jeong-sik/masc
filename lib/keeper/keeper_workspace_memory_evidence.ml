module Original = Workspace_memory_context
module Sources = World_memory_sources
module Shape = Argument_shape
module Ids = Set_util.StringSet

type t =
  { originals : Original.original_state list option
  ; classification : Sources.alignment option
  ; peers : string list option
  }

let state_name = function
  | Original.In_snapshot -> "exact_current"
  | Merged_or_revised -> "merged_or_revised"
  | Archived_by_molt -> "molted"
  | Not_in_snapshot -> "not_current"
  | Unresolved -> "unresolved"
;;

let classification_name = function
  | Sources.One_claim -> "one_claim"
  | Multiple_claims -> "multiple_claims"
  | In_conflict -> "in_conflict"
  | Unresolved -> "unresolved"
;;

let originals_key = "source_states"
let classification_key = "curator_sources"
let peers_key = "conflicting_fact_ids"
let present row =
  List.exists (fun key -> List.mem_assoc key row) [ originals_key; classification_key; peers_key ]
;;

let strings name items = `List (List.map (fun item -> `String (name item)) items)
let conflict_field peers = peers_key, strings Fun.id peers

let fields t =
  List.filter_map Fun.id
    [ Option.map conflict_field t.peers
    ; Option.map (fun states -> originals_key, strings state_name states) t.originals
    ; Option.map (fun group -> classification_key, `String (classification_name group)) t.classification
    ]
;;

let source_fields states alignment =
  fields { originals = Some (List.sort_uniq compare states); classification = Some alignment; peers = None }
;;

let choices name all = Shape.one_of (List.map (fun value -> name value, value) all)
let states = Shape.many (choices state_name Original.all_of_original_state)
let alignment = choices classification_name Sources.all_of_alignment
let ids = Shape.many Shape.any_text

let recorded ~fact_id row =
  let open Option.Syntax in
  let optional name shape =
    match List.assoc_opt name row with
    | None -> Some None
    | Some value -> Result.to_option (Shape.read shape name value) |> Option.map Option.some
  in
  let* originals = optional originals_key states in
  let* classification = optional classification_key alignment in
  let* peers = optional peers_key ids in
  let distinct items = List.length (List.sort_uniq compare items) = List.length items in
  let valid ids =
    List.for_all (fun peer ->
      World_memory_types.is_world_fact_id peer && not (String.equal peer fact_id)) ids
    && distinct ids
  in
  if Option.for_all distinct originals && Option.for_all valid peers
  then Some { originals; classification; peers }
  else None
;;

let consistent facts =
  let module Map = Set_util.StringMap in
  let page =
    List.fold_left (fun index (id, { peers; _ }) ->
      Map.add id (Option.map Ids.of_list peers) index) Map.empty facts
  in
  let linked id peer =
    match Map.find_opt peer page with
    | None -> true
    | Some None -> false
    | Some (Some ids) -> Ids.mem id ids
  in
  Map.for_all (fun _ peers -> Option.is_none peers) page
  || Map.for_all (fun id peers -> Option.exists (Ids.for_all (linked id)) peers) page
;;
