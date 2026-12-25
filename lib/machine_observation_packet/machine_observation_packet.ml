open Result.Syntax

module Screen = struct
  type t = { width : int; height : int; png : string }

  let of_png png =
    match Rgb_png.dimensions png with
    | Some (width, height) when Rgb_png.has_complete_chunks png -> Ok { width; height; png }
    | Some _ | None -> Error "machine screen is not a complete PNG file"
end

module Screen_reference = struct
  type t = { width : int; height : int; uri : string; sha256 : Agent_core_sha256.t }

  let to_json r =
    `Assoc ["format", `String "png"; "width", `Int r.width; "height", `Int r.height;
      "png", `Assoc ["uri", `String r.uri; "sha256", `String (Agent_core_sha256.to_hex r.sha256)]]

  let incomplete = "machine screen PNG reference needs its URI and SHA-256"

  let of_json = function
    | `Assoc fields when List.sort String.compare (List.map fst fields)
                         = ["format"; "height"; "png"; "width"] ->
        (match List.assoc "format" fields, List.assoc "width" fields,
               List.assoc "height" fields, List.assoc "png" fields with
         | `String "png", `Int width, `Int height, `Assoc png
           when width > 0 && height > 0
                && List.sort String.compare (List.map fst png) = ["sha256"; "uri"] ->
             (match List.assoc "uri" png, List.assoc "sha256" png with
              | `String uri, `String digest when uri <> "" ->
                  (match Agent_core_sha256.of_hex digest with
                   | Ok sha256 -> Ok { width; height; uri; sha256 }
                   | Error _ -> Error incomplete)
              | _ -> Error incomplete)
         | _ -> Error "machine screen must be a PNG with a positive size and its file reference")
    | _ -> Error "machine screen must name exactly format, width, height and png"
end

module Wav = struct
  type t = { rate : int; samples : int }

  (* The header Dos_audio.wav_header writes: RIFF, WAVE, one 16-byte fmt
     chunk of PCM, then the data chunk to the end of the file. *)
  let header_bytes = 44
  let fmt_chunk_bytes = 16
  let pcm_format = 1
  let mono = 1
  let bits_per_sample = Machine_pcm.bits_per_sample
  let bytes_per_sample = Machine_pcm.bytes_per_sample

  let read bytes =
    let length = String.length bytes in
    let tag at expected = String.equal (String.sub bytes at 4) expected in
    let u16 at = String.get_uint16_le bytes at in
    let u32 at = Int32.to_int (String.get_int32_le bytes at) land 0xFFFF_FFFF in
    if length < header_bytes then Error "a WAV file starts with a 44-byte header"
    else if not (tag 0 "RIFF" && tag 8 "WAVE" && tag 12 "fmt " && tag 36 "data") then
      Error "a WAV file is RIFF WAVE with one fmt chunk and then its data chunk"
    else if u32 4 <> length - 8 || u32 40 <> length - header_bytes then
      Error "the WAV header's sizes do not match the file"
    else if u32 16 <> fmt_chunk_bytes || u16 20 <> pcm_format || u16 22 <> mono
            || u16 34 <> bits_per_sample || u16 32 <> mono * bytes_per_sample then
      Error "the WAV file is not mono 16-bit PCM"
    else
      let rate = u32 24 in
      let data = length - header_bytes in
      if rate <= 0 || u32 28 <> rate * mono * bytes_per_sample then
        Error "the WAV header's rate and byte rate do not agree"
      else if data mod bytes_per_sample <> 0 then Error "the WAV data is not whole 16-bit samples"
      else Ok { rate; samples = data / bytes_per_sample }
end

module Sound = struct
  type range = { origin : int; first_sample : int; samples : int; rate : int }
  type t = Off | Silent of range | Clip of range * string

  let off = Off

  let valid_range r = r.origin >= 0 && r.first_sample >= 0 && r.samples >= 0 && r.rate > 0

  let silent_data wav =
    let rec zero at = at >= String.length wav || (Char.code wav.[at] = 0 && zero (at + 1)) in
    zero Wav.header_bytes

  let recorded range ~wav =
    let* () = if valid_range range then Ok ()
      else Error "a machine sound range needs a positive rate and no negative position or count" in
    let* header = Wav.read wav in
    if header.Wav.rate <> range.rate || header.Wav.samples <> range.samples then
      Error "the WAV header does not name the sound's rate and sample count"
    else if silent_data wav then Ok (Silent range)
    else Ok (Clip (range, wav))
end

module Sound_reference = struct
  type wav = { uri : string; sha256 : Agent_core_sha256.t }
  type t = Off | Silent of Sound.range | Clip of Sound.range * wav

  let wav_uri sha256 = "lane-wav:" ^ Agent_core_sha256.to_hex sha256

  let range_fields { Sound.origin; first_sample; samples; rate } =
    ["origin", `Int origin; "first_sample", `Int first_sample;
     "samples", `Int samples; "rate", `Int rate]

  let to_json = function
    | Off -> `Assoc ["kind", `String "off"]
    | Silent range -> `Assoc (("kind", `String "silent") :: range_fields range)
    | Clip (range, wav) ->
        `Assoc (("kind", `String "clip") :: range_fields range
          @ ["wav", `Assoc ["uri", `String wav.uri;
               "sha256", `String (Agent_core_sha256.to_hex wav.sha256)]])

  let keys fields = List.sort String.compare (List.map fst fields)
  let range_keys = ["first_sample"; "kind"; "origin"; "rate"; "samples"]

  let range_of fields =
    match List.assoc "origin" fields, List.assoc "first_sample" fields,
          List.assoc "samples" fields, List.assoc "rate" fields with
    | `Int origin, `Int first_sample, `Int samples, `Int rate ->
        let range = { Sound.origin; first_sample; samples; rate } in
        if Sound.valid_range range then Ok range
        else Error "machine sound needs a positive rate and no negative position or count"
    | _ -> Error "machine sound origin, first_sample, samples and rate are integers"

  let unnamed_wav = "a machine sound clip names its lane-wav blob by SHA-256"

  let of_json = function
    | `Assoc fields ->
        (match List.assoc_opt "kind" fields with
         | Some (`String "off") when keys fields = ["kind"] -> Ok Off
         | Some (`String "silent") when keys fields = range_keys ->
             Result.map (fun range -> Silent range) (range_of fields)
         | Some (`String "clip") when keys fields = List.sort String.compare ("wav" :: range_keys) ->
             let* range = range_of fields in
             let* () = if range.Sound.samples > 0 then Ok ()
               else Error "a machine sound clip holds at least one sample" in
             (match List.assoc "wav" fields with
              | `Assoc wav when keys wav = ["sha256"; "uri"] ->
                  (match List.assoc "uri" wav, List.assoc "sha256" wav with
                   | `String uri, `String digest ->
                       (match Agent_core_sha256.of_hex digest with
                        | Ok sha256 when String.equal uri (wav_uri sha256) ->
                            Ok (Clip (range, { uri; sha256 }))
                        | Ok _ | Error _ -> Error unnamed_wav)
                   | _ -> Error unnamed_wav)
              | _ -> Error "a machine sound clip's wav names exactly uri and sha256")
         | Some _ | None ->
             Error "machine sound is exactly off, silent with its range, or clip with its range and WAV")
    | _ -> Error "machine sound must be an object"
end

let reference_of bytes =
  let digest = Agent_core_sha256.(to_hex (digest_string bytes)) in
  `Assoc ["uri", `String ("lane-evidence:" ^ digest); "sha256", `String digest]

let artifact ~id ~mime_type bytes =
  `Assoc ["id", `String id; "mime_type", `String mime_type;
    "data_base64", `String (Base64.encode_string bytes)]

(* The screen's PNG is its own image/png artifact. The host retains it as
   [evidence/<sha256>.png] and names it [lane-png:<sha256>]; the machine_live
   artifact keeps the screen's format and size and that name. *)
let with_screen ~row_id ~screen live =
  match screen, live with
  | None, _ -> Ok (live, [], [])
  | Some (_ : Screen.t), `Assoc fields when List.mem_assoc "screen" fields ->
      Error "machine_live already has a screen; the packet encoder writes it"
  | Some (screen : Screen.t), `Assoc fields ->
      let id = "machine-screen/" ^ row_id in
      let sha256 = Agent_core_sha256.digest_string screen.Screen.png in
      let reference = Screen_reference.to_json
          { Screen_reference.width = screen.Screen.width; height = screen.Screen.height;
            uri = "lane-png:" ^ Agent_core_sha256.to_hex sha256; sha256 } in
      Ok (`Assoc (fields @ ["screen", reference]),
          [`Assoc ["artifact_id", `String id]],
          [artifact ~id ~mime_type:"image/png" screen.Screen.png])
  | Some _, _ -> Error "machine_live must be an object to carry a screen"

(* Every machine_live names its sound. A clip's WAV is its own audio/wav
   artifact, declared as row evidence like the screen: the host retains it as
   [evidence/<sha256>.wav] and names it [lane-wav:<sha256>]. Off and silence
   carry no bytes. *)
let with_sound ~row_id ~(sound : Sound.t) live =
  match live with
  | `Assoc fields when List.mem_assoc "sound" fields ->
      Error "machine_live already has a sound; the packet encoder writes it"
  | `Assoc fields ->
      let carried reference = `Assoc (fields @ ["sound", Sound_reference.to_json reference]) in
      (match sound with
       | Sound.Off -> Ok (carried Sound_reference.Off, [], [])
       | Sound.Silent range -> Ok (carried (Sound_reference.Silent range), [], [])
       | Sound.Clip (range, wav) ->
           let id = "machine-sound/" ^ row_id in
           let sha256 = Agent_core_sha256.digest_string wav in
           Ok (carried (Sound_reference.Clip (range, { Sound_reference.uri = Sound_reference.wav_uri sha256; sha256 })),
               [`Assoc ["artifact_id", `String id]],
               [artifact ~id ~mime_type:"audio/wav" wav]))
  | _ -> Error "machine_live must be an object to carry a sound"

type encoded = { packet : Yojson.Safe.t; live_bytes : int }

let encode_measured ~screen ~sound = function
  | `Assoc packet ->
      let* rows = match List.assoc_opt "rows" packet with
        | Some (`List rows) -> Ok rows | _ -> Error "machine packet requires rows" in
      let* rows, artifacts, live_size = List.fold_left (fun acc row ->
        let* rows, artifacts, live_size = acc in
        match row with
        | `Assoc fields ->
            (match List.assoc_opt "fields" fields with
             | Some (`Assoc values) ->
                 (match List.assoc_opt "machine_live" values with
                  | None -> Ok (row::rows, artifacts, live_size)
                  | Some live ->
                      let* () = match live_size with
                        | None -> Ok ()
                        | Some _ -> Error "machine packet carries one machine_live row" in
                      let* row_id = match List.assoc_opt "id" fields with
                        | Some (`String id) -> Ok id
                        | _ -> Error "machine row requires an id" in
                      let id = "machine-live/" ^ row_id in
                      let* live, screen_evidence, screen_artifacts =
                        with_screen ~row_id ~screen live in
                      let* live, sound_evidence, sound_artifacts = with_sound ~row_id ~sound live in
                      let bytes = Yojson.Safe.to_string live in
                      let reference = reference_of bytes in
                      let* evidence = match List.assoc_opt "evidence" fields with
                        | Some (`List evidence) -> Ok evidence | _ -> Error "machine row requires evidence" in
                      let row = `Assoc (List.map (fun (name,value) -> name,
                        if name = "fields" then `Assoc (("machine_live",reference) :: List.remove_assoc "machine_live" values)
                        else if name = "evidence" then
                          `List ((`Assoc ["artifact_id", `String id] :: screen_evidence @ sound_evidence) @ evidence)
                        else value) fields) in
                      let artifact = artifact ~id ~mime_type:"application/json" bytes in
                      Ok (row::rows,
                          List.rev_append sound_artifacts
                            (List.rev_append screen_artifacts (artifact::artifacts)),
                          Some (String.length bytes)))
             | _ -> Error "machine row requires fields")
        | _ -> Error "machine row must be an object") (Ok ([],[],None)) rows in
      (match live_size with
       | None when Option.is_some screen -> Error "machine screen requires a row with machine_live"
       | None -> Error "machine sound requires a row with machine_live"
       | Some live_bytes ->
           let packet = `Assoc (("rows", `List (List.rev rows)) :: ("artifacts", `List (List.rev artifacts))
             :: List.remove_assoc "rows" packet) in
           Ok {packet; live_bytes})
  | _ -> Error "machine packet must be an object"

let encode ~screen ~sound value =
  Result.map (fun encoded -> encoded.packet) (encode_measured ~screen ~sound value)
