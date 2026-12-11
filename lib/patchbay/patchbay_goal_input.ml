let ( let* ) = Result.bind
module S = Patchbay_signal
module FC = Patchbay_first_class
type t = { event_id:string; goal_id:string; revision_digest:string; row:string; row_sha256:string }
let equal a b = a=b
let digest row = Agent_core_sha256.(digest_string row |> to_hex)
let text fields key =
  match List.filter (fun (name,_) -> name=key) fields with
  | [_,`String value] when String.trim value<>"" -> Ok value
  | _ -> Error ("frozen Goal input requires one nonblank " ^ key)
let row_identity raw =
  let* json = try Ok (Yojson.Safe.from_string raw) with
    | Yojson.Json_error detail -> Error detail in
  let* fields = match json with `Assoc fields -> Ok fields | _ -> Error "frozen Goal row is not an object" in
  let* event_id = text fields "event_id" in
  let* goal_id = text fields "goal_id" in
  Ok (event_id,goal_id)
let validate row =
  let* event_id,goal_id = row_identity row.row in
  if event_id=row.event_id && goal_id=row.goal_id && String.trim row.revision_digest<>""
     && digest row.row=row.row_sha256
  then Ok () else Error "frozen Goal occurrence disagrees with its row or revision"
let matches_ref input (pointer:FC.payload_ref) =
  FC.equal_payload_ref_kind pointer.kind FC.Goal_ref
  && pointer.id=input.goal_id && pointer.revision_digest=input.revision_digest
let make ~(event:S.trigger_envelope) ~row =
  let* _,goal_id = row_identity row in
  let* () = if FC.equal_module_addr event.source (FC.Mod_goal (Specific_goal goal_id))
      && event.subject_key=goal_id
      && (S.out_port_matches_fact FC.Out_goal_phase_changed event.fact
          || S.out_port_matches_fact FC.Out_goal_criterion_reviewed event.fact)
    then Ok () else Error "only the Goal source can freeze its ledger occurrence" in
  let* pointer = match List.filter (fun (pointer:FC.payload_ref) ->
      FC.equal_payload_ref_kind pointer.kind FC.Goal_ref && pointer.id=goal_id) event.refs with
    | [pointer] -> Ok pointer
    | _ -> Error "Goal source has no unique revision reference" in
  let input = {event_id=event.event_id;goal_id;revision_digest=pointer.revision_digest;row;row_sha256=digest row} in
  let* () = validate input in Ok input
let merge inputs =
  List.fold_left (fun result input ->
    let* rows = result in
    match List.find_opt (fun row -> row.event_id=input.event_id) rows with
    | None -> Ok (input::rows)
    | Some previous when equal previous input -> Ok rows
    | Some _ -> Error ("conflicting frozen Goal occurrence: " ^ input.event_id)) (Ok []) inputs
  |> Result.map (List.sort (fun a b -> String.compare a.event_id b.event_id))
let to_yojson input = `Assoc ["event_id",`String input.event_id;"goal_id",`String input.goal_id;
  "revision_digest",`String input.revision_digest;"row",`String input.row;"row_sha256",`String input.row_sha256]
let of_yojson = function
  | `Assoc fields when List.sort String.compare (List.map fst fields)
      = ["event_id";"goal_id";"revision_digest";"row";"row_sha256"] ->
    let* event_id = text fields "event_id" in
    let* goal_id = text fields "goal_id" in
    let* revision_digest = text fields "revision_digest" in
    let* row = text fields "row" in
    let* row_sha256 = text fields "row_sha256" in
    let input = {event_id;goal_id;revision_digest;row;row_sha256} in
    let* () = validate input in Ok input
  | _ -> Error "frozen Goal input has unknown, repeated or missing fields"
