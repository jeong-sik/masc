open Agent_core_test_deps
open Llm_provider
open Complete_sampling

let rules =
  [ (* --- gemini_url tests ---
    
       [gemini_url] reads [base_url] and [model_id] only, so each test takes the
       rest of its config from [Provider_config.make]. *)
    holds "gemini_url sync no api_key" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:"https://gen.googleapis.com/v1beta"
          ()
      in
      gemini_url ~config ~stream:false
      = "https://gen.googleapis.com/v1beta/models/gemini-3.7-flash:generateContent")
  ; holds "gemini_url sync with api_key" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:"https://gen.googleapis.com/v1beta"
          ~api_key:"mykey"
          ()
      in
      gemini_url ~config ~stream:false
      = "https://gen.googleapis.com/v1beta/models/gemini-3.7-flash:generateContent")
  ; holds "gemini_url stream with api_key" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:"https://gen.googleapis.com/v1beta"
          ~api_key:"mykey"
          ()
      in
      gemini_url ~config ~stream:true
      = "https://gen.googleapis.com/v1beta/models/gemini-3.7-flash:streamGenerateContent?alt=sse")
  ; holds "gemini_url stream no api_key" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:"https://gen.googleapis.com/v1beta"
          ()
      in
      gemini_url ~config ~stream:true
      = "https://gen.googleapis.com/v1beta/models/gemini-3.7-flash:streamGenerateContent?alt=sse")
  ; holds "gemini_url never leaks api_key even when set" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:"https://gen.googleapis.com/v1beta"
          ~api_key:"mykey"
          ()
      in
      let leaks url =
        Agent_core_strings.contains_substring ~haystack:url ~needle:"mykey"
      in
      (not (leaks (gemini_url ~config ~stream:false)))
      && not (leaks (gemini_url ~config ~stream:true)))
  ; holds "gemini_url empty base_url no trailing slash" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3.7-flash"
          ~base_url:""
          ()
      in
      gemini_url ~config ~stream:false = "/models/gemini-3.7-flash:generateContent")
  ]
;;

let suites = [ "complete_sampling", rules ]
