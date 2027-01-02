module Ask = Radio_store_ask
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

let behind_the_question db (kept : Script.kept) =
  match kept.version.copy with
  | Copy.Presents _ | Copy.Reads _ -> Ok []
  | Copy.Answers { about; _ } ->
    let* asked = Ask.find db about.ask in
    match asked with
    | None -> Ok []
    | Some item ->
      let* opening = Script.opening db ~channel:kept.channel ~thread:item.ask.ak_thread in
      let+ question = match item.question with
        | None -> Ok None
        | Some piece -> Script.of_words db piece.piece.pc_id in
      let asked_with =
        Option.fold ~none:[] ~some:(fun (script : Script.kept) -> Copy.sources script.version.copy) question in
      let report = Option.bind opening (fun (first : Script.opening) -> first.report) in
      let report = List.map (fun (report : Copy.report) -> report.url) (Option.to_list report) in
      asked_with @ List.filter (fun url -> not (List.mem url asked_with)) report
