module Code = Keeper_code_progress
let ( let* ) = Result.bind
let query = {|query($owner:String!,$name:String!,$branch:String!,$after:String) {
 repository(owner:$owner,name:$name) {
  url
  pullRequests(headRefName:$branch,states:[OPEN,CLOSED,MERGED],first:100,after:$after) {
   pageInfo { hasNextPage endCursor }
   nodes { url title body isDraft state createdAt updatedAt headRefName headRefOid headRepository { url }
           commits(last:1) { nodes { commit { oid tree { oid } } } } }
  }
 }
}|}
let field name json = match Json_util.assoc_member_opt name json with
  | Some value -> Ok value | None -> Error ("PR response lacks " ^ name)
let text name json =
  let* value = field name json in
  match value with
  | `String value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null
  -> Error ("PR response " ^ name ^ " is not text")
let boolean name json =
  let* value = field name json in
  match value with
  | `Bool value -> Ok value
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _
  -> Error ("PR response " ^ name ^ " is not boolean")
let timestamp name json =
  let* value = text name json in
  match Ptime.of_rfc3339 value with
  | Ok (time,_,_) -> Ok (Ptime.to_float_s time)
  | Error _ -> Error ("PR response " ^ name ^ " is not an RFC3339 timestamp")
let object_id name json =
  let* value = text name json in
  if (String.length value=40 || String.length value=64)
     && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) value then Ok value
  else Error ("PR " ^ name ^ " is not a complete Git object name")

let tree_of_head head json =
  let* commits = field "commits" json in
  let* nodes = field "nodes" commits in
  match nodes with
  | `List [] | `List [`Null] -> Ok None
  | `List [node] ->
      let* commit = field "commit" node in
      let* oid = object_id "oid" commit in
      if not (String.equal oid head) then Ok None else
      let* tree = field "tree" commit in
      Result.map Option.some (object_id "oid" tree)
  | `List (_ :: _ :: _) | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _
    -> Error "PR last-commit response did not contain at most one commit"

let decode_pull ~repository_url json =
  let* canonical_id = text "url" json in
  let* title = text "title" json in
  let* body = text "body" json in
  let* draft = boolean "isDraft" json in
  let* created_at = timestamp "createdAt" json in
  let* updated_at = timestamp "updatedAt" json in
  let* state = text "state" json in
  let* state = match state with
    | "OPEN" -> Ok Patchbay_code_obligation.Open
    | "CLOSED" -> Ok Patchbay_code_obligation.Closed
    | "MERGED" -> Ok Patchbay_code_obligation.Merged
    | other -> Error ("unknown PR state: " ^ other) in
  let* head_branch = text "headRefName" json in
  let* head = object_id "headRefOid" json in
  let* head_tree = tree_of_head head json in
  let* repository = field "headRepository" json in
  let* head_repository_url = match repository with
    | `Null -> Ok None
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      Result.map Option.some (text "url" repository) in
  Ok {Patchbay_code_obligation.canonical_id;repository_url;head_repository_url;head_branch;head;head_tree;title;body;draft;created_at;updated_at;state}
let read ~github (work : Code.work_ref) =
  let* repository = github ~repository_id:work.repository_id in
  let rec pages after collected =
    let variables = `Assoc [
      "owner",`String repository.Lane_addon_records.owner;
      "name",`String repository.name;
      "branch",`String work.branch;
      "after",(match after with None -> `Null | Some cursor -> `String cursor)] in
    let* response = repository.post (`Assoc ["query",`String query;"variables",variables]) in
    let* data = field "data" response in
    let* repo = field "repository" data in
    let* repository_url = text "url" repo in
    let* () = match Agent_observation.canonical_url_of_remote repository_url,
        Agent_observation.canonical_url_of_remote work.repository_url with
      | Some observed,Some expected when observed=expected -> Ok ()
      | Some _,Some _ | Some _,None | None,Some _ | None,None ->
        Error "PR provider response does not identify the admitted repository" in
    let* connection = field "pullRequests" repo in
    let* nodes = field "nodes" connection in
    let* pulls = match nodes with
      | `List nodes -> List.fold_left (fun result node ->
          let* rows = result in let* row = decode_pull ~repository_url node in Ok (row::rows)) (Ok []) nodes
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _
      -> Error "PR nodes are not a list" in
    let* page = field "pageInfo" connection in
    let* more = boolean "hasNextPage" page in
    let collected = List.rev_append pulls collected in
    if not more then Ok (List.rev collected)
    else
      let* cursor = text "endCursor" page in
      if Some cursor = after then Error "PR pagination did not advance"
      else pages (Some cursor) collected
  in pages None []
let install () =
  Code.install_recovery ();
  Code.install_pull_reader (fun ~config ->
    match Server_repository_pulls.reader_state ~config with
    | Repository_pulls.Reader_not_declared -> Code.Reader_not_declared
    | Reader_declaration_invalid detail -> Code.Reader_unavailable detail
    | Reader_token_unreadable _ as reader ->
        Code.Reader_unavailable (Yojson.Safe.to_string (Repository_pulls.reader_to_yojson reader))
    | Reader_ready ->
        Code.Read_pulls (read ~github:(Server_repository_pulls.lane_addon_github ~now:Time_compat.now
          ~http_post:Server_repository_pulls.default_http_post ~config)))
