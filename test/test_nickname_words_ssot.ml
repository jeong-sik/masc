(* Nickname word lists. The agent-nickname adjective/animal vocabulary lives in
   [Nickname_words] (masc.config); the generator and the prefix reader of
   [Nickname] both use it, so a name the generator produces is always
   recognized. *)

open Alcotest

let test_generator_output_recognized () =
  (* Whatever adjective/animal [generate] picks, it is from the shared list, so
     its prefix is always found. *)
  check (option string) "a generated nickname gives back its agent type" (Some "qa")
    (Nickname.extract_agent_type (Nickname.generate "qa"))

let test_non_dictionary_rejected () =
  check (option string) "non-dictionary adjective is rejected (the list is consulted)" None
    (Nickname.extract_agent_type "qa-notword-fox")

(* Only a dictionary nickname has a stable prefix. The last segment of any other
   dashed name is not an agent type. *)
let test_dashed_names_without_a_dictionary_suffix_have_no_prefix () =
  List.iter
    (fun name ->
       check (option string) ("Nickname.extract_agent_type " ^ name) None
         (Nickname.extract_agent_type name))
    [ "claude-sonnet-5"; "vincent-dev"; "codex-mcp-client"; "gpt-4-turbo-preview" ];
  check (option string) "a bare name is its own type" (Some "codex")
    (Nickname.extract_agent_type "codex")

let () =
  run "nickname_words_ssot"
    [
      ( "ssot",
        [
          test_case "generator output recognized" `Quick
            test_generator_output_recognized;
          test_case "non-dictionary rejected" `Quick test_non_dictionary_rejected;
          test_case "dashed names without a dictionary suffix have no prefix" `Quick
            test_dashed_names_without_a_dictionary_suffix_have_no_prefix;
        ] );
    ]
