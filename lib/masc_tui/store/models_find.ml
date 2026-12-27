open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

type aim = Go | Replace

type leads =
  | Goes_to of Models_rows.t
  | Replaces of { service : string; model : string }

type line = { leads : leads; name : Say.t; kind : Say.t }
type t = { aim : aim; query : string; chosen : leads option }

let leads line = line.leads
let service_named settings name = Say.literal (Models_words.service settings name)

let line settings (row : Models_rows.t) =
  let subject = Models_subject.of_row settings row in
  let service = service_named settings in
  let leads = Goes_to row in
  let called kind = Option.map (fun name -> { leads; name; kind }) subject in
  match row with
  | Without_order | Unused_orders | Off_services | Quiet_jobs | Follows_default _ -> None
  | Order name ->
      let calling (patch : Wire_models.patch) =
        Say.make ~ko:("패치 " ^ patch.name) ~en:("Patch " ^ patch.name)
      in
      called
        (Say.concat ~sep:" · "
           (Say.make ~ko:"순서" ~en:"Order" :: List.map calling (Models_rows.patches settings name)))
  | Context_cap -> called (Say.make ~ko:"모든 순서" ~en:"Every order")
  | Service _ -> called (Say.make ~ko:"모델 계정" ~en:"Model accounts")
  | Account { service = name; _ } | Described { service = name; _ } -> called (service name)
  | Job _ | Empty_seat _ | Step { owner = In_seat _; _ } ->
      called (Say.make ~ko:"내부 작업" ~en:"Internal job")
  | Step { owner = In_order _ | In_job _; was; _ } ->
      let kind place = Say.concat ~sep:" · " [ place; service was.service ] in
      Option.map (fun place -> { leads; name = Models_words.model was; kind = kind place }) subject

let everything : Models_rows.folds = { unused = true; off = true; quiet = true }

let has ~query (texts : Say.t list) =
  Models_words.matches ~query
    (List.concat_map (fun (text : Say.t) -> [ text.ko; text.en ]) texts)

let places settings ~query =
  let has = has ~query in
  let named, others =
    Models_rows.list everything settings
    |> List.filter_map (line settings)
    |> List.filter (fun { name; kind; _ } -> has [ name; kind ])
    |> List.partition (fun { name; _ } -> has [ name ])
  in
  let placed, others = List.partition (fun { kind; _ } -> has [ kind ]) others in
  named @ placed @ others

(* The models that are called, each once however many steps call it. *)
let models settings ~query =
  let called : Models_rows.t -> (string * string) option = function
    | Step { was = { service; model; _ }; _ } -> Some (service, model)
    | Without_order | Order _ | Empty_seat _ | Unused_orders | Context_cap | Service _
    | Account _ | Described _ | Off_services | Job _ | Follows_default _ | Quiet_jobs ->
        None
  in
  let once seen call = if List.mem call seen then seen else seen @ [ call ] in
  let line (service, model) =
    let count = List.length (Models_edit.steps_calling settings ~service ~model) in
    let where =
      Say.make
        ~ko:(Printf.sprintf "%d곳" count)
        ~en:(if count = 1 then "1 place" else Printf.sprintf "%d places" count)
    in
    {
      leads = Replaces { service; model };
      name = Say.literal model;
      kind = Say.concat ~sep:" · " [ service_named settings service; where ];
    }
  in
  Models_rows.list everything settings
  |> List.filter_map called |> List.fold_left once [] |> List.map line
  |> List.filter (fun { name; kind; _ } -> has ~query [ name; kind ])

let lines settings { aim; query; _ } =
  match aim with Go -> places settings ~query | Replace -> models settings ~query

let on_the_first settings t = { t with chosen = Models_pick.first leads (lines settings t) }
let start settings aim = on_the_first settings { aim; query = ""; chosen = None }
let write settings change t = on_the_first settings { t with query = change t.query }

let move settings by t =
  { t with chosen = Models_pick.move leads by t.chosen (lines settings t) }

let current settings t = Models_pick.item leads t.chosen (lines settings t)

(* A step whose request changed meanwhile is the same line. *)
let follow ~before ~after t =
  let rows = Models_rows.list everything in
  let now = function
    | Goes_to row ->
        let at_spot = Models_rows.at_spot ~before:(rows before) (rows after) (Line row) in
        Goes_to (Option.value ~default:row at_spot)
    | Replaces _ as model -> model
  in
  { t with chosen = Option.map now t.chosen }
