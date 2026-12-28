type node_type =
  | Goal_node
  | Mcp_client_node
  | Task_node
  | Verification_run_node
  | Keeper_group_node
  | Goal_verification_review_run_node
  | Keeper_tool_approval_node
  | Wiki_page_node
  | Board_post_node
  | Board_comment_node
  | Board_sub_board_node
  | Keeper_ask_node
  | Lane_addon_ask_node
  | Attachment_node
  | Repository_node
  | Published_artifact_node
  | Keeper_node
  | Keeper_turn_node
  | Prompt_item_node
  | Prompt_override_node
[@@deriving enumerate]

let type_name = function
  | Goal_node -> "Goal"
  | Mcp_client_node -> "McpClient"
  | Task_node -> "Task"
  | Verification_run_node -> "VerificationRun"
  | Keeper_group_node -> "KeeperGroup"
  | Goal_verification_review_run_node -> "GoalVerificationReviewRun"
  | Keeper_tool_approval_node -> "KeeperToolApproval"
  | Wiki_page_node -> "WikiPage"
  | Board_post_node -> "BoardPost"
  | Board_comment_node -> "BoardComment"
  | Board_sub_board_node -> "BoardSubBoard"
  | Keeper_ask_node -> "KeeperAsk"
  | Lane_addon_ask_node -> "LaneAddonAsk"
  | Attachment_node -> "Attachment"
  | Repository_node -> "Repository"
  | Published_artifact_node -> "PublishedArtifact"
  | Keeper_node -> "Keeper"
  | Keeper_turn_node -> "KeeperTurn"
  | Prompt_item_node -> "PromptItem"
  | Prompt_override_node -> "PromptOverride"

module Keeper_group_ref = struct
  type t =
    | Named of string
    | Ungrouped

  (* The tag keeps a group literally named ["ungrouped"] apart from the
     Keepers that declare no group. *)
  let named_tag = "named:"
  let ungrouped_field = "ungrouped"

  let of_group_name = function
    | Some name -> Named name
    | None -> Ungrouped

  let to_field = function
    | Named name -> named_tag ^ name
    | Ungrouped -> ungrouped_field

  let of_field field =
    if String.equal field ungrouped_field then Some Ungrouped
    else if String.starts_with ~prefix:named_tag field then
      let tag_length = String.length named_tag in
      match String.sub field tag_length (String.length field - tag_length) with
      | "" -> None
      | name -> Some (Named name)
    else None
end

type board =
  | Post of Board_types.Post_id.t
  | Comment of Board_types.Comment_id.t
  | Sub_board of Board_types.Sub_board_id.t

type keeper_ask = { keeper_name : string; ask_id : string }
type lane_addon_ask = { declaration_id : string; ask_id : string }
type lane_addon = Ask of lane_addon_ask
type keeper_turn = { keeper_name : string; turn_ref : Ids.Turn_ref.t }

type prompt =
  | Item of string
  | Override of string

type node_ref =
  | Goal of string
  | Mcp_client of string
  | Task of string
  | Verification_run of string
  | Keeper_group of Keeper_group_ref.t
  | Goal_verification_review_run of string
  | Keeper_tool_approval of string
  | Wiki_page of string
  | Board of board
  | Keeper_ask of keeper_ask
  | Lane_addon of lane_addon
  | Attachment of Agent_core_sha256.t
  | Repository of string
  | Published_artifact of string
  | Keeper of Keeper_id.Keeper_name.t
  | Keeper_turn of keeper_turn
  | Prompt of prompt

let type_of_ref = function
  | Goal _ -> Goal_node
  | Mcp_client _ -> Mcp_client_node
  | Task _ -> Task_node
  | Verification_run _ -> Verification_run_node
  | Keeper_group _ -> Keeper_group_node
  | Goal_verification_review_run _ -> Goal_verification_review_run_node
  | Keeper_tool_approval _ -> Keeper_tool_approval_node
  | Wiki_page _ -> Wiki_page_node
  | Board (Post _) -> Board_post_node
  | Board (Comment _) -> Board_comment_node
  | Board (Sub_board _) -> Board_sub_board_node
  | Keeper_ask _ -> Keeper_ask_node
  | Lane_addon (Ask _) -> Lane_addon_ask_node
  | Attachment _ -> Attachment_node
  | Repository _ -> Repository_node
  | Published_artifact _ -> Published_artifact_node
  | Keeper _ -> Keeper_node
  | Keeper_turn _ -> Keeper_turn_node
  | Prompt (Item _) -> Prompt_item_node
  | Prompt (Override _) -> Prompt_override_node

(* A field of two columns. Each column is written as one RFC 3986 path segment,
   which holds no ['/'], so the ['/'] between them is the only one. *)
let column_separator = '/'

let field_of_columns left right =
  let segment = Uri.pct_encode ~component:`Path in
  segment left ^ String.make 1 column_separator ^ segment right

let columns_of_field field =
  match String.split_on_char column_separator field with
  | [ left; right ] when left <> "" && right <> "" ->
      Some (Uri.pct_decode left, Uri.pct_decode right)
  | [ _; _ ] | [] | [ _ ] | _ :: _ :: _ :: _ -> None

let field_of_ref = function
  | Goal id
  | Mcp_client id
  | Task id
  | Verification_run id
  | Goal_verification_review_run id
  | Keeper_tool_approval id
  | Wiki_page id
  | Repository id
  | Published_artifact id
  | Prompt (Item id | Override id) -> id
  | Keeper_group group -> Keeper_group_ref.to_field group
  | Board (Post id) -> Board_types.Post_id.to_string id
  | Board (Comment id) -> Board_types.Comment_id.to_string id
  | Board (Sub_board id) -> Board_types.Sub_board_id.to_string id
  | Attachment sha256 -> Attachment_store.id_of_sha256 sha256
  | Keeper_ask { keeper_name; ask_id } -> field_of_columns keeper_name ask_id
  | Lane_addon (Ask { declaration_id; ask_id }) ->
      field_of_columns declaration_id ask_id
  | Keeper name -> Keeper_id.Keeper_name.to_string name
  | Keeper_turn { keeper_name; turn_ref } ->
      field_of_columns keeper_name (Ids.Turn_ref.to_string turn_ref)

let separator = ':'

let encode node_ref =
  Base64.encode_string
    (type_name (type_of_ref node_ref)
     ^ String.make 1 separator
     ^ field_of_ref node_ref)

let ref_of_field node_type field =
  match node_type with
  | Goal_node -> Some (Goal field)
  | Mcp_client_node -> Some (Mcp_client field)
  | Task_node -> Some (Task field)
  | Verification_run_node -> Some (Verification_run field)
  | Keeper_group_node ->
      Option.map (fun group -> Keeper_group group)
        (Keeper_group_ref.of_field field)
  | Goal_verification_review_run_node ->
      Some (Goal_verification_review_run field)
  | Keeper_tool_approval_node -> Some (Keeper_tool_approval field)
  | Wiki_page_node -> Some (Wiki_page field)
  | Board_post_node ->
      Option.map (fun id -> Board (Post id))
        (Result.to_option (Board_types.Post_id.of_string field))
  | Board_comment_node ->
      Option.map (fun id -> Board (Comment id))
        (Result.to_option (Board_types.Comment_id.of_string field))
  | Board_sub_board_node ->
      Option.map (fun id -> Board (Sub_board id))
        (Result.to_option (Board_types.Sub_board_id.of_string field))
  | Keeper_ask_node ->
      Option.map
        (fun (keeper_name, ask_id) -> Keeper_ask { keeper_name; ask_id })
        (columns_of_field field)
  | Lane_addon_ask_node ->
      Option.map
        (fun (declaration_id, ask_id) ->
          Lane_addon (Ask { declaration_id; ask_id }))
        (columns_of_field field)
  | Attachment_node ->
      Option.map (fun sha256 -> Attachment sha256)
        (Result.to_option (Attachment_store.parse_id field))
  | Repository_node -> Some (Repository field)
  | Published_artifact_node ->
      if Published_artifact.valid_id field then Some (Published_artifact field)
      else None
  | Keeper_node ->
      Option.map (fun name -> Keeper name)
        (Result.to_option (Keeper_id.Keeper_name.of_string field))
  | Keeper_turn_node ->
      Option.bind (columns_of_field field) (fun (keeper_name, turn_ref) ->
          Option.map
            (fun turn_ref -> Keeper_turn { keeper_name; turn_ref })
            (Ids.Turn_ref.of_string turn_ref))
  | Prompt_item_node -> Some (Prompt (Item field))
  | Prompt_override_node -> Some (Prompt (Override field))

let node_type_of_name name =
  List.find_opt
    (fun node_type -> String.equal (type_name node_type) name)
    all_of_node_type

let decode id =
  let open Option.Syntax in
  let* text = Result.to_option (Base64.decode id) in
  let* at = String.index_opt text separator in
  let* node_type = node_type_of_name (String.sub text 0 at) in
  let* node_ref =
    match String.sub text (at + 1) (String.length text - at - 1) with
    | "" -> None
    | field -> ref_of_field node_type field
  in
  if String.equal (encode node_ref) id then Some node_ref else None

let decode_goal id =
  match decode id with
  | Some (Goal goal_id) -> Some goal_id
  | Some
      ( Mcp_client _ | Task _ | Verification_run _ | Keeper_group _
      | Goal_verification_review_run _ | Keeper_tool_approval _ | Wiki_page _
      | Board _ | Keeper_ask _ | Lane_addon _ | Attachment _ | Repository _
      | Published_artifact _ | Keeper _ | Keeper_turn _ | Prompt _ )
  | None ->
      None

let decode_board id =
  match decode id with
  | Some (Board board) -> Some board
  | Some
      ( Goal _ | Mcp_client _ | Task _ | Verification_run _ | Keeper_group _
      | Goal_verification_review_run _ | Keeper_tool_approval _ | Wiki_page _
      | Keeper_ask _ | Lane_addon _ | Attachment _ | Repository _
      | Published_artifact _ | Keeper _ | Keeper_turn _ | Prompt _ )
  | None ->
      None

let decode_prompt id =
  match decode id with
  | Some (Prompt prompt) -> Some prompt
  | Some
      ( Goal _ | Mcp_client _ | Task _ | Verification_run _ | Keeper_group _
      | Goal_verification_review_run _ | Keeper_tool_approval _ | Wiki_page _
      | Board _ | Keeper_ask _ | Lane_addon _ | Attachment _ | Repository _
      | Published_artifact _ | Keeper _ | Keeper_turn _ )
  | None ->
      None

type 'a loaded =
  | Found of 'a
  | Hidden
  | Forbidden of string
  | Failed of Gql_field_error.t

let answer_one = function
  | Found value -> Ok (Some value)
  | Hidden -> Ok None
  | Forbidden reason -> Error (Gql_field_error.Forbidden reason)
  | Failed error -> Error error

let answer_each load items =
  let rec keep kept = function
    | [] -> Ok (List.rev kept)
    | item :: rest ->
        (match load item with
         | Found value -> keep (value :: kept) rest
         | Hidden | Forbidden _ -> keep kept rest
         | Failed error -> Error error)
  in
  keep [] items

type ('ctx, 'value) pointed =
  { typ : ('ctx, 'value option) Gql_field_error.Schema.typ
  ; read : 'ctx -> string -> ('value option, Gql_field_error.t) result
  }

let keeper_field keeper name_of =
  let module Schema = Gql_field_error.Schema in
  Schema.io_field "keeper"
    ~doc:
      "The Keeper that keeperName names. Null when there is no name, or the \
       roster lists no Keeper of that name."
    ~typ:keeper.typ
    ~args:Schema.Arg.[]
    ~resolve:(fun info source ->
      match name_of source with
      | None -> Ok None
      | Some name -> keeper.read info.Schema.ctx name)
