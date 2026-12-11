module Code = Keeper_code_progress
let ( let* ) = Result.bind
let query = {|query($owner:String!,$name:String!,$branch:String!,$after:String) {
 repository(owner:$owner,name:$name) {
  url
  pullRequests(headRefName:$branch,states:[OPEN],first:100,after:$after) {
   pageInfo { hasNextPage endCursor }
   nodes { url title body isDraft headRefName headRefOid headRepository { url } }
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
  | `Tuple _ | `Variant _ -> Error ("PR response " ^ name ^ " is not text")
let boolean name json =
  let* value = field name json in
  match value with
  | `Bool value -> Ok value
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _
  | `Tuple _ | `Variant _ -> Error ("PR response " ^ name ^ " is not boolean")
let decode_pull ~repository_url json =
  let* canonical_id = text "url" json in
  let* title = text "title" json in
  let* body = text "body" json in
  let* draft = boolean "isDraft" json in
  let* head_branch = text "headRefName" json in
  let* head = text "headRefOid" json in
  let* repository = field "headRepository" json in
  let* head_repository_url = text "url" repository in
  Ok {Code.canonical_id;repository_url;head_repository_url;head_branch;head;title;body;draft}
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
    let* connection = field "pullRequests" repo in
    let* nodes = field "nodes" connection in
    let* pulls = match nodes with
      | `List nodes -> List.fold_left (fun result node ->
          let* rows = result in let* row = decode_pull ~repository_url node in Ok (row::rows)) (Ok []) nodes
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _
      | `Tuple _ | `Variant _ -> Error "PR nodes are not a list" in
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
  Code.install_pull_reader (fun ~config work ->
    read ~github:(Server_repository_pulls.lane_addon_github ~now:Time_compat.now
      ~http_post:Server_repository_pulls.default_http_post ~config) work)
