(** The address of one REST read: the declaration's base address and the
    read's path, with the call's arguments percent-encoded into their places
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.4). A refusal is checked by its case and by its words. *)

module Address = Keeper_rest_address
module Provider = Keeper_oauth_provider
module Surface = Keeper_rest_surface

let check = Alcotest.check
let str = Alcotest.string

(* What a service declaration says before its [rest] table. *)
let service =
  [ {|id = "acme"|}
  ; {|label = "Acme"|}
  ; {|mcp_url = "https://mcp.acme.test/mcp"|}
  ; {|access_token_env = "ACME_ACCESS_TOKEN"|}
  ; {|expires_at_env = "ACME_ACCESS_TOKEN_EXPIRES_AT"|}
  ; {|refresh_token_file = "/home/keeper/.acme/refresh_token"|}
  ; {|renew_before_sec = 600|}
  ]
;;

let rest_of base_url reads : Surface.t =
  let contents =
    String.concat "\n"
      (service
      @ [ "[rest]"; Printf.sprintf {|base_url = "%s"|} base_url; {|token_env = "ACME_API_KEY"|} ]
      @ reads)
  in
  match Provider.load ~file_name:"acme" ~contents with
  | Error error -> Alcotest.failf "declaration rejected: %s" (Provider.error_to_string error)
  | Ok provider ->
    (match provider.Provider.rest with
     | Some rest -> rest
     | None -> Alcotest.fail "the declaration's [rest] table was dropped")
;;

(* One [[rest.reads.params]] table: a name and where it goes. *)
let param name place =
  [ "[[rest.reads.params]]"; Printf.sprintf {|name = "%s"|} name; Printf.sprintf {|in = "%s"|} place ]
;;

let read_lines name path params =
  [ "[[rest.reads]]"; Printf.sprintf {|name = "%s"|} name; {|description = "A read."|} ]
  @ [ Printf.sprintf {|path = "%s"|} path ]
  @ params
;;

(* One read: the things of one account, with an optional [limit] on the query. *)
let things =
  read_lines "list_things" "/v2/accounts/{account_id}/things"
    (param "account_id" "path" @ param "limit" "query" @ [ {|required = false|} ])
;;

let whoami = read_lines "whoami" "/v1/me" []

(* A declaration with both reads. *)
let declared = things @ whoami

let read_of (rest : Surface.t) name =
  match List.find_opt (fun (read : Surface.read) -> String.equal read.name name) rest.reads with
  | Some read -> read
  | None -> Alcotest.failf "the declaration has no read named %s" name
;;

let address rest read arguments = Address.address ~rest ~read ~arguments

(* The address, or the refusal as the test's failure. *)
let built rest read arguments =
  match address rest read arguments with
  | Ok address -> address
  | Error error -> Alcotest.failf "the arguments were refused: %s" (Address.error_to_string ~read error)
;;

(* Each case of refusal, as a word, and what was built where nothing was
   refused. *)
let refused_or_built = function
  | Ok address -> Alcotest.failf "%S was built from arguments that should be refused" address
  | Error Address.Not_an_object -> "not an object"
  | Error (Address.Given_twice _) -> "given twice"
  | Error (Address.Unknown _) -> "unknown"
  | Error (Address.Not_a_string _) -> "not a string"
  | Error (Address.Missing _) -> "missing"
  | Error (Address.Empty_path_value _) -> "empty path value"
  | Error (Address.Dot_path_value _) -> "dot path value"
  | Error (Address.Not_one_segment _) -> "not one segment"
;;

let words rest name arguments =
  let read = read_of rest name in
  Address.error_to_string ~read (Result.get_error (address rest read arguments))
;;

let test_the_address_starts_from_the_declaration_and_the_arguments_fill_their_places () =
  let at base_url =
    let rest = rest_of base_url things in
    built rest (read_of rest "list_things") (`Assoc [ ("account_id", `String "1234") ])
  in
  check str "the base address and the filled path" "https://api.example.test/v2/accounts/1234/things"
    (at "https://api.example.test");
  check str "a base address written with a final slash names the same read"
    "https://api.example.test/v2/accounts/1234/things" (at "https://api.example.test/");
  check str "a base address with a path of its own" "https://api.example.test/api/v2/accounts/1234/things"
    (at "https://api.example.test/api");
  check str "with a final slash after that path" "https://api.example.test/api/v2/accounts/1234/things"
    (at "https://api.example.test/api/");
  check (Alcotest.bool) "the address is https, as the declared base address is" true
    (String.starts_with ~prefix:"https://" (at "https://api.example.test"));
  let rest = rest_of "https://api.example.test" declared in
  check str "an optional query argument that is given"
    "https://api.example.test/v2/accounts/1234/things?limit=50"
    (built rest (read_of rest "list_things") (`Assoc [ ("account_id", `String "1234"); ("limit", `String "50") ]));
  check str "a read that takes no argument"
    "https://api.example.test/v1/me" (built rest (read_of rest "whoami") (`Assoc []))
;;

let test_a_name_that_is_twice_in_the_path_gets_one_value_in_both_places () =
  let reads = read_lines "moved" "/a/{x}/b/{x}" (param "x" "path") in
  let rest = rest_of "https://api.example.test" reads in
  check str "both places hold the encoded value"
    "https://api.example.test/a/a%2Bb/b/a%2Bb"
    (built rest (read_of rest "moved") (`Assoc [ ("x", `String "a+b") ]))
;;

let test_the_query_carries_the_given_query_arguments_in_declaration_order () =
  let reads = read_lines "search" "/v1/search" (param "q" "query" @ param "page" "query" @ [ {|required = false|} ]) in
  let rest = rest_of "https://api.example.test" reads in
  let read = read_of rest "search" in
  check str "the one given" "https://api.example.test/v1/search?q=kimchi"
    (built rest read (`Assoc [ ("q", `String "kimchi") ]));
  check str "both, as declared" "https://api.example.test/v1/search?q=kimchi&page=3"
    (built rest read (`Assoc [ ("page", `String "3"); ("q", `String "kimchi") ]))
;;

let test_only_the_unreserved_characters_stay_as_written () =
  check str "the unreserved characters" "AZaz09-._~" (Address.percent_encode "AZaz09-._~");
  check str "the reserved characters and the space"
    "%3F%23%25%2B%26%3D%3B%2F%3A%40%5C%22%7B%7D%60%27%21%28%29%2A%2C%5B%5D%7C%20"
    (Address.percent_encode "?#%+&=;/:@\\\"{}`'!()*,[]| ");
  check str "control characters" "%0A%0D%00%09%7F" (Address.percent_encode "\n\r\000\t\127");
  check str "a letter outside ASCII, as its UTF-8 bytes" "%C3%A9%ED%95%9C" (Address.percent_encode "\xc3\xa9\xed\x95\x9c");
  let rest = rest_of "https://api.example.test" declared in
  check str "a path argument"
    "https://api.example.test/v2/accounts/a%20b%20%3Fc%23d%25e%2Bf%26g%3Dh%3Bi/things"
    (built rest (read_of rest "list_things") (`Assoc [ ("account_id", `String "a b ?c#d%e+f&g=h;i") ]));
  check str "a query argument holding & = +, a space, a slash and a backslash"
    "https://api.example.test/v2/accounts/1/things?limit=x%26y%3Dz%2Bw%20%2F%5C"
    (built rest (read_of rest "list_things")
       (`Assoc [ ("account_id", `String "1"); ("limit", `String "x&y=z+w /\\") ]));
  check str "a value that is itself percent-encoded stays data, not a path"
    "https://api.example.test/v2/accounts/%252E%252E/things"
    (built rest (read_of rest "list_things") (`Assoc [ ("account_id", `String "%2E%2E") ]))
;;

let test_a_dot_an_empty_value_and_arguments_that_do_not_fit_are_refused () =
  let rest = rest_of "https://api.example.test" declared in
  let read = read_of rest "list_things" in
  let refused arguments = refused_or_built (address rest read arguments) in
  check str ".." "dot path value" (refused (`Assoc [ ("account_id", `String "..") ]));
  check str "." "dot path value" (refused (`Assoc [ ("account_id", `String ".") ]));
  check str "empty" "empty path value" (refused (`Assoc [ ("account_id", `String "") ]));
  check str "an argument the read does not declare" "unknown"
    (refused (`Assoc [ ("account_id", `String "1"); ("depth", `String "2") ]));
  check str "an argument given twice" "given twice"
    (refused (`Assoc [ ("account_id", `String "1"); ("account_id", `String "2") ]));
  check str "a number" "not a string" (refused (`Assoc [ ("account_id", `Int 7) ]));
  check str "null" "not a string" (refused (`Assoc [ ("account_id", `Null) ]));
  check str "an object" "not a string"
    (refused (`Assoc [ ("account_id", `Assoc [ ("id", `String "1") ]) ]));
  check str "a required argument that is not given" "missing"
    (refused (`Assoc [ ("limit", `String "5") ]));
  check str "arguments that are a list" "not an object" (refused (`List [ `String "1" ]));
  check str "arguments that are null" "not an object" (refused `Null);
  check str "arguments that are a string" "not an object" (refused (`String "1"));
  (* A value that only looks like a dot segment is one segment. *)
  check str "a space" "https://api.example.test/v2/accounts/%20/things"
    (built rest read (`Assoc [ ("account_id", `String " ") ]));
  check str "two dots and more" "https://api.example.test/v2/accounts/.../things"
    (built rest read (`Assoc [ ("account_id", `String "...") ]))
;;

(* A path argument is one segment of the path. A slash or a backslash in it
   is sent escaped, and a service that decodes the path before it routes
   would read it back as a boundary between segments, so the argument would
   choose the address. *)
let test_a_path_argument_is_one_segment () =
  let rest = rest_of "https://api.example.test" declared in
  let read = read_of rest "list_things" in
  let refused value = refused_or_built (address rest read (`Assoc [ ("account_id", `String value) ])) in
  check str "a slash" "not one segment" (refused "/");
  check str "a backslash" "not one segment" (refused "\\");
  check str "a value that climbs out of its place" "not one segment" (refused "a/../../b");
  check str "a slash inside an otherwise plain value" "not one segment" (refused "12/34");
  check str "a backslash at the end" "not one segment" (refused "1234\\");
  check str "a dot and a slash" "not one segment" (refused "./../");
  check str "the refusal names the argument"
    "the path argument account_id must be one segment of the path: it must not hold / or \\"
    (words rest "list_things" (`Assoc [ ("account_id", `String "a/../../b") ]))
;;

let test_the_refusal_names_the_argument_and_what_the_read_takes () =
  let rest = rest_of "https://api.example.test" declared in
  check str "an unknown argument"
    "the read list_things takes no argument depth; it takes account_id, limit"
    (words rest "list_things" (`Assoc [ ("account_id", `String "1"); ("depth", `String "2") ]));
  check str "a missing argument" "the argument account_id is required; it takes account_id, limit"
    (words rest "list_things" (`Assoc [ ("limit", `String "5") ]));
  check str "a value that is not a string" "the argument account_id must be a string"
    (words rest "list_things" (`Assoc [ ("account_id", `Int 1) ]));
  check str "an argument given twice" "the argument account_id is given twice"
    (words rest "list_things" (`Assoc [ ("account_id", `String "1"); ("account_id", `String "2") ]));
  check str "an empty path value" "the path argument account_id must not be empty"
    (words rest "list_things" (`Assoc [ ("account_id", `String "") ]));
  check str "a dot path value" "the path argument account_id must not be . or .."
    (words rest "list_things" (`Assoc [ ("account_id", `String "..") ]));
  check str "arguments that are not an object" "arguments must be an object"
    (words rest "list_things" (`List []));
  check str "a read that takes no argument" "the read whoami takes no argument depth; it takes none"
    (words rest "whoami" (`Assoc [ ("depth", `String "2") ]))
;;

let () =
  Alcotest.run "keeper_rest_address"
    [ ( "address",
        [ Alcotest.test_case "the address starts from the declaration and the arguments fill their places" `Quick
            test_the_address_starts_from_the_declaration_and_the_arguments_fill_their_places
        ; Alcotest.test_case "a name that is twice in the path gets one value in both places" `Quick
            test_a_name_that_is_twice_in_the_path_gets_one_value_in_both_places
        ; Alcotest.test_case "the query carries the given query arguments in declaration order" `Quick
            test_the_query_carries_the_given_query_arguments_in_declaration_order
        ; Alcotest.test_case "only the unreserved characters stay as written" `Quick
            test_only_the_unreserved_characters_stay_as_written
        ] )
    ; ( "refusal",
        [ Alcotest.test_case "a dot, an empty value and arguments that do not fit are refused" `Quick
            test_a_dot_an_empty_value_and_arguments_that_do_not_fit_are_refused
        ; Alcotest.test_case "a path argument is one segment" `Quick test_a_path_argument_is_one_segment
        ; Alcotest.test_case "the refusal names the argument and what the read takes" `Quick
            test_the_refusal_names_the_argument_and_what_the_read_takes
        ] )
    ]
;;
