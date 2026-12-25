module Worker = Addon_worker

let ( let* ) = Result.bind
let lane = "phrase"

(* -- What the companion wrote. A missing key reads as null. -- *)

let member fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let object_ name = function
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error (name ^ " must be an object")

let optional_object name = function
  | `Null -> Ok None
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as value ->
    Result.map Option.some (object_ name value)

let text ?(of_ = "") fields key = match member fields key with
  | `String value when value <> "" -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (of_ ^ key ^ " must be a nonempty string")

let digest fields key =
  let* value = text ~of_:"render." fields key in
  Agent_core_sha256.of_hex value |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
    "render." ^ key ^ " is not a SHA-256 digest")

(* The name of the instrument. A phrase without one plays the SoundFont. *)
let instrument fields =
  let* selection = optional_object "selection" (member fields "selection") in
  match selection with
  | None -> Ok "SoundFont"
  | Some selection ->
    let* (_ : string) = text ~of_:"selection." selection "plugin_path" in
    text ~of_:"selection." selection "name"

type render = { midi : Agent_core_sha256.t; output : Yojson.Safe.t }

let render fields =
  let* render = optional_object "render" (member fields "render") in
  match render with
  | None -> Ok None
  | Some render ->
    let* midi = digest render "midi_sha256" in
    let* (_ : Agent_core_sha256.t) = digest render "wav_sha256" in
    Ok (Some { midi; output = member render "output_path" })

(* A failed export published no file, so all it may cite is the snapshot that
   the host kept. *)
let cites_no_file (source : Worker.source) observation =
  let* cited = Worker.evidence (member observation "evidence") in
  match cited, source.snapshot with
  | [], (Some _ | None) -> Ok ()
  | [ one ], Some snapshot when Yojson.Safe.equal one snapshot -> Ok ()
  | _ :: _, (Some _ | None) -> Error "a failed export cannot claim a published render"

(* What each state brings with it. *)
let complete source observation fields state render = match state, render with
  | ( "rendering" | "player_started" | "player_finished" | "player_ended" | "stop_requested" | "pause_requested"
    | "resume_requested" ), (Some _ | None)
  | "rendered", Some _ -> Ok ()
  | "failed", (Some _ | None) -> Result.map (fun (_ : string) -> ()) (text fields "error")
  | "exported", Some render ->
    let* destination = text fields "export_path" in
    if Yojson.Safe.equal render.output (`String destination) then Ok ()
    else Error "an exported render must be at its destination"
  | "export_failed", None ->
    let* (_ : string) = text fields "error" in
    let* (_ : string) = text fields "export_path" in
    cites_no_file source observation
  | "export_failed", Some _ -> Error "a failed export cannot claim a published render"
  | ("rendered" | "exported"), None -> Error (state ^ " requires its render")
  | _, (Some _ | None) -> Error ("unknown phrase state " ^ state)

(* -- Rows. -- *)

let phrase source observation =
  let* fields = object_ "phrase fields" (member observation "fields") in
  let* state = text fields "state" in
  let* instrument = instrument fields in
  let* render = render fields in
  let* () = complete source observation fields state render in
  let* subject = match render with
    | Some render -> Ok (Agent_core_sha256.to_hex render.midi)
    | None -> text ~of_:"observation." observation "id" in
  Worker.row ~kind:Worker.Value source observation ~lane ~subject ~title:(instrument ^ ": " ^ state)
    ~fields:(fields @ [
        "scope", `String "latest_local_phrase_state";
        "playback_evidence", `String "local player process events; device audibility is not measured";
        "action_receipt", `Bool false ])

let read (source : Worker.source) =
  let phrases, others = List.partition_map (fun observation -> match member observation "kind" with
      | `String "vst_phrase" -> Either.Left observation
      | `String kind -> Either.Right kind
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Either.Right "untyped")
      source.observations in
  let* rows = Masc_result_list.map (phrase source) phrases in
  let missing =
    (match List.sort_uniq String.compare others with
     | [] -> []
     | kinds -> [ "Kinds outside this package: " ^ String.concat ", " kinds ])
    @ (match phrases with [] -> [ "No native phrase observation supplied" ] | _ :: _ -> []) in
  Ok (rows, Worker.coverage ~missing source)

let unobserved =
  `Assoc [ "source_id", `String "vst-phrase"; "incarnation", `String "unobserved"; "cursor", `Null;
           "complete", `Bool false; "detail", `String "No native phrase snapshot supplied" ]

let observe sources =
  let* read = Masc_result_list.map read sources in
  let coverage = match read with [] -> [ unobserved ] | _ :: _ -> List.map snd read in
  Ok (`Assoc [ "rows", `List (List.concat_map fst read); "coverage", `List coverage ])

let server () =
  Worker.server ~name:"masc-vst-phrase" ~version:"0.2.0"
    ~description:"Report the latest state of the native phrase player" ~samples:false
    (fun _context ~binding:_ sources -> observe sources)
