open Result.Syntax

type sample =
  | Value of Goal_measure.finite
  | Unavailable of Goal_measure.label

type window = {
  unit : Goal_measure.label;
  source : Goal_measure.label;
  scope : Goal_measure.label;
  start_at : Ptime.t;
  end_at : Ptime.t;
  sample : sample;
}

type previous = { id : string; evidence : string; reading : window }
type t = Text of string | Window of window * previous option

(* Evidence the verification store can read: its reference classifier, plus
   the artifact path check its snapshotter applies (an [artifact:] path that
   is empty, absolute, or has [.]/[..]/empty segments snapshots as an invalid
   reference). Both are calls into Workspace_verification_store, not copies.
   A row is only built after this passes, when a request records it and when
   the store is read. *)
let evidence_reference value =
  let reference = String.trim value in
  let refused () =
    Error
      ("goal_measurement: evidence must be one of "
       ^ String.concat ", " Workspace_verification_store.resolvable_reference_forms)
  in
  match Workspace_verification_store.classify_evidence_reference reference with
  | Workspace_verification_store.Artifact_reference path ->
      if Workspace_verification_store.valid_producer_relative_path path
      then Ok reference
      else refused ()
  | Workspace_verification_store.Note_reference _
  | Workspace_verification_store.Collaboration_reference _ -> Ok reference
  (* A check run speaks about the files of a Task submission. A measurement
     has none. *)
  | Workspace_verification_store.Check_reference _
  | Workspace_verification_store.Unresolvable_reference -> refused ()

let text s =
  let s = Safe_ops.sanitize_text_utf8 s in
  if String.trim s = "" then Error "goal_measurement: blank observed_value"
  else Ok (Text s)

let instant t = Ptime.to_rfc3339 ~tz_offset_s:0 t

let window_json w =
  let sample =
    match w.sample with
    | Value n -> "value", `Float (n :> float)
    | Unavailable why -> "unavailable_reason", `String (why :> string)
  in
  `Assoc
    [ "unit", `String (w.unit :> string)
    ; "source", `String (w.source :> string)
    ; "scope", `String (w.scope :> string)
    ; "start_at", `String (instant w.start_at)
    ; "end_at", `String (instant w.end_at)
    ; sample ]

let content = function
  | Text s -> `String s
  | Window (w, _) -> window_json w

let fields = function
  | Text s -> ["observed_value", `String s]
  | Window (w, previous) ->
      ("window", window_json w) ::
      Option.to_list (Option.map (fun prior ->
        "previous_window", `Assoc
          [ "id", `String prior.id; "evidence", `String prior.evidence; "window", window_json prior.reading ])
        previous)

let same_window a b =
  a.unit = b.unit && a.source = b.source && a.scope = b.scope &&
  Ptime.equal a.start_at b.start_at && Ptime.equal a.end_at b.end_at

let with_previous ~previous reading =
  match previous, reading with
  | _, Text _ | (None | Some (_, _, Text _)), Window _ -> reading
  | Some (id, evidence, Window (a, prior)), Window (b, _) ->
      let previous = if same_window a b then prior else Some { id; evidence; reading = a } in
      Window (b, previous)

let label json name =
  let* s = Json_decode_fields.required_string_field json name in
  if not (String.equal s (Safe_ops.sanitize_text_utf8 s)) then
    Error ("goal_measurement.window: invalid text in " ^ name)
  else Goal_measure.make_label s

let timestamp json name =
  let* s = Json_decode_fields.required_string_field json name in
  match Ptime.of_rfc3339 ~strict:true s with
  | Ok (at, Some _, _) when Ptime.Span.equal (Ptime.frac_s at) Ptime.Span.zero -> Ok at
  | Ok _ | Error _ ->
      Error ("goal_measurement.window: " ^ name ^ " requires RFC 3339 whole seconds with a known offset")

let window json =
  let* fields =
    Json_decode_fields.object_fields ~context:"goal_measurement.window"
      ~required:["unit"; "source"; "scope"; "start_at"; "end_at"]
      ~optional:["value"; "unavailable_reason"] json
  in
  let* unit = label json "unit" in
  let* source = label json "source" in
  let* scope = label json "scope" in
  let* start_at = timestamp json "start_at" in
  let* end_at = timestamp json "end_at" in
  if Ptime.compare start_at end_at >= 0 then Error "goal_measurement.window: start_at must precede end_at"
  else
    let+ sample =
      match List.assoc_opt "value" fields, List.assoc_opt "unavailable_reason" fields with
      | Some (`Int n), None ->
          let value = float_of_int n in
          if Int.of_float value <> n then Error "goal_measurement.window: integer loses precision"
          else let+ n = Goal_measure.make_finite value in Value n
      | Some (`Float n), None ->
          let+ n = Goal_measure.make_finite n in Value n
      | None, Some _ ->
          let+ why = label json "unavailable_reason" in Unavailable why
      | Some _, None | None, None | Some _, Some _ ->
          Error "goal_measurement.window: supply either a finite value or an unavailable_reason"
    in
    { unit; source; scope; start_at; end_at; sample }

let of_fields json =
  let get name = Json_util.assoc_member_opt name json in
  match get "observed_value", get "window", get "previous_window" with
  | Some (`String s), None, None -> text s
  | None, Some w, prior ->
      let* current = window w in
      let+ previous = match prior with
        | None -> Ok None
        | Some row ->
            let* _ = Json_decode_fields.object_fields ~context:"previous_window"
                ~required:["id"; "evidence"; "window"] row in
            let* id = Json_decode_fields.required_string_field row "id" in
            let* evidence = Result.bind (Json_decode_fields.required_string_field row "evidence") evidence_reference in
            let* reading = window (Json_decode_fields.member "window" row) in
            if String.trim id = "" || reading.unit <> current.unit || same_window reading current then
              Error "goal_measurement: invalid previous window"
            else Ok (Some { id; evidence; reading })
      in
      Window (current, previous)
  | Some _, None, _ | Some _, Some _, _ | None, None, _ ->
      Error "goal_measurement: supply either observed_value text or a window"

(* A snapshot, a verification observation and a replayed event must all
   describe a closed interval at the original recording time. Looking at
   today's clock during recovery would turn a premature report into evidence. *)
let closed_at ~recorded_at = function
  | Text _ -> Ok ()
  | Window (current, previous) ->
      match Ptime.of_rfc3339 ~strict:true recorded_at with
      | Ok (at, Some _, _) ->
          let closed w = Ptime.compare w.end_at at <= 0 in
          if not (closed current) then Error "goal_measurement.window: the interval has not ended yet"
          else if Option.exists (fun p -> not (closed p.reading)) previous then
            Error "goal_measurement.previous_window: the interval had not ended at recording"
          else Ok ()
      | Ok (_, None, _) | Error _ -> Error "goal_measurement.window: invalid recorded_at"

let restore ~recorded_at json =
  let* reading = of_fields json in
  let+ () = closed_at ~recorded_at reading in
  reading

let check_measure measure = function
  | Text _ -> Ok ()
  | Window (w, _) ->
      match measure with
      | Goal_measure.Count _ | Goal_measure.Done_when _ ->
          Error "goal_measurement.window: a time window requires a quantity Goal"
      | Goal_measure.Quantity { unit; _ } ->
          if String.equal (w.unit :> string) (unit :> string) then Ok ()
          else Error "goal_measurement.window: unit differs from the Goal's declared unit"

let check ~recorded_at measure reading =
  let* () = check_measure measure reading in
  closed_at ~recorded_at reading

let render = function
  | Text s -> s
  | Window (w, _) ->
      let result =
        match w.sample with
        | Value n -> Yojson.Safe.to_string (`Float (n :> float))
        | Unavailable reason -> "미측정 · " ^ (reason :> string)
      in
      Printf.sprintf "%s · %s · [%s, %s) · %s / %s"
        (w.unit :> string) result (instant w.start_at) (instant w.end_at)
        (w.source :> string) (w.scope :> string)

type comparison =
  | Unstructured
  | First_window
  | Different_source
  | Different_scope
  | Different_duration
  | Not_adjacent
  | Missing_value
  | Comparable of { previous : float; current : float }

let comparison reading =
  let duration w = Ptime.diff w.end_at w.start_at in
  match reading with
  | Text _ -> Unstructured
  | Window (_, None) -> First_window
  | Window (b, Some { reading = a; _ }) ->
      if a.source <> b.source then Different_source
      else if a.scope <> b.scope then Different_scope
      else if not (Ptime.Span.equal (duration a) (duration b)) then Different_duration
      else if not (Ptime.equal a.end_at b.start_at) then Not_adjacent
      else
        match a.sample, b.sample with
        | Value previous, Value current ->
            Comparable { previous = (previous :> float); current = (current :> float) }
        | Unavailable _, (Value _ | Unavailable _) | Value _, Unavailable _ -> Missing_value

let display reading =
  let value = render reading in
  match comparison reading with
  | Comparable { previous; _ } ->
      value ^ " · 직전 동기간 " ^ Yojson.Safe.to_string (`Float previous)
  | Different_scope -> value ^ " · 집계 범위 변경"
  | Different_source -> value ^ " · 출처 변경"
  | Different_duration -> value ^ " · 기간 길이 다름"
  | Not_adjacent -> value ^ " · 연속된 기간 아님"
  | Missing_value -> value ^ " · 비교값 미확인"
  | Unstructured | First_window -> value
