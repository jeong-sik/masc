module Copy = Radio_store_copy
module Script = Radio_store_script
module Story = Radio_store_story

open Result.Syntax

let cited db (kept : Script.kept) =
  match kept.version.copy with
  | Copy.Presents _ | Copy.Answers _ -> Ok (Some (Copy.sources kept.version.copy))
  | Copy.Reads { story = { origin = Private _ | Of_the_desk { edition = None; _ }; _ }; _ } -> Ok (Some [])
  | Copy.Reads { story = { origin = Of_the_desk { id; edition = Some read }; _ }; _ } ->
    let* found = Story.find db id in
    match found with
    | None -> Ok None
    | Some row ->
      let+ edition = Story.edition row in
      match row.source, edition with
      | Some source, Some edition when String.equal edition read -> Some [ source.url ]
      | Some _, (Some _ | None) | None, (Some _ | None) -> None
