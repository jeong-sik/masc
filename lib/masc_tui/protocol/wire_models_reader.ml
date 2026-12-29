open Wire_models
module G = Model_settings_graphql_t

open Result.Syntax
let unknown path token = Error (Printf.sprintf "%s: unknown value %S" path token)

let closed table path token =
  let named (value, name) = if String.equal name token then Some value else None in
  match List.find_map named table with
  | Some value -> Ok value
  | None -> unknown path token

let optional decode = function
  | None -> Ok None
  | Some value -> Result.map Option.some (decode value)

let each path decode items =
  let rec go index acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
        let* value = decode (Printf.sprintf "%s[%d]" path index) item in
        go (index + 1) (value :: acc) rest
  in
  go 0 [] items

let effort path token =
  match effort_of_token token with
  | Some effort -> Ok effort
  | None -> unknown path token

let billing =
  closed [ (Subscription, "SUBSCRIPTION"); (Api_key, "API_KEY"); (Local, "LOCAL") ]

let offer path (o : G.offer) : (offer, string) result =
  let* efforts = optional (each (path ^ ".efforts") effort) o.efforts in
  let* unverified_efforts =
    optional (each (path ^ ".unverifiedEfforts") effort) o.unverified_efforts
  in
  Ok
    {
      model = o.model;
      window = o.window;
      efforts;
      unverified_efforts;
      thinking_switch = o.thinking_switch;
      takes_tools = o.takes_tools;
      takes_images = o.takes_images;
      makes_images = o.makes_images;
      described = o.described;
    }
