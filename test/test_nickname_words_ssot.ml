(* Nickname word lists. The agent-nickname adjective/animal vocabulary lives in
   [Nickname_words] (masc.config); the generator ([Nickname]) and its strict
   classifier read it, so a name the generator produces is always recognized. *)

open Alcotest

let test_word_list_sizes () =
  check int "30 adjectives" 30 (Array.length Nickname_words.adjectives);
  check int "30 animals" 30 (Array.length Nickname_words.animals)

let test_canonical_words_present () =
  check bool "\"swift\" is an adjective" true
    (Array.exists (String.equal "swift") Nickname_words.adjectives);
  check bool "\"fox\" is an animal" true
    (Array.exists (String.equal "fox") Nickname_words.animals)

let test_generator_output_recognized () =
  (* Whatever adjective/animal [generate] picks, it is from the shared list, so
     the strict classifier always recognizes its own output. *)
  check bool "generated nickname is recognized as dictionary-generated" true
    (Nickname.is_dictionary_generated_nickname (Nickname.generate "qa"))

let test_non_dictionary_rejected () =
  check bool "non-dictionary adjective is rejected (the list is consulted)" false
    (Nickname.is_dictionary_generated_nickname "qa-notword-fox")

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
          test_case "word-list sizes pinned" `Quick test_word_list_sizes;
          test_case "canonical words present" `Quick test_canonical_words_present;
          test_case "generator output recognized" `Quick
            test_generator_output_recognized;
          test_case "non-dictionary rejected" `Quick test_non_dictionary_rejected;
          test_case "dashed names without a dictionary suffix have no prefix" `Quick
            test_dashed_names_without_a_dictionary_suffix_have_no_prefix;
        ] );
    ]
