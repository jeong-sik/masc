type identity = {
  source_id : Agent_core_sha256.t;
  sha256 : Agent_core_sha256.t;
  recorded_bytes : int;
  is_error : bool;
}
type unavailable = Turn_untraced | Original_not_retained
type response = Pending | Unavailable of unavailable | Page of identity * Keeper_artifact_read.page
let unavailable_to_string = function
  | Turn_untraced -> "turn_untraced"
  | Original_not_retained -> "original_not_retained"
let page_envelope ?mcp_view ?(mcp_images=[]) ~keeper ~execution_id identity page =
  let preview (ref_ : Tool_output.artifact_ref) =
    `Assoc ["sha256",`String (Agent_core_sha256.to_hex ref_.sha256);
      "mime_type",`String ref_.mime; "bytes",`Int ref_.bytes] in
  let gallery = match mcp_images with
    | [] -> []
    | _ :: _ when identity.is_error -> []
    | images -> ["mcp_images",`List (List.map preview images)] in
  let display = match mcp_view with
    | Some view when not identity.is_error -> ["mcp_view", Keeper_mcp_view.to_json view]
    | Some _ | None -> [] in
  `Assoc (["keeper",`String keeper;"execution_id",`String execution_id;
    "state",`String "page";"source_id",`String (Agent_core_sha256.to_hex identity.source_id);
    "body_sha256",`String (Agent_core_sha256.to_hex identity.sha256);
    "recorded_bytes",`Int identity.recorded_bytes;
    "is_error",`Bool identity.is_error;"page",page] @ display @ gallery)
let to_json ~keeper ~execution_id = function
  | Page (identity,page) ->
      page_envelope ~keeper ~execution_id identity (Keeper_artifact_read.page_to_json page)
  | Pending -> `Assoc ["keeper",`String keeper;"execution_id",`String execution_id;
      "state",`String "pending"]
  | Unavailable reason -> `Assoc ["keeper",`String keeper;"execution_id",`String execution_id;
      "state",`String "unavailable";"reason",`String (unavailable_to_string reason)]

