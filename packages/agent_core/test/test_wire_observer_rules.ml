open Agent_core_test_deps
open Llm_provider
open Wire_observer

let rules =
  [ (* An [Authorization:] header value is hidden to the end of its line or quote
       span (#54414), so text that follows the token on the same line is hidden
       with it. The observer hands that redacted chunk through untouched. *)
    holds "observer receives one redacted observation with exact metadata" (fun () ->
      let authorization = "Authorization: Bearer opaque-token" in
      let observed = ref None in
      let result =
        observe
          (fun observation ->
             observed := Some observation;
             Ok ())
          ~capture_id:(Some "request-1")
          ~provider:"openai"
          ~model:"exact-model"
          ~chunk:("prefix " ^ authorization ^ " suffix")
      in
      result = Ok ()
      &&
      match !observed with
      | Some
          { capture_id = Some "request-1"
          ; provider = "openai"
          ; model = "exact-model"
          ; redacted_chunk = "prefix Authorization: Bearer [REDACTED]"
          } -> true
      | Some _ | None -> false)
  ; holds "caller rejection remains exact typed evidence" (fun () ->
      let rejection = { reason = "caller queue unavailable" } in
      match
        observe
          (fun _ -> Error rejection)
          ~capture_id:None
          ~provider:"anthropic"
          ~model:"exact-model"
          ~chunk:"chunk"
      with
      | Error
          { capture_id = None
          ; provider = "anthropic"
          ; model = "exact-model"
          ; cause = Observer_rejected actual
          } -> actual = rejection
      | Error { cause = Observer_rejected _ | Observer_raised _; _ } | Ok () -> false)
  ; holds "ordinary observer exception becomes typed evidence" (fun () ->
      match
        observe
          (fun _ -> failwith "observer unavailable")
          ~capture_id:(Some "request-2")
          ~provider:"ollama"
          ~model:"exact-model"
          ~chunk:"chunk"
      with
      | Error { cause = Observer_raised { message; _ }; _ } ->
        String.equal message "Failure(\"observer unavailable\")"
      | Error { cause = Observer_rejected _; _ } | Ok () -> false)
  ; holds "reserved observer exception preserves propagation" (fun () ->
      match
        observe
          (fun _ -> raise Sys.Break)
          ~capture_id:None
          ~provider:"openai"
          ~model:"exact-model"
          ~chunk:"chunk"
      with
      | exception Sys.Break -> true
      | Ok () | Error _ -> false)
  ]
;;

let suites = [ "wire_observer", rules ]
