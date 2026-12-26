(** [Mutation.savePromptOverride] and [Mutation.deletePromptOverride]: they are
    made only over the texts that were read, only an operator sends them, and
    they answer with the prompt as it is now. *)

open Masc
open Alcotest
open Yojson.Safe.Util

let key = "test.plain"
let templated_key = "test.templated"
let dropped_key = "test.dropped"
let default_text = "the text of the file"

let write_prompt dir key ~variables body =
  Out_channel.with_open_bin
    (Filename.concat dir (key ^ ".md"))
    (fun channel ->
      Printf.fprintf channel
        "---\ndescription: a prompt\ncategory: test\ntemplate_variables: [%s]\n---\n%s"
        variables body)

let with_config f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path =
    Filename.temp_dir "masc-graphql-prompt-writes-" "" |> Unix.realpath
  in
  Fun.protect
    ~finally:(fun () ->
      Prompt_registry.clear ();
      Fs_compat.remove_tree base_path)
  @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let config = Workspace_utils.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let prompts = Filename.concat base_path "prompts" in
  Unix.mkdir prompts 0o755;
  write_prompt prompts key ~variables:"" default_text;
  write_prompt prompts templated_key ~variables:"facts" "known: {{facts}}";
  Prompt_registry.clear ();
  Prompt_registry.set_markdown_dir prompts;
  f ~config

let send ~config ?(caller = Masc_test_deps.operator_caller ()) query =
  let response = Masc_test_graphql.handle_query ~config ~caller ~query () in
  check bool "answers with HTTP 200" true (response.status = `OK);
  Yojson.Safe.from_string response.body

let errors json = match member "errors" json with `Null -> [] | list -> to_list list

let data ~config query =
  let json = send ~config query in
  check int "no field error" 0 (List.length (errors json));
  member "data" json

let override_fields = "id key value heldBackReason defaultMoved revision"

let prompt_fields =
  Printf.sprintf "id effective source revision override { %s }" override_fields

let prompt_id key = Graphql_node_ref.(encode (Prompt (Item key)))
let override_id key = Graphql_node_ref.(encode (Prompt (Override key)))

let node ~config id =
  data ~config
    (Printf.sprintf
       "{ node(id: %S) { __typename ... on PromptItem { %s } ... on \
        PromptOverride { %s } } }"
       id prompt_fields override_fields)
  |> member "node"

let read_prompt ~config key = node ~config (prompt_id key)
let text name json = json |> member name |> to_string
let typename = text "__typename"

(* A node as another path answers it, which asks for no type name. *)
let without_typename = function
  | `Assoc fields -> `Assoc (List.remove_assoc "__typename" fields)
  | json -> json

let save_mutation ~id ~revision value =
  Printf.sprintf
    {|mutation {
        savePromptOverride(input: {
          promptId: %S, value: %S, expectedRevision: %S
        }) {
          __typename
          ... on PromptOverrideSaved { prompt { %s } curatorRefresh { state } }
          ... on PromptOverrideMoved { prompt { %s } }
          ... on PromptOverrideRefused { reason }
        }
      }|}
    id value revision prompt_fields prompt_fields

let delete_mutation ~id ~revision =
  Printf.sprintf
    {|mutation {
        deletePromptOverride(input: { overrideId: %S, expectedRevision: %S }) {
          __typename
          ... on PromptOverrideDeleted { deletedId prompt { %s } }
          ... on PromptOverrideMoved { prompt { %s } }
          ... on PromptOverrideRefused { reason }
        }
      }|}
    id revision prompt_fields prompt_fields

let save ~config ~key ~revision value =
  data ~config (save_mutation ~id:(prompt_id key) ~revision value)
  |> member "savePromptOverride"

let delete ~config ~key ~revision =
  data ~config (delete_mutation ~id:(override_id key) ~revision)
  |> member "deletePromptOverride"

(* Two people have the same prompt open and save one after the other. *)
let test_a_write_replaces_only_what_was_read () =
  with_config @@ fun ~config ->
  let opened = read_prompt ~config key in
  check string "the default is in force" default_text (text "effective" opened);
  check bool "and nothing is saved" true (member "override" opened = `Null);
  let revision = text "revision" opened in
  let first = save ~config ~key ~revision "from the first" in
  check string "the first save is made" "PromptOverrideSaved" (typename first);
  check bool "the curator does not read this prompt" true
    (member "curatorRefresh" first = `Null);
  let saved = member "prompt" first in
  check string "on the same prompt" (prompt_id key) (text "id" saved);
  check string "whose text is the saved one" "from the first" (text "effective" saved);
  check string "from an override" "OVERRIDE" (text "source" saved);
  check bool "the prompt is what a read answers now" true
    (saved = without_typename (read_prompt ~config key));
  let second = save ~config ~key ~revision "from the second" in
  check string "the second is not" "PromptOverrideMoved" (typename second);
  check bool "it answers with the prompt as it is" true (saved = member "prompt" second);
  check string "nor is a text dropped that was not read" "PromptOverrideMoved"
    (typename (delete ~config ~key ~revision));
  check string "the first text is still in force" "from the first"
    (Prompt_registry.get_prompt key);
  let deleted = delete ~config ~key ~revision:(text "revision" saved) in
  check string "after reading it, it is dropped" "PromptOverrideDeleted"
    (typename deleted);
  check string "the answer names what is gone" (override_id key)
    (text "deletedId" deleted);
  check bool "the prompt is the one that was opened first" true
    (without_typename opened = member "prompt" deleted);
  check bool "and the saved text is no longer found" true
    (node ~config (override_id key) = `Null)

let test_a_text_the_prompt_cannot_take_is_refused () =
  with_config @@ fun ~config ->
  let revision = text "revision" (read_prompt ~config templated_key) in
  let refused = save ~config ~key:templated_key ~revision "{{unknown}}" in
  check string "refused" "PromptOverrideRefused" (typename refused);
  check bool "with a reason" true (text "reason" refused <> "");
  check bool "nothing is saved" true
    (member "override" (read_prompt ~config templated_key) = `Null)

(* A server keeps a saved text it cannot use. Without a prompt of its key the
   catalog's own list is the only place that shows it. *)
let test_a_text_without_a_prompt_can_be_dropped () =
  with_config @@ fun ~config ->
  let base_path = config.Workspace.base_path in
  let path =
    Filename.concat
      (Common.masc_dir_from_base_path ~base_path)
      Prompt_override_persistence.filename
  in
  (match
     Prompt_override_persistence.save ~path
       [ { Prompt_override_persistence.key = dropped_key
         ; value = "what the operator wrote"
         ; authored_against = "the default of then"
         ; template_variables = []
         } ]
   with
  | Ok () -> ()
  | Error error -> fail (Prompt_override_persistence.error_to_string error));
  Prompt_registry.restore_overrides base_path;
  let held_back () =
    data ~config
      (Printf.sprintf "{ prompts { heldBack { %s } } }" override_fields)
    |> member "prompts" |> member "heldBack" |> to_list
  in
  let saved =
    match held_back () with
    | [ saved ] -> saved
    | list -> failf "expected one saved text, found %d" (List.length list)
  in
  check string "by its id" (override_id dropped_key) (text "id" saved);
  check string "with its text" "what the operator wrote" (text "value" saved);
  check bool "and why it is not used" true (text "heldBackReason" saved <> "");
  check bool "the id finds the same" true
    (saved = without_typename (node ~config (override_id dropped_key)));
  check bool "no prompt has the key" true
    (read_prompt ~config dropped_key = `Null);
  let revision = text "revision" saved in
  check string "so a text cannot be saved for it" "PromptOverrideRefused"
    (typename (save ~config ~key:dropped_key ~revision "another text"));
  let deleted = delete ~config ~key:dropped_key ~revision in
  check string "it is dropped" (override_id dropped_key)
    (text "deletedId" deleted);
  check bool "there is no prompt to answer with" true
    (member "prompt" deleted = `Null);
  check int "and the catalog no longer lists it" 0 (List.length (held_back ()))

let test_who_and_what_it_names () =
  with_config @@ fun ~config ->
  let revision = text "revision" (read_prompt ~config key) in
  let one_error label json =
    check int label 1 (List.length (errors json));
    check bool (label ^ ": no answer") true (member "data" json = `Null)
  in
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  one_error "a worker may not save"
    (send ~config ~caller:worker
       (save_mutation ~id:(prompt_id key) ~revision "mine"));
  one_error "a worker may not delete"
    (send ~config ~caller:worker
       (delete_mutation ~id:(override_id key) ~revision));
  one_error "a saved text's id names no prompt"
    (send ~config (save_mutation ~id:(override_id key) ~revision "mine"));
  one_error "a prompt's id names no saved text"
    (send ~config (delete_mutation ~id:(prompt_id key) ~revision));
  one_error "a key is not an id"
    (send ~config (save_mutation ~id:key ~revision "mine"));
  check string "the default is still in force" default_text
    (Prompt_registry.get_prompt key)

let () =
  run "graphql_prompt_writes"
    [ ( "a saved text"
      , [ test_case "a write replaces only what was read" `Quick
            test_a_write_replaces_only_what_was_read
        ; test_case "a text the prompt cannot take is refused" `Quick
            test_a_text_the_prompt_cannot_take_is_refused
        ; test_case "one without a prompt can be dropped" `Quick
            test_a_text_without_a_prompt_can_be_dropped
        ; test_case "the caller and the id are checked first" `Quick
            test_who_and_what_it_names
        ] )
    ]
