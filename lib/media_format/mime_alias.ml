let canonical = function
  | "image/jpg" -> "image/jpeg"
  | "audio/mp3" -> "audio/mpeg"
  | "audio/x-wav" | "audio/wave" -> "audio/wav"
  | "audio/x-midi" | "audio/mid" -> "audio/midi"
  | "audio/x-m4a" | "audio/m4a" -> "audio/mp4"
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
