module Export = Lane_addon_tool_export

type plan =
  | New_turn
  | Read of Export.t
  | Check of {
      reader : Export.t;
      scope : Yojson.Safe.t;
      candidate : Export.t;
      revision_field : string;
    }

open Option.Syntax
let require b = if b then Some () else None

let fields (json:Yojson.Safe.t) = match json with
  | `Assoc entries when List.length entries = List.length (List.sort_uniq String.compare (List.map fst entries)) ->
      Some entries
  | `Assoc _ | `List _ | `String _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ -> None

let different_worker (prior:Export.t) live =
  match List.filter (fun (e:Export.t) -> e.tool.name = prior.tool.name) live with
  | [next] when not (Export.equal_owner prior.owner next.owner) -> Some next
  | [] | [_] | _ :: _ :: _ -> None

let checked_reader ~(original:Export.t) ~(candidate:Export.t) ~admitted ~live =
  let* check = Export.replacement_check original.owner in
  let name = original.tool.name in
  let* () = require (name = check.read_tool || List.mem name check.checked_tools) in
  let* () = require (Export.same_installation original.owner candidate.owner
                     && original.tool = candidate.tool) in
  let* (previous:Export.t) = admitted check.read_tool in
  let* () = require (Export.equal_owner previous.owner original.owner) in
  let* annotation = previous.tool.annotations in
  let* () = require (annotation.read_only_hint = Some true) in
  let* reader = different_worker previous live in
  let* () = require (Export.same_installation previous.owner reader.owner
                     && previous.tool = reader.tool
                     && Export.equal_owner reader.owner candidate.owner) in
  Some (check,reader)

let plan ~(original:Export.t) ~arguments ~admitted ~live =
  let* frozen = admitted original.tool.name in
  let* () = require (original == frozen) in
  let* candidate = different_worker original live in
  match checked_reader ~original ~candidate ~admitted ~live with
  | Some (check,reader) when original.tool.name = check.read_tool -> Some (Read reader)
  | Some (check,reader) ->
    let* args = fields arguments in
    let scope = `Assoc (List.filter (fun (key,_) -> key = check.scope_field) args) in
    Some (Check {reader;scope;candidate;revision_field=check.revision_field})
  | None ->
    (* A name under the same installation and package can explain a stale
       handle even across runs. Only checked_reader can grant a fresh call. *)
    let* () = require
      (String.equal (Export.installation_id original.owner) (Export.installation_id candidate.owner)
       && String.equal (Export.package_id original.owner) (Export.package_id candidate.owner)) in
    Some New_turn

let confirms ~revision_field ~arguments ~status =
  let revision json =
    let* entries = fields json in
    match List.assoc_opt revision_field entries with
    | Some (`String rev) when String.trim rev <> "" -> Some rev
    | None | Some _ -> None in
  match revision arguments, revision status with
  | Some submitted, Some current -> String.equal submitted current
  | None, _ | Some _, None -> false
