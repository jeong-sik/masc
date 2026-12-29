module Schema = Gql_field_error.Schema
module Norm = World_constitution_types
module Store = World_constitution_store
module Index = Map.Make (String)
module Gaps = Set.Make (Int)

type movement = Addition | Replacement | Removal

type record =
  { sequence : int
  ; movement : movement
  ; by : string
  ; at : float
  ; reason : string option
  ; article : Norm.t option
  ; previous : int list
  }

type book =
  { current : int list
  ; records : record list
  ; restricted : bool
  ; isolated : int list
  ; unreadable : int list
  }

(* A reference is a literal Board id, sometimes with a board: scheme and a
   parenthesized note. Keep the entire note as testimony. Do not follow URLs
   or pick other names or ids out of its prose. *)
let board_node reference =
  let raw = String.trim reference in
  let coordinate =
    match String.index_opt raw ' ' with
    | Some i when i + 1 < String.length raw && raw.[i + 1] = '('
                  && String.ends_with ~suffix:")" raw -> String.sub raw 0 i
    | Some _ | None -> raw
  in
  let open Graphql_node_ref in
  let parse id =
    match Board_types.Comment_id.of_string id with
    | Ok comment -> Some (encode (Board (Comment comment)))
    | Error _ ->
      if String.starts_with ~prefix:"p-" id then
        Board_types.Post_id.of_string id |> Result.to_option
        |> Option.map (fun post -> encode (Board (Post post)))
      else None
  in
  match String.split_on_char ':' coordinate with
  | [ id ] | [ "board"; id ] -> parse id
  | _ -> None

(* This index links editions, it does not decide which norms are held.
   Forget *all* affected links on a withheld move. A later adoption must
   not appear to replace an earlier text across a gap in the record. *)
let project ~resolve_subject ~reads_keeper (ledger : Store.ledger) =
  let id = Norm.Article_id.to_string in
  (* A rejected line has no trustworthy target. It breaks attribution
     across that point, but cannot revoke any text held by the store. *)
  let gaps =
    List.fold_left (fun acc (line : Store.rejected_line) ->
      Gaps.add line.decoded_before acc) Gaps.empty ledger.rejected
  in
  let step (index, records, restricted, seq) entry =
    let sequence = seq + 1 in
    let last_gap = Gaps.find_last_opt (fun n -> n < sequence) gaps |> Option.value ~default:0 in
    let movement, by, at, reason, article, affected =
      match entry with
      | Norm.Added a -> Addition, a.author, a.at, None, Some a, [ a.id ]
      | Norm.Replaced { article; by; at; reason; superseded } ->
        Replacement, by, at, reason, Some article, article.id :: superseded
      | Norm.Removed { id; by; at; reason } -> Removal, by, at, reason, None, [ id ]
    in
    let subjects_match accepts =
      accepts by && Option.for_all (fun (a : Norm.t) -> accepts a.author) article
    in
    let index, previous =
      List.fold_left
        (fun (index, previous) key ->
           let key = id key in
           match Index.find_opt key index with
           | None -> index, previous
           | Some record ->
             let previous = if record > last_gap then record :: previous else previous in
             Index.remove key index, previous)
        (index, []) affected
    in
    if not (subjects_match resolve_subject) then index, records, restricted, sequence
    else if not (subjects_match reads_keeper) then index, records, true, sequence
    else
      let index = match article with
        | Some a -> Index.add (id a.id) sequence index
        | None -> index
      in
      let row =
        { sequence; movement; by; at; reason; article; previous = List.rev previous }
      in
      index, row :: records, restricted, sequence
  in
  let index, records, restricted, _ =
    List.fold_left step (Index.empty, [], false, 0) ledger.entries
  in
  { current = List.filter_map
        (fun (a : Norm.t) -> Index.find_opt (id a.id) index) ledger.articles
  ; records = List.rev records
  ; restricted
  ; isolated = List.map (fun (l : Store.isolated_line) -> l.line_number) ledger.isolated
  ; unreadable = List.map (fun (l : Store.rejected_line) -> l.line_number) ledger.rejected
  }

let read (config : Workspace.config) reads_keeper =
  let open Result.Syntax in
  let* resolve_subject = Keeper_constitution_roster.read ~config in
  let+ ledger = Store.load ~base_path:config.base_path ~resolve_subject in
  project ~resolve_subject ~reads_keeper ledger

let make_field ~authorize =
  let field name typ get =
    Schema.field name ~typ ~args:Schema.Arg.[] ~resolve:(fun _ parent -> get parent)
  in
  let required = Schema.non_null in
  let many item = required (Schema.list (required item)) in
  let citation =
    Schema.obj "WorldConstitutionCitation"
      ~fields:
        [ field "reference" (required Schema.string) (fun (e : Norm.evidence) -> e.uri)
        ; field "boardNodeId" Schema.guid (fun (e : Norm.evidence) -> board_node e.uri)
        ]
  in
  let article =
    let field name typ (get : Norm.t -> _) = field name typ get in
    Schema.obj "WorldConstitutionArticle"
      ~fields:
        [ field "articleId" (required Schema.string) (fun a -> Norm.Article_id.to_string a.id)
        ; field "text" (required Schema.string) (fun a -> a.text)
        ; field "author" (required Schema.string) (fun a -> a.author)
        ; field "writtenAt" (required Schema.float) (fun a -> a.at)
        ; field "evidence" (many citation) (fun a -> a.evidence)
        ]
  in
  let movement =
    Schema.enum "WorldConstitutionMovement"
      ~values:
        [ Schema.enum_value "ADDED" ~value:Addition
        ; Schema.enum_value "REPLACED" ~value:Replacement
        ; Schema.enum_value "REMOVED" ~value:Removal
        ]
  in
  let record =
    Schema.obj "WorldConstitutionRecord"
      ~fields:
        [ field "sequence" (required Schema.int) (fun r -> r.sequence)
        ; field "kind" (required movement) (fun r -> r.movement)
        ; field "by" (required Schema.string) (fun r -> r.by)
        ; field "at" (required Schema.float) (fun r -> r.at)
        ; field "reason" Schema.string (fun r -> r.reason)
        ; field "previous" (many Schema.int) (fun r -> r.previous)
        ; field "article" article (fun r -> r.article)
        ]
  in
  let book =
    Schema.obj "WorldConstitution"
      ~fields:
        [ field "current" (many Schema.int) (fun b -> b.current)
        ; field "records" (many record) (fun b -> b.records)
        ; field "restricted" (required Schema.bool) (fun b -> b.restricted)
        ; field "isolatedLines" (many Schema.int) (fun b -> b.isolated)
        ; field "unreadableLines" (many Schema.int) (fun b -> b.unreadable)
        ]
  in
  Schema.io_field "worldConstitution" ~typ:(required book) ~args:Schema.Arg.[]
    ~resolve:(fun info () ->
      let open Result.Syntax in
      let* config, reads_keeper = authorize info.Schema.ctx in
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        read config reads_keeper)
      |> Result.map_error (fun error ->
        Log.Misc.warn "graphql worldConstitution: %s" (Store.read_error_to_string error);
        Gql_field_error.Failed "World constitution unavailable"))
