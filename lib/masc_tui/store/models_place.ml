type t = {
  folds : Models_rows.folds;
  row : Models_rows.t option;
  index : int;
}

let start = { folds = Models_rows.folded; row = None; index = 0 }
let rows settings t = Models_rows.list t.folds settings

let line_at rows index =
  let index = Int.max 0 (Int.min (List.length rows - 1) index) in
  (index, List.nth_opt rows index)

let at rows index t =
  let index, row = line_at rows index in
  { t with row; index }

let on rows row t =
  match List.find_index (Models_rows.equal row) rows with
  | Some index -> { t with row = Some row; index }
  | None -> t

(* An order nobody uses is folded away, and so are an account that is off and a job
   that asks for nothing. The fold is opened for it. *)
let look line settings t =
  List.find_map
    (fun folds ->
      let t = { t with folds } in
      let rows = rows settings t in
      Option.map (fun row -> on rows row t) (line rows))
    [
      t.folds;
      { t.folds with unused = true };
      { t.folds with off = true };
      { t.folds with quiet = true };
    ]

let find ?before settings spot t =
  look (fun rows -> Models_rows.at_spot ?before rows spot) settings t

let settle ~before settings t =
  let before = Option.fold ~none:[] ~some:(fun before -> rows before t) before in
  match t.row with
  | Some row ->
      Option.value (find ~before settings (Line row) t) ~default:{ t with row = None }
  | None when before <> [] -> t
  | None ->
      let rows = rows settings t in
      at rows (Option.value ~default:0 (Models_rows.first Orders rows)) t

let stand_on settings spot t =
  match find settings spot t with
  | Some t -> t
  | None ->
      Option.value ~default:t
        (look (fun rows -> Models_rows.nearest rows spot) settings t)

let move settings by t =
  let index =
    match t.row with
    | Some _ -> t.index + by
    (* The line that took the place of the one before is the next one down. *)
    | None -> if by > 0 then t.index + by - 1 else t.index + by
  in
  at (rows settings t) index t

let jump settings by t =
  let rows = rows settings t in
  let starts =
    List.filter_map
      (fun section ->
        Option.map (fun index -> (section, index)) (Models_rows.first section rows))
      [ Models_rows.Orders; Accounts; Jobs ]
  in
  let here (section, _) = Option.map Models_rows.section t.row = Some section in
  match List.length starts, List.find_index here starts with
  | 0, _ -> t
  | count, now ->
      let next =
        match now with
        | Some index -> (((index + by) mod count) + count) mod count
        | None -> if by > 0 then 0 else count - 1
      in
      Option.fold ~none:t
        ~some:(fun (_, index) -> at rows index t)
        (List.nth_opt starts next)

(* Every line there is, folded or not, the places of these among them, and the place of
   the chosen one. *)
let among settings spots t =
  let rows = Models_rows.list { unused = true; off = true; quiet = true } settings in
  let index row = List.find_index (Models_rows.equal row) rows in
  let places =
    List.filter_map (fun spot -> Option.bind (Models_rows.nearest rows spot) index) spots
    |> List.sort_uniq Int.compare
  in
  (rows, places, Option.bind t.row index)

let passed settings spots t =
  let _, places, here = among settings spots t in
  let nth = Option.bind here (fun here -> List.find_index (Int.equal here) places) in
  (Option.map succ nth, List.length places)

let next settings spots t =
  let rows, places, here = among settings spots t in
  let below =
    Option.bind here (fun here -> List.find_opt (fun place -> place > here) places)
  in
  let first = List.nth_opt places 0 in
  Option.bind (if Option.is_some below then below else first) (List.nth_opt rows)
  |> Option.fold ~none:t ~some:(fun row -> stand_on settings (Line row) t)

let near settings t =
  match t.row with
  | Some _ as row -> row
  | None -> snd (line_at (rows settings t) t.index)
