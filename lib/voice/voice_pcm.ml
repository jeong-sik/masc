let sample_rate = 16_000

(* 16-bit signed mono is what the recorder is told to produce. Anything else
   would be decoded as noise rather than refused, so the capture pins the
   encoding on the command line and this pins the same numbers here. sox
   defaults to 32-bit when left alone -- measured 2026-09-04, and it made a
   hand-computed RMS read 0.41 against sox's 0.011. *)
let bytes_per_sample = 2
let full_scale = 32_768.0

let riff_header_bytes = 12
let chunk_header_bytes = 8

let chunk_size header =
  Int64.logand (Int64.of_int32 (Bytes.get_int32_le header 4)) 0xffff_ffffL
;;

let find_data_chunk channel file_length =
  let riff = really_input_string channel riff_header_bytes in
  if not (String.equal (String.sub riff 0 4) "RIFF"
          && String.equal (String.sub riff 8 4) "WAVE")
  then None
  else
    let header = Bytes.create chunk_header_bytes in
    let rec read_chunk offset =
      if offset > file_length - chunk_header_bytes
      then None
      else (
        seek_in channel offset;
        really_input channel header 0 chunk_header_bytes;
        let payload = offset + chunk_header_bytes in
        let size = chunk_size header in
        if String.equal (Bytes.sub_string header 0 4) "data"
        then Some (payload, size)
        else (
          (* RIFF stores the payload size without its optional pad byte. *)
          let padded_size = Int64.add size (Int64.logand size 1L) in
          if padded_size > Int64.of_int (file_length - payload)
          then None
          else read_chunk (payload + Int64.to_int padded_size)))
    in
    read_chunk riff_header_bytes
;;

let tail_rms ?(window_seconds = 0.3) path =
  match open_in_bin path with
  | exception Sys_error message -> Error message
  | channel ->
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () ->
         try
           let file_length = in_channel_length channel in
           match find_data_chunk channel file_length with
           (* The recorder creates the file before it writes anything into it,
              and with a trigger it may never write. An empty file is the normal
              state at the start of every capture, not a fault. *)
           | None -> Error "no audio yet"
           | Some (data_offset, declared_size) ->
             let available = file_length - data_offset in
             let available =
               (* A live recorder may leave its data length at zero until close. *)
               if Int64.equal declared_size 0L
               then available
               else Int64.to_int (min declared_size (Int64.of_int available))
             in
             (* Align the end of the read to the last complete PCM frame.
                The last byte may be the first half of an in-progress frame. *)
             let complete_bytes = available - (available mod bytes_per_sample) in
             let window_bytes =
               int_of_float (window_seconds *. float_of_int sample_rate)
               * bytes_per_sample
             in
             let span = min window_bytes complete_bytes in
             if span < bytes_per_sample
             then Error "no audio yet"
             else (
               seek_in channel (data_offset + complete_bytes - span);
               let pcm = really_input_string channel span in
               let count = span / bytes_per_sample in
               let sum = ref 0.0 in
               for index = 0 to count - 1 do
                 let low = Char.code pcm.[index * 2] in
                 let high = Char.code pcm.[(index * 2) + 1] in
                 let raw = low lor (high lsl 8) in
                 let signed = if raw >= 32_768 then raw - 65_536 else raw in
                 let sample = float_of_int signed in
                 sum := !sum +. (sample *. sample)
               done;
               Ok (sqrt (!sum /. float_of_int count) /. full_scale))
         with
         | End_of_file -> Error "no audio yet"
         | Sys_error message -> Error message)
;;
