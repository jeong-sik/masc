type t =
  | Leaf of { path : string; block : Yojson.Safe.t }
  | Layout of { label : string option; children : t list; fallback : t list }
  | Container of { title : Yojson.Safe.t; subtitle : Yojson.Safe.t option;
                   icon : Yojson.Safe.t option; children : t list }

(* The only possible parents follow from the two-level nesting rule. *)
type group = Grid | Panel
type position = Root | Child of group | Grandchild of group

open Result.Syntax
let error path detail = Error (path ^ " " ^ detail)
let index path i = Printf.sprintf "%s[%d]" path i

let field key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let name path = function
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String name) when String.trim name <> "" -> Ok name
     | Some _ | None -> error (path ^ ".type") "must be a non-empty Block Kit type")
  | _ -> error path "must be a JSON object"

let permitted position kind =
  match position, kind with
  | _, ("alert" | "auth_provider") -> false
  | Root, _ -> true
  | (Child _ | Grandchild _), ("actions" | "context" | "divider" | "file" | "header"
            | "image" | "input" | "rich_text" | "section" | "table" | "video") -> true
  | (Child Grid | Grandchild Grid), ("card" | "carousel" | "data_table" | "data_visualization")
  | Child Grid, "container"
  | Child Panel, "layout" -> true
  | (Child (Grid | Panel) | Grandchild (Grid | Panel)), _ -> false

let map_at path f items =
  let rec loop i rev = function
    | [] -> Ok (List.rev rev)
    | item :: rest ->
      let* next = f (index path i) item in
      loop (i + 1) (next :: rev) rest
  in
  loop 0 [] items

let array ~min ~max path key item =
  match field key item with
  | Some (`List xs) when List.compare_length_with xs min >= 0 && List.compare_length_with xs max <= 0 ->
    Ok xs
  | Some _ | None ->
    error (path ^ "." ^ key) (Printf.sprintf "requires %d to %d items" min max)

let heading_limit = Slack_limits.heading_chars

let heading ~allow_mrkdwn path item =
  let* () =
    match field "type" item with
    | Some (`String "plain_text") -> Ok ()
    | Some (`String "mrkdwn") when allow_mrkdwn -> Ok ()
    | Some _ | None ->
      error (path ^ ".type")
        (if allow_mrkdwn then "must be plain_text or mrkdwn" else "must be plain_text")
  in
  match field "text" item with
  | Some (`String s) when String.trim s <> "" && String_util.utf8_length s <= heading_limit -> Ok item
  | Some _ | None ->
    error path (Printf.sprintf "needs text of 1 to %d characters" heading_limit)

let container_title path block =
  let* plain =
    match field "title" block with
    | Some title -> Result.map Option.some (heading ~allow_mrkdwn:false (path ^ ".title") title)
    | None -> Ok None
  in
  match field "rich_text_title" block, plain with
  | None, Some title -> Ok title
  | None, None -> error path "needs a plain title or rich_text_title"
  | Some rich, _ ->
    let path = path ^ ".rich_text_title" in
    match field "type" rich, field "elements" rich with
    | Some (`String "rich_text"), Some (`List (_ :: _)) -> Ok rich
    | Some (`String "rich_text"), _ -> error (path ^ ".elements") "needs a non-empty array"
    | _ -> error (path ^ ".type") "must be rich_text"

(* Older clients substitute these stable blocks for the grid. *)
let layout_fallback ~posting path block =
  let path = path ^ ".fallback" in
  let check path item =
    let* kind = name path item in
    match kind with
    | "context" | "divider" | "header" | "image" | "rich_text" | "section" | "table" | "video" ->
      let+ () = if posting then Slack_block_fields.validate ~path item else Ok () in
      Leaf {path; block = item}
    | _ -> error (path ^ ".type") (Printf.sprintf "%S is not a layout fallback block" kind)
  in
  match field "fallback" block with
  | None -> Ok []
  | Some (`List items) -> map_at path check items
  | Some _ -> error path "must be an array of blocks"

let width path item =
  match field "width" item with
  | Some (`String "narrow") -> Ok 1
  | None | Some (`String "standard") -> Ok 2
  | Some (`String "wide") -> Ok 3
  | Some _ -> error (path ^ ".width") "must be narrow, standard, or wide"

let layout_row parse_child path row =
  let parse_item path item =
    let* weight = width path item in
    let block_path = path ^ ".block" in
    match field "block" item with
    | None -> error block_path "is required"
    | Some block ->
      let* kind = name block_path block in
      let* node = parse_child block_path kind block in
      Ok (kind, weight, node)
  in
  let* items = array ~min:1 ~max:3 path "items" row in
  let* parsed = map_at (path ^ ".items") parse_item items in
  let wide =
    List.filter (function
      | ("carousel" | "data_table" | "data_visualization"), _, _ -> true
      | _ -> false) parsed in
  let total = List.fold_left (fun sum (_, weight, _) -> sum + weight) 0 parsed in
  match wide with
  | _ :: _ :: _ -> error path "can contain only one carousel, data table or chart"
  | [ "data_visualization", weight, _ ] when 2 * weight <= total ->
    error path "must give a chart more than half of the row width"
  | [] | [ _ ] -> Ok (List.map (fun (_, _, node) -> node) parsed)

let rec parse ~posting position path kind block =
  let* () = if posting then Slack_block_fields.validate ~path block else Ok () in
  let next parent = if position = Root then Child parent else Grandchild parent in
  match position, kind with
  | Grandchild _, ("layout" | "container") -> error path "exceeds two levels of layout and container"
  | _ when not (permitted position kind) ->
    error (path ^ ".type") (Printf.sprintf "%S is not allowed here in a message" kind)
  | (Root | Child _), "layout" ->
    let* label =
      match field "label" block with
      | Some (`String s) when String.trim s <> "" && String_util.utf8_length s <= heading_limit ->
        Ok (if field "is_label_visible" block = Some (`Bool true) then Some s else None)
      | Some _ | None ->
        error (path ^ ".label") (Printf.sprintf "needs 1 to %d characters" heading_limit)
    in
    (* A malformed alternative must stop a new post, but cannot erase
       the primary rows of a message Slack has already delivered. *)
    let* fallback =
      let parsed = layout_fallback ~posting path block in
      if posting then parsed else Ok (Result.value ~default:[] parsed)
    in
    let* rows = array ~min:1 ~max:5 path "rows" block in
    let child = parse ~posting (next Grid) in
    let* tree = map_at (path ^ ".rows") (layout_row child) rows in
    Ok (Layout { label; children = List.concat tree; fallback })
  | (Root | Child _), "container" ->
    let* title = container_title path block in
    let* subtitle =
      match field "subtitle" block with
      | Some item -> Result.map Option.some (heading ~allow_mrkdwn:true (path ^ ".subtitle") item)
      | None -> Ok None
    in
    let* blocks = array ~min:1 ~max:10 path "child_blocks" block in
    let child path item =
      let* kind = name path item in
      parse ~posting (next Panel) path kind item in
    let* children = map_at (path ^ ".child_blocks") child blocks in
    Ok (Container { title; subtitle; icon = Connector_choice.Wire.field "icon" block; children })
  | (Root | Child _ | Grandchild _), _ -> Ok (Leaf { path; block })

let top ~posting path block =
  let* kind = name path block in
  parse ~posting Root path kind block

let read block = top ~posting:false "block" block

(* Slack clients without action cells show their fallback text. Compare
   the total for each client instead of mixing longer cells from both. *)
type cell_cost = { interactive : int; static : int }
let both n = { interactive = n; static = n }
let add a b = { interactive = a.interactive + b.interactive; static = a.static + b.static }

type usage = { blocks : int; charts : int; markdown : int; table : int; data_table : cell_cost }

let checked path label limit value =
  if value <= limit then Ok value
  else error path (Printf.sprintf "exceeds %d %s per message" limit label)

let required_text path cell =
  match field "text" cell with
  | Some (`String text) when text <> "" -> Ok text
  | Some _ | None -> error (path ^ ".text") "requires non-empty text"

type table_kind = Plain | Data

let raw_cell path typ cell =
  let* () = match typ with
    | "raw_text" -> Ok ()
    | "raw_number" ->
      (match field "value" cell with
       | Some (`Int _ | `Intlit _) -> Ok ()
       | Some (`Float n) when Float.is_finite n -> Ok ()
       | Some _ | None -> error (path ^ ".value") "must be a finite number")
    | _ -> error path "requires a raw_text or raw_number cell" in
  Result.map Slack_limits.utf_16_units (required_text path cell)

let cell_chars ~kind ~header path cell =
  let* typ = name path cell in
  match kind, typ with
  | (Plain | Data), ("raw_text" | "raw_number") -> Result.map both (raw_cell path typ cell)
  | Data, "action_cell" ->
    let* label = match Connector_choice.Wire.field "element" cell with
      | Some button -> Slack_block_fields.button_text ~path:(path ^ ".element") button
      | None -> error path "needs a button element" in
    let interactive = Slack_limits.utf_16_units label in
    (match field "fallback" cell with
     | None -> Ok (both interactive)
     | Some fallback ->
       let path = path ^ ".fallback" in
       let* typ = name path fallback in
       let+ static = raw_cell path typ fallback in
       {interactive; static})
  | Data, "rich_text" when header -> error path "cannot be rich_text in a data_table header"
  | (Plain | Data), "rich_text" -> Result.map both (Slack_rich_text.measure ~path cell)
  | (Plain | Data), _ -> error path "has an unsupported table cell type"

let measure_rows kind path block =
  let* rows =
    match kind with
    | Plain -> array ~min:1 ~max:Slack_limits.table_rows path "rows" block
    | Data ->
      let* () =
        match field "caption" block with
        | Some (`String _) -> Ok ()
        | Some _ | None -> error (path ^ ".caption") "is required for a data_table" in
      let* () =
        match field "page_size" block with
        | None -> Ok ()
        | Some (`Int n) when n >= 1 && n <= Slack_limits.data_table_page_size -> Ok ()
        | Some _ -> error (path ^ ".page_size")
            (Printf.sprintf "must be 1 to %d" Slack_limits.data_table_page_size) in
      array ~min:Slack_limits.data_table_min_rows ~max:Slack_limits.data_table_rows path "rows" block in
  let width = match rows with `List head :: _ -> List.length head | _ -> 0 in
  let* () =
    match kind, field "row_header_column_index" block with
    | Data, Some (`Int index) when index >= 0 && index < width -> Ok ()
    | Data, Some _ -> error (path ^ ".row_header_column_index") "must name a column in the header"
    | Data, None | Plain, _ -> Ok () in
  let rec sum i total = function
    | [] -> Ok total
    | row :: rest ->
      let path = index (path ^ ".rows") i in
      match row with
      | `List (_ :: _ as cells) when List.compare_length_with cells Slack_limits.max_columns <= 0 ->
        if kind = Data && List.compare_length_with cells width <> 0 then
          error path "must have the same number of cells as the header"
        else
          let rec measure j total = function
            | [] -> sum (i+1) total rest
            | cell :: cells ->
              let* cost = cell_chars ~kind ~header:(i = 0) (index path j) cell in
              measure (j+1) (add total cost) cells
          in
          measure 0 total cells
      | _ -> error path (Printf.sprintf "requires 1 to %d cells" Slack_limits.max_columns)
  in
  sum 0 (both 0) rows

let account path usage block =
  let open Slack_limits in
  match field "type" block with
  | Some (`String "data_visualization") ->
    let* charts = checked path "charts" charts_per_message (usage.charts + 1) in
    Ok { usage with charts }
  | Some (`String "markdown") ->
    let* text = required_text path block in
    let* markdown = checked path "Markdown characters" markdown_text_chars
        (usage.markdown + String_util.utf8_length text) in
    Ok { usage with markdown }
  | Some (`String "data_table") ->
    let* chars = measure_rows Data path block in
    let data_table = add usage.data_table chars in
    let* _ = checked path "data_table characters" data_table_chars
        (max data_table.interactive data_table.static) in
    Ok { usage with data_table }
  | Some (`String "table") ->
    let* chars = measure_rows Plain path block in
    let* table = checked path "table characters" table_chars (usage.table + chars.interactive) in
    Ok { usage with table }
  | Some _ | None -> Ok usage

let rec count ~fallback usage node =
  let counted = { usage with blocks = usage.blocks + 1 } in
  match node with
  | Leaf { path; block } -> account path counted block
  | Layout { fallback = blocks; _ } when fallback -> count_children ~fallback usage blocks
  | Layout { children; _ } | Container { children; _ } ->
    count_children ~fallback counted children

and count_children ~fallback usage children =
  List.fold_left (fun state child ->
    let* usage = state in count ~fallback usage child) (Ok usage) children

let message_block_count blocks =
  let* nodes = map_at "blocks" (top ~posting:true) blocks in
  let empty = { blocks = 0; charts = 0; markdown = 0; table = 0; data_table = both 0 } in
  let* primary = count_children ~fallback:false empty nodes in
  let rec substitutes = function
    | Leaf _ -> false
    | Layout {fallback; _} -> fallback <> []
    | Container {children; _} -> List.exists substitutes children
  in
  if not (List.exists substitutes nodes) then Ok primary.blocks
  else
    let+ alternative = count_children ~fallback:true empty nodes in
    max primary.blocks alternative.blocks

let rec find_action_id matches (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.find_map
      (fun (key, value) ->
         match key, value with
         | "action_id", `String text when matches text ->
           Some text
         | _, value -> find_action_id matches value)
      fields
  | `List items -> List.find_map (find_action_id matches) items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> None
;;
