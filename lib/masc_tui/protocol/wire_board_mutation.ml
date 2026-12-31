open Json_decode_fields
open Wire_common
open Result.Syntax

type publication =
  | Published of { id : string; unresolved : string list }
  | Committed_without_reply of string

type post_outcome = Post_confirmed of publication | Post_unconfirmed

type vote = Recorded | Already_voted

type deletion = Deleted | Persistence_pending | Decision_pending

type pin_reply = Pin_confirmed | Pin_refused of string

type delete_reply = Delete_outcome of deletion | Delete_refused of string

let published data =
  let* id = required_nonblank_string data "id" in
  let* _ = required_nonblank_string data "author" in
  let* unresolved = required_string_list data "unresolved" in
  if List.exists (fun name -> Option.is_none (nonblank_text name)) unresolved then
    Error "Invalid unresolved Board recipient"
  else Ok (Published { id; unresolved })

let post ~title ~body ~hearth ~attachment_ids json =
  let* result = completed_tool_result ~tool_name:"masc_board_post" json in
  let* data = required_object_field result "data" in
  let* () = require_string_value data "title" (String.trim title) in
  let* () = require_string_value data "body_sha256" (Agent_core_sha256.hex (String.trim body)) in
  let* received = optional_string_field data "hearth" in
  let expected = nonblank_opt_str hearth |> Option.map String.lowercase_ascii in
  let* files =
    if has_field data "attachment_ids" then required_string_list data "attachment_ids"
    else Ok []
  in
  (* The server promotes each upload once, preserving the first occurrence. *)
  let expected_files =
    List.filter_map nonblank_text attachment_ids
    |> List.fold_left (fun seen id -> if List.mem id seen then seen else id :: seen) []
    |> List.rev
  in
  if Option.equal String.equal expected received && List.equal String.equal files expected_files
  then published data
  else Error "The post's hearth or attachments differ from the submission"

let post_after_error json =
  let* ok = required_bool_field json "ok" in
  let* result = required_object_field json "result" in
  let* () = require_string_value result "tool_name" "masc_board_post" in
  let* () = require_string_value result "disposition" "failed" in
  let* disposition = required_nonblank_string result "effect_disposition" in
  if ok then Error "Contradictory post receipt" else
  match disposition with
  | "effect_outcome_unknown" -> Ok Post_unconfirmed
  | "proven_post_effect" ->
      let* data = required_object_field result "data" in
      let* id = required_nonblank_string data "committed_post_id" in
      Ok (Post_confirmed (Committed_without_reply id))
  | _ -> Error "No evidence of publication"

let comment ~post_id ~content ~parent_id json =
  let* result = completed_tool_result ~tool_name:"masc_board_comment" json in
  let* data = required_object_field result "data" in
  let* () = require_string_value data "post_id" post_id in
  let* () = require_string_value data "content_sha256" (Agent_core_sha256.hex content) in
  let* parent = required_nullable_string_field data "parent_id" in
  if Option.equal String.equal parent (nonblank_opt_str parent_id) then published data
  else Error "The comment belongs to a different parent"

let vote ~target ~direction json =
  let tool_name, field, id, other =
    match target with
    | `Post id -> "masc_board_vote", "post_id", id, "comment_id"
    | `Comment id -> "masc_board_comment_vote", "comment_id", id, "post_id"
  in
  let* result = completed_tool_result ~tool_name json in
  let* metadata = required_object_field result "metadata" in
  let* vote = required_object_field metadata "vote" in
  let* () = require_string_value vote field id in
  let* () = require_string_value vote "direction" (match direction with `Up -> "up" | `Down -> "down") in
  let* changed = required_bool_field vote "changed" in
  if has_field vote other then Error "Conflicting Board vote targets"
  else Ok (if changed then Recorded else Already_voted)

let read_graphql_answer name of_string json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  match of_string (Yojson.Safe.to_string data) with
  | answer -> Ok answer
  | exception Atdgen_runtime.Oj_run.Error msg ->
      Error (Printf.sprintf "%s GraphQL decode failed: %s" name msg)
  | exception Yojson.Json_error msg ->
      Error (Printf.sprintf "%s GraphQL JSON error: %s" name msg)

let pin ~post_id ~node_id ~pinned json =
  let* (root : Board_posts_graphql_t.set_board_post_pinned_mutation_root) =
    read_graphql_answer "setBoardPostPinned"
      Board_posts_graphql_j.set_board_post_pinned_mutation_root_of_string json
  in
  match root.set_board_post_pinned with
  | Board_posts_graphql_t.BoardPinFailed { detail } -> Ok (Pin_refused detail)
  | Board_posts_graphql_t.BoardPinWritten { entry = None } -> Ok Pin_confirmed
  | Board_posts_graphql_t.BoardPinWritten
      { entry = Some (Board_posts_graphql_t.PinnedPost row) } ->
      if
        String.equal row.id node_id
        && String.equal row.post_id (String.trim post_id)
        && Bool.equal row.pinned pinned
      then Ok Pin_confirmed
      else Error "Board pin state does not match the request"

let delete ~node_id json =
  let* (root : Board_posts_graphql_t.delete_board_post_mutation_root) =
    read_graphql_answer "deleteBoardPost"
      Board_posts_graphql_j.delete_board_post_mutation_root_of_string json
  in
  match root.delete_board_post with
  | Board_posts_graphql_t.DeleteFailed { detail } -> Ok (Delete_refused detail)
  | Board_posts_graphql_t.BoardPostDeleted { deleted_id } ->
      if String.equal deleted_id node_id then Ok (Delete_outcome Deleted)
      else Error "Board deletion answered for a different post"
  | Board_posts_graphql_t.BoardPostDeletionPending
      { deleted_id = Some id; detail = _ } ->
      if String.equal id node_id then Ok (Delete_outcome Persistence_pending)
      else Error "Board deletion answered for a different post"
  | Board_posts_graphql_t.BoardPostDeletionPending
      { deleted_id = None; detail = _ } ->
      Ok (Delete_outcome Decision_pending)
