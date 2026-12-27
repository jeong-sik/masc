let snapshot ~additional_secret_files ~base_path ~keeper_name =
  Keeper_secret_redaction.snapshot_with_additional_secret_files_waiting
    ~redact_identity_scalars:File_setting.(read redact_account_names)
    ~additional_secret_files
    ~base_path
    ~keeper_name
;;

(* Every byte the command printed is matched against the Keeper's own secret
   values and the known secret shapes. A long output goes to the worker pool,
   with the copy of the patterns that belongs to that worker's domain. The
   command has ended by now, so a turn cancelled here still gets the output
   back: its live stream and its capture must say how the command ended. *)
let output redaction ~stdout ~stderr =
  let mask redaction =
    let stdout = Keeper_secret_redaction.redact_text redaction stdout in
    let stderr = Keeper_secret_redaction.redact_text redaction stderr in
    stdout, stderr, if String.equal stderr "" then stdout else stdout ^ stderr
  in
  if String.length stdout + String.length stderr < Safe_ops.json_parse_offload_min_bytes
  then mask redaction
  else
    Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ (fun () ->
      mask (Keeper_secret_redaction.copy_for_current_domain redaction))
;;
