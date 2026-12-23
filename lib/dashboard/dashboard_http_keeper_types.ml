let live_keeper_runtime_id_result (raw : string) :
    (string, [ `Unresolved of string ]) result =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then Error (`Unresolved raw) else Ok trimmed

let prompt_block_json key =
  let resolved = Prompt_registry.resolve_prompt key in
  `Assoc
    [
      ("key", `String key);
      ( "source",
        `String (Prompt_registry.prompt_source_to_string resolved.source) );
      ("text", `String resolved.effective);
    ]

let tokens_per_sec_json ~tokens ~latency_ms =
  if tokens <= 0 || latency_ms <= 0 then `Null
  else `Float ((float_of_int tokens *. 1000.0) /. float_of_int latency_ms)

let last_latency_ms_json latency_ms =
  if latency_ms <= 0 then `Null else `Int latency_ms

let decision_tail_max_bytes = 500_000
