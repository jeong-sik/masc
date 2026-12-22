module Ring = Masc_byte_ring

let bits_per_sample = 16
let bytes_per_sample = bits_per_sample / 8
let samples pcm = String.length pcm / bytes_per_sample

let wav ~header ~rate pcm =
  Bytes.to_string (header ~rate ~data_bytes:(String.length pcm)) ^ pcm

type 'clip t = {
  clip : first_sample:int -> pcm:string -> 'clip;
  pending : Ring.t;
  mutable taken : int;
  mutable bounded : bool;
  mutable sealed : (int * 'clip) option;
}

let create ~clip =
  { clip; pending = Ring.create (); taken = 0; bounded = false; sealed = None }

let record t ~keep pcm =
  let len = Bytes.length pcm in
  if len mod bytes_per_sample <> 0 then invalid_arg "Machine_pcm.record: incomplete sample";
  let n = len / bytes_per_sample in
  if n > max_int - t.taken then invalid_arg "Machine_pcm.record: sample counter overflow";
  (match keep with
   | None ->
       if len > Sys.max_string_length - Ring.length t.pending then
         invalid_arg "Machine_pcm.record: recording exceeds string capacity";
       Ring.append t.pending ~limit:Sys.max_string_length pcm ~pos:0 ~len
   | Some n when n <= 0 -> Ring.clear t.pending ~release:true
   | Some n ->
       let limit = min n (Sys.max_string_length / bytes_per_sample) * bytes_per_sample in
       Ring.append t.pending ~limit pcm ~pos:0 ~len);
  t.bounded <- Option.is_some keep;
  t.taken <- t.taken + n

let seal t ~count =
  match t.sealed with
  | Some (sealed, clip) when sealed = count -> clip
  | Some _ | None ->
      let pcm = Ring.contents t.pending in
      let clip = t.clip ~first_sample:(t.taken - samples pcm) ~pcm in
      Ring.clear t.pending ~release:(not t.bounded);
      t.sealed <- Some (count, clip);
      clip
