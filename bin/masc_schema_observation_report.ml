(* See the interface. *)

let write observer directory =
  let report = Schema_observation.snapshot observer in
  match
    Fs_compat.write_file_atomic_strict_staged
      (Filename.concat directory "report.json")
      ~write:(fun channel ->
        Schema_observation.write_report_json ~write:(output_string channel) report)
  with
  | Ok () -> ()
  | Error failure -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace

let log_other (error, backtrace) =
  Eio.traceln "schema-observe: additional failure: %s\n%s"
    (Printexc.to_string error)
    (Printexc.raw_backtrace_to_string backtrace)

let raise_if_reserved (error, backtrace) ~other =
  match Agent_core.Llm_provider.Reserved_exn.reraise_if_reserved error with
  | () -> ()
  | exception reserved ->
    log_other other;
    Printexc.raise_with_backtrace reserved backtrace

(* [Eio.Exn.combine] would discard a bare cancellation, so one leaves as it
   is. *)
let raise_both ~served ~report =
  raise_if_reserved served ~other:report;
  raise_if_reserved report ~other:served;
  let combined, backtrace = Eio.Exn.combine served report in
  Printexc.raise_with_backtrace combined backtrace

let around ~mode ~directory serve =
  Unix.mkdir directory 0o700;
  let observer = Schema_observation.create ~mode in
  (* Written once [within] has returned: every switch and pool job of the
     server has settled, and the report does not observe itself. *)
  match Schema_observation.within observer serve with
  | result ->
    write observer directory;
    result
  | exception error ->
    let served = error, Printexc.get_raw_backtrace () in
    (match write observer directory with
     | () -> Printexc.raise_with_backtrace error (snd served)
     | exception report_error ->
       raise_both ~served ~report:(report_error, Printexc.get_raw_backtrace ()))
