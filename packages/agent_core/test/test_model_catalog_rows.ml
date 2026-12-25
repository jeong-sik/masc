open Agent_core_test_deps
open Llm_provider

(* One [[models]] row, read the way the shipped list is read. *)
let row fields =
  Model_catalog.of_toml_string
    ~source:"model row"
    ("[[models]]\nmodel_id = \"row-fixture\"\n" ^ fields)
;;

let entry fields =
  match Result.map Model_catalog.model_entries (row fields) with
  | Ok [ entry ] -> entry
  | Ok ([] | _ :: _ :: _) -> failwith "one row was declared"
  | Error _ -> failwith ("the row was refused: " ^ fields)
;;

let rules =
  [ holds "a row that says something unknown is refused, not read as silence" (fun () ->
      List.for_all
        (fun fields -> Result.is_error (row fields))
        [ "suports_tools = true"
        ; "supported_models = []"
        ; "supported_models = [\"   \"]"
        ; "supported_models = [\"model-a\", \"model-a\"]"
        ; "task = \"chat\""
        ; "anthropic_thinking_control = \"guessing\""
        ; "anthropic_thinking_control = \"adaptive_only\""
        ; "ignored_sampling_parameters = [\"temp\"]"
        ; "base = \"not_a_preset\""
        ])
  ; holds "a declared value reads as its variant" (fun () ->
      (entry "task = \"transcription\"").task = Some Capability_vocab.Transcription
      && (entry "anthropic_thinking_control = \"adaptive_default\"").anthropic_thinking_control
         = Some Capability_vocab.Adaptive_default
      && (entry "ignored_sampling_parameters = [\"temperature\", \"top_p\"]")
           .ignored_sampling_parameters
         = Some [ Capability_vocab.Temperature; Capability_vocab.Top_p ])
  ; holds "an undeclared task stays undeclared" (fun () -> (entry "").task = None)
  ]
;;

let suites = [ "model rows", rules ]
