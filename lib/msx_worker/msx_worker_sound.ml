module P = Machine_observation_packet
module S = Mcp_protocol.Mcp_types

(* One reply line as the host's transport counts it: the SDK's JSON-RPC
   response with the widest integer request id, and its newline. The host
   refuses a longer line, screen and all. *)
let reply_bytes (result : S.tool_result) =
  String.length
    (Yojson.Safe.to_string
       (Mcp_protocol.Jsonrpc.make_response_json ~id:(Mcp_protocol.Jsonrpc.Int min_int)
          ~result:(S.tool_result_to_yojson result)))
  + 1

let sound_of (clip : Msx_lane.sound_clip) =
  P.Sound.recorded
    { P.Sound.origin = clip.origin; first_sample = clip.first_sample;
      samples = Msx_lane.sound_samples clip; rate = clip.rate }
    ~wav:(Msx_lane.sound_wav clip)

let drop_oldest (clip : Msx_lane.sound_clip) n =
  let n = min n (Msx_lane.sound_samples clip) in
  { clip with first_sample = clip.first_sample + n;
              pcm = String.sub clip.pcm (2 * n) (String.length clip.pcm - (2 * n)) }

(* A sample's 2 bytes are 8/3 base64 characters, and the reply carries the
   packet twice, as text and as structured content: 16/3 bytes a sample. *)
let samples_in ~bytes = ((bytes * 3) + 15) / 16
let most_samples ~max_reply_bytes = samples_in ~bytes:max_reply_bytes

let fit ~max_reply_bytes ~reply clip =
  let open Result.Syntax in
  let rec go clip =
    let* sound = sound_of clip in
    let* answer = reply sound in
    let excess = reply_bytes answer - max_reply_bytes in
    match sound with
    | P.Sound.Clip _ when excess > 0 -> go (drop_oldest clip (max 1 (samples_in ~bytes:excess)))
    | P.Sound.Clip _ | P.Sound.Silent _ | P.Sound.Off -> Ok (clip, answer)
  in
  go clip
