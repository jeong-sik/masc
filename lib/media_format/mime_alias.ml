let canonical = function
  | "image/jpg" -> "image/jpeg"
  | "audio/mp3" -> "audio/mpeg"
  | "audio/x-wav" | "audio/wave" -> "audio/wav"
  | "audio/x-midi" | "audio/mid" -> "audio/midi"
  | "audio/x-m4a" | "audio/m4a" -> "audio/mp4"
  | "audio/x-flac" -> "audio/flac"
  | "video/x-m4v" -> "video/mp4"
  (* Other names for HWP and HWPX that clients declare: freedesktop
     shared-mime-info (7261213d200b), which a Linux browser reads, makes
     application/x-hwpx its HWPX type; Apache Tika (bc502d9c81ae) calls an
     HWP 5 file application/x-hwp-v5. IANA registers no HWP type. *)
  | "application/vnd.haansoft-hwp" | "application/x-hwp-v5" ->
    Document_format.wire_mime Document_format.Hwp
  | "application/x-hwpx" | "application/vnd.hancom.hwpx" | "application/x-hwp+zip" ->
    Document_format.wire_mime Document_format.Hwpx
  | other -> other
;;

let audio_extension declared =
  let essence =
    match String.index_opt declared ';' with
    | None -> declared
    | Some parameters -> String.sub declared 0 parameters
  in
  match canonical (String.lowercase_ascii (String.trim essence)) with
  | "audio/wav" -> Some ".wav"
  | "audio/mpeg" -> Some ".mp3"
  | "audio/ogg" -> Some ".ogg"
  | "audio/flac" -> Some ".flac"
  | "audio/mp4" -> Some ".m4a"
  | "audio/webm" -> Some ".webm"
  | _ -> None
;;
