let max_wire_bytes = 4096
let current_schema_version = 1

type wire_error =
  | Wire_exceeds_max_bytes of {
      actual_bytes : int;
      max_bytes : int;
    }
  | Malformed_wire_json of string
  | Unsupported_schema_version of int
  | Invalid_summary_field of string

let wire_error_to_string = function
  | Wire_exceeds_max_bytes { actual_bytes; max_bytes } ->
      Printf.sprintf
        "turn_head_summary wire size %d exceeds max_wire_bytes %d"
        actual_bytes
        max_bytes
  | Malformed_wire_json detail -> "malformed wire JSON: " ^ detail
  | Unsupported_schema_version v ->
      Printf.sprintf "unsupported turn_head_summary schema_version %d" v
  | Invalid_summary_field detail -> detail

let sha256_k : int32 array =
  [|
    0x428a2f98l; 0x71374491l; 0xb5c0fbcfL |> Int64.to_int32;
    0xe9b5dba5L |> Int64.to_int32; 0x3956c25bl; 0x59f111f1l;
    0x923f82a4L |> Int64.to_int32; 0xab1c5ed5L |> Int64.to_int32;
    0xd807aa98L |> Int64.to_int32; 0x12835b01l; 0x243185bel; 0x550c7dc3l;
    0x72be5d74l; 0x80deb1feL |> Int64.to_int32; 0x9bdc06a7L |> Int64.to_int32;
    0xc19bf174L |> Int64.to_int32; 0xe49b69c1L |> Int64.to_int32;
    0xefbe4786L |> Int64.to_int32; 0x0fc19dc6l; 0x240ca1ccl; 0x2de92c6fl;
    0x4a7484aal; 0x5cb0a9dcl; 0x76f988dal; 0x983e5152L |> Int64.to_int32;
    0xa831c66dL |> Int64.to_int32; 0xb00327c8L |> Int64.to_int32;
    0xbf597fc7L |> Int64.to_int32; 0xc6e00bf3L |> Int64.to_int32;
    0xd5a79147L |> Int64.to_int32; 0x06ca6351l; 0x14292967l;
    0x27b70a85l; 0x2e1b2138l; 0x4d2c6dfcl; 0x53380d13l;
    0x650a7354l; 0x766a0abbl; 0x81c2c92eL |> Int64.to_int32;
    0x92722c85L |> Int64.to_int32; 0xa2bfe8a1L |> Int64.to_int32;
    0xa81a664bL |> Int64.to_int32; 0xc24b8b70L |> Int64.to_int32;
    0xc76c51a3L |> Int64.to_int32; 0xd192e819L |> Int64.to_int32;
    0xd6990624L |> Int64.to_int32; 0xf40e3585L |> Int64.to_int32;
    0x106aa070l; 0x19a4c116l; 0x1e376c08l; 0x2748774cl; 0x34b0bcb5l;
    0x391c0cb3l; 0x4ed8aa4al; 0x5b9cca4fl; 0x682e6ff3l;
    0x748f82eel; 0x78a5636fl; 0x84c87814L |> Int64.to_int32;
    0x8cc70208L |> Int64.to_int32; 0x90befffaL |> Int64.to_int32;
    0xa4506cebL |> Int64.to_int32; 0xbef9a3f7L |> Int64.to_int32;
    0xc67178f2L |> Int64.to_int32;
  |]

let rotr32 x n =
  Int32.logor (Int32.shift_right_logical x n) (Int32.shift_left x (32 - n))

let sha256_hex (msg : string) : string =
  let len = String.length msg in
  let bit_len = Int64.mul (Int64.of_int len) 8L in
  let rem = (len + 9) mod 64 in
  let pad_zeros = if rem = 0 then 0 else 64 - rem in
  let total_len = len + 1 + pad_zeros + 8 in
  let buf = Bytes.make total_len '\x00' in
  Bytes.blit_string msg 0 buf 0 len;
  Bytes.set buf len '\x80';
  for i = 0 to 7 do
    let shift = (7 - i) * 8 in
    let byte =
      Int64.to_int (Int64.logand (Int64.shift_right_logical bit_len shift) 0xffL)
    in
    Bytes.set buf (total_len - 8 + i) (Char.chr byte)
  done;
  let h0 = ref 0x6a09e667l in
  let h1 = ref (0xbb67ae85L |> Int64.to_int32) in
  let h2 = ref 0x3c6ef372l in
  let h3 = ref (0xa54ff53aL |> Int64.to_int32) in
  let h4 = ref 0x510e527fl in
  let h5 = ref (0x9b05688cL |> Int64.to_int32) in
  let h6 = ref 0x1f83d9abl in
  let h7 = ref 0x5be0cd19l in
  let w = Array.make 64 0l in
  let blocks = total_len / 64 in
  for b = 0 to blocks - 1 do
    let base = b * 64 in
    for i = 0 to 15 do
      let off = base + (i * 4) in
      let b0 = Int32.of_int (Char.code (Bytes.get buf off)) in
      let b1 = Int32.of_int (Char.code (Bytes.get buf (off + 1))) in
      let b2 = Int32.of_int (Char.code (Bytes.get buf (off + 2))) in
      let b3 = Int32.of_int (Char.code (Bytes.get buf (off + 3))) in
      w.(i) <-
        Int32.logor
          (Int32.shift_left b0 24)
          (Int32.logor
             (Int32.shift_left b1 16)
             (Int32.logor (Int32.shift_left b2 8) b3))
    done;
    for i = 16 to 63 do
      let s0 =
        Int32.logxor
          (rotr32 w.(i - 15) 7)
          (Int32.logxor (rotr32 w.(i - 15) 18) (Int32.shift_right_logical w.(i - 15) 3))
      in
      let s1 =
        Int32.logxor
          (rotr32 w.(i - 2) 17)
          (Int32.logxor (rotr32 w.(i - 2) 19) (Int32.shift_right_logical w.(i - 2) 10))
      in
      w.(i) <-
        Int32.add
          (Int32.add w.(i - 16) s0)
          (Int32.add w.(i - 7) s1)
    done;
    let a = ref !h0 in
    let b_reg = ref !h1 in
    let c = ref !h2 in
    let d = ref !h3 in
    let e = ref !h4 in
    let f = ref !h5 in
    let g = ref !h6 in
    let h = ref !h7 in
    for i = 0 to 63 do
      let s1 =
        Int32.logxor
          (rotr32 !e 6)
          (Int32.logxor (rotr32 !e 11) (rotr32 !e 25))
      in
      let ch =
        Int32.logxor (Int32.logand !e !f) (Int32.logand (Int32.lognot !e) !g)
      in
      let temp1 =
        Int32.add
          !h
          (Int32.add s1 (Int32.add ch (Int32.add sha256_k.(i) w.(i))))
      in
      let s0 =
        Int32.logxor
          (rotr32 !a 2)
          (Int32.logxor (rotr32 !a 13) (rotr32 !a 22))
      in
      let maj =
        Int32.logxor
          (Int32.logand !a !b_reg)
          (Int32.logxor (Int32.logand !a !c) (Int32.logand !b_reg !c))
      in
      let temp2 = Int32.add s0 maj in
      h := !g;
      g := !f;
      f := !e;
      e := Int32.add !d temp1;
      d := !c;
      c := !b_reg;
      b_reg := !a;
      a := Int32.add temp1 temp2
    done;
    h0 := Int32.add !h0 !a;
    h1 := Int32.add !h1 !b_reg;
    h2 := Int32.add !h2 !c;
    h3 := Int32.add !h3 !d;
    h4 := Int32.add !h4 !e;
    h5 := Int32.add !h5 !f;
    h6 := Int32.add !h6 !g;
    h7 := Int32.add !h7 !h
  done;
  Printf.sprintf
    "%08lx%08lx%08lx%08lx%08lx%08lx%08lx%08lx"
    !h0
    !h1
    !h2
    !h3
    !h4
    !h5
    !h6
    !h7

type turn_head_summary = {
  schema_version : int;
  keeper_id : string;
  corporation_id : string option;
  turn_seq : int;
  checkpoint_sha256 : string;
  checkpoint_bytes : int;
  carried_message_count : int;
  estimated_prompt_tokens : int;
  context_window_tokens : int;
  tool_schema_bytes : int;
  memory_recall_bytes : int;
  resolved_model_id : string;
  tail_preview : string;
}

type body_reconciliation =
  | Header_verified_against_body
  | Header_body_mismatch_rescan_required of {
      expected_sha256 : string;
      actual_sha256 : string;
      expected_bytes : int;
      actual_bytes : int;
    }

let reconcile_head_with_body (h : turn_head_summary) ~body_blob =
  let actual_bytes = String.length body_blob in
  let actual_sha256 = sha256_hex body_blob in
  if
    actual_bytes = h.checkpoint_bytes
    && String.equal actual_sha256 h.checkpoint_sha256
  then Header_verified_against_body
  else
    Header_body_mismatch_rescan_required
      {
        expected_sha256 = h.checkpoint_sha256;
        actual_sha256;
        expected_bytes = h.checkpoint_bytes;
        actual_bytes;
      }

type pressure_source =
  | Tool_schema_pressure
  | Memory_recall_pressure
  | Transcript_history_pressure
  | Balanced_budget

type request_forecast = {
  utilization_bps : int;
  dominant_pressure : pressure_source;
  should_compact_before_turn : bool;
  headroom_tokens : int;
}

let utf8_safe_prefix s max_bytes =
  let len = String.length s in
  if len <= max_bytes then s
  else if max_bytes <= 0 then ""
  else
    let rec back i =
      if i <= 0 then 0
      else
        let code = Char.code s.[i] in
        if code >= 0x80 && code <= 0xbf then back (i - 1)
        else
          let seq_len =
            if code < 0x80 then 1
            else if code < 0xe0 then 2
            else if code < 0xf0 then 3
            else 4
          in
          if i + seq_len <= max_bytes then i + seq_len else i
    in
    let cut = back (max_bytes - 1) in
    String.sub s 0 cut

let turn_head_summary_to_yojson (h : turn_head_summary) : Yojson.Safe.t =
  let corp_json =
    match h.corporation_id with
    | None -> `Null
    | Some c -> `String c
  in
  `Assoc
    [
      ("schema_version", `Int h.schema_version);
      ("keeper_id", `String h.keeper_id);
      ("corporation_id", corp_json);
      ("turn_seq", `Int h.turn_seq);
      ("checkpoint_sha256", `String h.checkpoint_sha256);
      ("checkpoint_bytes", `Int h.checkpoint_bytes);
      ("carried_message_count", `Int h.carried_message_count);
      ("estimated_prompt_tokens", `Int h.estimated_prompt_tokens);
      ("context_window_tokens", `Int h.context_window_tokens);
      ("tool_schema_bytes", `Int h.tool_schema_bytes);
      ("memory_recall_bytes", `Int h.memory_recall_bytes);
      ("resolved_model_id", `String h.resolved_model_id);
      ("tail_preview", `String h.tail_preview);
    ]

let encode_head_summary_wire (h : turn_head_summary) :
    (string, wire_error) result =
  let wire = Yojson.Safe.to_string (turn_head_summary_to_yojson h) in
  let actual_bytes = String.length wire in
  if actual_bytes > max_wire_bytes then
    Error (Wire_exceeds_max_bytes { actual_bytes; max_bytes = max_wire_bytes })
  else Ok wire

let build_head_summary ~keeper_id ~corporation_id ~turn_seq ~checkpoint_sha256
    ~checkpoint_bytes ~carried_message_count ~estimated_prompt_tokens
    ~context_window_tokens ~tool_schema_bytes ~memory_recall_bytes
    ~resolved_model_id ~raw_tail_preview =
  let keeper_id = String.trim keeper_id in
  let resolved_model_id = String.trim resolved_model_id in
  if String.length keeper_id = 0 then
    Error (Invalid_summary_field "keeper_id must not be empty")
  else if String.length resolved_model_id = 0 then
    Error (Invalid_summary_field "resolved_model_id must not be empty")
  else if turn_seq < 0 || checkpoint_bytes < 0 || carried_message_count < 0 then
    Error
      (Invalid_summary_field
         "turn_seq, checkpoint_bytes and carried_message_count must be >= 0")
  else if context_window_tokens <= 0 then
    Error (Invalid_summary_field "context_window_tokens must be > 0")
  else if
    estimated_prompt_tokens < 0
    || tool_schema_bytes < 0
    || memory_recall_bytes < 0
  then Error (Invalid_summary_field "token and byte metrics must be >= 0")
  else
    let rec fit preview_cap =
      let preview = utf8_safe_prefix raw_tail_preview preview_cap in
      let candidate =
        {
          schema_version = current_schema_version;
          keeper_id;
          corporation_id;
          turn_seq;
          checkpoint_sha256;
          checkpoint_bytes;
          carried_message_count;
          estimated_prompt_tokens;
          context_window_tokens;
          tool_schema_bytes;
          memory_recall_bytes;
          resolved_model_id;
          tail_preview = preview;
        }
      in
      match encode_head_summary_wire candidate with
      | Ok _ -> Ok candidate
      | Error _ as err ->
          if preview_cap <= 0 then err else fit (preview_cap / 2)
    in
    fit 1024

let find_field fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Malformed_wire_json (Printf.sprintf "missing field %S" key))

let decode_string fields key =
  match find_field fields key with
  | Error _ as err -> err
  | Ok (`String s) -> Ok s
  | Ok _ ->
      Error
        (Malformed_wire_json (Printf.sprintf "field %S must be a string" key))

let decode_opt_string fields key =
  match find_field fields key with
  | Error _ as err -> err
  | Ok `Null -> Ok None
  | Ok (`String s) -> Ok (Some s)
  | Ok _ ->
      Error
        (Malformed_wire_json
           (Printf.sprintf "field %S must be string or null" key))

let decode_int fields key =
  match find_field fields key with
  | Error _ as err -> err
  | Ok (`Int n) -> Ok n
  | Ok _ ->
      Error
        (Malformed_wire_json (Printf.sprintf "field %S must be an integer" key))

let decode_head_summary_wire (wire : string) :
    (turn_head_summary, wire_error) result =
  let actual_bytes = String.length wire in
  if actual_bytes > max_wire_bytes then
    Error (Wire_exceeds_max_bytes { actual_bytes; max_bytes = max_wire_bytes })
  else
    match Yojson.Safe.from_string wire with
    | exception Yojson.Json_error msg -> Error (Malformed_wire_json msg)
    | `Assoc fields ->
        let ( let* ) = Result.bind in
        let* schema_version = decode_int fields "schema_version" in
        let* keeper_id = decode_string fields "keeper_id" in
        let* corporation_id = decode_opt_string fields "corporation_id" in
        let* turn_seq = decode_int fields "turn_seq" in
        let* checkpoint_sha256 = decode_string fields "checkpoint_sha256" in
        let* checkpoint_bytes = decode_int fields "checkpoint_bytes" in
        let* carried_message_count = decode_int fields "carried_message_count" in
        let* estimated_prompt_tokens =
          decode_int fields "estimated_prompt_tokens"
        in
        let* context_window_tokens =
          decode_int fields "context_window_tokens"
        in
        let* tool_schema_bytes = decode_int fields "tool_schema_bytes" in
        let* memory_recall_bytes = decode_int fields "memory_recall_bytes" in
        let* resolved_model_id = decode_string fields "resolved_model_id" in
        let* tail_preview = decode_string fields "tail_preview" in
        if schema_version <> current_schema_version then
          Error (Unsupported_schema_version schema_version)
        else
          Ok
            {
              schema_version;
              keeper_id;
              corporation_id;
              turn_seq;
              checkpoint_sha256;
              checkpoint_bytes;
              carried_message_count;
              estimated_prompt_tokens;
              context_window_tokens;
              tool_schema_bytes;
              memory_recall_bytes;
              resolved_model_id;
              tail_preview;
            }
    | _ -> Error (Malformed_wire_json "wire payload must be a JSON object")

let pressure_source_to_string = function
  | Tool_schema_pressure -> "tool_schema_pressure"
  | Memory_recall_pressure -> "memory_recall_pressure"
  | Transcript_history_pressure -> "transcript_history_pressure"
  | Balanced_budget -> "balanced_budget"

let forecast_next_request ~compaction_threshold_bps (h : turn_head_summary) :
    request_forecast =
  let utilization_bps =
    (h.estimated_prompt_tokens * 10000) / max 1 h.context_window_tokens
  in
  let headroom_tokens =
    max 0 (h.context_window_tokens - h.estimated_prompt_tokens)
  in
  let approx_total_bytes =
    max 1 (h.tool_schema_bytes + h.memory_recall_bytes + h.checkpoint_bytes)
  in
  let tool_share_bps = (h.tool_schema_bytes * 10000) / approx_total_bytes in
  let memory_share_bps = (h.memory_recall_bytes * 10000) / approx_total_bytes in
  let history_share_bps = (h.checkpoint_bytes * 10000) / approx_total_bytes in
  let dominant_pressure =
    if utilization_bps < 4000 && tool_share_bps < 3500 && memory_share_bps < 3500
    then Balanced_budget
    else if tool_share_bps >= memory_share_bps && tool_share_bps >= history_share_bps
    then Tool_schema_pressure
    else if memory_share_bps >= history_share_bps then Memory_recall_pressure
    else Transcript_history_pressure
  in
  {
    utilization_bps;
    dominant_pressure;
    should_compact_before_turn = utilization_bps >= compaction_threshold_bps;
    headroom_tokens;
  }

let request_forecast_to_yojson (f : request_forecast) : Yojson.Safe.t =
  `Assoc
    [
      ("utilization_bps", `Int f.utilization_bps);
      ("dominant_pressure", `String (pressure_source_to_string f.dominant_pressure));
      ("should_compact_before_turn", `Bool f.should_compact_before_turn);
      ("headroom_tokens", `Int f.headroom_tokens);
    ]

type turn_frame = {
  seq : int;
  role : string;
  payload_bytes : int;
  frame_sha256 : string;
  content : string;
}

type delta_cursor = {
  session_id : string;
  acked_seq : int;
  rolling_chain_sha256 : string;
}

type delta_slice =
  | Incremental_append of {
      from_seq_exclusive : int;
      to_seq_inclusive : int;
      frames : turn_frame list;
      new_cursor : delta_cursor;
      wire_bytes_saved : int;
    }
  | Cursor_diverged_full_resync of {
      reason : string;
      frames : turn_frame list;
      reset_cursor : delta_cursor;
    }

let make_turn_frame ~seq ~role ~content =
  {
    seq;
    role;
    payload_bytes = String.length content;
    frame_sha256 =
      sha256_hex (Printf.sprintf "%d:%s:%s" seq role content);
    content;
  }

let genesis_chain_seed session_id = sha256_hex ("genesis:" ^ session_id)

let step_chain prev_hash (f : turn_frame) =
  sha256_hex (Printf.sprintf "%s|%d|%s" prev_hash f.seq f.frame_sha256)

let compute_chain ~session_id frames =
  List.fold_left step_chain (genesis_chain_seed session_id) frames

let slice_resume_delta ~session_id ~cursor ~history =
  let sorted = List.sort (fun a b -> Int.compare a.seq b.seq) history in
  let final_seq =
    match List.rev sorted with
    | [] -> 0
    | last :: _ -> last.seq
  in
  let full_chain = compute_chain ~session_id sorted in
  let full_cursor =
    {
      session_id;
      acked_seq = final_seq;
      rolling_chain_sha256 = full_chain;
    }
  in
  match cursor with
  | None ->
      Incremental_append
        {
          from_seq_exclusive = 0;
          to_seq_inclusive = final_seq;
          frames = sorted;
          new_cursor = full_cursor;
          wire_bytes_saved = 0;
        }
  | Some prev ->
      if not (String.equal prev.session_id session_id) then
        Cursor_diverged_full_resync
          {
            reason =
              Printf.sprintf
                "session_id changed (%s -> %s)"
                prev.session_id
                session_id;
            frames = sorted;
            reset_cursor = full_cursor;
          }
      else
        let prefix, suffix =
          List.partition (fun f -> f.seq <= prev.acked_seq) sorted
        in
        let prefix_last_seq =
          match List.rev prefix with
          | [] -> 0
          | last :: _ -> last.seq
        in
        let prefix_chain = compute_chain ~session_id prefix in
        if
          prefix_last_seq <> prev.acked_seq
          || not (String.equal prefix_chain prev.rolling_chain_sha256)
        then
          Cursor_diverged_full_resync
            {
              reason =
                "prefix rolling SHA-256 mismatch (compaction or purge occurred)";
              frames = sorted;
              reset_cursor = full_cursor;
            }
        else
          let wire_bytes_saved =
            List.fold_left (fun acc f -> acc + f.payload_bytes) 0 prefix
          in
          Incremental_append
            {
              from_seq_exclusive = prev.acked_seq;
              to_seq_inclusive = final_seq;
              frames = suffix;
              new_cursor = full_cursor;
              wire_bytes_saved;
            }

type source_delivery_state =
  | Settled
  | Pending_retry of { failed_reason : string }

type gate_entry = {
  source_id : string;
  last_sha256 : string;
  observed_seq : int;
  skipped_unchanged_count : int;
  delivery_state : source_delivery_state;
}

type pending_source_wake = {
  source_id : string;
  candidate_sha256 : string;
  observed_seq : int;
  prior_skipped_count : int;
}

type probe_decision =
  | Probe_wake_changed of {
      previous_sha256 : string option;
      pending : pending_source_wake;
    }
  | Probe_wake_retry_failed_delivery of {
      failed_reason : string;
      pending : pending_source_wake;
    }
  | Probe_skip_unchanged_settled of {
      current_sha256 : string;
      updated_entry : gate_entry;
    }

let probe_source_payload ~entry ~source_id ~observed_seq ~payload =
  let current_sha256 = sha256_hex payload in
  match entry with
  | None ->
      Probe_wake_changed
        {
          previous_sha256 = None;
          pending =
            {
              source_id;
              candidate_sha256 = current_sha256;
              observed_seq;
              prior_skipped_count = 0;
            };
        }
  | Some prev ->
      if not (String.equal prev.last_sha256 current_sha256) then
        Probe_wake_changed
          {
            previous_sha256 = Some prev.last_sha256;
            pending =
              {
                source_id;
                candidate_sha256 = current_sha256;
                observed_seq;
                prior_skipped_count = prev.skipped_unchanged_count;
              };
          }
      else
        (match prev.delivery_state with
         | Pending_retry { failed_reason } ->
             Probe_wake_retry_failed_delivery
               {
                 failed_reason;
                 pending =
                   {
                     source_id;
                     candidate_sha256 = current_sha256;
                     observed_seq;
                     prior_skipped_count = prev.skipped_unchanged_count;
                   };
               }
         | Settled ->
             let updated_entry =
               {
                 prev with
                 observed_seq;
                 skipped_unchanged_count = prev.skipped_unchanged_count + 1;
               }
             in
             Probe_skip_unchanged_settled
               { current_sha256; updated_entry })

let commit_source_wake (pending : pending_source_wake) : gate_entry =
  {
    source_id = pending.source_id;
    last_sha256 = pending.candidate_sha256;
    observed_seq = pending.observed_seq;
    skipped_unchanged_count = pending.prior_skipped_count;
    delivery_state = Settled;
  }

let record_source_delivery_failure (pending : pending_source_wake)
    ~failed_reason : gate_entry =
  {
    source_id = pending.source_id;
    last_sha256 = pending.candidate_sha256;
    observed_seq = pending.observed_seq;
    skipped_unchanged_count = pending.prior_skipped_count;
    delivery_state = Pending_retry { failed_reason };
  }

let turn_frame_to_yojson (f : turn_frame) : Yojson.Safe.t =
  `Assoc
    [
      ("seq", `Int f.seq);
      ("role", `String f.role);
      ("payload_bytes", `Int f.payload_bytes);
      ("frame_sha256", `String f.frame_sha256);
      ("content_preview", `String (utf8_safe_prefix f.content 120));
    ]

let delta_cursor_to_yojson (c : delta_cursor) : Yojson.Safe.t =
  `Assoc
    [
      ("session_id", `String c.session_id);
      ("acked_seq", `Int c.acked_seq);
      ("rolling_chain_sha256", `String c.rolling_chain_sha256);
    ]

let delta_slice_to_yojson = function
  | Incremental_append
      {
        from_seq_exclusive;
        to_seq_inclusive;
        frames;
        new_cursor;
        wire_bytes_saved;
      } ->
      `Assoc
        [
          ("kind", `String "incremental_append");
          ("from_seq_exclusive", `Int from_seq_exclusive);
          ("to_seq_inclusive", `Int to_seq_inclusive);
          ("frames", `List (List.map turn_frame_to_yojson frames));
          ("new_cursor", delta_cursor_to_yojson new_cursor);
          ("wire_bytes_saved", `Int wire_bytes_saved);
        ]
  | Cursor_diverged_full_resync { reason; frames; reset_cursor } ->
      `Assoc
        [
          ("kind", `String "cursor_diverged_full_resync");
          ("reason", `String reason);
          ("frames", `List (List.map turn_frame_to_yojson frames));
          ("reset_cursor", delta_cursor_to_yojson reset_cursor);
        ]

let delivery_state_to_yojson = function
  | Settled -> `Assoc [ ("status", `String "settled") ]
  | Pending_retry { failed_reason } ->
      `Assoc
        [
          ("status", `String "pending_retry");
          ("failed_reason", `String failed_reason);
        ]

let delivery_state_of_yojson = function
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let* status = decode_string fields "status" in
      (match status with
       | "settled" -> Ok Settled
       | "pending_retry" ->
           let* failed_reason = decode_string fields "failed_reason" in
           Ok (Pending_retry { failed_reason })
       | other ->
           Error
             (Malformed_wire_json
                (Printf.sprintf "unknown delivery_state status %S" other)))
  | _ -> Error (Malformed_wire_json "delivery_state must be a JSON object")

let gate_entry_to_yojson (e : gate_entry) : Yojson.Safe.t =
  `Assoc
    [
      ("source_id", `String e.source_id);
      ("last_sha256", `String e.last_sha256);
      ("observed_seq", `Int e.observed_seq);
      ("skipped_unchanged_count", `Int e.skipped_unchanged_count);
      ("delivery_state", delivery_state_to_yojson e.delivery_state);
    ]

let gate_entry_of_yojson = function
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let* source_id = decode_string fields "source_id" in
      let* last_sha256 = decode_string fields "last_sha256" in
      let* observed_seq = decode_int fields "observed_seq" in
      let* skipped_unchanged_count =
        decode_int fields "skipped_unchanged_count"
      in
      let* raw_delivery = find_field fields "delivery_state" in
      let* delivery_state = delivery_state_of_yojson raw_delivery in
      Ok
        {
          source_id;
          last_sha256;
          observed_seq;
          skipped_unchanged_count;
          delivery_state;
        }
  | _ -> Error (Malformed_wire_json "gate_entry must be a JSON object")
