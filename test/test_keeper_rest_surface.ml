(** The [rest] table of a service declaration, read through the declaration
    loader. A refusal is checked by its message, so the field it names is the
    one the operator sees in the file. *)

let check = Alcotest.check
let str = Alcotest.string

(* What a service declaration says before any [rest] table. *)
let service =
  [ {|id = "acme"|}
  ; {|label = "Acme"|}
  ; {|mcp_url = "https://mcp.acme.test/mcp"|}
  ; {|access_token_env = "ACME_ACCESS_TOKEN"|}
  ; {|expires_at_env = "ACME_ACCESS_TOKEN_EXPIRES_AT"|}
  ; {|refresh_token_file = "/home/keeper/.acme/refresh_token"|}
  ; {|renew_before_sec = 600|}
  ]

let base_url = {|base_url = "https://api.figma.com"|}
let token_env = {|token_env = "FIGMA_API_KEY"|}
let description_line = {|description = "The top-level folders of one team."|}

let param =
  [ {|name = "team_id"|}; {|in = "path"|}; {|required = true|}
  ; {|description = "The team's numeric ID."|}
  ]

let read_named name path =
  [ Printf.sprintf {|name = "%s"|} name; description_line; Printf.sprintf {|path = "%s"|} path ]

let read = read_named "list_team_folders" "/v2/teams/{team_id}/folders"

(* A declaration whose [rest] table is assembled from its parts: the lines of
   the table, and for each read its lines and the lines of each parameter. *)
let declaration ?(rest = [ base_url; token_env ]) ?(reads = [ (read, [ param ]) ]) () =
  String.concat "\n"
    ( service @ [ "[rest]" ] @ rest
    @ List.concat_map
        (fun (one, params) ->
          "[[rest.reads]]" :: one
          @ List.concat_map (fun lines -> "[[rest.reads.params]]" :: lines) params)
        reads )

let load contents = Keeper_oauth_provider.load ~file_name:"acme" ~contents

let rest_of contents =
  match load contents with
  | Error err ->
      Alcotest.failf "declaration rejected: %s" (Keeper_oauth_provider.error_to_string err)
  | Ok provider ->
      (match provider.Keeper_oauth_provider.rest with
       | Some rest -> rest
       | None -> Alcotest.fail "the declaration's [rest] table was dropped")

let place = function
  | Keeper_rest_surface.Path -> "path"
  | Keeper_rest_surface.Query -> "query"

let test_the_table_reads_with_every_field () =
  let rest =
    rest_of
      (declaration
         ~rest:[ base_url; token_env; {|token_header = "X-Figma-Token"|}; {|token_prefix = ""|} ]
         ())
  in
  check str "base_url" "https://api.figma.com" rest.Keeper_rest_surface.base_url;
  check str "token_env" "FIGMA_API_KEY" rest.Keeper_rest_surface.token_env;
  check str "token_header" "X-Figma-Token" rest.Keeper_rest_surface.token_header;
  check str "token_prefix" "" rest.Keeper_rest_surface.token_prefix;
  (match rest.Keeper_rest_surface.reads with
   | [ one ] ->
       check str "name" "list_team_folders" one.Keeper_rest_surface.name;
       check str "description" "The top-level folders of one team."
         one.Keeper_rest_surface.description;
       check str "path" "/v2/teams/{team_id}/folders" one.Keeper_rest_surface.path;
       (match one.Keeper_rest_surface.params with
        | [ p ] ->
            check str "parameter name" "team_id" p.Keeper_rest_surface.name;
            check str "in" "path" (place p.Keeper_rest_surface.in_);
            check Alcotest.bool "required" true p.Keeper_rest_surface.required;
            check str "parameter description" "The team's numeric ID."
              p.Keeper_rest_surface.description
        | _ -> Alcotest.fail "one parameter is declared")
   | _ -> Alcotest.fail "one read is declared")

(* The prefix follows the header: [Bearer ] for [Authorization], nothing for
   any other header. *)
let test_header_and_prefix_default_together () =
  let header_and_prefix rest =
    let rest = rest_of (declaration ~rest:(base_url :: token_env :: rest) ()) in
    (rest.Keeper_rest_surface.token_header, rest.Keeper_rest_surface.token_prefix)
  in
  check (Alcotest.pair str str) "no header is named" ("Authorization", "Bearer ")
    (header_and_prefix []);
  check (Alcotest.pair str str) "Authorization is named" ("Authorization", "Bearer ")
    (header_and_prefix [ {|token_header = "Authorization"|} ]);
  check (Alcotest.pair str str) "another header is named" ("X-Figma-Token", "")
    (header_and_prefix [ {|token_header = "X-Figma-Token"|} ]);
  (* A field name does not differ by case. *)
  check (Alcotest.pair str str) "lowercase authorization is named" ("authorization", "Bearer ")
    (header_and_prefix [ {|token_header = "authorization"|} ]);
  check (Alcotest.pair str str) "uppercase AUTHORIZATION is named" ("AUTHORIZATION", "Bearer ")
    (header_and_prefix [ {|token_header = "AUTHORIZATION"|} ])

(* A parameter's description that is empty says what no description says. *)
let test_a_parameter_s_empty_description_is_as_good_as_none () =
  let at_path = [ {|name = "team_id"|}; {|in = "path"|} ] in
  let at_query = [ {|name = "q"|}; {|in = "query"|}; {|description = ""|} ] in
  let rest =
    rest_of
      (declaration
         ~reads:[ (read_named "list_team_folders" "/v2/teams/{team_id}", [ at_path; at_query ]) ]
         ())
  in
  (match rest.Keeper_rest_surface.reads with
   | [ one ] ->
       (match one.Keeper_rest_surface.params with
        | [ bare; empty ] ->
            check str "a parameter with no description" "" bare.Keeper_rest_surface.description;
            check str "a parameter with an empty description" ""
              empty.Keeper_rest_surface.description
        | _ -> Alcotest.fail "two parameters are declared")
   | _ -> Alcotest.fail "one read is declared")

let test_no_table_is_none () =
  match load (String.concat "\n" service) with
  | Error err ->
      Alcotest.failf "a declaration without [rest] was rejected: %s"
        (Keeper_oauth_provider.error_to_string err)
  | Ok provider ->
      check Alcotest.bool "absent is none" true
        (Option.is_none provider.Keeper_oauth_provider.rest)

(* A read takes no parameter until it says so. A {name} may be filled twice,
   and a query parameter may be optional. A parameter is required until the
   declaration says it is not. *)
let test_a_name_may_be_twice_and_a_query_parameter_optional () =
  let twice =
    ( read_named "list_a" "/a/{x}/b/{x}"
    , [ [ {|name = "x"|}; {|in = "path"|} ]
      ; [ {|name = "q"|}; {|in = "query"|}; {|required = false|} ]
      ; [ {|name = "p"|}; {|in = "query"|} ]
      ] )
  in
  let rest =
    rest_of (declaration ~reads:[ (read_named "list_team_folders" "/v2/teams", []); twice ] ())
  in
  (match rest.Keeper_rest_surface.reads with
   | [ none; two ] ->
       check (Alcotest.list str) "a read without parameters" []
         (List.map (fun (p : Keeper_rest_surface.param) -> p.name)
            none.Keeper_rest_surface.params);
       check str "path" "/a/{x}/b/{x}" two.Keeper_rest_surface.path;
       (match two.Keeper_rest_surface.params with
        | [ x; q; p ] ->
            check str "x" "path" (place x.Keeper_rest_surface.in_);
            check Alcotest.bool "a path parameter is required" true x.Keeper_rest_surface.required;
            check str "no description" "" x.Keeper_rest_surface.description;
            check str "q" "query" (place q.Keeper_rest_surface.in_);
            check Alcotest.bool "q is optional" true (not q.Keeper_rest_surface.required);
            check Alcotest.bool "p says no required and is required" true
              p.Keeper_rest_surface.required
        | _ -> Alcotest.fail "three parameters are declared")
   | _ -> Alcotest.fail "two reads are declared")

(* The loader's reason for refusing [contents], or a word saying it did not. *)
let refusal contents =
  match load contents with
  | Ok _ -> "accepted"
  | Error err -> Keeper_oauth_provider.error_to_string err

let refuses (message, contents) = check str message message (refusal contents)

let address_rule =
  "rest.base_url must be an https:// address with a host, using only letters, digits, - _ . / and :"

let name_rule =
  "rest.reads[0].name must be lowercase letters, digits and _, starting with a lowercase letter"

let host_rule =
  "rest.base_url must be an https:// address whose host the HTTP client reads as written"

let port_rule =
  "rest.base_url must be an https:// address whose port is one to five digits from 1 to 65535"

let path_rule =
  "rest.reads[0].path must be a path that starts with / but not //, with no ?, # or control character"

let header_rule =
  "rest.token_header must be an HTTP header name: letters, digits and !#$%&'*+-.^_`|~"

let env_rule =
  "rest.token_env must be a name of a secret entry: letters, digits and _, starting with a letter or _"

let brace_rule =
  "rest.reads[0].path must be a path whose {names} are closed and hold no brace"

let parameter_name_rule index =
  Printf.sprintf
    "rest.reads[0].params[%d].name must be lowercase letters, digits and _, starting with a lowercase letter"
    index

(* The header, the prefix and the key's name reach a request and a command
   line, so each is checked when the file is read. *)
let test_the_header_the_prefix_and_the_key_name_are_checked () =
  let at_header ?(prefix = []) header =
    declaration ~rest:([ base_url; token_env; header ] @ prefix) ()
  in
  List.iter
    (fun header -> refuses (header_rule, at_header header))
    [ {|token_header = "X Figma-Token"|}; {|token_header = "Figma-Token:"|}
    ; {|token_header = "X-Figma-Token\r\nInjected: 1"|}
    ];
  refuses
    ( "rest.token_prefix must be free of control characters"
    , at_header ~prefix:[ {|token_prefix = "Bearer \r\nX-Injected: 1"|} ]
        {|token_header = "X-Figma-Token"|} );
  (* The name of a secret entry has one shape. Any other name holds no key. *)
  let key_named env = declaration ~rest:[ base_url; env ] () in
  List.iter
    (fun env -> refuses (env_rule, key_named env))
    [ {|token_env = "FIGMA API KEY"|}; {|token_env = " FIGMA_API_KEY "|}
    ; {|token_env = "FIGMA=KEY"|}; {|token_env = "FIGMA-KEY"|}; {|token_env = "FIGMA.KEY"|}
    ; {|token_env = "1FIGMA"|}
    ];
  refuses ("rest.token_env must not be empty", key_named {|token_env = ""|});
  refuses ("rest.token_env must be a string", key_named {|token_env = 1|});
  List.iter
    (fun (env, name) ->
       check str "the name is kept as written" name
         (rest_of (key_named env)).Keeper_rest_surface.token_env)
    [ ({|token_env = "_team_key"|}, "_team_key")
    ; ({|token_env = "FIGMA_API_KEY_v2"|}, "FIGMA_API_KEY_v2")
    ]

let test_the_table_is_refused () =
  List.iter
    refuses
    [ ("rest must be a table", String.concat "\n" (service @ [ {|rest = "yes"|} ]))
    ; ("rest.extra is not a field of this file",
       declaration ~rest:[ base_url; token_env; {|extra = true|} ] ())
    ; ("rest.base_url is required", declaration ~rest:[ token_env ] ())
    ; ("rest.base_url must be a string", declaration ~rest:[ {|base_url = 1|}; token_env ] ())
    ; ("rest.token_env is required", declaration ~rest:[ base_url ] ())
    ; ("rest.reads is required", declaration ~reads:[] ())
    ; ("rest.reads must be an array of tables with at least one read",
       declaration ~rest:[ base_url; token_env; {|reads = []|} ] ~reads:[] ())
    ; ("rest.reads must be an array of tables",
       declaration
         ~rest:[ base_url; token_env; {|reads = { name = "list_team_folders" }|} ]
         ~reads:[] ())
    ; ("rest.reads[0] must be a table",
       declaration ~rest:[ base_url; token_env; {|reads = ["x"]|} ] ~reads:[] ())
    ]

(* The address must start with https:// and hold a host, and the host must be
   the one the HTTP client reads. The client reads [https://1.2.3.4.5/x] as
   host [1.2.3.4] and path [.5/x], so the Keeper's key would go to a host the
   operator did not write. It cannot read a digit run longer than an int. *)
let test_the_address_names_the_host_the_client_reads () =
  let at_base url = declaration ~rest:[ Printf.sprintf {|base_url = %s|} url; token_env ] () in
  let quoted url = declaration ~rest:[ Printf.sprintf {|base_url = "%s"|} url; token_env ] () in
  List.iter
    (fun url -> refuses (address_rule, at_base url))
    [ {|"https://api.figma.com@evil.com"|}
    ; {|'https://evil.com\@api.figma.com'|}
    ; {|"https://api.figma.com?x=1"|}
    ; {|"https://api.figma.com#f"|}
    ; {|"https:///v2"|}
    ; {|"https://:443/x"|}
    ; {|"https://"|}
    ; {|"http://api.figma.com"|}
    ];
  List.iter
    (fun url -> refuses (host_rule, at_base url))
    [ {|"https://1.2.3.4.5/x"|}; {|"https://1.2.3.4.5"|}; {|"https://1.2.3.4./x"|}
    ; {|"https://0.0.0.0.0"|}
    ; {|"https://1234567890123456789012345678901234567890/x"|}
    ];
  (* The client reads a port as a number. What is not one is no port to it,
     or becomes part of the path. *)
  List.iter
    (fun url -> refuses (port_rule, at_base url))
    [ {|"https://api.figma.com:99999999999999999999/x"|}
    ; {|"https://api.figma.com:-1/x"|}
    ; {|"https://api.figma.com:0/x"|}
    ; {|"https://api.figma.com:65536/x"|}
    ; {|"https://api.figma.com:443:443/x"|}
    ; {|"https://api.figma.com:4a43/x"|}
    ];
  (* A host's case does not matter, an empty port is no port, and a short
     numeric host is read as written. *)
  List.iter
    (fun url -> check str "read as written" url (rest_of (quoted url)).Keeper_rest_surface.base_url)
    [ "https://HOST.example"; "https://host.example:/v2"; "https://127.1/x"
    ; "https://host:443/v2"; "https://host.example:8443/v2"
    ]

(* The table's reads and their parameters may be written inline. *)
let test_the_reads_may_be_inline () =
  let inline =
    {|reads = [{ name = "list_team_folders", description = "The top-level folders of one team.", path = "/v2/teams/{team_id}/folders", params = [{ name = "team_id", in = "path" }] }]|}
  in
  let rest = rest_of (declaration ~rest:[ base_url; token_env; inline ] ~reads:[] ()) in
  match rest.Keeper_rest_surface.reads with
  | [ one ] ->
      check str "name" "list_team_folders" one.Keeper_rest_surface.name;
      check str "description" "The top-level folders of one team." one.Keeper_rest_surface.description;
      check str "path" "/v2/teams/{team_id}/folders" one.Keeper_rest_surface.path;
      (match one.Keeper_rest_surface.params with
       | [ p ] ->
           check str "parameter" "team_id" p.Keeper_rest_surface.name;
           check str "in" "path" (place p.Keeper_rest_surface.in_);
           check Alcotest.bool "required by default" true p.Keeper_rest_surface.required
       | _ -> Alcotest.fail "one parameter is declared")
  | _ -> Alcotest.fail "one read is declared"

(* A declaration refused for a reason of its own names that reason, even when
   its [rest] table is wrong too. *)
let test_the_declaration_s_own_reason_comes_first () =
  let negative =
    List.map
      (fun line ->
         if String.equal line {|renew_before_sec = 600|} then {|renew_before_sec = -1|} else line)
      service
  in
  let reason = "renew_before_sec must be a non-negative integer" in
  (* No token_env, so the [rest] table alone would be refused. *)
  refuses (reason, String.concat "\n" (negative @ [ "[rest]"; base_url ]));
  refuses (reason, String.concat "\n" (negative @ [ "[rest]"; base_url; token_env ]))

let test_a_read_is_refused () =
  let with_parameters params lines = declaration ~reads:[ (lines, params) ] () in
  let without_parameter = with_parameters [] in
  List.iter
    refuses
    [ ("rest.reads[0].extra is not a field of this file",
       with_parameters [ param ] (read @ [ {|extra = true|} ]))
    ; ("rest.reads[0].name is required", with_parameters [ param ] [ description_line ])
    ; (name_rule, without_parameter (read_named "List_Team_Folders" "/v2/teams"))
    ; (name_rule, without_parameter (read_named "list-team-folders" "/v2/teams"))
      (* A digit or [_] cannot start it. *)
    ; (name_rule, without_parameter (read_named "1list_team_folders" "/v2/teams"))
    ; (name_rule, without_parameter (read_named "_list_team_folders" "/v2/teams"))
    ; ("rest.reads[1].name must be distinct from the other reads",
       declaration ~reads:[ (read, [ param ]); (read, [ param ]) ] ())
    ; ("rest.reads[0].description is required",
       with_parameters [] [ {|name = "list_team_folders"|}; {|path = "/v2/teams"|} ])
    ; ( "rest.reads[0].description must not be empty"
      , with_parameters []
          [ {|name = "list_team_folders"|}; {|description = "  "|}; {|path = "/v2/teams"|} ] )
    ; (path_rule, without_parameter (read_named "list_team_folders" "v2/teams"))
    ; (path_rule, without_parameter (read_named "list_team_folders" "//v2/teams"))
    ; (path_rule, without_parameter (read_named "list_team_folders" "/v2/teams?x=1"))
    ; (path_rule, without_parameter (read_named "list_team_folders" "/v2/teams#f"))
      (* The client reads an address up to a line break. *)
    ; (path_rule, without_parameter (read_named "list_team_folders" {|/v2/teams\n/else|}))
    ; (path_rule, without_parameter (read_named "list_team_folders" {|/v2/teams\t|}))
    ; (path_rule, without_parameter (read_named "list_team_folders" {|/v2/teams\r\nX: 1|}))
    ; ( "rest.reads[0].path must be a path with a path parameter for every {name}"
      , without_parameter read )
    ; ("rest.reads[0].params must be an array of tables",
       with_parameters [] (read @ [ {|params = "team_id"|} ]))
    ; ("rest.reads[0].params[0] must be a table",
       with_parameters [] (read @ [ {|params = ["x"]|} ]))
      (* A brace left open, closed with none open, or opened inside a name. *)
    ; (brace_rule, without_parameter (read_named "list_team_folders" "/v2/teams/{team_id"))
    ; (brace_rule, without_parameter (read_named "list_team_folders" "/v2/teams}"))
    ; (brace_rule, without_parameter (read_named "list_team_folders" "/v2/teams/{team{id}"))
    ]

let test_a_parameter_is_refused () =
  (* Each read declares one list of parameters. [naming] is a read whose path
     names {team_id}, and [naming_none] one whose path names no parameter. *)
  let of_read lines params = declaration ~reads:[ (lines, [ params ]) ] () in
  let naming = of_read read in
  let bare = read_named "list_team_folders" "/v2/teams" in
  let naming_none = of_read bare in
  let named name = [ Printf.sprintf {|name = "%s"|} name; {|in = "path"|} ] in
  let q = [ {|name = "q"|}; {|in = "query"|} ] in
  List.iter
    refuses
    [ ("rest.reads[0].params[0].extra is not a field of this file",
       naming (param @ [ {|extra = true|} ]))
    ; ("rest.reads[0].params[0].name is required", naming [ {|in = "path"|} ])
    ; ("rest.reads[0].params[0].name must not be empty", naming_none (named ""))
    ; ("rest.reads[0].params[0].name must be a {name} of the path", naming_none param)
    ; ( "rest.reads[0].params[0].required must be true for a path parameter"
      , naming [ {|name = "team_id"|}; {|in = "path"|}; {|required = false|} ] )
    ; ( "rest.reads[0].params[0].in must be \"path\" for a parameter named in the path"
      , naming [ {|name = "team_id"|}; {|in = "query"|} ] )
    ; ("rest.reads[0].params[0].in is required", naming_none [ {|name = "q"|} ])
    ; ("rest.reads[0].params[0].in must be a string", naming_none [ {|name = "q"|}; {|in = 1|} ])
    ; ( "rest.reads[0].params[0].in must be \"path\" or \"query\""
      , naming_none [ {|name = "q"|}; {|in = "header"|} ] )
    ; ( "rest.reads[0].params[0].required must be a boolean"
      , naming_none [ {|name = "q"|}; {|in = "query"|}; {|required = "yes"|} ] )
    ; ( "rest.reads[0].params[0].description must be a string"
      , naming_none [ {|name = "q"|}; {|in = "query"|}; {|description = 1|} ] )
    ; ( "rest.reads[0].params[1].name must be distinct from the other parameters"
      , declaration ~reads:[ (bare, [ q; q ]) ] () )
      (* A parameter's name has the shape of a read's name. *)
    ; (parameter_name_rule 0, naming_none [ {|name = "team id"|}; {|in = "path"|} ])
    ; (parameter_name_rule 0, naming_none [ {|name = "1q"|}; {|in = "query"|} ])
    ; (parameter_name_rule 0, naming_none [ {|name = "_q"|}; {|in = "query"|} ])
    ; ( parameter_name_rule 1
      , declaration
          ~reads:[ (bare, [ q; [ {|name = "Team ID"|}; {|in = "query"|} ] ]) ]
          () )
    ]

(* The fields of the answer that are kept. A list that would keep nothing, or
   that holds what is no name, is refused where the operator sees the file. *)
let test_the_fields_of_the_answer_are_names () =
  let with_fields line = declaration ~reads:[ (read @ line, [ param ]) ] () in
  let fields line =
    match (rest_of (with_fields line)).Keeper_rest_surface.reads with
    | [ one ] -> one.Keeper_rest_surface.fields
    | _ -> Alcotest.fail "one read is declared"
  in
  let names = Alcotest.(option (list string)) in
  check names "no list keeps the whole answer" None (fields []);
  check names "the names in their order" (Some [ "name"; "lastModified" ])
    (fields [ {|fields = ["name", "lastModified"]|} ]);
  List.iter
    (fun (message, line) -> refuses (message, with_fields [ line ]))
    [ ("rest.reads[0].fields must be an array with at least one name", {|fields = []|})
    ; ("rest.reads[0].fields must be an array of strings", {|fields = "name"|})
    ; ("rest.reads[0].fields[1] must be a string", {|fields = ["name", 1]|})
    ; ("rest.reads[0].fields[1] must not be empty", {|fields = ["name", " "]|})
    ; ("rest.reads[0].fields[1] must be distinct from the other fields", {|fields = ["name", "name"]|})
    ]

let () =
  Alcotest.run "keeper_rest_surface"
    [ ( "declaration"
      , [ Alcotest.test_case "the table reads with every field" `Quick
            test_the_table_reads_with_every_field
        ; Alcotest.test_case "the header and the prefix default together" `Quick
            test_header_and_prefix_default_together
        ; Alcotest.test_case "no table is none" `Quick test_no_table_is_none
        ; Alcotest.test_case "a name may be twice in a path and a query parameter optional"
            `Quick test_a_name_may_be_twice_and_a_query_parameter_optional
        ; Alcotest.test_case "a parameter's empty description is as good as none" `Quick
            test_a_parameter_s_empty_description_is_as_good_as_none
        ; Alcotest.test_case "the table is refused" `Quick test_the_table_is_refused
        ; Alcotest.test_case "the address names the host the client reads" `Quick
            test_the_address_names_the_host_the_client_reads
        ; Alcotest.test_case "the reads may be inline" `Quick test_the_reads_may_be_inline
        ; Alcotest.test_case "the declaration's own reason comes first" `Quick
            test_the_declaration_s_own_reason_comes_first
        ; Alcotest.test_case "a read is refused" `Quick test_a_read_is_refused
        ; Alcotest.test_case "a parameter is refused" `Quick test_a_parameter_is_refused
        ; Alcotest.test_case "the fields of the answer are names" `Quick
            test_the_fields_of_the_answer_are_names
        ; Alcotest.test_case "the header, the prefix and the key's name are checked" `Quick
            test_the_header_the_prefix_and_the_key_name_are_checked
        ] )
    ]
