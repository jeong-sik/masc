(** See keeper_identity_rest_call.mli. *)

module Address = Keeper_rest_address
module Declarations = Keeper_oauth_declarations
module Surface = Keeper_rest_surface

(* ---- what a call says ---- *)

type call =
  | Listing of { provider : string }
  | Reading of { provider : string; operation : string; arguments : (string * Yojson.Safe.t) list }

let string_field (fields : (string * Yojson.Safe.t) list) name =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" -> Ok (Some value)
  | Some (`String _) -> Error (Printf.sprintf "%s must not be blank" name)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
    Error (Printf.sprintf "%s must be a string" name)
  | None -> Ok None
;;

let required fields name =
  match string_field fields name with
  | Ok (Some value) -> Ok value
  | Ok None -> Error (Printf.sprintf "%s is required" name)
  | Error message -> Error message
;;

(* The arguments, strictly. An unknown field or one given twice is refused
   before any declaration is read, and [operation] and [arguments] belong to
   [read] alone: a [list] that carries either meant something else. *)
let call (args : Yojson.Safe.t) : (call, string) result =
  match args with
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names <> List.length (List.sort_uniq String.compare names)
    then Error "keeper_identity_rest takes each argument once"
    else
      (match
         List.find_opt
           (fun (name, _) -> not (List.mem name [ "provider"; "action"; "operation"; "arguments" ]))
           fields
       with
       | Some (name, _) -> Error (Printf.sprintf "keeper_identity_rest takes no %s argument" name)
       | None ->
         let open Result.Syntax in
         let* provider = required fields "provider" in
         let* action = required fields "action" in
         let* operation = string_field fields "operation" in
         let* arguments =
           match List.assoc_opt "arguments" fields with
           | None -> Ok None
           | Some (`Assoc arguments) -> Ok (Some arguments)
           | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) ->
             Error "arguments must be an object"
         in
         (match action, operation, arguments with
          | "list", None, None -> Ok (Listing { provider })
          | "list", _, _ -> Error "operation and arguments are given with action list, which takes neither"
          | "read", Some operation, arguments ->
            Ok (Reading { provider; operation; arguments = Option.value arguments ~default:[] })
          | "read", None, _ -> Error "operation is required with action read"
          | other, _, _ -> Error (Printf.sprintf "action must be read or list, not %S" other)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "keeper_identity_rest takes an object"
;;

(* ---- whether the call is admitted ---- *)

type admitted =
  | Listing of Surface.t
  | Reading of { rest : Surface.t; name : string; url : string }

(* Every service that declares REST reads, in declaration order. *)
let declaring (declarations : Declarations.declaration list) =
  List.filter_map
    (fun declaration ->
       match declaration with
       | Declarations.Declared provider ->
         (match provider.Keeper_oauth_provider.rest with
          | Some rest -> Some (provider.Keeper_oauth_provider.id, rest)
          | None -> None)
       | Declarations.Unreadable _ -> None)
    declarations
;;

let names services = String.concat ", " (List.map fst services)

(* Which services this Keeper can read over REST, for a refusal that names
   what can be used instead. A switch store that does not read leaves the
   declaring services named, without a claim that they can be read. *)
let readable_sentence ~base_path ~keeper_name declaring =
  match declaring with
  | [] -> "No service declares REST reads."
  | _ :: _ ->
    (match Keeper_identity_switch.disabled_providers_for_keeper ~base_path ~keeper_name with
     | Error _ -> Printf.sprintf "Services that declare REST reads: %s." (names declaring)
     | Ok off ->
       (match List.filter (fun (id, _) -> not (List.mem id off)) declaring with
        | [] -> "Every service that declares REST reads is switched off for this Keeper."
        | on -> Printf.sprintf "Services this Keeper can read over REST: %s." (names on)))
;;

(* The service's [rest] table: a declared service that has one. Each
   refusal is one sentence, since a sentence naming what can be read
   follows it. *)
let service ~base_path ~keeper_name declarations provider_id =
  let refused detail =
    Error (detail ^ " " ^ readable_sentence ~base_path ~keeper_name (declaring declarations))
  in
  match List.find_opt (fun d -> String.equal (Declarations.id_of d) provider_id) declarations with
  | None -> refused (Printf.sprintf "No service is declared as %S." provider_id)
  | Some (Declarations.Unreadable { problem; _ }) ->
    refused (Printf.sprintf "The declaration of %s cannot be read: %s." provider_id problem)
  | Some (Declarations.Declared provider) ->
    (match provider.Keeper_oauth_provider.rest with
     | Some rest -> Ok rest
     | None -> refused (Printf.sprintf "No REST read is declared for %s." provider_id))
;;

let switched_on ~base_path ~keeper_name provider_id =
  match Keeper_identity_switch.disabled_providers_for_keeper ~base_path ~keeper_name with
  | Error problem -> Error (Printf.sprintf "%s cannot be read now: %s" provider_id problem)
  | Ok off when List.mem provider_id off ->
    Error (Printf.sprintf "An operator switched %s off for this Keeper" provider_id)
  | Ok _ -> Ok ()
;;

let declared_read (rest : Surface.t) operation =
  let takes = String.concat ", " (List.map (fun (read : Surface.read) -> read.name) rest.reads) in
  match List.find_opt (fun (read : Surface.read) -> String.equal read.name operation) rest.reads with
  | Some read -> Ok read
  | None -> Error (Printf.sprintf "The service declares no read named %S; its reads are: %s" operation takes)
;;

(* Three of the four checks of the design's table (section 2.3), each decided
   before any request is sent, and a refusal that says which one failed: the
   service is declared with a [rest] table, it is not switched off, and for a
   read the read is declared and the arguments fit. A listing passes the
   first two and needs neither a key nor a read.

   The fourth check, the key, is not made here. It is the caller's and comes
   last, so that a secret is read only when every other check has passed and
   a request is about to be sent. A call with a wrong operation and no key
   names the operation. *)
let admit ~base_path ~keeper_name args =
  let open Result.Syntax in
  let* asked = call args in
  let declarations = Declarations.all () in
  let provider_id = (match asked with Listing { provider } | Reading { provider } -> provider) in
  let* rest = service ~base_path ~keeper_name declarations provider_id in
  let* () = switched_on ~base_path ~keeper_name provider_id in
  match asked with
  | Listing _ -> Ok (Listing rest)
  | Reading { operation; arguments; _ } ->
    let* read = declared_read rest operation in
    let* url =
      Result.map_error
        (Address.error_to_string ~read)
        (Address.address ~rest ~read ~arguments:(`Assoc arguments))
    in
    Ok (Reading { rest; name = read.name; url })
;;
