module Export = Lane_addon_tool_export

type plan =
  | Read of Export.t
  | Check of {
      reader : Export.t;
      scope : Yojson.Safe.t;
      candidate : Export.t;
      revision_field : string;
    }

let ( let* ) = Option.bind
let require b = if b then Some () else None

let fields (json:Yojson.Safe.t) = match json with
  | `Assoc entries when List.length entries = List.length (List.sort_uniq String.compare (List.map fst entries)) ->
      Some entries
  | `Assoc _ | `List _ | `String _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ -> None

let plan ~(original:Export.t) ~arguments ~admitted ~live =
  let* check = Export.replacement_check original.owner in
  let name = original.tool.name in
  let* () = require (name = check.read_tool || List.mem name check.checked_tools) in
  let* frozen = admitted name in
  let* () = require (original == frozen) in
  let* (previous:Export.t) = admitted check.read_tool in
  let* () = require (Export.equal_owner previous.owner original.owner) in
  let* annotation = previous.tool.annotations in
  let* () = require (annotation.read_only_hint = Some true) in
  let successor (prior:Export.t) =
    match List.filter (fun (e:Export.t) -> e.tool.name = prior.tool.name) live with
    | [next] when not (Export.equal_owner prior.owner next.owner)
                  && Export.same_installation prior.owner next.owner
                  && prior.tool = next.tool -> Some next
    | [] | [_] | _ :: _ :: _ -> None in
  let* reader = successor previous in
  if name = check.read_tool then Some (Read reader)
  else
    let* candidate = successor original in
    let* () = require (Export.equal_owner reader.owner candidate.owner) in
    let* args = fields arguments in
    let scope = `Assoc (List.filter (fun (key,_) -> key = check.scope_field) args) in
    Some (Check {reader;scope;candidate;revision_field=check.revision_field})

let confirms ~revision_field ~arguments ~status =
  let revision json =
    let* entries = fields json in
    match List.assoc_opt revision_field entries with
    | Some (`String rev) when String.trim rev <> "" -> Some rev
    | None | Some _ -> None in
  match revision arguments, revision status with
  | Some submitted, Some current -> String.equal submitted current
  | None, _ | Some _, None -> false
