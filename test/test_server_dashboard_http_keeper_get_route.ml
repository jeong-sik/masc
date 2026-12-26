(* The GET sub-route type. Every route is found by its own suffix, and no
   suffix ends another, which is why the order of the routes does not matter. *)

open Alcotest

module R = Server_dashboard_http_keeper_get_route

let prefix = "/api/v1/keepers/"

let pp ppf = function
  | None -> Format.pp_print_string ppf "None"
  | Some (R.Keeper (route, name)) ->
    Format.fprintf ppf "Keeper (%s, %S)" (R.suffix route) name
;;

let routed = testable pp ( = )

let test_each_route_is_found_by_its_suffix () =
  List.iter
    (fun route ->
       let suffix = R.suffix route in
       check
         routed
         suffix
         (Some (R.Keeper (route, "k")))
         (R.of_path (prefix ^ "k" ^ suffix)))
    R.all
;;

let test_no_suffix_ends_another () =
  List.iter
    (fun a ->
       List.iter
         (fun b ->
            if a <> b
            then
              check
                bool
                (Printf.sprintf "%s ends %s" (R.suffix a) (R.suffix b))
                false
                (String.ends_with ~suffix:(R.suffix a) (R.suffix b)))
         R.all)
    R.all
;;

let test_keeper_name () =
  let config path name =
    check routed path (Some (R.Keeper (R.Config, name))) (R.of_path (prefix ^ path))
  in
  config "a/b/config" "a/b";
  config " a /config" "a";
  (* The name is not percent-decoded. The handler refuses what is no name. *)
  config "a%2Fb/config" "a%2Fb";
  (* A name that is empty or blank after trimming is no route, so a handler
     never sees one. *)
  check routed "a blank name" None (R.of_path (prefix ^ " /config"));
  check routed "a form feed and a line break" None (R.of_path (prefix ^ "\012\r\n/config"));
  check routed "a route needs a name" None (R.of_path (prefix ^ "/config"))
;;

let test_composite () =
  check
    routed
    "one keeper"
    (Some (R.Keeper (R.Composite, "k")))
    (R.of_path (prefix ^ "k/composite"));
  check routed "a trailing slash" None (R.of_path (prefix ^ "composite/"))
;;

let test_not_a_route () =
  check routed "outside the prefix" None (R.of_path "/api/v1/keeper/k/config");
  check routed "no prefix" None (R.of_path "/k/config");
  check routed "empty" None (R.of_path "");
  check routed "unknown suffix" None (R.of_path (prefix ^ "k/unknown"));
  check routed "retired last-prompt suffix" None (R.of_path (prefix ^ "k/last-prompt"));
  check routed "the prefix alone" None (R.of_path prefix)
;;

(* The router judges the route it finds in the request path. The handler finds a
   route again in the request the auth gate hands it, so the two must find the
   same one. An escape such as [%63onfig] is no [config] to the router, and must
   not turn into one on the way to the handler. *)
let test_the_handler_reads_the_route_the_router_matched () =
  List.iter
    (fun path ->
       let request = Httpun.Request.create `GET (path ^ "?token=leak&light=true") in
       let handed = Server_auth_context.strip_single_user_auth_headers request in
       check
         routed
         path
         (R.of_path (Masc.Http_server_eio.Request.path request))
         (R.of_path (Masc.Http_server_eio.Request.path handed)))
    [ prefix ^ "k/config"
    ; prefix ^ "k/%63onfig"
    ; prefix ^ "k/c%6Fnfig"
    ; prefix ^ "k/runtime%2Dtrace"
    ; prefix ^ "%6B/config"
    ; prefix ^ "%ed%95%9c/config"
    ; prefix ^ "k/unknown"
    ]
;;

(* A key is judged the way a handler decodes it, so an escaped one is the same
   key. What stays is handed on in the bytes it came in. *)
let test_the_query_is_handed_on_without_credentials () =
  List.iter
    (fun (target, carries_token, handed) ->
       let request = Httpun.Request.create `GET target in
       check
         bool
         ("carries a token: " ^ target)
         carries_token
         (Server_auth_context.request_carries_any_query_token request);
       check
         string
         target
         handed
         (Server_auth_context.strip_single_user_auth_headers request).Httpun.Request.target)
    [ "/graphql", false, "/graphql"
    ; "/graphql?token=leak", true, "/graphql"
    ; "/graphql?%74ok%65n=leak&a=1", true, "/graphql?a=1"
    ; "/graphql?a=1&Access%5FToken=leak&b=2", true, "/graphql?a=1&b=2"
    ; "/graphql?a=1&token", true, "/graphql?a=1"
    ; "/graphql?m%65=spoof&agent=spoof&agent_name=spoof", false, "/graphql"
    ; ( "/graphql?query=%7Btoken%7D&v=%7B%22a%22%3A%5B1%2C2%5D%7D&s=a+b,c"
      , false
      , "/graphql?query=%7Btoken%7D&v=%7B%22a%22%3A%5B1%2C2%5D%7D&s=a+b,c" )
    ]
;;

let () =
  run
    "keeper_get_route"
    [ ( "of_path"
      , [ test_case
            "each route is found by its suffix"
            `Quick
            test_each_route_is_found_by_its_suffix
        ; test_case "no suffix ends another" `Quick test_no_suffix_ends_another
        ; test_case "keeper name" `Quick test_keeper_name
        ; test_case "composite" `Quick test_composite
        ; test_case "not a route" `Quick test_not_a_route
        ; test_case
            "the handler reads the route the router matched"
            `Quick
            test_the_handler_reads_the_route_the_router_matched
        ; test_case
            "the query is handed on without credentials"
            `Quick
            test_the_query_is_handed_on_without_credentials
        ] )
    ]
;;
