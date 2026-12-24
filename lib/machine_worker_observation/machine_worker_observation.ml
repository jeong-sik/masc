module P = Machine_observation_packet
module S = Mcp_protocol.Mcp_types

let json_response data : S.tool_result =
  { content = [S.TextContent {type_ = "text"; text = Yojson.Safe.to_string data; annotations = None}];
    is_error = Some false; structured_content = Some data; _meta = None }

(* The packet carries the same base64 string in both representations.
   Each padded group occupies four unescaped bytes in each and holds up
   to three raw bytes. Divide the frame before multiplying. *)
let raw_group = 3
let encoded_group = 4 + 4
let capacity bytes = max 0 bytes / encoded_group * raw_group
let encoded_bytes raw = ((raw + raw_group - 1) / raw_group) * encoded_group

let most_samples ~max_reply_bytes =
  capacity max_reply_bytes / P.Wav.bytes_per_sample

(* Keep the sample at the end fixed. For any non-silent suffix, only
   two base64 values change length: the WAV itself, and the live JSON
   containing the decimal first_sample and samples. Both digest strings
   have fixed widths. Silent suffixes have no WAV at all. *)
let digits n = String.length (string_of_int n)

let shorter_count n =
  let rec loop place value =
    if value < 10 then place - 1 else loop (place * 10) (value / 10) in
  if n < 10 then -1 else loop 1 n

let longest ~limit ~bytes ~live_bytes ~wav_bytes (range : P.Sound.range) =
  let fixed = bytes - encoded_bytes live_bytes
              - Option.fold ~none:0 ~some:encoded_bytes wav_bytes in
  let metadata = live_bytes - digits range.first_sample - digits range.samples in
  let finish = range.first_sample + range.samples in
  let rec search count =
    if count < 0 then None else
    let live = metadata + digits (finish - count) + digits count in
    let available = limit - fixed - encoded_bytes live in
    let bound = match wav_bytes with
      | None -> if available >= 0 then count else -1
      | Some _ ->
          let room = capacity available - P.Wav.header_bytes in
          if room < 0 then -1 else room / P.Wav.bytes_per_sample in
    if count <= bound then Some count
    (* As count decreases within one decimal width, first_sample can
       only grow. Nothing above bound can fit until count loses a digit. *)
    else search (max bound (shorter_count count))
  in
  search (range.samples - 1)

(* [Clip] guarantees at least one nonzero sample after the WAV header. *)
let trailing_silence wav =
  let rec find i =
    if i < P.Wav.header_bytes || wav.[i] <> '\000' then
      (String.length wav - i - 1) / P.Wav.bytes_per_sample
    else find (i - 1)
  in
  find (String.length wav - 1)

module type Machine = sig
  type change_mark = { count : int; incarnation : string }
  type sound_clip = { origin : int; first_sample : int; rate : int; pcm : string }

  val sound_samples : sound_clip -> int
  val sound_wav : sound_clip -> string
end

module Make (M : Machine) = struct
  type fitted = (M.sound_clip * S.tool_result, string) result

  let sound_of (clip : M.sound_clip) =
    P.Sound.recorded
      { P.Sound.origin = clip.origin; first_sample = clip.first_sample;
        samples = M.sound_samples clip; rate = clip.rate }
      ~wav:(M.sound_wav clip)

  let newest (clip : M.sound_clip) keep =
    let bytes = keep * P.Wav.bytes_per_sample in
    { clip with first_sample = clip.first_sample + (M.sound_samples clip - keep);
                pcm = String.sub clip.pcm (String.length clip.pcm - bytes) bytes }

  let encode ~screen packet sound =
    Result.map (fun (encoded : P.encoded) ->
      let answer = json_response encoded.packet in
      answer, Lane_worker_reply.bytes answer, encoded.live_bytes)
      (P.encode_measured ~screen ~sound packet)

  let too_large bytes limit =
    Error (Printf.sprintf "machine observation exceeds the reply limit (%d bytes, limit %d)" bytes limit)

  let fit ~max_reply_bytes ~screen packet clip =
    let open Result.Syntax in
    let rec loop clip =
      let* sound = sound_of clip in
      let* answer, bytes, live_bytes = encode ~screen packet sound in
      if bytes <= max_reply_bytes then Ok (clip, answer)
      else
        let suffix = longest ~limit:max_reply_bytes ~bytes ~live_bytes in
        match sound with
        | P.Sound.Clip (range, wav) ->
            let keep = Option.value ~default:0 (suffix ~wav_bytes:(Some (String.length wav)) range) in
            (* A silent tail can be longer than any WAV that fits. *)
            loop (newest clip (max keep (trailing_silence wav)))
        | P.Sound.Silent range ->
            (match suffix ~wav_bytes:None range with
             | None -> too_large bytes max_reply_bytes
             | Some keep -> loop (newest clip keep))
        | P.Sound.Off -> too_large bytes max_reply_bytes
    in
    if clip.M.first_sample > max_int - M.sound_samples clip then Error "machine sound range overflows"
    else loop clip

  let create ~max_reply_bytes ~run =
    let last = ref None in
    fun ~screen packet -> function
      | None ->
          let open Result.Syntax in
          let* answer, bytes, _ = encode ~screen packet P.Sound.off in
          if bytes <= max_reply_bytes then Ok answer else too_large bytes max_reply_bytes
      | Some ((mark : M.change_mark), clip) ->
          let clip = match !last with
            | Some ((previous : M.change_mark), kept)
              when previous.count = mark.count && String.equal previous.incarnation mark.incarnation -> kept
            | Some _ | None -> clip in
          Result.map (fun (kept, answer) -> last := Some (mark, kept); answer)
            (run (fun () -> fit ~max_reply_bytes ~screen packet clip))
end
