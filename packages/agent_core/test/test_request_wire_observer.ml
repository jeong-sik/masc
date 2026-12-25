open Agent_core_test_deps
open Llm_provider
open Request_wire_observer

let rules =
  [ holds "observation measures the exact serialized body" (fun () ->
      let body = {|{"model":"m","messages":[]}|} in
      let actual =
        observation
          ~capture_id:(Some "request-1")
          ~provider:"openai"
          ~model:"m"
          ~http_codec:"openai_chat"
          ~stream:false
          ~body
      in
      actual.body_bytes = String.length body
      && String.equal actual.body_sha256 (Agent_core_sha256.hex body))
  ; holds "observer rejection remains typed" (fun () ->
      let observed =
        observation
          ~capture_id:None
          ~provider:"ollama"
          ~model:"m"
          ~http_codec:"ollama_chat"
          ~stream:true
          ~body:"{}"
      in
      match observe (fun _ -> Error { reason = "queue full" }) observed with
      | Error { observation = actual; cause = Observer_rejected { reason = "queue full" } } ->
        actual = observed
      | Error { cause = Observer_rejected _ | Observer_raised _; _ } | Ok () -> false)
  ; holds "ordinary observer exception becomes typed evidence" (fun () ->
      let observed =
        observation
          ~capture_id:None
          ~provider:"openai"
          ~model:"m"
          ~http_codec:"openai_chat"
          ~stream:false
          ~body:"{}"
      in
      match observe (fun _ -> failwith "observer unavailable") observed with
      | Error { cause = Observer_raised { message; _ }; _ } ->
        String.equal message "Failure(\"observer unavailable\")"
      | Error { cause = Observer_rejected _; _ } | Ok () -> false)
  ; holds "reserved observer exception propagates" (fun () ->
      let observed =
        observation
          ~capture_id:None
          ~provider:"openai"
          ~model:"m"
          ~http_codec:"openai_chat"
          ~stream:false
          ~body:"{}"
      in
      match observe (fun _ -> raise Sys.Break) observed with
      | exception Sys.Break -> true
      | Ok () | Error _ -> false)
  ]
;;

let suites = [ "request_wire_observer", rules ]
