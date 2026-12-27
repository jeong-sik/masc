open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

type line = { row : Models_rows.t; name : Say.t; kind : Say.t }
type t = { query : string; chosen : Models_rows.t option }

let row line = line.row

let line settings (row : Models_rows.t) =
  let subject = Models_subject.of_row settings row in
  let service name = Say.literal (Models_words.service settings name) in
  let called kind = Option.map (fun name -> { row; name; kind }) subject in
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
      Option.map (fun place -> { row; name = Models_words.model was; kind = kind place }) subject

let everything : Models_rows.folds = { unused = true; off = true; quiet = true }

let lines settings ~query =
  let has (texts : Say.t list) =
    Models_words.matches ~query
      (List.concat_map (fun (text : Say.t) -> [ text.ko; text.en ]) texts)
  in
  let named, others =
    Models_rows.list everything settings
    |> List.filter_map (line settings)
    |> List.filter (fun { name; kind; _ } -> has [ name; kind ])
    |> List.partition (fun { name; _ } -> has [ name ])
  in
  let placed, others = List.partition (fun { kind; _ } -> has [ kind ]) others in
  named @ placed @ others

let on_the_first settings query =
  { query; chosen = Models_pick.first row (lines settings ~query) }

let start settings = on_the_first settings ""
let write settings change t = on_the_first settings (change t.query)

let move settings by t =
  { t with chosen = Models_pick.move row by t.chosen (lines settings ~query:t.query) }

let current settings t = Models_pick.item row t.chosen (lines settings ~query:t.query)

(* A step whose request changed meanwhile is the same line. *)
let follow ~before ~after t =
  let rows = Models_rows.list everything in
  let now row =
    Models_rows.at_spot ~before:(rows before) (rows after) (Line row)
    |> Option.value ~default:row
  in
  { t with chosen = Option.map now t.chosen }
