open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

type line = { row : Models_rows.t; name : Say.t; kind : Say.t; words : string list }
type t = { query : string; chosen : Models_rows.t option }

let row line = line.row
let both (text : Say.t) = [ text.ko; text.en ]

let line settings (row : Models_rows.t) =
  let subject = Models_subject.of_row settings row in
  let called ?(words = []) kind =
    Option.map (fun name -> { row; name; kind; words }) subject
  in
  let of_service service =
    let label = Models_words.service settings service in
    called (Say.literal label) ~words:[ label ]
  in
  match row with
  | Without_order | Unused_orders | Off_services | Quiet_jobs | Follows_default _ -> None
  | Order _ -> called (Say.make ~ko:"순서" ~en:"Order")
  | Context_cap -> called (Say.make ~ko:"모든 순서" ~en:"Every order")
  | Service _ -> called (Say.make ~ko:"모델 계정" ~en:"Model accounts")
  | Account { service; _ } | Described { service; _ } -> of_service service
  | Job _ | Empty_seat _ | Step { owner = In_seat _; _ } ->
      called (Say.make ~ko:"내부 작업" ~en:"Internal job")
  | Step { owner = (In_order name | In_job name) as owner; was; _ } ->
      let service = Models_words.service settings was.service in
      let list =
        match owner with
        | In_job _ -> both (Models_words.job name).name
        | In_order _ | In_seat _ -> [ name ]
      in
      Option.map
        (fun place ->
          {
            row;
            name = Models_words.model was;
            kind = Say.concat ~sep:" · " [ place; Say.literal service ];
            words = service :: list;
          })
        subject

let everything : Models_rows.folds = { unused = true; off = true; quiet = true }

let lines settings ~query =
  let named, others =
    Models_rows.list everything settings
    |> List.filter_map (line settings)
    |> List.filter (fun line -> Models_words.matches ~query (both line.name @ line.words))
    |> List.partition (fun line -> Models_words.matches ~query (both line.name))
  in
  let steps, others =
    List.partition (fun line -> Option.is_some (Models_rows.step line.row)) others
  in
  named @ others @ steps

let on_the_first settings query =
  { query; chosen = Models_pick.first row (lines settings ~query) }

let start settings = on_the_first settings ""
let write settings change t = on_the_first settings (change t.query)

let move settings by t =
  { t with chosen = Models_pick.move row by t.chosen (lines settings ~query:t.query) }

let current settings t = Models_pick.item row t.chosen (lines settings ~query:t.query)
